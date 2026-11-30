//! Thin wrapper around the libghostty-vt Zig API.

const std = @import("std");
const ghostty = @import("ghostty-vt");

pub const Terminal = struct {
    handle: ghostty.Terminal = undefined,
    stream: ghostty.TerminalStream = undefined,
    columns: u16 = 0,
    rows: u16 = 0,

    /// Initialize in place so the stream keeps a stable pointer to the
    /// terminal handle.
    pub fn init(
        self: *Terminal,
        io: std.Io,
        gpa: std.mem.Allocator,
        columns: u16,
        rows: u16,
    ) !void {
        self.handle = try ghostty.Terminal.init(io, gpa, .{
            .cols = columns,
            .rows = rows,
        });
        self.stream = self.handle.vtStream();
        self.columns = columns;
        self.rows = rows;
    }

    pub fn deinit(self: *Terminal, gpa: std.mem.Allocator) void {
        self.stream.deinit();
        self.handle.deinit(gpa);
    }

    /// Feed raw pty bytes to the VT parser.
    pub fn write(self: *Terminal, bytes: []const u8) void {
        self.stream.nextSlice(bytes);
    }
};
