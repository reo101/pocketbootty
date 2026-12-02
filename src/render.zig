//! Draw a ghostty render state into a grayscale framebuffer using TrueType glyphs.

const std = @import("std");
const ghostty = @import("ghostty-vt");
const truetype = @import("truetype.zig");

pub const FrameBuffer = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn init(gpa: std.mem.Allocator, width: u32, height: u32) !FrameBuffer {
        std.debug.assert(width > 0);
        std.debug.assert(height > 0);

        const pixel_count = @as(usize, width) * @as(usize, height);
        const pixels = try gpa.alloc(u8, pixel_count);
        return .{ .width = width, .height = height, .pixels = pixels };
    }

    pub fn deinit(self: *FrameBuffer, gpa: std.mem.Allocator) void {
        gpa.free(self.pixels);
    }

    pub fn clear(self: *FrameBuffer, value: u8) void {
        @memset(self.pixels, value);
    }

    pub fn setPixel(self: *FrameBuffer, x: u32, y: u32, value: u8) void {
        std.debug.assert(x < self.width);
        std.debug.assert(y < self.height);
        self.pixels[@as(usize, y) * @as(usize, self.width) + @as(usize, x)] = value;
    }

    pub fn getPixel(self: *const FrameBuffer, x: u32, y: u32) u8 {
        std.debug.assert(x < self.width);
        std.debug.assert(y < self.height);
        return self.pixels[@as(usize, y) * @as(usize, self.width) + @as(usize, x)];
    }
};

pub const Renderer = struct {
    state: ghostty.RenderState = .empty,
    fonts: *truetype.FontFamily,
    // Invert dark default terminal colors to black-on-white for e-ink readability.
    invert: bool = true,

    pub fn init(fonts: *truetype.FontFamily, invert: bool) Renderer {
        return .{
            .state = .empty,
            .fonts = fonts,
            .invert = invert,
        };
    }

    pub fn update(
        self: *Renderer,
        gpa: std.mem.Allocator,
        terminal: *ghostty.Terminal,
    ) !void {
        try self.state.update(gpa, terminal);
    }

    pub fn deinit(self: *Renderer, gpa: std.mem.Allocator) void {
        self.state.deinit(gpa);
    }

    pub fn draw(
        self: *Renderer,
        gpa: std.mem.Allocator,
        framebuffer: *FrameBuffer,
    ) !void {
        const cell_width = self.fonts.cell_width;
        const cell_height = self.fonts.cell_height;
        std.debug.assert(cell_width > 0);
        std.debug.assert(cell_height > 0);

        framebuffer.clear(self.shade(self.state.colors.background));

        const range = self.state.rowDataRange();
        for (range.start..range.end) |row_index| {
            const viewport_y = self.state.viewportY(row_index);
            if (viewport_y < 0) continue;
            const row = self.state.row_data.get(row_index);
            var cells = row.cells;
            for (0..self.state.cols) |column| {
                const cell = cells.get(column);
                if (cell.raw.wide == .spacer_tail) continue;
                const cell_span: u32 = if (cell.raw.wide == .wide) 2 else 1;
                const draw_width = cell_width * cell_span;
                const x = @as(u32, @intCast(column)) * cell_width;
                const y = @as(u32, @intCast(viewport_y)) * cell_height;
                try self.drawCell(gpa, framebuffer, cell, x, y, draw_width, cell_height);
            }
        }

        if (self.state.cursor.visible) {
            if (self.state.cursor.viewport) |viewport| {
                const x = @as(u32, @intCast(viewport.x)) * cell_width;
                const y = @as(u32, @intCast(viewport.y)) * cell_height;
                const cursor_height: u32 = @max(2, cell_height / 10);
                const cursor_y = y + cell_height -| cursor_height;
                fillRectangle(
                    framebuffer,
                    x,
                    cursor_y,
                    cell_width,
                    cursor_height,
                    self.shade(self.state.colors.foreground),
                );
            }
        }

        self.state.clean();
    }

    fn drawCell(
        self: *Renderer,
        gpa: std.mem.Allocator,
        framebuffer: *FrameBuffer,
        cell: ghostty.RenderState.Cell,
        x: u32,
        y: u32,
        cell_width: u32,
        cell_height: u32,
    ) !void {
        var style = cell.style;
        if (!cell.raw.hasStyling()) {
            style = std.mem.zeroes(@TypeOf(style));
        }

        var background = style.bg(&cell.raw, &self.state.colors.palette) orelse
            self.state.colors.background;
        var foreground = style.fg(.{
            .default = self.state.colors.foreground,
            .palette = &self.state.colors.palette,
        });
        if (style.flags.inverse) {
            const temporary = background;
            background = foreground;
            foreground = temporary;
        }
        if (style.flags.invisible) {
            foreground = background;
        }

        const bg_shade = self.shade(background);
        var fg_shade = self.shade(foreground);
        if (style.flags.faint) {
            fg_shade = blendShade(fg_shade, bg_shade, 128);
        }

        fillRectangle(framebuffer, x, y, cell_width, cell_height, bg_shade);

        if (cell.raw.hasText()) {
            const font_style = truetype.Style.fromFlags(style.flags.bold, style.flags.italic);
            const glyph = try self.fonts.glyph(gpa, cell.raw.codepoint(), font_style);
            const glyph_x: i32 = @as(i32, @intCast(x)) + glyph.x_offset;
            const glyph_y: i32 = @as(i32, @intCast(y)) +
                self.fonts.baseline_offset + glyph.y_offset;
            drawAlphaGlyph(framebuffer, glyph_x, glyph_y, glyph, fg_shade, bg_shade);
        }

        const rule_thickness: u32 = @max(1, self.fonts.pixel_height / 16);
        if (style.flags.strikethrough) {
            const strike_y = y + @divFloor(cell_height, 2);
            fillRectangle(framebuffer, x, strike_y, cell_width, rule_thickness, fg_shade);
        }

        if (style.flags.underline != .none) {
            const underline_y = y + cell_height -| rule_thickness -| 1;
            fillRectangle(framebuffer, x, underline_y, cell_width, rule_thickness, fg_shade);
        }
    }

    fn shade(self: *const Renderer, rgb: ghostty.color.RGB) u8 {
        const value = grayscale(rgb);
        return if (self.invert) 255 - value else value;
    }
};

fn grayscale(rgb: ghostty.color.RGB) u8 {
    const red: u32 = rgb.r;
    const green: u32 = rgb.g;
    const blue: u32 = rgb.b;
    return @intCast(@divFloor(red * 299 + green * 587 + blue * 114, 1000));
}

fn blendShade(foreground: u8, background: u8, alpha: u8) u8 {
    const fg: u32 = foreground;
    const bg: u32 = background;
    const a: u32 = alpha;
    return @intCast(@divFloor(fg * a + bg * (255 - a) + 127, 255));
}

pub fn fillRectangle(
    framebuffer: *FrameBuffer,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    value: u8,
) void {
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const pixel_y = y + row;
        if (pixel_y >= framebuffer.height) break;
        var column: u32 = 0;
        while (column < width) : (column += 1) {
            const pixel_x = x + column;
            if (pixel_x >= framebuffer.width) break;
            framebuffer.setPixel(pixel_x, pixel_y, value);
        }
    }
}

pub fn drawBorder(
    framebuffer: *FrameBuffer,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    thickness: u32,
    value: u8,
) void {
    if (width == 0 or height == 0 or thickness == 0) return;
    fillRectangle(framebuffer, x, y, width, thickness, value);
    fillRectangle(framebuffer, x, y + height -| thickness, width, thickness, value);
    fillRectangle(framebuffer, x, y, thickness, height, value);
    fillRectangle(framebuffer, x + width -| thickness, y, thickness, height, value);
}

pub fn drawText(
    gpa: std.mem.Allocator,
    framebuffer: *FrameBuffer,
    fonts: *truetype.FontFamily,
    origin_x: u32,
    origin_y: u32,
    text: []const u8,
    fg_shade: u8,
    bg_shade: u8,
    style: truetype.Style,
) !void {
    var cursor_x: u32 = origin_x;
    var index: usize = 0;
    while (index < text.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[index]) catch 1;
        const end = @min(index + seq_len, text.len);
        const codepoint: u21 = std.unicode.utf8Decode(text[index..end]) catch '?';
        index = end;

        const glyph = try fonts.glyph(gpa, codepoint, style);
        const glyph_x: i32 = @as(i32, @intCast(cursor_x)) + glyph.x_offset;
        const glyph_y: i32 = @as(i32, @intCast(origin_y)) +
            fonts.baseline_offset + glyph.y_offset;
        drawAlphaGlyph(framebuffer, glyph_x, glyph_y, glyph, fg_shade, bg_shade);
        cursor_x += fonts.cell_width;
        if (cursor_x >= framebuffer.width) break;
    }
}

fn drawAlphaGlyph(
    framebuffer: *FrameBuffer,
    origin_x: i32,
    origin_y: i32,
    glyph: *const truetype.Glyph,
    fg_shade: u8,
    bg_shade: u8,
) void {
    if (glyph.width == 0 or glyph.height == 0) return;

    const fb_width: i32 = @intCast(framebuffer.width);
    const fb_height: i32 = @intCast(framebuffer.height);

    var row: u32 = 0;
    while (row < glyph.height) : (row += 1) {
        const pixel_y = origin_y + @as(i32, @intCast(row));
        if (pixel_y < 0) continue;
        if (pixel_y >= fb_height) break;

        const row_offset: usize = @as(usize, row) * @as(usize, glyph.width);
        var column: u32 = 0;
        while (column < glyph.width) : (column += 1) {
            const alpha = glyph.pixels[row_offset + @as(usize, column)];
            if (alpha == 0) continue;

            const pixel_x = origin_x + @as(i32, @intCast(column));
            if (pixel_x < 0) continue;
            if (pixel_x >= fb_width) break;

            const blended = blendShade(fg_shade, bg_shade, alpha);
            framebuffer.setPixel(@intCast(pixel_x), @intCast(pixel_y), blended);
        }
    }
}

test "framebuffer writes and clears" {
    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var framebuffer = try FrameBuffer.init(allocator, 4, 3);
    defer framebuffer.deinit(allocator);

    framebuffer.clear(7);
    try std.testing.expectEqual(@as(u8, 7), framebuffer.pixels[0]);

    framebuffer.setPixel(1, 2, 9);
    try std.testing.expectEqual(@as(u8, 9), framebuffer.getPixel(1, 2));
}

test "blendShade interpolates endpoints" {
    try std.testing.expectEqual(@as(u8, 255), blendShade(0, 255, 0));
    try std.testing.expectEqual(@as(u8, 0), blendShade(0, 255, 255));
    try std.testing.expectEqual(@as(u8, 128), blendShade(0, 255, 127));
}
