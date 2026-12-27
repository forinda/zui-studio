//! A design document: frames and the shapes in them, as plain data. No
//! UI here: the canvas draws it, the layers panel lists it, the
//! properties panel edits it. Coordinates are document units (logical
//! pixels at 100 % zoom), every node's rect absolute, not relative to its
//! parent: moving a frame moves its children with it (`move`).

const std = @import("std");
const Color = @import("zui").Color;

const Document = @This();

/// Nodes a document holds, at most.
// ponytail: a fixed array, no allocation; a growing list once designs
// pass a few hundred nodes.
pub const max_nodes = 256;
/// A name's bytes, at most (longer ones are cut).
pub const max_name = 32;

/// What a node is.
pub const Kind = enum { frame, rectangle, ellipse, text };

/// A rectangle in document units.
pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    /// Whether the point is inside.
    pub fn contains(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
};

/// One frame or shape.
pub const Node = struct {
    kind: Kind,
    name_buf: [max_name]u8 = undefined,
    name_len: u8 = 0,
    rect: Rect,
    fill: Color,
    /// The frame it is in; null at the top level.
    parent: ?u16 = null,

    /// Its name, as the layers panel shows it.
    pub fn name(n: *const Node) []const u8 {
        return n.name_buf[0..n.name_len];
    }
};

/// A node as a design file keeps it (`zui.Persisted`'s plain values).
pub const StoredNode = struct {
    kind: Kind = .rectangle,
    name: std.ArrayList(u8) = .empty,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    /// 0xRRGGBBAA.
    fill: u32 = 0x000000ff,
    parent: ?u16 = null,
};

/// The document as a design file keeps it.
// ponytail: a JSON file in the studio's folder of the project, until
// screens are saved as their ZON (#1).
pub const Stored = struct {
    nodes: std.ArrayList(StoredNode) = .empty,
};

/// `d` into `out` (its lists reused).
pub fn store(d: *const Document, gpa: std.mem.Allocator, out: *Stored) !void {
    for (out.nodes.items) |*n| n.name.deinit(gpa);
    out.nodes.clearRetainingCapacity();
    try out.nodes.ensureTotalCapacity(gpa, d.len);
    for (d.nodes[0..d.len]) |*n| {
        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(gpa, n.name());
        out.nodes.appendAssumeCapacity(.{
            .kind = n.kind,
            .name = name,
            .x = n.rect.x,
            .y = n.rect.y,
            .w = n.rect.w,
            .h = n.rect.h,
            .fill = @as(u32, n.fill.r) << 24 | @as(u32, n.fill.g) << 16 | @as(u32, n.fill.b) << 8 | n.fill.a,
            .parent = n.parent,
        });
    }
}

/// A design file's document (untrusted): past `max_nodes` cut, numbers
/// that aren't finite 0 (others held within ±1e5), a parent that isn't
/// an earlier frame none.
pub fn fromStored(s: *const Stored) Document {
    var d: Document = .{};
    for (s.nodes.items) |n| {
        const k = d.len;
        const parent: ?u16 = if (n.parent) |pi| (if (pi < k and d.nodes[pi].kind == .frame) pi else null) else null;
        const c = n.fill;
        _ = d.add(n.kind, n.name.items, .{ .x = finite(n.x), .y = finite(n.y), .w = @max(0, finite(n.w)), .h = @max(0, finite(n.h)) }, .{ .r = @truncate(c >> 24), .g = @truncate(c >> 16), .b = @truncate(c >> 8), .a = @truncate(c) }, parent) catch break;
    }
    return d;
}

fn finite(v: f32) f32 {
    return if (std.math.isFinite(v)) std.math.clamp(v, -1e5, 1e5) else 0;
}

/// A hash of what's drawn (not the selection): a change to it is an edit.
pub fn hash(d: *const Document) u64 {
    var h = std.hash.Wyhash.init(0);
    for (d.nodes[0..d.len]) |*n| {
        h.update(std.mem.asBytes(&n.kind));
        h.update(n.name());
        h.update(std.mem.asBytes(&n.rect));
        h.update(&.{ n.fill.r, n.fill.g, n.fill.b, n.fill.a });
        h.update(std.mem.asBytes(&n.parent));
    }
    return h.final();
}

nodes: [max_nodes]Node = undefined,
len: u16 = 0,
/// The node selected, if any.
selected: ?u16 = null,

/// Adds a node; its index, or `error.Full`.
pub fn add(d: *Document, kind: Kind, name: []const u8, rect: Rect, fill: Color, parent: ?u16) error{Full}!u16 {
    if (d.len >= max_nodes) return error.Full;
    var n: Node = .{ .kind = kind, .rect = rect, .fill = fill, .parent = parent };
    const len = @min(name.len, max_name);
    @memcpy(n.name_buf[0..len], name[0..len]);
    n.name_len = @intCast(len);
    d.nodes[d.len] = n;
    d.len += 1;
    return d.len - 1;
}

/// Every node, in the order added (drawn in this order: later on top).
pub fn all(d: *Document) []Node {
    return d.nodes[0..d.len];
}

/// Selects node `i`, or nothing.
pub fn select(d: *Document, i: ?u16) void {
    d.selected = if (i) |k| (if (k < d.len) k else null) else null;
}

/// The topmost node under the point: shapes over the frames they're in.
pub fn hit(d: *const Document, x: f32, y: f32) ?u16 {
    var i = d.len;
    while (i > 0) {
        i -= 1;
        if (d.nodes[i].rect.contains(x, y)) return i;
    }
    return null;
}

/// Moves node `i` by (dx, dy), its children with it.
pub fn move(d: *Document, i: u16, dx: f32, dy: f32) void {
    for (d.nodes[0..d.len], 0..) |*n, k| {
        if (k == i or d.inside(@intCast(k), i)) {
            n.rect.x += dx;
            n.rect.y += dy;
        }
    }
}

/// Whether node `k` is somewhere inside node `i`.
fn inside(d: *const Document, k: u16, i: u16) bool {
    var p = d.nodes[k].parent;
    while (p) |q| : (p = d.nodes[q].parent) if (q == i) return true;
    return false;
}

/// How deep node `i` is: 0 at the top level.
pub fn depth(d: *const Document, i: u16) usize {
    var n: usize = 0;
    var p = d.nodes[i].parent;
    while (p) |q| : (p = d.nodes[q].parent) n += 1;
    return n;
}

/// The nodes as the layers panel lists them: each followed by what is
/// inside it. Returns how many it wrote into `out`.
pub fn layers(d: *const Document, out: *[max_nodes]u16) []u16 {
    var n: usize = 0;
    d.children(null, out, &n);
    return out[0..n];
}

fn children(d: *const Document, parent: ?u16, out: *[max_nodes]u16, n: *usize) void {
    for (d.nodes[0..d.len], 0..) |node, k| if (node.parent == parent) {
        out[n.*] = @intCast(k);
        n.* += 1;
        d.children(@intCast(k), out, n);
    };
}

/// The frame a point is in, topmost: where a new shape goes.
pub fn frameAt(d: *const Document, x: f32, y: f32) ?u16 {
    var i = d.len;
    while (i > 0) {
        i -= 1;
        if (d.nodes[i].kind == .frame and d.nodes[i].rect.contains(x, y)) return i;
    }
    return null;
}

/// The starting document: "Frame 1" with a few shapes in it.
pub fn sample() Document {
    var d: Document = .{};
    const frame = d.add(.frame, "Frame 1", .{ .x = 0, .y = 0, .w = 480, .h = 320 }, .hex(0xffffff), null) catch unreachable;
    _ = d.add(.rectangle, "Rectangle 1", .{ .x = 40, .y = 40, .w = 160, .h = 100 }, .hex(0x3584e4), frame) catch unreachable;
    _ = d.add(.ellipse, "Ellipse 1", .{ .x = 260, .y = 60, .w = 120, .h = 120 }, .hex(0xe66100), frame) catch unreachable;
    _ = d.add(.text, "Title", .{ .x = 40, .y = 220, .w = 200, .h = 40 }, .hex(0x241f31), frame) catch unreachable;
    return d;
}

const testing = std.testing;

test "add names nodes and refuses past max_nodes" {
    var d: Document = .{};
    const i = try d.add(.rectangle, "A very long name that is cut at thirty-two bytes", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expectEqual(0, i);
    try testing.expectEqual(max_name, d.nodes[i].name().len);
    for (1..max_nodes) |_| _ = try d.add(.rectangle, "r", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expectError(error.Full, d.add(.rectangle, "r", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null));
}

test "select takes a node or nothing, never one past the end" {
    var d = sample();
    d.select(1);
    try testing.expectEqual(1, d.selected);
    d.select(200);
    try testing.expectEqual(null, d.selected);
    d.select(null);
    try testing.expectEqual(null, d.selected);
}

test "hit finds the topmost node: a shape over its frame, the frame around it, nothing outside" {
    var d = sample();
    try testing.expectEqual(1, d.hit(50, 50));
    try testing.expectEqual(0, d.hit(5, 5));
    try testing.expectEqual(null, d.hit(-5, 5));
    try testing.expectEqual(0, d.frameAt(50, 50));
}

test "moving a frame moves what's in it; moving a shape moves it alone" {
    var d = sample();
    d.move(0, 10, 20);
    try testing.expectEqual(10, d.nodes[0].rect.x);
    try testing.expectEqual(60, d.nodes[1].rect.y);
    d.move(1, 5, 0);
    try testing.expectEqual(55, d.nodes[1].rect.x);
    try testing.expectEqual(270, d.nodes[2].rect.x);
}

test "layers list each node after its parent, with its depth" {
    var d = sample();
    _ = try d.add(.frame, "Frame 2", .{ .x = 600, .y = 0, .w = 100, .h = 100 }, .hex(0xffffff), null);
    _ = try d.add(.rectangle, "Late", .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .hex(0), 0);
    var buf: [max_nodes]u16 = undefined;
    try testing.expectEqualSlices(u16, &.{ 0, 1, 2, 3, 5, 4 }, d.layers(&buf));
    try testing.expectEqual(1, d.depth(5));
    try testing.expectEqual(0, d.depth(4));
}
