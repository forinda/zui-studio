# Contributing

Thanks for helping. zui Studio is pre-alpha; issues and small pull requests
are welcome.

- Zig 0.17 only, no dependency but zui. A missing piece of zui goes to
  [forinda/z-ui](https://github.com/forinda/z-ui) as an issue; the app works
  around it simply meanwhile.
- Tests first: a failing test, then the change. UI behavior is tested headless
  (`zui.headless.Window`, `zui.testing` finders), the first frame audited for
  accessibility.
- Before a pull request: `zig fmt --check src build.zig` and `zig build test`.
- Commits are conventional (`feat(canvas): ...`, `fix(layers): ...`).
- Every file starts with a `//!` header; public declarations get `///` docs;
  deliberate shortcuts get a `ponytail:` comment naming the limit.
