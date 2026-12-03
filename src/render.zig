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
        term: *const ghostty.Terminal,
    ) !void {
        const cell_width = self.fonts.cell_width;
        const cell_height = self.fonts.cell_height;
        std.debug.assert(cell_width > 0);
        std.debug.assert(cell_height > 0);

        const default_bg_shade = self.shade(self.state.colors.background);
        framebuffer.clear(default_bg_shade);

        self.drawImageLayer(framebuffer, term, .below_background);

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
                self.drawCellBackground(framebuffer, cell, x, y, draw_width, cell_height, default_bg_shade);
            }
        }

        self.drawImageLayer(framebuffer, term, .below_text);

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
                try self.drawCellForeground(gpa, framebuffer, cell, x, y, draw_width, cell_height);
            }
        }

        self.drawImageLayer(framebuffer, term, .above_text);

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

    /// Return the OSC 8 hyperlink URI at viewport cell `(column, row)`, or null.
    /// The returned slice points into terminal page memory and is valid until the next write.
    pub fn hyperlinkAt(self: *const Renderer, column: u16, row: u16) ?[]const u8 {
        if (column >= self.state.cols or row >= self.state.rows) return null;
        const vp_start = self.state.viewportStart();
        const row_pins = self.state.row_data.items(.pin);
        if (vp_start + row >= row_pins.len) return null;

        const pin = row_pins[vp_start + row];
        const link_page = pin.node.page();
        const rac = link_page.getRowAndCell(column, pin.y);
        if (!rac.cell.hyperlink) return null;

        const link_id = link_page.lookupHyperlink(rac.cell) orelse return null;
        const entry = link_page.hyperlink_set.get(link_page.memory, link_id);
        return entry.uri.slice(link_page.memory);
    }

    fn drawImageLayer(
        self: *const Renderer,
        framebuffer: *FrameBuffer,
        term: *const ghostty.Terminal,
        layer: ghostty.RenderState.ImageLayer,
    ) void {
        const cell_width: i32 = @intCast(self.fonts.cell_width);
        const cell_height: i32 = @intCast(self.fonts.cell_height);
        const storage = &term.screens.active.kitty_images;

        var iter = self.state.imagePlacementIterator();
        var count: u32 = 0;
        const count_max: u32 = 512;
        while (count < count_max) : (count += 1) {
            const placement = iter.next() orelse break;
            if (placement.layer != layer) continue;

            const image = storage.imageById(placement.image_id) orelse continue;
            const pixels = image.data.bytes() orelse continue;
            if (image.width == 0 or image.height == 0) continue;
            if (placement.width == 0 or placement.height == 0) continue;
            if (placement.source_width == 0 or placement.source_height == 0) continue;

            const dst_x = placement.x * cell_width + @as(i32, @intCast(placement.offset_x));
            const dst_y = placement.y * cell_height + @as(i32, @intCast(placement.offset_y));
            blitKittyImage(
                framebuffer,
                image,
                pixels,
                dst_x,
                dst_y,
                placement.width,
                placement.height,
                placement.source_x,
                placement.source_y,
                placement.source_width,
                placement.source_height,
            );
        }
    }

    fn resolveCellColors(
        self: *const Renderer,
        cell: ghostty.RenderState.Cell,
    ) struct { style: ghostty.Style, fg_shade: u8, bg_shade: u8, has_explicit_bg: bool } {
        var style = cell.style;
        if (!cell.raw.hasStyling()) {
            style = std.mem.zeroes(@TypeOf(style));
        }

        const explicit_bg = style.bg(&cell.raw, &self.state.colors.palette);
        var background = explicit_bg orelse self.state.colors.background;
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

        return .{
            .style = style,
            .fg_shade = fg_shade,
            .bg_shade = bg_shade,
            .has_explicit_bg = explicit_bg != null or style.flags.inverse,
        };
    }

    fn drawCellBackground(
        self: *const Renderer,
        framebuffer: *FrameBuffer,
        cell: ghostty.RenderState.Cell,
        x: u32,
        y: u32,
        cell_width: u32,
        cell_height: u32,
        default_bg_shade: u8,
    ) void {
        const colors = self.resolveCellColors(cell);
        if (colors.has_explicit_bg or colors.bg_shade != default_bg_shade) {
            fillRectangle(framebuffer, x, y, cell_width, cell_height, colors.bg_shade);
        }
    }

    fn drawCellForeground(
        self: *Renderer,
        gpa: std.mem.Allocator,
        framebuffer: *FrameBuffer,
        cell: ghostty.RenderState.Cell,
        x: u32,
        y: u32,
        cell_width: u32,
        cell_height: u32,
    ) !void {
        const colors = self.resolveCellColors(cell);
        const style = colors.style;

        if (cell.raw.hasText()) {
            const font_style = truetype.Style.fromFlags(style.flags.bold, style.flags.italic);
            const glyph = try self.fonts.glyph(gpa, cell.raw.codepoint(), font_style);
            const glyph_x: i32 = @as(i32, @intCast(x)) + glyph.x_offset;
            const glyph_y: i32 = @as(i32, @intCast(y)) +
                self.fonts.baseline_offset + glyph.y_offset;
            drawAlphaGlyph(framebuffer, glyph_x, glyph_y, glyph, colors.fg_shade, colors.bg_shade);
        }

        const rule_thickness: u32 = @max(1, self.fonts.pixel_height / 16);
        if (style.flags.strikethrough) {
            const strike_y = y + @divFloor(cell_height, 2);
            fillRectangle(framebuffer, x, strike_y, cell_width, rule_thickness, colors.fg_shade);
        }

        if (style.flags.underline != .none) {
            const underline_y = y + cell_height -| rule_thickness -| 1;
            fillRectangle(framebuffer, x, underline_y, cell_width, rule_thickness, colors.fg_shade);
        } else if (cell.raw.hyperlink) {
            const underline_y = y + cell_height -| rule_thickness -| 1;
            drawDottedLine(framebuffer, x, underline_y, cell_width, rule_thickness, colors.fg_shade);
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

fn drawDottedLine(
    framebuffer: *FrameBuffer,
    x: u32,
    y: u32,
    width: u32,
    thickness: u32,
    value: u8,
) void {
    var col: u32 = 0;
    while (col < width) : (col += 1) {
        if ((col / 2) % 2 == 0) {
            fillRectangle(framebuffer, x + col, y, 1, thickness, value);
        }
    }
}

fn blitKittyImage(
    framebuffer: *FrameBuffer,
    image: ghostty.kitty.graphics.Image,
    pixels: []const u8,
    dst_x: i32,
    dst_y: i32,
    dst_width: u32,
    dst_height: u32,
    src_x: u32,
    src_y: u32,
    src_width: u32,
    src_height: u32,
) void {
    const bpp: usize = switch (image.format) {
        .gray => 1,
        .gray_alpha => 2,
        .rgb => 3,
        .rgba => 4,
        .png => return,
    };

    const fb_width: i32 = @intCast(framebuffer.width);
    const fb_height: i32 = @intCast(framebuffer.height);

    var dy: u32 = 0;
    while (dy < dst_height) : (dy += 1) {
        const py = dst_y + @as(i32, @intCast(dy));
        if (py < 0) continue;
        if (py >= fb_height) break;

        const sy = src_y + @as(u32, @intCast((@as(u64, dy) * @as(u64, src_height)) / dst_height));
        if (sy >= image.height) continue;

        var dx: u32 = 0;
        while (dx < dst_width) : (dx += 1) {
            const px = dst_x + @as(i32, @intCast(dx));
            if (px < 0) continue;
            if (px >= fb_width) break;

            const sx = src_x + @as(u32, @intCast((@as(u64, dx) * @as(u64, src_width)) / dst_width));
            if (sx >= image.width) continue;

            const offset = (@as(usize, sy) * @as(usize, image.width) + @as(usize, sx)) * bpp;
            if (offset + bpp > pixels.len) continue;

            const sample = sampleKittyPixel(image.format, pixels[offset .. offset + bpp]);
            if (sample.alpha == 0) continue;

            const ux: u32 = @intCast(px);
            const uy: u32 = @intCast(py);
            if (sample.alpha == 255) {
                framebuffer.setPixel(ux, uy, sample.luma);
            } else {
                const bg = framebuffer.getPixel(ux, uy);
                framebuffer.setPixel(ux, uy, blendShade(sample.luma, bg, sample.alpha));
            }
        }
    }
}

fn sampleKittyPixel(
    format: @FieldType(ghostty.kitty.graphics.Image, "format"),
    pixel: []const u8,
) struct { luma: u8, alpha: u8 } {
    return switch (format) {
        .gray => .{ .luma = pixel[0], .alpha = 255 },
        .gray_alpha => .{ .luma = pixel[0], .alpha = pixel[1] },
        .rgb => .{
            .luma = grayscale(.{ .r = pixel[0], .g = pixel[1], .b = pixel[2] }),
            .alpha = 255,
        },
        .rgba => .{
            .luma = grayscale(.{ .r = pixel[0], .g = pixel[1], .b = pixel[2] }),
            .alpha = pixel[3],
        },
        .png => .{ .luma = 0, .alpha = 0 },
    };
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

test "renderer resolves OSC 8 hyperlinks and blits Kitty graphics" {
    const terminal = @import("terminal.zig");

    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var fonts: truetype.FontFamily = undefined;
    try fonts.initDefault(std.testing.io, allocator, 24);
    defer fonts.deinit(allocator);

    var term: terminal.Terminal = undefined;
    try term.init(std.testing.io, allocator, 40, 10, fonts.cell_width, fonts.cell_height);
    defer term.deinit(allocator);

    // Emit an OSC 8 hyperlink on row 0, cols 0..3.
    term.write("\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\\r\n");
    // Emit a 1x1 black RGB Kitty image at row 1, col 0.
    term.write("\x1b_Ga=T,t=d,f=24,i=9,s=1,v=1,c=2,r=1;AAAA\x1b\\");

    var renderer = Renderer.init(&fonts, true);
    defer renderer.deinit(allocator);
    try renderer.update(allocator, &term.handle);

    const uri = renderer.hyperlinkAt(1, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("https://example.com", uri);
    try std.testing.expectEqual(@as(?[]const u8, null), renderer.hyperlinkAt(10, 0));

    var fb = try FrameBuffer.init(allocator, 40 * fonts.cell_width, 10 * fonts.cell_height);
    defer fb.deinit(allocator);
    try renderer.draw(allocator, &fb, &term.handle);

    // Row 1, col 0 should have the black image pixel (luma 0).
    try std.testing.expectEqual(@as(u8, 0), fb.getPixel(0, fonts.cell_height));
}
