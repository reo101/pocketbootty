# PB 632 observations

Probed the physical device over SSH on 2026-12-01. These observations take
precedence over the earlier research assumptions in `research.md`.

## CPU, kernel, and memory

- Model: PocketBook Touch HD 3, PB632, variant U632 (`device.cfg`).
- Device tree: `sun8iw10p1`. `/proc/cpuinfo` reports hardware `sun8iw10`.
- Two ARM Cortex-A7 cores, part `0xc07`, revision 5.
- VFP, NEON, VFPv3, VFPv4, and integer divide are present.
- Kernel: `3.10.65+`, SMP, build dated 2026-07-10.
- RAM at this sample: 500 MiB total, 136 MiB used excluding caches,
  106 MiB free, about 364 MiB free including reclaimable caches. No swap.
- Firmware release string: not established. The kernel date is not a
  firmware release number.

## ABI and shells

- GNU glibc 2.41, Buildroot, compiled with GCC 15.2.0.
- Native loader: `/lib/ld-linux.so.3`.
- BusyBox 1.36.1, built 2026-07-08.
- `/bin/sh` and `/bin/ash` point to BusyBox.
- Both BusyBox and libinkview ELF headers contain flags `0x05000200`:
  EABI5 with the soft-float calling convention. This describes the native
  binary interface, not the available CPU instructions.
- An independent static hard-float binary can use the available VFP hardware.
  A program that links directly to the firmware libraries must match their
  soft-float calling convention instead.
- SSH shell environment: `HOME=/mnt/secure`, `SHELL=/bin/sh`,
  `PATH=/usr/bin:/bin`. Do not hardcode `/root` for the terminal shell.
- `xterm` and `xterm-256color` terminfo entries are installed.

## Framebuffer

Read `FBIOGET_VSCREENINFO` and `FBIOGET_FSCREENINFO` with `scripts/probe.zig`.
The probe does not set a mode, write pixels, or request a refresh.

| Field | Observed value |
| --- | --- |
| Device | `/dev/fb0`, accessible to all users for read/write |
| Physical and virtual geometry | 1448 x 1072 |
| Pixel depth | 8 bits |
| Line length | 1448 bytes |
| Memory length | 1,552,384 bytes |
| Rotation | 2 |
| `grayscale` | 0 |
| Visual | 2 (`FB_VISUAL_TRUECOLOR`) |
| Red field | offset 5, length 3 |
| Green field | offset 2, length 3 |
| Blue field | offset 0, length 2 |

The reported pixel fields describe RGB332, not a declared grayscale mode.
Do not assume that a linear gray byte has the expected panel value. Check
that against the actual refresh path before implementing display writes.
The portrait panel size is 1072 x 1448, but the memory coordinates are landscape.
The exact touch/display transform needs a visible calibration test.

`/dev/disp` and `/dev/ion` exist. Kernel messages contain `[epdc]` refresh
records with waveform, update mode, rectangle, and temperature fields.
The refresh ioctl ABI and waveform policy have not been verified. This is
an engineering task, not a question for the device owner.

## Input

| Event | Name | Role indicated by name and capabilities |
| --- | --- | --- |
| event0 | sunxi-ths | Temperature sensor |
| event1 | sunxi-keyboard | Hardware buttons |
| event2 | axp22-powerkey | Power key |
| event3 | audiocodec Headphone Jack | Headphone switch |
| event4 | gpio_keys | GPIO keys |
| event5 | cyttsp5_mt | Multitouch |
| event6 | sc7a | Sensor/key events; precise role unverified |

The `keyboard0` symlink points at event0, which is the temperature sensor.
Select devices by their queried names and capabilities, not that symlink.
Do not rely on event numbers being stable after a reboot.

Touch absolute ranges from `EVIOCGABS`:

| Axis | Range |
| --- | --- |
| `ABS_MT_SLOT` | 0..31 |
| `ABS_MT_POSITION_X` | 0..1447 |
| `ABS_MT_POSITION_Y` | 0..1071 |
| `ABS_MT_TRACKING_ID` | 0..65535 |
| `ABS_MT_PRESSURE` | 0..255 |
| `ABS_MT_TOUCH_MAJOR`, `ABS_MT_TOUCH_MINOR` | 0..255 |
| `ABS_MT_ORIENTATION` | -127..127 |

No input events were consumed or grabbed. Physical button mappings need a
short interactive capture later.

## Native services and assets

- `/usr/lib/libinkview.so` resolves into the firmware cramfs image.
  Size: 1,231,748 bytes. Its API/version string has not been established.
- Stock reader processes run as `sreader`.
- KOReader is installed under `/mnt/ext1/applications/koreader`.
- Liberation Mono regular, bold, italic, and bold italic are available
  under `/ebrmain/fonts` and `/ebrmain/share/fonts`.
- Two backlight channels, `lm3630_bled1` and `lm3630_bled2`, each report
  maximum brightness 255. Their warm/cool mapping was not tested.
- Power supply nodes: `ac`, `battery`, `usb`.
- `/dev/ptmx` and devpts are present.

## Storage and deployment

- Root filesystem and `/ebrmain` are read-only.
- `/mnt/ext1` is writable FAT with `nosuid,nodev`, about 11 GiB available.
- `/mnt/secure` is writable ext2, about 46.6 MiB available.
- `/tmp` is on a writable tmpfs, about 127 MiB available at this sample.
- Put temporary probes in `/tmp`. Put normal application files under
  `/mnt/ext1/applications`. Do not modify the root filesystem.

## On-device execution check

Built `scripts/probe.zig` with Zig 0.17.1:

```sh
zig build-exe scripts/probe.zig \
  -target arm-linux.3.10-musleabihf -mcpu cortex_a7 \
  -O ReleaseSafe -lc -femit-bin=.zig-cache/pb-probe-musl
```

The ELF is static ARM EABI5. It ran on the physical PB 632 and returned
framebuffer and touch parameters successfully. The remote executable was
removed afterward. A libc-free build also ran successfully.
This verifies the toolchain and basic syscalls, not the full terminal.

## SSH compatibility

The server identifies as Dropbear 2016.74 and runs from the installed pbjb
services. The default OpenSSH 10.6 connection reset during key exchange.
An ECDH-specific attempt also closed. The current Dropbear client rejected
the available host-key algorithm. These failures do not establish the exact
cause of the OpenSSH reset.

A client built from the Dropbear 2016.74 release tarball connected with
password authentication through nixpkgs `sshpass -f`. The password file was
not printed or copied. Public-key support was not tested. No SSH server or
client configuration was changed. Do not treat skipped host verification
used for this first probe as a long-term connection policy.
