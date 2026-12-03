# pocketbootty

A terminal for the PocketBook PB 632 (Touch HD 3), built on `libghostty-vt`.

## Features

- VT emulation via `libghostty-vt` (`vendor/ghostty`).
- TrueType rendering via `stb_truetype` with Liberation Mono (regular, bold, italic, bold italic) and runtime zoom.
- PocketBook InkView display and input backend (`libinkview.so` loaded via `dlopen`) with full, partial, and fast e-ink refreshes.
- Portrait and landscape orientation support.
- On-screen 5-row full English keyboard, compact extra-key strip, and native PocketBook keyboard dialog (`OpenKeyboard`).
- External Bluetooth and USB HID keyboard support via Linux `evdev` (`/dev/input/event*`).
- Page-turn scrollback, `Home` modal menu, `Back` dismiss hierarchy, and optional root shell elevation via `/mnt/secure/su`.
- Kitty Graphics Protocol (KIP, including PNG via pure-Zig decoder) and clickable OSC 8 hyperlinks.
- Host `demo` and `run` modes that render frames to PPM files.

## Build

The project requires Zig 0.17 and a Ghostty source checkout pinned to commit `4344d66ff2b8c9d865bc648d5ae4f96abed3757a`.

```sh
# Place the Ghostty checkout at vendor/ghostty and apply the ARM32 TinyIo patch:
git -C vendor/ghostty apply ../../patches/ghostty-tinyio-arm32.patch

nix develop
zig build
zig build test
./zig-out/bin/pocketbootty demo --out frame.ppm
./zig-out/bin/pocketbootty demo --landscape --font-size 32 --out frame-landscape.ppm
```

Cross-build for the PocketBook PB 632 (ARMv7 Cortex-A7, soft-float glibc 2.41):

```sh
zig build -Dtarget=arm-linux-gnueabi.2.41 -Dcpu=cortex_a7 -Doptimize=ReleaseSafe
```

## Deploy on PB 632

Copy `zig-out/bin/pocketbootty` to `/mnt/ext1/applications/pocketbootty/pocketbootty` and create `/mnt/ext1/applications/pocketbootty.app`:

```sh
#!/bin/sh
export GLIBC_TUNABLES="${GLIBC_TUNABLES}${GLIBC_TUNABLES:+:}glibc.rtld.execstack=2"
export LC_ALL="en_US.UTF-8"
if [ -x /mnt/secure/su ]; then
    if [ ! -w /dev/ptmx ]; then
        /mnt/secure/su /bin/chmod 0666 /dev/ptmx 2>/dev/null || true
    fi
    /mnt/secure/su /bin/chmod a+r /dev/input/event* 2>/dev/null || true
fi
exec /mnt/ext1/applications/pocketbootty/pocketbootty "$@" >> /tmp/pocketbootty.log 2>&1
```

## Ghostty dependency

`build.zig.zon` uses a path dependency on `vendor/ghostty` with `.simd = false` so cross-builds do not compile SIMD C++ helpers for the host architecture.

`patches/ghostty-tinyio-arm32.patch` fixes a 32-bit ARM build error in Ghostty's `TinyIo` by calling libc `lseek` when libc is linked.

## Fonts

`assets/fonts/` holds Liberation Mono (regular, bold, italic, bold italic) for host builds and tests. On the PB 632, `pocketbootty` also searches `/ebrmain/fonts` and `/ebrmain/share/fonts`.

## Device notes

Hardware observations from the physical PB 632 are in `docs/device.md`.

## License

MIT. See `LICENSE`. Third-party notices: `third_party/stb_truetype.h` (public domain / MIT) and `assets/fonts/LICENSE` (SIL OFL 1.1).
