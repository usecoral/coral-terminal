import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// A text that shows each of its `frames` in turn, run by Coral (K6, docs/36 §9.4; herdr's `.frames(["⠋", "⠙", …], 90)`):
/// a spinner, "z zz zzz" over a sleeping agent, dots that grow. No code of the mod's runs for it.
///
///     text("⠋", { frames: ["⠋", "⠙", "⠹", "⠸"], interval: 90, label: "Working" })
///
/// It stands on the text's own words (else its first frame) under Reduce Motion, in Low Power Mode, while its window
/// doesn't show and when a tree holds more than `limit`. It keeps the room of its widest frame, so nothing beside it
/// moves. VoiceOver reads its `label`, else its own words, once, never each frame.
struct PartFramesModel: Equatable {
    let frames: [String]
    /// Seconds a frame shows.
    let interval: Double

    /// More texts with frames than this in one tree and none of them runs.
    static let limit = 16
    /// The most frames one text cycles through, and the longest one may be.
    static let most = PartFramesSpec.most
    static let longest = 200
    /// One frame shows at least this long: 20 changes a second at most (`PartFramesSpec.shortest`, said in the read
    /// below as a number for the guide's test).
    static let shortest = Double(PartFramesSpec.shortest)

    init?(_ node: PartNode) {
        guard node.type == PartPrimitive.text.rawValue, case .array(let items)? = node.props["frames"] else { return nil }
        let frames = items.prefix(Self.most).compactMap { $0.string.map { String($0.prefix(Self.longest)) } }
        // A frame with the words of Coral's own asks would cycle them onto whatever it sits on: no frames at all.
        guard frames.count >= 2, !frames.contains(where: { PartCheck.trustWord(in: $0) != nil }) else { return nil }
        self.frames = frames
        interval = Double(node.number("interval", in: 50...10_000) ?? 100) / 1_000
    }

    /// The frame `seconds` in.
    func frame(at seconds: Double) -> String {
        let step = Int((max(seconds, 0) / interval).rounded(.down))
        return frames[step % frames.count]
    }

    static func count(in tree: PartNode) -> Int {
        tree.children.reduce(PartFramesModel(tree) == nil ? 0 : 1) { $0 + count(in: $1) }
    }
}

extension EnvironmentValues {
    /// False when the tree holds more texts with frames than the host runs: then each stands still.
    @Entry var partRunsFrames = true
}

struct PartFramesText: View {
    let node: PartNode
    let model: PartFramesModel
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.partRunsFrames) private var allowed
    @State private var seen = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    /// What it shows when it doesn't run: the text's own words, else its first frame.
    var rest: String {
        let own = node.text("text") ?? ""
        return own.isEmpty ? model.frames[0] : String(own.prefix(PartFramesModel.longest))
    }

    /// The frame that takes the most room, by its characters: with `rest`, what holds the text's width. Two hidden
    /// texts, not one a frame.
    var widest: String { model.frames.max { $0.count < $1.count } ?? "" }

    var body: some View {
        let runs = PartLoop.runs(reduceMotion: reduceMotion, allowed: allowed, seen: seen, lowPower: lowPower)
        ZStack(alignment: Alignment(horizontal: node.horizontalAlignment, vertical: .center)) {
            // The widest frame holds the room, unseen.
            PartText.styled(Text(widest), node: node, family: look?.uiFont).hidden()
            PartText.styled(Text(rest), node: node, family: look?.uiFont).hidden()
            TimelineView(.animation(minimumInterval: model.interval, paused: !runs)) { timeline in
                PartText.styled(Text(runs ? model.frame(at: timeline.date.timeIntervalSinceReferenceDate) : rest), node: node,
                                family: look?.uiFont)
                    .contentTransition(.identity)
            }
        }
        .background(PartSeen { seen = $0 }.frame(width: 0, height: 0))
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.props["label"] == nil ? rest : node.label("label"))
        .accessibilityAddTraits(.isStaticText)
    }
}
