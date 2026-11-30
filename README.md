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

The project needs Zig 0.17. `libghostty-vt` is pinned in `build.zig.zon`.

```
nix develop
zig build
./zig-out/bin/pocketbootty demo --out frame.ppm
```

Cross build for the PB 632 (ARMv7, static musl):

```
zig build -Dtarget=arm-linux-musleabihf -Dcpu=baseline -Doptimize=ReleaseFast
```

## Ghostty dependency

`build.zig.zon` fetches Ghostty directly from GitHub with `.simd = false`
so cross-builds do not compile SIMD C++ helpers for the host architecture.

## Device notes

PB 632 is an ARMv7 device with an e-ink framebuffer. The skeleton does not
open `/dev/fb0` yet. The framebuffer and e-ink refresh ioctls need a probe on
the device. The same applies to touch input and the PocketBook keyboard.
