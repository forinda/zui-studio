//! A zui project as the studio's tools see it, for `tools/project.zig`:
//! its manifest, its generated build file and New Project's starter.

pub const Manifest = @import("Manifest.zig");
pub const build_file = @import("build_file.zig");
pub const starter = @import("starter.zig");
