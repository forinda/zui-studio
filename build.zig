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
    // The studio's own build.zig.zon: the zui New Project's starter uses.
    exe.root_module.addAnonymousImport("studio.zon", .{ .root_source_file = b.path("build.zig.zon") });
    b.installArtifact(exe);
    // The notices for what zui compiles into the app, shipped with it.
    b.installDirectory(.{ .source_dir = zui_dep.namedLazyPath("licenses"), .install_dir = .prefix, .install_subdir = "share/licenses/zui-studio" });

    const run = b.addRunArtifact(exe);
    b.step("run", "Run zui Studio").dependOn(&run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names hold one of these") orelse &.{};
    const tests = b.addTest(.{ .root_module = exe.root_module, .filters = filters });
    const run_tests = b.addRunArtifact(tests);
    // Goldens are paths from the project's folder; ZUI_UPDATE_GOLDENS
    // decides what they do, so run every time.
    run_tests.setCwd(b.path("."));
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&run_tests.step);

    const studio = b.createModule(.{
        .root_source_file = b.path("src/project/project.zig"),
        .imports = &.{.{ .name = "zui", .module = zui }},
    });
    studio.addAnonymousImport("studio.zon", .{ .root_source_file = b.path("build.zig.zon") });
    // The studio's project operations on the command line
    // (`zig build project -- regenerate testdata/project`).
    const tool = b.addExecutable(.{
        .name = "zui-studio-project",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/project.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "studio", .module = studio }},
        }),
    });
    const run_tool = b.addRunArtifact(tool);
    run_tool.addPassthruArgs();
    run_tool.setCwd(b.path("."));
    b.step("project", "Run the studio's project operations (regenerate <dir>)").dependOn(&run_tool.step);

    // Projects built as a person would, `zig build` in their folder, offline:
    // zui from the studio's own package folder (`--system`). The test
    // project (a screen, an asset, an icon, a package) builds and its tests
    // pass; one whose screen doesn't fit its `App` fails naming the file.
    const pkg_dir = std.fs.path.dirname(b.fmt("{f}", .{zui_dep.builder.root})).?;
    const good = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "install", "test", "--system" });
    good.addDirectoryArg(b.graph.cwdRelativePath(pkg_dir));
    good.setCwd(b.path("testdata/project"));
    good.has_side_effects = true;
    good.expectExitCode(0);
    test_step.dependOn(&good.step);
    const bad = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "--system" });
    bad.addDirectoryArg(b.graph.cwdRelativePath(pkg_dir));
    bad.setCwd(b.path("testdata/bad_screen"));
    bad.has_side_effects = true;
    bad.expectExitCode(1);
    bad.addCheck(.{ .expect_stderr_match = "screens/main.zon:3:" });
    test_step.dependOn(&bad.step);
    // New Project's starter, written by the studio's code, builds and its
    // first frame's test passes.
    const new = b.addRunArtifact(tool);
    new.addArg("new");
    const starter_dir = new.addOutputDirectoryArg("My Notes");
    new.addArgs(&.{ "My Notes", "org.example.mynotes" });
    const starter = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "install", "test", "--system" });
    starter.addDirectoryArg(b.graph.cwdRelativePath(pkg_dir));
    starter.setCwd(starter_dir);
    starter.has_side_effects = true;
    starter.expectExitCode(0);
    test_step.dependOn(&starter.step);
}
