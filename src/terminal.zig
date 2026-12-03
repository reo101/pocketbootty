//! Thin wrapper around the libghostty-vt Zig API.

const std = @import("std");
const ghostty = @import("ghostty-vt");
const png = @import("png.zig");

const kitty_image_storage_limit_bytes: usize = 16 * 1024 * 1024;
const reply_buffer_bytes_max: usize = 64 * 1024;

pub const Terminal = struct {
    handle: ghostty.Terminal = undefined,
    stream: ghostty.TerminalStream = undefined,
    gpa: std.mem.Allocator = undefined,
    reply_buffer: std.ArrayList(u8) = .empty,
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
        cell_width: u32,
        cell_height: u32,
    ) !void {
        std.debug.assert(columns > 0);
        std.debug.assert(rows > 0);
        std.debug.assert(cell_width > 0);
        std.debug.assert(cell_height > 0);

        ghostty.sys.decode_png = &png.decodeForGhostty;

        self.gpa = gpa;
        self.reply_buffer = .empty;
        self.handle = try ghostty.Terminal.init(io, gpa, .{
            .cols = columns,
            .rows = rows,
            .max_scrollback_bytes = 4 * 1024 * 1024,
            .kitty_image_storage_limit = kitty_image_storage_limit_bytes,
            .kitty_image_loading_limits = ghostty.kitty.graphics.LoadingImage.Limits.allWithTempDir(
                "/tmp",
            ),
        });
        errdefer self.handle.deinit(gpa);

        self.handle.width_px = @as(u32, columns) * cell_width;
        self.handle.height_px = @as(u32, rows) * cell_height;

        var handler = self.handle.vtHandler();
        handler.effects.write_pty = &writePtyCallback;
        self.stream = ghostty.TerminalStream.init(.{
            .allocator = gpa,
            .handler = handler,
        });
        self.columns = columns;
        self.rows = rows;
    }

    pub fn deinit(self: *Terminal, gpa: std.mem.Allocator) void {
        self.stream.deinit();
        self.reply_buffer.deinit(gpa);
        self.handle.deinit(gpa);
    }

    /// Feed raw pty bytes to the VT parser.
    pub fn write(self: *Terminal, bytes: []const u8) void {
        self.stream.nextSlice(bytes);
    }

    /// Return any queued VT responses (such as Kitty graphics OK/error replies)
    /// and clear the pending buffer after the caller consumes it.
    pub fn pendingReplies(self: *const Terminal) []const u8 {
        return self.reply_buffer.items;
    }

    pub fn clearReplies(self: *Terminal) void {
        self.reply_buffer.clearRetainingCapacity();
    }

    fn writePtyCallback(handler: *ghostty.TerminalStream.Handler, data: []const u8) void {
        const self: *Terminal = @fieldParentPtr("handle", handler.terminal);
        if (self.reply_buffer.items.len + data.len > reply_buffer_bytes_max) return;
        self.reply_buffer.appendSlice(self.gpa, data) catch {};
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
    try term.init(std.testing.io, allocator, 40, 10, 11, 24);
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

test "terminal emits Kitty graphics APC reply" {
    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var term: Terminal = undefined;
    try term.init(std.testing.io, allocator, 40, 10, 11, 24);
    defer term.deinit(allocator);

    // 1x1 white RGB image transmit+display with ID 7.
    term.write("\x1b_Ga=T,t=d,f=24,i=7,s=1,v=1;////\x1b\\");
    try std.testing.expectEqualStrings("\x1b_Gi=7;OK\x1b\\", term.pendingReplies());
    term.clearReplies();
    try std.testing.expectEqual(@as(usize, 0), term.pendingReplies().len);
}
