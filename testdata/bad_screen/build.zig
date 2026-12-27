//! The app's build: the studio's generated file wires zui, the packages
//! and the `project` module; the rest is the person's.

const std = @import("std");
const zui_project = @import("build/zui_project.zig");

/// The app and its tests, wired by the generated build file.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exe = b.addExecutable(.{
        .name = "badscreen",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize }),
    });
    zui_project.add(b, exe, .{ .target = target, .optimize = optimize });
    b.installArtifact(exe);
    b.step("run", "Run the app").dependOn(&b.addRunArtifact(exe).step);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = exe.root_module }));
    b.step("test", "Run the tests").dependOn(&tests.step);
}
