import AppKit
import AVFoundation
import Observation
import WebKit

// Record and Instant replay (T5.21 phase 5, Figma LP6). The page is pictured from the web view itself, a few times a
// second, so no Screen Recording permission is asked and nothing else on the screen is ever in it. While the pane
// is open the last 30 s are kept in memory (Instant replay); Record keeps every picture from its start. A clip is
// written to an MP4 on this Mac; the agent gets its path, a few key frames and what the page logged in that time.

/// One picture of the page, as JPEG.
struct PreviewFrame: Sendable, Equatable {
    let at: Date
    let jpeg: Data
}

/// The pictures kept while the pane is open: the last `window` seconds, plus everything since Record.
@MainActor
@Observable
final class PreviewReplay {
    /// Instant replay: how far back it reaches.
    static let window: TimeInterval = 30
    /// Pictures a second.
    static let interval: TimeInterval = 0.25
    /// Record stops itself after this long.
    static let longest: TimeInterval = 120
    /// The widest picture, in pixels: enough to read a page, small enough to keep many.
    static let width: CGFloat = 960
    /// Memory for pictures at most; the oldest go first past it.
    static let maxBytes = 48 << 20

    /// Record is on since then.
    private(set) var recordingSince: Date?
    /// The buffer is filling (the pane is on screen).
    private(set) var running = false

    @ObservationIgnored private(set) var frames: [PreviewFrame] = []
    @ObservationIgnored private var bytes = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private weak var view: WKWebView?
    @ObservationIgnored private var taking = false
    /// Settings › General › Preview › Instant replay: off, pictures are taken only while recording.
    @ObservationIgnored var keepsReplay = true
    /// Record reached `longest`: the model makes the clip.
    @ObservationIgnored var reachedLongest: () -> Void = {}

    /// Panes showing this page: moving the pane (Focus) shows the new one before the old one goes.
    @ObservationIgnored private var showing = 0

    /// A pane showing the page appeared: pictures start.
    func run(_ view: WKWebView) {
        self.view = view
        showing += 1
        guard timer == nil else { return }
        running = true
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = Self.interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A pane showing the page went. When none is left, pictures stop and the replay's go with them (a recording
    /// keeps its own).
    func pause() {
        showing = max(0, showing - 1)
        guard showing == 0 else { return }
        stop()
    }

    /// No more pictures, whatever shows.
    func stop() {
        showing = 0
        timer?.invalidate()
        timer = nil
        running = false
        if recordingSince == nil { drop() }
    }

    func drop() {
        frames = []
        bytes = 0
    }

    func startRecording(at now: Date = .now) {
        recordingSince = now
        tick()
    }

    /// Record stops: its pictures, from its start to now.
    func stopRecording(at now: Date = .now) -> [PreviewFrame] {
        guard let since = recordingSince else { return [] }
        recordingSince = nil
        let clip = Self.frames(frames, from: since, to: now)
        trim(now: now)
        return clip
    }

    /// Instant replay: the last 30 s (or as much as there is).
    func last(at now: Date = .now) -> [PreviewFrame] {
        Self.frames(frames, from: now.addingTimeInterval(-Self.window), to: now)
    }

    /// The pictures from `from` to `to`; the one showing at `from` (taken before it) opens the clip, retimed to it.
    nonisolated static func frames(_ all: [PreviewFrame], from: Date, to: Date) -> [PreviewFrame] {
        var out = all.filter { $0.at >= from && $0.at <= to }
        if let before = all.last(where: { $0.at < from }), out.first?.at != from {
            out.insert(PreviewFrame(at: from, jpeg: before.jpeg), at: 0)
        }
        return out
    }

    /// Keeps `window` seconds, or everything since Record, and never more than `maxBytes`. The picture showing at
    /// the cut stays, so a clip always has its first picture.
    func trim(now: Date = .now) {
        let cut = min(recordingSince ?? now, now.addingTimeInterval(-Self.window))
        if let keepFrom = frames.lastIndex(where: { $0.at <= cut }), keepFrom > 0 {
            bytes -= frames[..<keepFrom].reduce(0) { $0 + $1.jpeg.count }
            frames.removeFirst(keepFrom)
        }
        while bytes > Self.maxBytes, frames.count > 1 {
            bytes -= frames.removeFirst().jpeg.count
        }
    }

    func add(_ frame: PreviewFrame) {
        // A page that didn't change: the last picture holds, nothing new is kept.
        if frames.last?.jpeg == frame.jpeg { return }
        frames.append(frame)
        bytes += frame.jpeg.count
        trim(now: frame.at)
    }

    private func tick() {
        if let since = recordingSince, Date.now.timeIntervalSince(since) >= Self.longest {
            reachedLongest()
            return
        }
        // Replay off: nothing is kept unless Record is on.
        guard keepsReplay || recordingSince != nil else { return }
        // Only while it shows: a window behind others, minimized or on another Space takes no pictures.
        guard !taking, let view, let window = view.window, window.occlusionState.contains(.visible),
              view.bounds.width >= 1, view.bounds.height >= 1 else { return }
        taking = true
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        // In points: on a Retina screen the picture is twice as wide, so ask for half, and keep at most `width` pixels.
        let scale = max(view.window?.backingScaleFactor ?? 1, 1)
        config.snapshotWidth = NSNumber(value: Double(min(view.bounds.width, Self.width / scale)))
        let at = Date.now
        view.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    self.taking = false
                    return
                }
                let picture = cg
                Task { @MainActor [weak self] in
                    let jpeg = await Task.detached(priority: .utility) { PreviewClipWriter.jpeg(picture) }.value
                    guard let self else { return }
                    self.taking = false
                    if let jpeg, self.running || self.recordingSince != nil { self.add(PreviewFrame(at: at, jpeg: jpeg)) }
                }
            }
        }
    }
}

/// A clip made from the pictures (Figma LP6): its file on this Mac, how long it is, a few key frames for agents that
/// can't watch video, and the time it covers, for the page's log from then.
struct PreviewClip: Identifiable, Equatable, Sendable {
    let id = UUID()
    var file: URL
    var from: Date
    var to: Date
    /// Up to 4 pictures, evenly spread, the first and last included: JPEG.
    var keyFrames: [(at: TimeInterval, jpeg: Data)]
    /// The pages shown in that time.
    var pages: Int
    /// Record, or the last 30 s.
    var replay: Bool
    var note = ""

    var duration: TimeInterval { to.timeIntervalSince(from) }

    /// "0:12", "1:05".
    static func time(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.note == b.note }

    /// Up to `count` of `frames`, evenly spread, the first and the last always in.
    static func keyFrames(_ frames: [PreviewFrame], count: Int = 4) -> [(at: TimeInterval, jpeg: Data)] {
        guard let first = frames.first else { return [] }
        let picked: [PreviewFrame]
        if frames.count <= count {
            picked = frames
        } else {
            picked = (0..<count).map { frames[Int((Double($0) * Double(frames.count - 1) / Double(count - 1)).rounded())] }
        }
        return picked.map { ($0.at.timeIntervalSince(first.at), $0.jpeg) }
    }
}

/// Writing a clip: H.264 in an MP4, the frames at the times they were taken.
enum PreviewClipWriter {
    /// The clips' folder: `Clips` in Coral Terminal's data folder. Clips older than a week go when a new one is made.
    static var folder: URL { AgentGuard.appSupportFolder.appendingPathComponent("Clips", isDirectory: true) }

    nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }

    nonisolated static func image(_ jpeg: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A new clip's file, after clearing clips older than a week. Only the owner can read the folder.
    static func newFile(in folder: URL = folder, now: Date = .now) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let old = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in old where file.pathExtension == "mp4" {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > 7 * 24 * 3600 { try? files.removeItem(at: file) }
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = format.string(from: now)
        return folder.appendingPathComponent("preview-\(stamp)-\(UUID().uuidString.prefix(6)).mp4")
    }

    enum WriteError: Error { case noFrames, cantWrite }

    /// The frames into `file`, each held until the next, the last until `end`.
    nonisolated static func write(_ frames: [PreviewFrame], until end: Date, to file: URL) async throws {
        guard let first = frames.first, let opening = image(first.jpeg) else { throw WriteError.noFrames }
        // H.264 wants even sides.
        let width = max(2, opening.width & ~1), height = max(2, opening.height & ~1)
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw WriteError.cantWrite }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? WriteError.cantWrite }
        writer.startSession(atSourceTime: .zero)
        var times = frames.map { CMTime(seconds: $0.at.timeIntervalSince(first.at), preferredTimescale: 600) }
        var pictures = frames.map(\.jpeg)
        // The last picture holds to the end.
        let last = CMTime(seconds: max(end.timeIntervalSince(first.at), 0), preferredTimescale: 600)
        if let final = times.last, last > final, let jpeg = pictures.last {
            times.append(last)
            pictures.append(jpeg)
        }
        var previous = CMTime.invalid
        for (time, jpeg) in zip(times, pictures) where !previous.isValid || time > previous {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard let cg = image(jpeg), let buffer = pixelBuffer(cg, pool: adaptor.pixelBufferPool, width: width, height: height) else { continue }
            if adaptor.append(buffer, withPresentationTime: time) { previous = time }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: previous.isValid ? previous : .zero)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? WriteError.cantWrite }
    }

    /// `image` fit into a `width` × `height` frame on black.
    nonisolated private static func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool?, width: Int, height: Int) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        if made == nil {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        }
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let fit = min(CGFloat(width) / CGFloat(image.width), CGFloat(height) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        context.draw(image, in: CGRect(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2,
                                       width: size.width, height: size.height))
        return buffer
    }
}

/// What the agent reads with a clip (Figma LP6): the clip's path, the key frames in order, and the console errors
/// and failed requests from that time. The page's words are its own, cut short; the window scrubs secrets after.
enum PreviewClipMessage {
    static func text(_ clip: PreviewClip, url: URL, requests: [PreviewRequest], lines: [PreviewConsoleLine], images: Int) -> String {
        let what = clip.replay ? "The last \(PreviewClip.time(clip.duration)) of the preview" : "A \(PreviewClip.time(clip.duration)) recording of the preview"
        let times = clip.keyFrames.prefix(images).map { PreviewClip.time($0.at) }.joined(separator: ", ")
        let attached = images == 0 ? "no pictures attached" : "\(images) key frame\(images == 1 ? "" : "s") attached, in order, at \(times)"
        var out = ["\(what) of \(PreviewPolicy.shown(url)) (\(attached)).",
                   "The whole clip, if you can watch video: \(clip.file.path)"]
        let note = clip.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { out += ["", note] }
        let errors = lines.filter { $0.level == .error }
        if !errors.isEmpty {
            out += ["", "Console errors in that time:"]
            for line in errors.prefix(20) {
                let first = line.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
                out.append("- " + PreviewMark.clip(first, 300) + (line.source.map { " (\($0))" } ?? ""))
            }
            if errors.count > 20 { out.append("- and \(errors.count - 20) more") }
        }
        let failed = requests.filter(\.failed)
        if !failed.isEmpty {
            out += ["", "Failed requests in that time:"]
            for request in failed.prefix(20) {
                var answer = "failed"
                if let error = request.error {
                    answer = error
                } else if let status = request.status {
                    answer = status == 0 ? "no answer" : String(status)
                }
                out.append("- \(request.method) \(request.shown(on: url)) → \(answer)")
            }
            if failed.count > 20 { out.append("- and \(failed.count - 20) more") }
        }
        return out.joined(separator: "\n")
    }
}
