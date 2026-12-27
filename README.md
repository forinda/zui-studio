# zui Studio

A visual UI designer in Zig, built from scratch on [zui](https://github.com/forinda/z-ui):
frames on a canvas, docked panels, designs saved as zui screens.

Status: **pre-alpha**. The first frame is in: a menu bar, a toolbar of tools,
Layers and Assets, the canvas and Properties in a dock layout whose tabs drag
between stacks, a status bar. Shapes are selected from the canvas or the
layers, moved by dragging or by their X and Y, and drawn with the Rectangle,
Ellipse, Frame and Text tools. File › New Project writes a starter project
(`zui.zon`, a generated `build/zui_project.zig`, screens, styles, assets,
icons) that builds with a plain `zig build run`; a project opened again comes
back as the studio left it. Designs aren't saved yet.

![zui Studio's window](testdata/studio.png)

## Build

Zig 0.17, nothing else: zui is fetched as a package and draws its own pixels,
talking to the system directly (Wayland or X11 on Linux).

```sh
zig build            # zig-out/bin/zui-studio, zui's notices in zig-out/share/licenses
zig build run        # open the window
zig build test       # the tests, the window driven headless
zig fmt --check src tools build.zig
```

Goldens are written with `ZUI_UPDATE_GOLDENS=1 zig build test`.

## Learn more

zui's docs: https://zui.forinda.org/

## License

MIT, see [LICENSE](LICENSE).
