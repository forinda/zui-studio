//! The canvas: the document drawn at the app's zoom and pan on a gray
//! ground, the selection outlined. With the Move tool a press selects
//! the node under it and a drag moves it; the shape tools draw a new
//! node from the press to the release (a click alone gives it a default
//! size) and hand back to Move; the Hand tool pans.

const std = @import("std");
const zui = @import("zui");
const App = @import("App.zig");
const Document = @import("Document.zig");

const Rect = zui.DrawList.Rect;
const Point = zui.Event.Point;

/// A press on the canvas, kept while the button is held.
pub const Drag = struct {
    on: bool = false,
    /// The node it moves or draws.
    node: ?u16 = null,
    /// Drawing a new node from `origin` (document units).
    drawing: bool = false,
    origin: [2]f32 = .{ 0, 0 },
    /// The pointer when last seen, pixels.
    last: Point = .{ .x = 0, .y = 0 },
};

/// Drawn smaller than this (document units) on release: a click, given
/// the tool's default size.
const click_size = 4;

/// Where the document's point is, in pixels.
fn toScreen(app: *const App, f: *const zui.Ui.Frame, rect: Rect, r: Document.Rect) Rect {
    const k = app.zoom * f.scale;
    return .{
        .x = @round(rect.x + app.pan[0] * f.scale + r.x * k),
        .y = @round(rect.y + app.pan[1] * f.scale + r.y * k),
        .w = @round(r.w * k),
        .h = @round(r.h * k),
    };
}

/// The document's point under a pixel.
fn toDoc(app: *const App, f: *const zui.Ui.Frame, rect: Rect, p: Point) [2]f32 {
    return .{
        ((p.x - rect.x) / f.scale - app.pan[0]) / app.zoom,
        ((p.y - rect.y) / f.scale - app.pan[1]) / app.zoom,
    };
}

fn defaultName(d: *const Document, kind: Document.Kind, buf: []u8) []const u8 {
    var n: usize = 1;
    for (d.nodes[0..d.len]) |node| n += @intFromBool(node.kind == kind);
    const word = switch (kind) {
        .frame => "Frame",
        .rectangle => "Rectangle",
        .ellipse => "Ellipse",
        .text => "Text",
    };
    return std.fmt.bufPrint(buf, "{s} {d}", .{ word, n }) catch word;
}

/// Takes the canvas's input, then draws it in `rect`.
pub fn draw(app: *App, f: *zui.Ui.Frame, rect: Rect) !void {
    const id = f.id(@src(), 0);
    const i = try f.interact(id, rect, .{ .click = true, .focus = true });
    const d = &app.doc;
    if (i.pressed) {
        const p = toDoc(app, f, rect, i.pressed_at);
        app.drag = .{ .on = true, .last = i.pressed_at, .origin = p };
        switch (app.tool) {
            .move => {
                d.select(d.hit(p[0], p[1]));
                app.drag.node = d.selected;
            },
            .hand => {},
            .frame, .rectangle, .ellipse, .text => |t| {
                const kind: Document.Kind = switch (t) {
                    .frame => .frame,
                    .rectangle => .rectangle,
                    .ellipse => .ellipse,
                    else => .text,
                };
                const fill: zui.Color = switch (kind) {
                    .frame => .hex(0xffffff),
                    .text => .hex(0x241f31),
                    else => .hex(0xc0bfbc),
                };
                const parent = if (kind == .frame) null else d.frameAt(p[0], p[1]);
                var buf: [Document.max_name]u8 = undefined;
                if (d.add(kind, defaultName(d, kind, &buf), .{ .x = p[0], .y = p[1], .w = 0, .h = 0 }, fill, parent)) |n| {
                    d.select(n);
                    app.drag.node = n;
                    app.drag.drawing = true;
                } else |_| app.drag.on = false;
            },
        }
    }
    if (app.drag.on) {
        if (f.pointer) |pt| {
            const k = f.scale * app.zoom;
            if (app.drag.drawing) {
                const n = &d.nodes[app.drag.node.?];
                const q = toDoc(app, f, rect, pt);
                n.rect = .{
                    .x = @min(app.drag.origin[0], q[0]),
                    .y = @min(app.drag.origin[1], q[1]),
                    .w = @abs(q[0] - app.drag.origin[0]),
                    .h = @abs(q[1] - app.drag.origin[1]),
                };
            } else if (app.tool == .hand) {
                app.pan[0] += (pt.x - app.drag.last.x) / f.scale;
                app.pan[1] += (pt.y - app.drag.last.y) / f.scale;
            } else if (app.drag.node) |n| {
                d.move(n, (pt.x - app.drag.last.x) / k, (pt.y - app.drag.last.y) / k);
            }
            app.drag.last = pt;
        }
        if (!i.active) {
            if (app.drag.drawing) {
                const n = &d.nodes[app.drag.node.?];
                if (n.rect.w < click_size and n.rect.h < click_size) {
                    n.rect.w = if (n.kind == .text) 160 else 100;
                    n.rect.h = if (n.kind == .text) 40 else 100;
                }
                app.tool = .move;
            }
            app.drag = .{};
        }
    }

    const sel_name = if (d.selected) |s| d.nodes[s].name() else "";
    try f.describe(.{ .id = id, .role = .image, .label = "Canvas", .value = sel_name, .bounds = rect });
    const ground: zui.Color = if (f.theme.scheme == .dark) .hex(0x2c2c2c) else .hex(0xe5e5e5);
    try f.draw(.{ .rect = .{ .bounds = rect, .color = ground } });
    const name_h = zui.widgets.controlHeight(f);
    for (d.all()) |*n| {
        const r = toScreen(app, f, rect, n.rect);
        switch (n.kind) {
            .frame => {
                try f.draw(.{ .rect = .{ .bounds = r, .color = n.fill } });
                try zui.widgets.labelDraw(f, .{ .x = r.x, .y = r.y - name_h, .w = r.w, .h = name_h }, n.name(), .{ .role = .caption, .color = f.theme.colors.text });
            },
            .rectangle => try f.draw(.{ .rect = .{ .bounds = r, .color = n.fill } }),
            // ponytail: an ellipse is a rect with fully rounded corners
            // (a circle when square, a pill otherwise); a path once
            // shapes get their own geometry.
            .ellipse => try f.draw(.{ .rect = .{ .bounds = r, .color = n.fill, .radius = .all(@min(r.w, r.h) / 2) } }),
            .text => try zui.widgets.labelDraw(f, r, n.name(), .{ .size = 16 * app.zoom, .color = n.fill }),
        }
    }
    if (d.selected) |s| {
        const r = toScreen(app, f, rect, d.nodes[s].rect);
        const t = @max(1, @round(2 * f.scale));
        try f.draw(.{ .border = .{ .bounds = .{ .x = r.x - t, .y = r.y - t, .w = r.w + 2 * t, .h = r.h + 2 * t }, .color = f.theme.colors.accent, .width = t } });
    }
    if (i.focused and f.focusVisible()) {
        const t = @max(1, @round(2 * f.scale));
        try f.draw(.{ .border = .{ .bounds = rect, .color = f.theme.colors.accent, .width = t } });
    }
}
