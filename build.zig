//! zui Studio's build: the app (`zig build`, `zig build run`), its tests
//! (`zig build test`, run from the project's folder, where the goldens
//! are), and zui's notices installed beside it, as zui's getting started
//! guide says (https://zui.forinda.org/guide/getting-started).

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const zui_dep = b.dependency("z_ui", .{ .target = target, .optimize = optimize });
    const zui = zui_dep.module("zui");

    const exe = b.addExecutable(.{
        .name = "zui-studio",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    b.installArtifact(exe);
    // The notices for what zui compiles into the app, shipped with it.
    b.installDirectory(.{ .source_dir = zui_dep.namedLazyPath("licenses"), .install_dir = .prefix, .install_subdir = "share/licenses/zui-studio" });

    const run = b.addRunArtifact(exe);
    b.step("run", "Run zui Studio").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const run_tests = b.addRunArtifact(tests);
    // Goldens are paths from the project's folder; ZUI_UPDATE_GOLDENS
    // decides what they do, so run every time.
    run_tests.setCwd(b.path("."));
    run_tests.has_side_effects = true;
    b.step("test", "Run the tests").dependOn(&run_tests.step);
}
