# Research notes

Date: 2026-12-01. Target: PocketBook PB 632 (Touch HD 3).

Physical-device findings: see [device.md](device.md). In particular, the native
firmware uses the soft-float ABI, its framebuffer reports RGB332 fields,
and the memory dimensions are landscape. The static hard-float musl probe
ran successfully, but the full terminal has not run on hardware yet.
The questions in [questions.md](questions.md) replace the original list.

## libghostty-vt

- libghostty-vt is a portable C library for terminal emulation. The latest
  release is 1.0.2. The ghostty main branch carries 1.0.3-dev.
- The C ABI is stable from 1.0. The Zig module API is not stable.
- The library has no required dependencies beyond libc. It builds for Linux,
  macOS, iOS, Android, FreeBSD, Windows, WebAssembly, and bare metal.
- Build flags for the C library:
  `-Demit-lib-vt=true -Dapp-runtime=none -Doptimize=ReleaseFast`.
  Artifacts: `lib/libghostty-vt.a`, `lib/libghostty-vt.so`, and headers under
  `include/ghostty/`.
- The render API is the correct path for a custom renderer:
  `ghostty_render_state_new`, `ghostty_render_state_update`,
  `ghostty_render_state_row_iterator_new`, row cells, styles, colors, cursor.
  The formatter is only for snapshots.
- The key and mouse encoders turn input events into the correct escape
  sequences, including Kitty keyboard and mouse protocols.
- Build documentation: <https://lib.ghostty.org/vt/>.
- Ghostty packaging: `PACKAGING-LIBGHOSTTY.md`, `nix/libghostty-vt.nix`,
  `deps/packages.nix`.

## Prior art

### pbterm

- Author: Jens Thoms Toerring. C++ with CMake, GPL3. Last push 2018.
- Tested on PB622 and PB623 with firmware 4.x.
- Uses the PocketBook SDK and `inkview.h`: `OpenScreen`, `OpenFont`,
  `SetFont`, `DrawLine`, `ClearScreen`, `SoftUpdate`, `Repaint`,
  `OpenKeyboard`, `OpenCustomKeyboard`.
- Starts a shell on a pty with `forkpty`. Falls back to pipes when pty
  permissions fail.
- Keeps a line buffer. It does not implement a full VT parser: no CSI cursor
  addressing, no colors, no alternate screen.
- Has an on-screen menu, rotation, a custom keyboard layout, and a command
  file.
- Strength: native PocketBook integration. Weakness: no modern terminal
  semantics.

### KOReader terminal plugin

- Lua, part of KOReader. `plugins/terminal.koplugin/main.lua`.
- Implements VT52 plus some ANSI/VT100. Sets `TERM=vt52`.
- Opens `/dev/ptmx`, calls `grantpt`, `unlockpt`, forks, opens the slave,
  `setsid`, `TIOCSCTTY`, `dup2`, execs the shell.
- Reads with a chunk size of 80x40 bytes and feeds
  `input_widget:interpretAnsiSeq`.
- Uses `ScrollTextWidget` and `TextWidget` for display, not a pixel renderer.
  Refresh is scheduled from 1/32 s up to 5 s.
- On PocketBook, KOReader uses the inkview library for the screen and events.
  Raw input is optional when root is available.
- `frontend/device/pocketbook/device.lua` maps codename 632 to
  `PocketBook632`: model `PBTouchHDPlus`, `display_dpi = 300`,
  `isAlwaysPortrait = yes`, `usingForcedRotation = landscape_ccw`,
  `hasNaturalLight = yes`. It probes B288 SoC quirks and disables hardware
  invert.

## PB 632 platform

- PB 632 is the PocketBook Touch HD 3. Screen: 6 inch, 1072x1448,
  300 DPI, 16 grayscale levels. SoC: Allwinner B288 (ARMv7, Cortex-A7
  class). KOReader carries B288-specific display quirks.
- The terminal must handle an e-ink framebuffer and e-ink refresh modes.
  A raw `/dev/fb0` write may show content, but the waveform and ghosting
  behavior depend on the PocketBook driver.
- PocketBook firmware provides `libinkview.so` and the inkview API. The
  library is proprietary and version-specific.
- The device has an on-screen keyboard through inkview. A self-contained
  terminal can draw its own keyboard instead.

## Nix + Zig dependency management

- Ghostty's own packaging is the strongest reference:
  - `deps/packages.nix` maps every `build.zig.zon` package hash to a
    `fetchzip` or `fetchurl` derivation.
  - `nix/libghostty-vt.nix` builds with `zig build --system ${deps}` and
    passes `-Dlib-version-string`, `-Dcpu=baseline`, `-Doptimize`,
    `-Dapp-runtime=none`, `-Demit-lib-vt=true`, and `-Dsimd`.
  - The `--system` directory is a package cache keyed by the Zig package
    hash. This keeps the build offline and reproducible.
- `nix-community/zon2nix` generates a Nix expression from `build.zig.zon`.
  The local `ink` project uses `build.zig.zon.nix` and
  `zig build --system ${deps}` with `zig.hook`.
- `silversquirl/zig-flake` provides the Zig compiler; the local projects
  use it with `zls`. It does not manage Zig package dependencies.
- nixpkgs has `libghostty-vt` 0.1.0-unstable with Zig 0.16, and `ghostty`
  1.4.0 with Zig 0.17. The nixpkgs libghostty-vt is older than the
  current 1.0.2.
- Recommendation for this project:
  - Pin the ghostty source and build libghostty-vt with its own Nix
    expression (`--system` deps) for host packages.
  - For the ARM device, build with Zig directly. Nix cross-compilation
    adds work without a clear gain for the first device build.
  - Keep a plain `zig build` path for development. Use a path dependency
    on a local ghostty checkout, and a URL dependency with a hash for CI.

## Build findings

- Host C library build works:
  `zig build -Demit-lib-vt=true -Dapp-runtime=none -Doptimize=ReleaseFast`.
  A C example links and prints `Hello, world!`.
- The C library ARM build fails on 32-bit ARM in ghostty's TinyIo:
  TinyIo passes a 64-bit offset to Zig's raw `lseek` syscall wrapper, whose
  offset argument is 32-bit on ARM.
- The Zig module build for `arm-linux-musleabihf` succeeds with
  `.simd = false` and a TinyIo patch. The result is a statically linked
  32-bit ARM EABI5 executable.
- `simd = false` is required for cross builds. Without it, ghostty builds
  its SIMD C++ helpers (simdutf, highway) for the host architecture, and
  the ARM link fails.
- TinyIo patch: call libc `lseek` when libc is linked. Musl uses a 64-bit
  `off_t`, so the offset fits. The patch is in
  `patches/ghostty-tinyio-arm32.patch`.

## Skeleton

- Zig 0.17.1. Uses the ghostty Zig module through a path dependency on
  `vendor/ghostty`. `simd = false`, `link_libc = true`.
- `src/terminal.zig`: terminal and stream wrapper.
- `src/render.zig`: ghostty render state to a grayscale framebuffer.
  8x8 public domain font, scale 3, underline, strikethrough, inverse,
  bold, cursor. Optional invert for a light e-ink theme.
- `src/pty.zig`: raw Linux syscalls for the pty. `/dev/ptmx`, unlock,
  slave number, window size, fork, setsid, controlling terminal, dup2,
  execve, nonblocking master, poll and wait4.
- `src/ppm.zig`: P6 PPM writer for host inspection.
- `src/main.zig`: `demo`, `run`, and `info` commands.
- Verified:
  - `zig build test` passes.
  - `pocketbootty demo --out frame.ppm` writes a 1072x1448 frame with
    44x60 cells.
  - `pocketbootty run --command "ls --color=always -la /"` runs the
    command on a pty and renders the final screen.
- Not implemented: device framebuffer, e-ink refresh ioctls, evdev input,
  on-screen keyboard, scrollback UI, session management.

## Open issues

- The device framebuffer format and the e-ink refresh ioctl are unknown.
- The inkview library may be required for a good refresh policy. It is
  proprietary and version-specific.
- The 8x8 font is a placeholder. E-ink text needs a scalable font with
  proper hinting.
- The Zig module API is unstable. The C ABI is stable and may be a better
  long-term boundary.
