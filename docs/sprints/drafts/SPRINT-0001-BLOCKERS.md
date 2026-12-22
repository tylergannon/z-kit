# Sprint 0001 blockers

- **Normal Hyprland desktop, 2026-12-21.** The process maps a Z-Kit Todo surface on `wayland-1`, but a compositor capture of that surface's bounds shows the session lock screen covering it. The compositor does not deliver target window focus or pointer input while locked. AT-SPI queries exercised Add, rename and ordering behind the lock. The full walkthrough passed on rendered private Sway. The ordinary visible Hyprland run remained blocked at the final check.
- **macOS execution, 2026-12-21.** This environment has no macOS runner. The arm64 macOS Zig cross-check and C ABI object compilation succeeded. The portable tests were executed on Linux.
