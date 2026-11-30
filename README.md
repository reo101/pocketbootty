# pocketbootty

A terminal skeleton for the PocketBook PB 632 (Touch HD 3), built on libghostty-vt.

## Status

This is a skeleton. It proves the VT engine and the renderer end to end:

- libghostty-vt parses a VT stream.
- A renderer draws the ghostty render state into a grayscale framebuffer.
- A PPM writer saves the frame for inspection on a host.

The pty, framebuffer, and input layers are the next steps. They depend on
device details that are not known yet.

## Build

The project needs Zig 0.17 and a ghostty source checkout.

```
# One time: put the ghostty source in vendor/ghostty.
# Apply patches/ghostty-tinyio-arm32.patch for 32-bit ARM builds.

nix develop
zig build
./zig-out/bin/pocketbootty demo --out frame.ppm
```

Cross build for the PB 632 (ARMv7, static musl):

```
zig build -Dtarget=arm-linux-musleabihf -Dcpu=baseline -Doptimize=ReleaseFast
```

## Ghostty dependency

`build.zig.zon` uses a path dependency on `vendor/ghostty`. This keeps the
skeleton independent of Zig package downloads. Pin a ghostty commit and
apply the patch in `patches/` when you vendor it.

The build uses `.simd = false`. Ghostty's SIMD C++ helpers otherwise build
for the host architecture and the ARM link fails.

## Patch

`patches/ghostty-tinyio-arm32.patch` fixes a 32-bit ARM build error in
ghostty's TinyIo. TinyIo passes a 64-bit offset to Zig's raw `lseek` syscall
wrapper, whose offset argument is 32-bit on ARM. The patch calls libc
`lseek` when libc is linked. Musl uses a 64-bit `off_t`, so the offset fits.

## Device notes

PB 632 is an ARMv7 device with an e-ink framebuffer. The skeleton does not
open `/dev/fb0` yet. The framebuffer and e-ink refresh ioctls need a probe on
the device. The same applies to touch input and the PocketBook keyboard.
