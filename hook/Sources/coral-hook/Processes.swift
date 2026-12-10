#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif

/// What the ancestor walks need from a process: its parent, short name and controlling terminal.
struct ProcessFacts {
    let ppid: pid_t
    let comm: String
    let tty: String?
}

/// This machine's name, for the `remote` block.
func hostName() -> String {
    var buf = [CChar](repeating: 0, count: 256)
    guard gethostname(&buf, buf.count - 1) == 0 else { return "" }
    return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

#if os(macOS)

/// Finds `pid`'s kinfo_proc via sysctl.
private func procInfo(_ pid: pid_t) -> kinfo_proc? {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info
}

private func commName(_ info: kinfo_proc) -> String {
    var comm = info.kp_proc.p_comm
    return withUnsafePointer(to: &comm) {
        $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) {
            String(cString: $0)
        }
    }
}

private func ttyPath(_ info: kinfo_proc) -> String? {
    let dev = info.kp_eproc.e_tdev
    guard dev != -1, let name = devname(dev, mode_t(S_IFCHR)) else { return nil }
    return "/dev/" + String(cString: name)
}

func processFacts(_ pid: pid_t) -> ProcessFacts? {
    guard let info = procInfo(pid) else { return nil }
    return ProcessFacts(ppid: info.kp_eproc.e_ppid, comm: commName(info), tty: ttyPath(info))
}

func exePath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
    return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// `pid`'s argv via `KERN_PROCARGS2`: an int argc, the exec path, NUL padding, then the arguments.
func processArguments(_ pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
    let argc = buf.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
    var i = MemoryLayout<Int32>.size
    while i < size, buf[i] != 0 { i += 1 }  // exec path
    while i < size, buf[i] == 0 { i += 1 }  // padding
    var args: [String] = []
    while i < size, args.count < argc {
        let start = i
        while i < size, buf[i] != 0 { i += 1 }
        args.append(String(decoding: buf[start..<i], as: UTF8.self))
        i += 1
    }
    return args
}

/// Changes on every boot, so Coral can tell a rebooted server's reused pids apart.
func bootID() -> String? {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &buf, &size, nil, 0) == 0 else { return nil }
    let id = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    return id.isEmpty ? nil : id
}

#elseif os(Linux)

/// A /proc file's bytes. They report size 0, so read until EOF (capped at 1 MB).
private func readProcFile(_ path: String) -> [UInt8]? {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var bytes: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 4096)
    while bytes.count < 1 << 20 {
        let n = read(fd, &chunk, chunk.count)
        if n < 0 {
            if errno == EINTR { continue }
            return nil
        }
        if n == 0 { break }
        bytes.append(contentsOf: chunk[0..<n])
    }
    return bytes
}

/// Decodes /proc's `tty_nr` (a dev_t) into the device path for pseudo terminals and consoles.
func ttyName(_ ttyNr: Int) -> String? {
    guard ttyNr != 0 else { return nil }
    let major = (ttyNr >> 8) & 0xfff
    let minor = (ttyNr & 0xff) | ((ttyNr >> 12) & 0xfff00)
    switch major {
    case 136...143: return "/dev/pts/\((major - 136) * 256 + minor)"
    case 4 where minor < 64: return "/dev/tty\(minor)"
    case 4: return "/dev/ttyS\(minor - 64)"
    default: return nil
    }
}

/// From `/proc/<pid>/stat`: `pid (comm) state ppid pgrp session tty_nr ...`. comm may hold spaces and
/// parens, so it runs from the first "(" to the last ")".
func processFacts(_ pid: pid_t) -> ProcessFacts? {
    guard let bytes = readProcFile("/proc/\(pid)/stat"),
          let open = bytes.firstIndex(of: UInt8(ascii: "(")),
          let close = bytes.lastIndex(of: UInt8(ascii: ")")), open < close else { return nil }
    let comm = String(decoding: bytes[(open + 1)..<close], as: UTF8.self)
    let fields = bytes[(close + 1)...].split(separator: UInt8(ascii: " ")).map { String(decoding: $0, as: UTF8.self) }
    guard fields.count > 4, let ppid = pid_t(fields[1]), let ttyNr = Int(fields[4]) else { return nil }
    return ProcessFacts(ppid: ppid, comm: comm, tty: ttyName(ttyNr))
}

func exePath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    let n = readlink("/proc/\(pid)/exe", &buf, buf.count)
    guard n > 0 else { return nil }
    var path = String(decoding: buf[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    // Claude Code's updater replaces its binary while sessions still run it.
    if path.hasSuffix(" (deleted)") { path.removeLast(" (deleted)".count) }
    return path
}

/// `pid`'s argv from `/proc/<pid>/cmdline`: NUL-terminated arguments.
func processArguments(_ pid: pid_t) -> [String] {
    guard let bytes = readProcFile("/proc/\(pid)/cmdline") else { return [] }
    var args = bytes.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    if args.last == "" { args.removeLast() }
    return args
}

/// Changes on every boot, so Coral can tell a rebooted server's reused pids apart.
func bootID() -> String? {
    guard let bytes = readProcFile("/proc/sys/kernel/random/boot_id") else { return nil }
    let id = String(decoding: bytes, as: UTF8.self).filter { !$0.isWhitespace }
    return id.isEmpty ? nil : id
}

#endif
