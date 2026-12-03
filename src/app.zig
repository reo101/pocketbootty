//! Interactive PocketBook InkView terminal session loop.

const std = @import("std");
const truetype = @import("truetype.zig");
const terminal = @import("terminal.zig");
const render = @import("render.zig");
const pty = @import("pty.zig");
const inkview = @import("inkview.zig");
const keyboard = @import("keyboard.zig");
const evdev = @import("evdev.zig");
const menu = @import("menu.zig");

const zoom_step_px: u32 = 4;
const ui_font_size_px: u32 = 22;
const full_refresh_interval: u32 = 25;
const idle_poll_ms: i32 = 16;
const evdev_rescan_interval: u32 = 100;
pub const Options = struct {
    command: ?[]const u8 = null,
    font_size: u32 = truetype.pixel_height_default,
    font_directory: ?[]const u8 = null,
    invert: bool = true,
    landscape: bool = false,
};

pub fn runInteractive(io: std.Io, gpa: std.mem.Allocator, options: Options) !void {
    var iv = try inkview.Library.open();
    defer iv.close();

    var orientation: inkview.Orientation = if (options.landscape) .landscape_cw else .portrait;
    if (options.landscape) {
        iv.setOrientation(orientation);
    }

    var term_fonts: truetype.FontFamily = undefined;
    try loadFontFamily(&term_fonts, io, gpa, options.font_directory, options.font_size);
    defer term_fonts.deinit(gpa);

    var ui_fonts: truetype.FontFamily = undefined;
    try loadFontFamily(&ui_fonts, io, gpa, options.font_directory, ui_font_size_px);
    defer ui_fonts.deinit(gpa);

    var kb: keyboard.Keyboard = .{ .mode = .full };
    var overlay_menu: menu.Menu = .{ .open = false };

    var screen_width = iv.width();
    var screen_height = iv.height();
    var framebuffer = try render.FrameBuffer.init(gpa, screen_width, screen_height);
    defer framebuffer.deinit(gpa);

    const initial_grid = computeTerminalGrid(
        screen_width,
        screen_height,
        &kb,
        &term_fonts,
    );

    var session: terminal.Terminal = undefined;
    try session.init(
        io,
        gpa,
        initial_grid.columns,
        initial_grid.rows,
        term_fonts.cell_width,
        term_fonts.cell_height,
    );
    defer session.deinit(gpa);

    var child = try pty.Pty.spawn(gpa, options.command, initial_grid.columns, initial_grid.rows);
    defer child.deinit();

    var renderer = render.Renderer.init(&term_fonts, options.invert);
    defer renderer.deinit(gpa);

    var hw_keyboards = evdev.KeyboardManager.init();
    defer hw_keyboards.deinit();

    var dirty = true;
    var pending_refresh: inkview.RefreshMode = .full;
    var partial_count: u32 = 0;
    var rescan_ticks: u32 = 0;
    var active = true;
    var native_keyboard_open = false;
    var running = true;
    var read_buffer: [4096]u8 = undefined;
    var key_buffer: [256]u8 = undefined;

    while (running) {
        // 1. Drain pty output without blocking.
        var pty_reads: u32 = 0;
        const pty_reads_max: u32 = 64;
        while (pty_reads < pty_reads_max) : (pty_reads += 1) {
            const count = try child.read(&read_buffer);
            if (count == 0) break;
            session.write(read_buffer[0..count]);
            const replies = session.pendingReplies();
            if (replies.len > 0) {
                try child.write(io, replies);
                session.clearReplies();
            }
            dirty = true;
            if (pending_refresh != .full) {
                pending_refresh = .partial;
            }
        }

        if (try child.childExited()) {
            running = false;
            break;
        }

        // 1b. Drain external Bluetooth/USB evdev keyboard input.
        const hw_bytes_len = hw_keyboards.readBytes(&key_buffer);
        if (hw_bytes_len > 0) {
            session.scrollBottom();
            try child.write(io, key_buffer[0..hw_bytes_len]);
            dirty = true;
            if (pending_refresh != .full) {
                pending_refresh = .fast;
            }
        }

        // 2. Poll InkView events (holds up to ~20ms when idle).
        iv.pollEvents();
        var events_processed: u32 = 0;
        const events_max: u32 = 64;
        while (events_processed < events_max) : (events_processed += 1) {
            const event = iv.nextEvent() orelse break;
            switch (event) {
                .exit => {
                    running = false;
                    break;
                },
                .native_text => |text_len| {
                    native_keyboard_open = false;
                    const text = inkview.Library.nativeTextSlice(text_len);
                    if (text.len > 0) {
                        session.scrollBottom();
                        try child.write(io, text);
                    }
                    dirty = true;
                    pending_refresh = .full;
                },
                .background => {
                    active = false;
                },
                .foreground, .repaint => {
                    active = true;
                    dirty = true;
                    pending_refresh = .full;
                },
                .orientation => |new_orientation| {
                    orientation = new_orientation;
                    iv.refreshCanvas();
                    try resizeLayout(
                        gpa,
                        &iv,
                        &framebuffer,
                        &session,
                        &child,
                        &kb,
                        &term_fonts,
                        &screen_width,
                        &screen_height,
                    );
                    dirty = true;
                    pending_refresh = .full;
                },
                .key_press, .key_repeat => |key| {
                    const delta_rows: isize = @max(1, @divFloor(@as(isize, session.rows), 2));
                    switch (key) {
                        .prev_page => {
                            session.scrollDelta(-delta_rows);
                            dirty = true;
                            if (pending_refresh != .full) pending_refresh = .partial;
                        },
                        .next_page => {
                            session.scrollDelta(delta_rows);
                            dirty = true;
                            if (pending_refresh != .full) pending_refresh = .partial;
                        },
                        .home, .menu => {
                            overlay_menu.open = !overlay_menu.open;
                            dirty = true;
                            pending_refresh = .partial;
                        },
                        .back => {
                            if (overlay_menu.open) {
                                overlay_menu.open = false;
                                dirty = true;
                                pending_refresh = .partial;
                            } else if (kb.mode == .full) {
                                kb.mode = .strip;
                                try resizeTerminalOnly(
                                    gpa,
                                    &session,
                                    &child,
                                    screen_width,
                                    screen_height,
                                    &kb,
                                    &term_fonts,
                                );
                                dirty = true;
                                pending_refresh = .partial;
                            } else if (kb.mode == .strip) {
                                kb.mode = .hidden;
                                try resizeTerminalOnly(
                                    gpa,
                                    &session,
                                    &child,
                                    screen_width,
                                    screen_height,
                                    &kb,
                                    &term_fonts,
                                );
                                dirty = true;
                                pending_refresh = .partial;
                            } else {
                                running = false;
                            }
                        },
                        .up => try child.write(io, "\x1b[A"),
                        .down => try child.write(io, "\x1b[B"),
                        .right => try child.write(io, "\x1b[C"),
                        .left => try child.write(io, "\x1b[D"),
                        .ok => try child.write(io, "\r"),
                        .other => {},
                    }
                },
                .pointer_up => |point| {
                    if (overlay_menu.open) {
                        if (overlay_menu.hitTest(screen_width, screen_height, point.x, point.y)) |item| {
                            switch (item) {
                                .zoom_in => {
                                    term_fonts.setPixelHeight(gpa, term_fonts.pixel_height + zoom_step_px);
                                    try resizeTerminalOnly(
                                        gpa,
                                        &session,
                                        &child,
                                        screen_width,
                                        screen_height,
                                        &kb,
                                        &term_fonts,
                                    );
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .full;
                                },
                                .zoom_out => {
                                    term_fonts.setPixelHeight(gpa, term_fonts.pixel_height -| zoom_step_px);
                                    try resizeTerminalOnly(
                                        gpa,
                                        &session,
                                        &child,
                                        screen_width,
                                        screen_height,
                                        &kb,
                                        &term_fonts,
                                    );
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .full;
                                },
                                .rotate => {
                                    orientation = if (orientation == .portrait or orientation == .portrait_inverted)
                                        .landscape_cw
                                    else
                                        .portrait;
                                    iv.setOrientation(orientation);
                                    try resizeLayout(
                                        gpa,
                                        &iv,
                                        &framebuffer,
                                        &session,
                                        &child,
                                        &kb,
                                        &term_fonts,
                                        &screen_width,
                                        &screen_height,
                                    );
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .full;
                                },
                                .cycle_keyboard => {
                                    kb.mode = switch (kb.mode) {
                                        .full => .strip,
                                        .strip => .hidden,
                                        .hidden => .full,
                                    };
                                    try resizeTerminalOnly(
                                        gpa,
                                        &session,
                                        &child,
                                        screen_width,
                                        screen_height,
                                        &kb,
                                        &term_fonts,
                                    );
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .partial;
                                },
                                .native_keyboard => {
                                    overlay_menu.open = false;
                                    if (iv.openNativeKeyboard("pocketbootty")) {
                                        native_keyboard_open = true;
                                        dirty = false;
                                    } else {
                                        dirty = true;
                                        pending_refresh = .partial;
                                    }
                                },
                                .full_refresh => {
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .full;
                                },
                                .scroll_bottom => {
                                    session.scrollBottom();
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .partial;
                                },
                                .root_shell => {
                                    // Trigger pbjb root elevation inside the active shell.
                                    try child.write(io, "/mnt/secure/su /bin/sh\r");
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .partial;
                                },
                                .close_menu => {
                                    overlay_menu.open = false;
                                    dirty = true;
                                    pending_refresh = .partial;
                                },
                                .quit => {
                                    running = false;
                                },
                            }
                        }
                    } else {
                        const action = kb.hitTest(screen_width, screen_height, point.x, point.y);
                        switch (action) {
                            .none => {
                                const term_top_y = kb.topY(screen_height);
                                if (point.x >= 0 and point.y >= 0 and
                                    @as(u32, @intCast(point.y)) < term_top_y)
                                {
                                    const col: u16 = @intCast(@divFloor(
                                        @as(u32, @intCast(point.x)),
                                        term_fonts.cell_width,
                                    ));
                                    const row: u16 = @intCast(@divFloor(
                                        @as(u32, @intCast(point.y)),
                                        term_fonts.cell_height,
                                    ));
                                    if (renderer.hyperlinkAt(col, row)) |uri| {
                                        openHyperlink(gpa, uri);
                                    }
                                }
                                // Tapping the terminal area when keyboard is hidden restores the strip.
                                if (kb.mode == .hidden) {
                                    kb.mode = .strip;
                                    try resizeTerminalOnly(
                                        gpa,
                                        &session,
                                        &child,
                                        screen_width,
                                        screen_height,
                                        &kb,
                                        &term_fonts,
                                    );
                                    dirty = true;
                                    pending_refresh = .partial;
                                } else {
                                    // Modifier toggle still needs a redraw.
                                    dirty = true;
                                    if (pending_refresh != .full) pending_refresh = .fast;
                                }
                            },
                            .bytes => |bytes| {
                                session.scrollBottom();
                                try child.write(io, bytes.slice());
                                dirty = true;
                                if (pending_refresh != .full) pending_refresh = .fast;
                            },
                            .toggle_mode => |new_mode| {
                                kb.mode = new_mode;
                                try resizeTerminalOnly(
                                    gpa,
                                    &session,
                                    &child,
                                    screen_width,
                                    screen_height,
                                    &kb,
                                    &term_fonts,
                                );
                                dirty = true;
                                pending_refresh = .partial;
                            },
                            .open_menu => {
                                overlay_menu.open = true;
                                dirty = true;
                                pending_refresh = .partial;
                            },
                        }
                    }
                },
                .pointer_down, .pointer_move => {},
            }
        }

        // 3. Render and push to e-ink when dirty and in foreground.
        if (running and active and dirty and !native_keyboard_open) {
            try renderer.update(gpa, &session.handle);
            try renderer.draw(gpa, &framebuffer, &session.handle);
            try kb.draw(gpa, &framebuffer, &ui_fonts);
            try overlay_menu.draw(gpa, &framebuffer, &ui_fonts);

            if (pending_refresh != .full) {
                partial_count += 1;
                if (partial_count >= full_refresh_interval) {
                    pending_refresh = .full;
                    partial_count = 0;
                }
            } else {
                partial_count = 0;
            }

            iv.present(&framebuffer, pending_refresh);
            dirty = false;
            pending_refresh = .partial;
        } else if (running and pty_reads == 0 and events_processed == 0 and hw_bytes_len == 0) {
            var poll_fds: [5]std.posix.pollfd = undefined;
            poll_fds[0] = .{
                .fd = child.master,
                .events = std.posix.POLL.IN,
                .revents = 0,
            };
            const kb_fd_count = hw_keyboards.collectPollFds(poll_fds[1..]);
            _ = std.posix.poll(poll_fds[0 .. 1 + kb_fd_count], idle_poll_ms) catch 0;

            rescan_ticks += 1;
            if (rescan_ticks >= evdev_rescan_interval) {
                rescan_ticks = 0;
                hw_keyboards.rescan();
            }
        }
    }
}

fn loadFontFamily(
    fonts: *truetype.FontFamily,
    io: std.Io,
    gpa: std.mem.Allocator,
    directory_path: ?[]const u8,
    pixel_height: u32,
) !void {
    if (directory_path) |path| {
        try fonts.initFromDirectory(io, gpa, path, pixel_height);
    } else {
        try fonts.initDefault(io, gpa, pixel_height);
    }
}

pub fn computeTerminalGrid(
    screen_width: u32,
    screen_height: u32,
    kb: *const keyboard.Keyboard,
    fonts: *const truetype.FontFamily,
) struct { columns: u16, rows: u16 } {
    std.debug.assert(fonts.cell_width > 0);
    std.debug.assert(fonts.cell_height > 0);
    const term_height = kb.topY(screen_height);
    const cols: u32 = @max(1, @divFloor(screen_width, fonts.cell_width));
    const rows: u32 = @max(1, @divFloor(term_height, fonts.cell_height));
    return .{
        .columns = @intCast(cols),
        .rows = @intCast(rows),
    };
}

fn resizeTerminalOnly(
    gpa: std.mem.Allocator,
    session: *terminal.Terminal,
    child: *pty.Pty,
    screen_width: u32,
    screen_height: u32,
    kb: *const keyboard.Keyboard,
    fonts: *const truetype.FontFamily,
) !void {
    const grid = computeTerminalGrid(screen_width, screen_height, kb, fonts);
    if (grid.columns != session.columns or grid.rows != session.rows) {
        try session.resize(gpa, grid.columns, grid.rows, fonts.cell_width, fonts.cell_height);
        try child.resize(grid.columns, grid.rows);
    }
}

fn resizeLayout(
    gpa: std.mem.Allocator,
    iv: *const inkview.Library,
    framebuffer: *render.FrameBuffer,
    session: *terminal.Terminal,
    child: *pty.Pty,
    kb: *const keyboard.Keyboard,
    fonts: *const truetype.FontFamily,
    screen_width: *u32,
    screen_height: *u32,
) !void {
    const new_width = iv.width();
    const new_height = iv.height();
    if (new_width != screen_width.* or new_height != screen_height.*) {
        framebuffer.deinit(gpa);
        framebuffer.* = try render.FrameBuffer.init(gpa, new_width, new_height);
        screen_width.* = new_width;
        screen_height.* = new_height;
    }
    try resizeTerminalOnly(gpa, session, child, screen_width.*, screen_height.*, kb, fonts);
}

fn openHyperlink(gpa: std.mem.Allocator, uri: []const u8) void {
    const is_http = std.mem.startsWith(u8, uri, "http://");
    const is_https = std.mem.startsWith(u8, uri, "https://");
    if (!is_http and !is_https) return;
    if (uri.len > 2048) return;

    const uri_z = gpa.printSentinel("{s}", .{uri}, 0) catch return;
    defer gpa.free(uri_z);

    const linux = std.os.linux;
    const pid = linux.fork();
    if (std.posix.errno(pid) != .SUCCESS) return;
    if (pid == 0) {
        // Double-fork so the browser process is reparented to init and leaves no zombie.
        const grand = linux.fork();
        if (std.posix.errno(grand) == .SUCCESS and grand == 0) {
            const browser: [:0]const u8 = "/ebrmain/bin/browser.app";
            var argv: [3]?[*:0]const u8 = .{ browser.ptr, uri_z.ptr, null };
            var envp: [1]?[*:0]const u8 = .{null};
            _ = linux.execve(browser.ptr, @ptrCast(&argv), @ptrCast(&envp));
        }
        std.process.exit(0);
    }

    var status: i32 = 0;
    _ = linux.wait4(@intCast(pid), &status, 0, null);
}
