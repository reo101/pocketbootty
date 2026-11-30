//! pocketbootty: a terminal skeleton for PocketBook, built on libghostty-vt.

const std = @import("std");
const terminal = @import("terminal.zig");
const render = @import("render.zig");
const ppm = @import("ppm.zig");
const pty = @import("pty.zig");

const default_width: u32 = 1072;
const default_height: u32 = 1448;
const default_scale: u32 = 3;

const demo_script =
    "\x1b[1;32mHello\x1b[0m, PocketBook!\r\n" ++
    "\x1b[4munderlined\x1b[0m text\r\n" ++
    "\x1b[7minverse\x1b[0m text\r\n" ++
    "ASCII only for the 8x8 font.\r\n" ++
    "The quick brown fox jumps over the lazy dog.\r\n" ++
    "0123456789\r\n";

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
        try std.Io.File.stdout().writeStreamingAll(io, "pocketbootty skeleton\n");
        return;
    }
    try printUsage(io);
}

fn printUsage(io: std.Io) !void {
    try std.Io.File.stdout().writeStreamingAll(io,
        \\pocketbootty - a terminal skeleton for PocketBook
        \\usage: pocketbootty <command> [options]
        \\  demo    render a scripted VT stream to a PPM file
        \\  run     run a command in a pty and render the final screen
        \\  info    print build information
        \\
    );
}

const DemoOptions = struct {
    width: u32 = default_width,
    height: u32 = default_height,
    scale: u32 = default_scale,
    invert: bool = false,
    output: []const u8 = "frame.ppm",
};

fn runDemo(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = DemoOptions{};
    try parseDemoOptions(arguments, &options);

    const cell_width = 8 * options.scale;
    const cell_height = 8 * options.scale;
    const columns = @as(u16, @intCast(@divFloor(options.width, cell_width)));
    const rows = @as(u16, @intCast(@divFloor(options.height, cell_height)));
    if (columns == 0 or rows == 0) {
        return error.InvalidSize;
    }

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, columns, rows);
    defer session.deinit(gpa);
    session.write(demo_script);

    var renderer: render.Renderer = .{
        .scale = options.scale,
        .invert = options.invert,
    };
    defer renderer.deinit(gpa);
    try renderer.update(gpa, &session.handle);

    var framebuffer = try render.FrameBuffer.init(gpa, options.width, options.height);
    defer framebuffer.deinit(gpa);
    renderer.draw(&framebuffer);
    try ppm.write(io, gpa, options.output, &framebuffer);

    try printFrameSummary(io, options.output, options.width, options.height, columns, rows);
}

const RunOptions = struct {
    command: []const u8 = "sh",
    width: u32 = default_width,
    height: u32 = default_height,
    scale: u32 = default_scale,
    invert: bool = false,
    output: []const u8 = "frame.ppm",
};

fn runCommand(io: std.Io, gpa: std.mem.Allocator, arguments: []const [:0]const u8) !void {
    var options = RunOptions{};
    try parseRunOptions(arguments, &options);

    const cell_width = 8 * options.scale;
    const cell_height = 8 * options.scale;
    const columns = @as(u16, @intCast(@divFloor(options.width, cell_width)));
    const rows = @as(u16, @intCast(@divFloor(options.height, cell_height)));
    if (columns == 0 or rows == 0) {
        return error.InvalidSize;
    }

    var session: terminal.Terminal = undefined;
    try session.init(io, gpa, columns, rows);
    defer session.deinit(gpa);

    var child = try pty.Pty.spawn(gpa, options.command, columns, rows);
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
    while (true) {
        const count = try child.read(&buffer);
        if (count == 0) break;
        session.write(buffer[0..count]);
    }

    var renderer: render.Renderer = .{
        .scale = options.scale,
        .invert = options.invert,
    };
    defer renderer.deinit(gpa);
    try renderer.update(gpa, &session.handle);

    var framebuffer = try render.FrameBuffer.init(gpa, options.width, options.height);
    defer framebuffer.deinit(gpa);
    renderer.draw(&framebuffer);
    try ppm.write(io, gpa, options.output, &framebuffer);

    try printFrameSummary(io, options.output, options.width, options.height, columns, rows);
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

fn parseDemoOptions(arguments: []const [:0]const u8, options: *DemoOptions) !void {
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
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
        if (std.mem.eql(u8, argument, "--scale")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.scale = try std.fmt.parseInt(u32, arguments[index], 10);
            continue;
        }
        if (std.mem.eql(u8, argument, "--out")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.output = arguments[index];
            continue;
        }
        if (std.mem.eql(u8, argument, "--invert")) {
            options.invert = true;
            continue;
        }
        return error.UnknownOption;
    }
}

fn parseRunOptions(arguments: []const [:0]const u8, options: *RunOptions) !void {
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
        if (std.mem.eql(u8, argument, "--command")) {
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
        if (std.mem.eql(u8, argument, "--scale")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.scale = try std.fmt.parseInt(u32, arguments[index], 10);
            continue;
        }
        if (std.mem.eql(u8, argument, "--out")) {
            index += 1;
            if (index >= arguments.len) return error.MissingOptionValue;
            options.output = arguments[index];
            continue;
        }
        if (std.mem.eql(u8, argument, "--invert")) {
            options.invert = true;
            continue;
        }
        return error.UnknownOption;
    }
}
