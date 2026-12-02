# pocketbootty

A terminal for the PocketBook PB 632 (Touch HD 3), built on libghostty-vt.

## Status

Working host and static ARMv7 musl build:

- libghostty-vt parses a VT stream.
- `stb_truetype` renders Liberation Mono (regular, bold, italic, bold italic) with configurable pixel size.
- A renderer draws the ghostty render state into a grayscale framebuffer in portrait or landscape.
- A PPM writer saves frames for inspection on a host.
- A Linux pty runner executes commands and renders the final screen.

Next steps: PB 632 framebuffer refresh ioctl, evdev touch and button input, on-screen keyboard, scrollback, selection, search, and optional root elevation.

## Build

The project needs Zig 0.17 and a ghostty source checkout.

```
# One time: put the ghostty source in vendor/ghostty.
# Apply patches/ghostty-tinyio-arm32.patch for 32-bit ARM builds.

nix develop
zig build
zig build test
./zig-out/bin/pocketbootty demo --out frame.ppm
./zig-out/bin/pocketbootty demo --landscape --font-size 32 --out frame-landscape.ppm
```

Cross build for the PB 632 (ARMv7, static musl):

```
zig build -Dtarget=arm-linux.3.10-musleabihf -Dcpu=cortex_a7 -Doptimize=ReleaseFast
```

## Ghostty dependency

`build.zig.zon` uses a path dependency on `vendor/ghostty`. This keeps the
build independent of Zig package downloads. Pin a ghostty commit and
apply the patch in `patches/` when you vendor it.

The build uses `.simd = false`. Ghostty's SIMD C++ helpers otherwise build
for the host architecture and the ARM link fails.

## Patch

`patches/ghostty-tinyio-arm32.patch` fixes a 32-bit ARM build error in
ghostty's TinyIo. TinyIo passes a 64-bit offset to Zig's raw `lseek` syscall
wrapper, whose offset argument is 32-bit on ARM. The patch calls libc
`lseek` when libc is linked. Musl uses a 64-bit `off_t`, so the offset fits.

## Fonts

`assets/fonts/` holds Liberation Mono (regular, bold, italic, bold italic) for
host builds and tests. On the PB 632, pocketbootty also checks `/ebrmain/fonts`
and `/ebrmain/share/fonts`.

## Device notes

Hardware observations from the physical PB 632 are recorded in `docs/device.md`.
Display writes and refresh ioctls are not wired yet.

## License

MIT. See `LICENSE`. Third-party notices: `third_party/stb_truetype.h` (public
domain / MIT) and `assets/fonts/LICENSE` (SIL OFL 1.1).
