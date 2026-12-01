# Remaining questions

The physical-device results are in [device.md](device.md). CPU, RAM, libc,
framebuffer layout, touch ranges, shells, fonts, and writable paths were
checked over SSH. Do not ask the owner to collect those again.

## Owner choices

1. What are the main workloads: local shell commands, SSH to another machine,
   `tmux`, `vim`, or something else? Which languages need readable glyphs?
2. Do you prefer portrait or landscape? Prefer large text or more columns?
   The system has Liberation Mono in regular, bold, italic, and bold italic.
3. For text entry, use the native PocketBook keyboard, a custom keyboard, or
   both? Proposed start: native text entry plus an always-available strip for
   Ctrl, Alt, Esc, Tab, and arrows.
4. What should the page-turn, Home, and Back buttons do? Proposed start:
   page-turn buttons scroll history, Home opens a terminal menu, and Back
   dismisses the keyboard or menu before asking to close the terminal.
5. Which features matter first: selection/copy/paste, search, mouse reporting,
   tabs, or graphics? Proposed start: one shell and scrollback, then selection
   and search. Do not enable terminal-driven clipboard access by default.
6. Should the shell run as `sreader` or root? SSH currently runs as root, but
   the stock reader apps run as `sreader`. Use `/bin/sh` unless you prefer a
   different shell. Do not assume that `HOME` is `/root`.
7. Can a long power-button hold recover the device if a test app hangs?
   What firmware version appears in Settings / About? The exact firmware
   release was not established from the files checked over SSH.
8. Which license should this project use? MIT would match Ghostty's license.

## Working defaults

These are reversible starting choices, not questions that block development.

- Target PB632 first. Keep hardware access behind a small backend interface.
- Provide Nix and plain Zig build paths. Pin compiler and Ghostty revisions.
- Use static musl for the standalone backend. Match the native soft-float ABI
  if a separate InkView frontend is needed.
- Start from the application launcher and allow an SSH diagnostic mode.
- Use a light theme, no blinking cursor, bounded scrollback, and batched dirty
  updates. Tune refresh modes after a visible device test.
- Keep frontlight and Wi-Fi under the firmware's control.
- Handle app foreground/background and suspend/resume without changing the
  firmware power settings.
- Do not require Kitty graphics or session recording for the first version.

## Engineering work, not owner questions

- Establish the B288 refresh ioctl ABI and waveform modes.
- Verify how the reported RGB332 framebuffer fields map to grayscale pixels.
- Calibrate the portrait display/touch transform.
- Capture physical button events during a short interactive test.
- Resolve InkView lifecycle integration and cleanup on exit.
- Verify the full libghostty terminal on the device. Only the small read-only
  Zig probe has run on hardware so far.
- Replace the temporary legacy SSH-client workaround with a maintained path.
  Public-key authentication has not been tested or diagnosed.
