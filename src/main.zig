//! pocketbootty: a terminal for PocketBook PB 632, built on libghostty-vt.

const std = @import("std");
const terminal = @import("terminal.zig");
const truetype = @import("truetype.zig");
const render = @import("render.zig");
const ppm = @import("ppm.zig");
const pty = @import("pty.zig");
const inkview = @import("inkview.zig");
const keyboard = @import("keyboard.zig");
const evdev = @import("evdev.zig");
const png = @import("png.zig");
const menu = @import("menu.zig");
const app = @import("app.zig");

const portrait_width: u32 = 1072;
const portrait_height: u32 = 1448;

const demo_script =
    "\x1b[1mBold\x1b[0m  \x1b[3mItalic\x1b[0m  \x1b[1;3mBold Italic\x1b[0m  Regular\r\n" ++
    "\x1b[4mUnderlined\x1b[0m  \x1b[9mStrikethrough\x1b[0m  \x1b[7mInverse\x1b[0m  \x1b[2mFaint\x1b[0m\r\n" ++
    "┌───────────────────────────────┐\r\n" ++
    "│ PocketBook PB 632 · TrueType  │\r\n" ++
    "└───────────────────────────────┘\r\n" ++
    "The quick brown fox jumps over the lazy dog.\r\n" ++
    "0123456789  ~`!@#$%^&*()_+-=[]{}|;:'\",.<>?/\r\n" ++
    "Link: \x1b]8;;https://ghostty.org\x1b\\ghostty.org\x1b]8;;\x1b\\\r\n";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);

    if (arguments.len < 2) {
        try runInteractive(io, gpa, &.{});
        return;
    }

    const command = arguments[1];
    if (std.mem.eql(u8, command, "app")) {
        try runInteractive(io, gpa, arguments[2..]);
        return;
    }
    if (std.mem.eql(u8, command, "demo")) {
        try runDemo(io, gpa, arguments[2..]);
        return;
    }
    if (std.mem.eql(u8, command, "run")) {
        try runCommand(io, gpa, arguments[2..]);
        return;
    }
    if (std.mem.eql(u8, command, "info")) {
        try std.Io.File.stdout().writeStreamingAll(
            io,
            "pocketbootty (libghostty-vt + stb_truetype + InkView)\n",
        );
        return;
    }
    if (std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h") or
        std.mem.eql(u8, command, "help"))
    {
        try printUsage(io);
        return;
    }
    try printUsage(io);
}

fn printUsage(io: std.Io) !void {
    try std.Io.File.stdout().writeStreamingAll(io,
        \\pocketbootty - a terminal for PocketBook PB 632
        \\usage: pocketbootty [command] [options]
        \\  app     launch the interactive PocketBook InkView terminal (default)
        \\  demo    render a scripted VT stream to a PPM file
        \\  run     run a command in a pty and render the final screen
        \\  info    print build information
        \\options:
        \\  --width <px>       frame width (default 1072)
        \\  --height <px>      frame height (default 1448)
        \\  --landscape        use landscape orientation (1448x1072)
        \\  --font-size <px>   TrueType pixel height (8..96, default 24)
        \\  --font-dir <path>  directory with LiberationMono-*.ttf
        \\  --dark             use dark background instead of e-ink light
        \\  --keyboard <mode>  demo overlay: hidden, strip, or full
        \\  --menu             show modal menu overlay in demo mode
        \\  --out <path>       output PPM path (default frame.ppm)
        \\  --command <cmd>    shell command for run or app
        \\
    );
}

const RenderOptions = struct {
    width: u32 = portrait_width,
    height: u32 = portrait_height,
    landscape: bool = false,
    font_size: u32 = truetype.pixel_height_default,
    font_directory: ?[]const u8 = null,
    invert: bool = true,
    output: []const u8 = "frame.ppm",
    command: ?[]const u8 = null,
    keyboard_mode: keyboard.Mode = .hidden,
    show_menu: bool = false,
};

fn loadFonts(
    fonts: *truetype.FontFamily,
    io: std.Io,
    gpa: std.mem.Allocator,
    options: *const RenderOptions,
    pixel_height: u32,
) !void {
    if (options.font_directory) |directory_path| {
        try fonts.initFromDirectory(io, gpa, directory_path, pixel_height);
    } else {
        try fonts.initDefault(io, gpa, pixel_height);
    }
}

fn computeGrid(
    width: u32,
    height: u32,
    cell_width: u32,
    cell_height: u32,
) !struct { columns: u16, rows: u16 } {
    std.debug.assert(cell_width > 0);
    std.debug.assert(cell_height > 0);

    const columns_raw = @divFloor(width, cell_width);
    const rows_raw = @divFloor(height, cell_height);
    if (columns_raw == 0 or rows_raw == 0) {
        return error.InvalidSize;
    }
    return .{
        .columns = @intCast(columns_raw),
        .rows = @intCast(rows_raw),
    };
}

fn runInteractive(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = RenderOptions{};
    try parseOptions(arguments, &options, true);
    try app.runInteractive(io, gpa, .{
        .command = options.command,
        .font_size = options.font_size,
        .font_directory = options.font_directory,
        .invert = options.invert,
        .landscape = options.landscape,
    });
}

fn runDemo(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = RenderOptions{};
    try parseOptions(arguments, &options, false);

    var fonts: truetype.FontFamily = undefined;
    try loadFonts(&fonts, io, gpa, &options, options.font_size);
    defer fonts.deinit(gpa);

    var ui_fonts: truetype.FontFamily = undefined;
    try loadFonts(&ui_fonts, io, gpa, &options, 22);
    defer ui_fonts.deinit(gpa);

    const kb: keyboard.Keyboard = .{ .mode = options.keyboard_mode };
    const overlay_menu: menu.Menu = .{ .open = options.show_menu };
    const term_height = kb.topY(options.height);
    const grid = try computeGrid(options.width, term_height, fonts.cell_width, fonts.cell_height);

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, grid.columns, grid.rows, fonts.cell_width, fonts.cell_height);
    defer session.deinit(gpa);
    session.write(demo_script);

    var renderer = render.Renderer.init(&fonts, options.invert);
    defer renderer.deinit(gpa);
    try renderer.update(gpa, &session.handle);

    var framebuffer = try render.FrameBuffer.init(gpa, options.width, options.height);
    defer framebuffer.deinit(gpa);
    try renderer.draw(gpa, &framebuffer, &session.handle);
    try kb.draw(gpa, &framebuffer, &ui_fonts);
    try overlay_menu.draw(gpa, &framebuffer, &ui_fonts);
    try ppm.write(io, gpa, options.output, &framebuffer);

    try printFrameSummary(
        io,
        options.output,
        options.width,
        options.height,
        grid.columns,
        grid.rows,
    );
}

fn runCommand(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = RenderOptions{};
    try parseOptions(arguments, &options, true);

    var fonts: truetype.FontFamily = undefined;
    try loadFonts(&fonts, io, gpa, &options, options.font_size);
    defer fonts.deinit(gpa);

    const grid = try computeGrid(options.width, options.height, fonts.cell_width, fonts.cell_height);

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, grid.columns, grid.rows, fonts.cell_width, fonts.cell_height);
    defer session.deinit(gpa);

    const command_text = options.command orelse "sh";
    var child = try pty.Pty.spawn(gpa, command_text, grid.columns, grid.rows);
    defer child.deinit();

    var buffer: [4096]u8 = undefined;
    var running = true;
    // The loop ends when the child exits. Polling keeps the parent responsive.
    while (running) {
        var poll_fds = [_]std.posix.pollfd{.{
            .fd = child.master,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const poll_result = try std.posix.poll(&poll_fds, 50);
        if (poll_result > 0) {
            const count = try child.read(&buffer);
            if (count > 0) {
                session.write(buffer[0..count]);
                const replies = session.pendingReplies();
                if (replies.len > 0) {
                    try child.write(io, replies);
                    session.clearReplies();
                }
            }
        }
        const exited = try child.childExited();
        running = !exited;
    }

    std.log.info("child exited with status {d}", .{child.status});
    var drain_iterations: u32 = 0;
    const drain_iterations_max: u32 = 1024;
    while (drain_iterations < drain_iterations_max) : (drain_iterations += 1) {
        const count = try child.read(&buffer);
        if (count == 0) break;
        session.write(buffer[0..count]);
    }

    var renderer = render.Renderer.init(&fonts, options.invert);
    defer renderer.deinit(gpa);
    try renderer.update(gpa, &session.handle);

    var framebuffer = try render.FrameBuffer.init(gpa, options.width, options.height);
    defer framebuffer.deinit(gpa);
    try renderer.draw(gpa, &framebuffer, &session.handle);
    try ppm.write(io, gpa, options.output, &framebuffer);

    try printFrameSummary(
        io,
        options.output,
        options.width,
        options.height,
        grid.columns,
        grid.rows,
    );
}

fn printFrameSummary(
    io: std.Io,
    output: []const u8,
    width: u32,
    height: u32,
    columns: u16,
    rows: u16,
) !void {
    var message_buffer: [128]u8 = undefined;
    const message = try std.fmt.bufPrint(
        &message_buffer,
        "wrote {s} ({d}x{d}, {d}x{d} cells)\n",
        .{ output, width, height, columns, rows },
    );
    try std.Io.File.stdout().writeStreamingAll(io, message);
}

fn parseOptions(
    arguments: []const [:0]const u8,
    options: *RenderOptions,
    allow_command: bool,
) !void {
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
        if (allow_command and std.mem.eql(u8, argument, "--command")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.command = arguments[index];
            continue;
        }
        if (std.mem.eql(u8, argument, "--width")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.width = try std.fmt.parseInt(u32, arguments[index], 10);
            continue;
        }
        if (std.mem.eql(u8, argument, "--height")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.height = try std.fmt.parseInt(u32, arguments[index], 10);
            continue;
        }
        if (std.mem.eql(u8, argument, "--landscape")) {
            options.landscape = true;
            options.width = portrait_height;
            options.height = portrait_width;
            continue;
        }
        if (std.mem.eql(u8, argument, "--font-size")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            const parsed = try std.fmt.parseInt(u32, arguments[index], 10);
            if (parsed < truetype.pixel_height_min or parsed > truetype.pixel_height_max) {
                return error.InvalidFontSize;
            }
            options.font_size = parsed;
            continue;
        }
        if (std.mem.eql(u8, argument, "--font-dir")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.font_directory = arguments[index];
            continue;
        }
        if (std.mem.eql(u8, argument, "--keyboard")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            const mode_name = arguments[index];
            if (std.mem.eql(u8, mode_name, "hidden")) {
                options.keyboard_mode = .hidden;
            } else if (std.mem.eql(u8, mode_name, "strip")) {
                options.keyboard_mode = .strip;
            } else if (std.mem.eql(u8, mode_name, "full")) {
                options.keyboard_mode = .full;
            } else {
                return error.InvalidKeyboardMode;
            }
            continue;
        }
        if (std.mem.eql(u8, argument, "--menu")) {
            options.show_menu = true;
            continue;
        }
        if (std.mem.eql(u8, argument, "--out")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.output = arguments[index];
            continue;
        }
        if (std.mem.eql(u8, argument, "--dark")) {
            options.invert = false;
            continue;
        }
        return error.UnknownOption;
    }
}

test {
    _ = truetype;
    _ = render;
    _ = terminal;
    _ = inkview;
    _ = keyboard;
    _ = evdev;
    _ = png;
    _ = menu;
}
