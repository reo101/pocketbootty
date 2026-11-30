//! Write a framebuffer as a binary PPM image.

const std = @import("std");
const render = @import("render.zig");

pub fn write(
    io: std.Io,
    gpa: std.mem.Allocator,
    path: []const u8,
    framebuffer: *const render.FrameBuffer,
) !void {
    const file_descriptor = try std.posix.openat(std.posix.AT.FDCWD, path, .{
        .ACCMODE = .WRONLY,
        .CREAT = true,
        .TRUNC = true,
    }, 0o644);
    var file = std.Io.File{
        .handle = file_descriptor,
        .flags = .{ .nonblocking = false },
    };
    defer file.close(io);

    var header_buffer: [64]u8 = undefined;
    const header = try std.fmt.bufPrint(
        &header_buffer,
        "P6\n{d} {d}\n255\n",
        .{ framebuffer.width, framebuffer.height },
    );
    try file.writeStreamingAll(io, header);

    const pixel_count = @as(usize, framebuffer.width) * @as(usize, framebuffer.height);
    const rgb = try gpa.alloc(u8, pixel_count * 3);
    defer gpa.free(rgb);
    for (framebuffer.pixels, 0..) |value, index| {
        rgb[index * 3 + 0] = value;
        rgb[index * 3 + 1] = value;
        rgb[index * 3 + 2] = value;
    }
    try file.writeStreamingAll(io, rgb);
}
