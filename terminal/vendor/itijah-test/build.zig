const std = @import("std");

// Runs vendored itijah's own tests (unit + UAX #9 conformance) against the
// uucode Ghostty pins, so the Zig 0.17 port is checked with the data we ship.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.option([]const u8, "lib", "itijah src/lib.zig").?;
    const ucd = b.option([]const u8, "ucd", "folder with BidiTest.txt").?;
    const fields: []const []const u8 = &.{ "bidi_class", "bidi_paired_bracket", "joining_type", "is_bidi_mirrored" };
    const uucode = b.dependency("uucode", .{ .target = target, .optimize = optimize, .fields = fields }).module("uucode");
    const mod = b.createModule(.{ .root_source_file = .{ .cwd_relative = lib }, .target = target, .optimize = optimize });
    mod.addImport("uucode", uucode);
    mod.addAnonymousImport("BidiTest", .{ .root_source_file = .{ .cwd_relative = b.fmt("{s}/BidiTest.txt", .{ucd}) } });
    mod.addAnonymousImport("BidiCharTest", .{ .root_source_file = .{ .cwd_relative = b.fmt("{s}/BidiCharacterTest.txt", .{ucd}) } });
    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "itijah tests").dependOn(&b.addRunArtifact(tests).step);
}
