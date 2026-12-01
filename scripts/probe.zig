//! Read-only Linux device probe. No display updates or input grabs.
const std = @import("std");
const linux = std.os.linux;
const builtin = @import("builtin");

comptime {
    if (builtin.target.os.tag != .linux or builtin.target.cpu.arch != .arm) {
        @compileError("This probe uses the 32-bit ARM Linux device ABI.");
    }
    std.debug.assert(@sizeOf(usize) == 4);
}

pub fn main() !void {
    const framebuffer = try std.posix.openat(std.posix.AT.FDCWD, "/dev/fb0", .{}, 0);
    defer close(framebuffer);
    // Use oversized, aligned buffers so the kernel owns the ABI layout.
    var variable: [256]u32 = @splat(0);
    var fixed: [256]u32 = @splat(0);
    try ioctl(framebuffer, 0x4600, @intFromPtr(&variable));
    try ioctl(framebuffer, 0x4602, @intFromPtr(&fixed));
    std.debug.print("fb variable first 40 u32: {any}\n", .{variable[0..40]});
    std.debug.print("fb fixed first 20 u32: {any}\n", .{fixed[0..20]});

    const touch = try std.posix.openat(std.posix.AT.FDCWD, "/dev/input/event5", .{}, 0);
    defer close(touch);
    const axes = [_]u32{ 0x2f, 0x30, 0x31, 0x34, 0x35, 0x36, 0x39, 0x3a };
    for (axes) |axis| {
        var info: [6]i32 = @splat(0);
        // EVIOCGABS: value, minimum, maximum, fuzz, flat, resolution.
        try ioctl(touch, 0x80184540 + axis, @intFromPtr(&info));
        std.debug.print("touch axis 0x{x}: {any}\n", .{ axis, info });
    }
}

fn ioctl(fd: i32, request: u32, argument: usize) !void {
    const result = linux.ioctl(fd, request, argument);
    if (std.posix.errno(result) != .SUCCESS) return error.IoctlFailed;
}

fn close(fd: i32) void {
    if (std.posix.errno(linux.close(fd)) != .SUCCESS) {
        std.debug.print("close failed: {d}\n", .{fd});
    }
}
