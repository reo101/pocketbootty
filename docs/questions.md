# Questions for the device owner

These questions are grouped. Short answers are enough. Run the device
commands over SSH when the terminal is ready.

## Hardware and firmware

1. What is the exact PB 632 firmware version? What does `uname -a` print?
2. What does `/proc/cpuinfo` print? Is the userland armv7 hard-float or
   soft-float?
3. What does `free -m` print? How much RAM is free with the reader open?
4. What does `ldd --version` print? Which libc and version does the
   firmware use?
5. What is `/sys/class/graphics/fb0/name`? What do `fbset -i` or the
   `FBIOGET_VSCREENINFO` values show: bpp, line_length, smem_len,
   xres/yres, rotate?
6. Which e-ink controller and refresh ioctls does the firmware use? Is
   there a `libinkview.so`, and which version and path?
7. Which `/dev/input/event*` devices exist? What are their names and
   capabilities? Does touch use `ABS_MT_*` or `ABS_X/Y`?
8. How is root access set up? Is SSH always available? Is there a
   recovery path if the terminal hangs the UI?
9. Which shells exist: `/bin/sh`, `bash`, `ash`, `hush`? Which one should
   the terminal start?

## Display and refresh

10. Should the terminal write to `/dev/fb0` directly, or use inkview for
    the screen and refresh? Direct is simpler and portable; inkview gives
    better e-ink behavior.
11. Which refresh policy do you want: full refresh on every frame,
    partial refresh on dirty rows, refresh on a timer, or refresh after
    output stops? How much ghosting is acceptable?
12. Do you want a light theme by default (black text on white), and how
    many gray levels should colors map to?
13. Should the terminal invert colors, dither, or use a fixed palette?
14. Should the terminal use the frontlight or ambient light sensor?

## Font and text

15. Use a PocketBook system font, embed a TTF, or keep a bitmap font?
    Which font path or font file do you prefer?
16. What text size and column count do you want? Monospace only?
17. Which character sets must work: Latin, Cyrillic, Greek, CJK, box
    drawing, emoji? Which Unicode coverage is required?
18. Do you need bold, italic, underline, strikethrough, and wide
    characters? How should they look on e-ink?

## Input

19. Which hardware buttons exist, and what should they do: page turn,
    menu, back, power, home?
20. Which touch gestures should the terminal support: tap, swipe, long
    press, two-finger scroll, pinch?
21. Should the terminal use the PocketBook on-screen keyboard, or draw
    its own? Do you need Ctrl, Alt, Esc, Tab, and arrow keys on screen?
22. Do you need text selection, copy, and paste? Which clipboard should
    it use?
23. Do you need mouse reporting for programs such as `vim`, `tmux`, or
    `htop`?

## Session and UI

24. Single shell, tabs, or splits? How much scrollback?
25. Should the terminal start from the PocketBook UI, from SSH, or both?
    How should it exit and restore the reader UI?
26. Should it take over the whole screen, or leave a status bar with
    battery, Wi-Fi, time, and keys?
27. Which environment should the shell get: `TERM`, `HOME`, `PATH`,
    locale, `SHELL`? Should it be a login shell?
28. Do you need search, copy mode, hyperlinks, or session recording?
29. Should the terminal handle suspend and resume, power management, and
    Wi-Fi status?

## Build and scope

30. Nix-only build or plain Zig build? Should the repo pin ghostty 1.0.2
    or 1.0.3-dev?
31. Accept the TinyIo arm32 patch, or wait for an upstream fix?
32. Use the stable C ABI, or the Zig module API with a pinned ghostty
    commit?
33. Cross target: `arm-linux-musleabihf` (static musl) or the firmware
    glibc? Static musl is simpler and avoids libc version problems.
34. Which libghostty-vt features do you want: Kitty graphics, mouse
    reporting, hyperlinks, OSC 52, notifications, progress, semantic
    prompts, search, selection?
35. Which license should the project use? Ghostty is MIT. The font is
    public domain. inkview is proprietary.
36. Can we install and run a test binary on the device? Where:
    `/mnt/ext1`, `/tmp`, or `/usr/bin`? Is the root filesystem writable?
37. Do you want a status bar, a menu, or a minimal full-screen terminal?
38. Should the terminal support multiple PocketBook models later, or
    only the PB 632?
