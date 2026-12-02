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
        std.debug.assert(columns > 0);
        std.debug.assert(rows > 0);
        self.handle = try ghostty.Terminal.init(io, gpa, .{
            .cols = columns,
            .rows = rows,
            .max_scrollback_bytes = 4 * 1024 * 1024,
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

    /// Resize the terminal grid and optional pixel cell dimensions.
    pub fn resize(
        self: *Terminal,
        gpa: std.mem.Allocator,
        columns: u16,
        rows: u16,
        cell_width: u32,
        cell_height: u32,
    ) !void {
        std.debug.assert(columns > 0);
        std.debug.assert(rows > 0);
        try self.handle.resize(gpa, .{
            .cols = columns,
            .rows = rows,
            .cell_size_px = .{
                .width = cell_width,
                .height = cell_height,
            },
        });
        self.columns = columns;
        self.rows = rows;
    }

    /// Scroll the viewport by a signed number of rows (negative scrolls up into history).
    pub fn scrollDelta(self: *Terminal, delta_rows: isize) void {
        self.handle.scrollViewport(.{ .delta = delta_rows });
    }

    /// Return the viewport to the live bottom of the terminal.
    pub fn scrollBottom(self: *Terminal) void {
        self.handle.scrollViewport(.bottom);
    }
};

test "terminal resize and scrollback" {
    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var term: Terminal = undefined;
    try term.init(std.testing.io, allocator, 40, 10);
    defer term.deinit(allocator);

    var line: u32 = 0;
    while (line < 30) : (line += 1) {
        term.write("scrollback line\r\n");
    }

    term.scrollDelta(-5);
    term.scrollBottom();

    try term.resize(allocator, 60, 15, 12, 24);
    try std.testing.expectEqual(@as(u16, 60), term.columns);
    try std.testing.expectEqual(@as(u16, 15), term.rows);
}
