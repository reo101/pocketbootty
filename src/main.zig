//! pocketbootty: a terminal for PocketBook PB 632, built on libghostty-vt.

const std = @import("std");
const terminal = @import("terminal.zig");
const truetype = @import("truetype.zig");
const render = @import("render.zig");
const ppm = @import("ppm.zig");
const pty = @import("pty.zig");

const portrait_width: u32 = 1072;
const portrait_height: u32 = 1448;

const demo_script =
    "\x1b[1mBold\x1b[0m  \x1b[3mItalic\x1b[0m  \x1b[1;3mBold Italic\x1b[0m  Regular\r\n" ++
    "\x1b[4mUnderlined\x1b[0m  \x1b[9mStrikethrough\x1b[0m  \x1b[7mInverse\x1b[0m  \x1b[2mFaint\x1b[0m\r\n" ++
    "┌───────────────────────────────┐\r\n" ++
    "│ PocketBook PB 632 · TrueType  │\r\n" ++
    "└───────────────────────────────┘\r\n" ++
    "The quick brown fox jumps over the lazy dog.\r\n" ++
    "0123456789  ~`!@#$%^&*()_+-=[]{}|;:'\",.<>?/\r\n";

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);

    if (arguments.len < 2) {
        try printUsage(io);
        return;
    }

    const command = arguments[1];
    if (std.mem.eql(u8, command, "demo")) {
        try runDemo(io, gpa, arguments[2..]);
        return;
    }
    if (std.mem.eql(u8, command, "run")) {
        try runCommand(io, gpa, arguments[2..]);
        return;
    }
    if (std.mem.eql(u8, command, "info")) {
        try std.Io.File.stdout().writeStreamingAll(io, "pocketbootty (libghostty-vt + stb_truetype)\n");
        return;
    }
    try printUsage(io);
}

fn printUsage(io: std.Io) !void {
    try std.Io.File.stdout().writeStreamingAll(io,
        \\pocketbootty - a terminal for PocketBook PB 632
        \\usage: pocketbootty <command> [options]
        \\  demo    render a scripted VT stream to a PPM file
        \\  run     run a command in a pty and render the final screen
        \\  info    print build information
        \\options:
        \\  --width <px>       frame width (default 1072)
        \\  --height <px>      frame height (default 1448)
        \\  --landscape        swap width and height (1448x1072)
        \\  --font-size <px>   TrueType pixel height (8..96, default 24)
        \\  --font-dir <path>  directory with LiberationMono-*.ttf
        \\  --dark             use dark background instead of e-ink light
        \\  --out <path>       output PPM path (default frame.ppm)
        \\  --command <cmd>    shell command for run (default sh)
        \\
    );
}

const RenderOptions = struct {
    width: u32 = portrait_width,
    height: u32 = portrait_height,
    font_size: u32 = truetype.pixel_height_default,
    font_directory: ?[]const u8 = null,
    invert: bool = true,
    output: []const u8 = "frame.ppm",
    command: []const u8 = "sh",
};

fn loadFonts(
    fonts: *truetype.FontFamily,
    io: std.Io,
    gpa: std.mem.Allocator,
    options: *const RenderOptions,
) !void {
    if (options.font_directory) |directory_path| {
        try fonts.initFromDirectory(io, gpa, directory_path, options.font_size);
    } else {
        try fonts.initDefault(io, gpa, options.font_size);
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

fn runDemo(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = RenderOptions{};
    try parseOptions(arguments, &options, false);

    var fonts: truetype.FontFamily = undefined;
    try loadFonts(&fonts, io, gpa, &options);
    defer fonts.deinit(gpa);

    const grid = try computeGrid(options.width, options.height, fonts.cell_width, fonts.cell_height);

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, grid.columns, grid.rows);
    defer session.deinit(gpa);
    session.write(demo_script);

    var renderer = render.Renderer.init(&fonts, options.invert);
    defer renderer.deinit(gpa);
    try renderer.update(gpa, &session.handle);

    var framebuffer = try render.FrameBuffer.init(gpa, options.width, options.height);
    defer framebuffer.deinit(gpa);
    try renderer.draw(gpa, &framebuffer);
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
    try loadFonts(&fonts, io, gpa, &options);
    defer fonts.deinit(gpa);

    const grid = try computeGrid(options.width, options.height, fonts.cell_width, fonts.cell_height);

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, grid.columns, grid.rows);
    defer session.deinit(gpa);

    var child = try pty.Pty.spawn(gpa, options.command, grid.columns, grid.rows);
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
    try renderer.draw(gpa, &framebuffer);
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
}
