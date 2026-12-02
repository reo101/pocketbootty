//! TrueType font loading, metrics, and cached glyph rasterization via stb_truetype.

const std = @import("std");

extern fn pbt_font_info_size() usize;
extern fn pbt_font_info_align() usize;
extern fn pbt_font_init(info: *anyopaque, data: [*]const u8, font_index: c_int) c_int;
extern fn pbt_font_metrics(
    info: *const anyopaque,
    pixel_height: f32,
    scale_out: *f32,
    ascent_out: *c_int,
    descent_out: *c_int,
    line_gap_out: *c_int,
    advance_out: *c_int,
) void;
extern fn pbt_font_find_glyph(info: *const anyopaque, codepoint: c_int) c_int;
extern fn pbt_font_glyph_box(
    info: *const anyopaque,
    glyph_index: c_int,
    scale: f32,
    x0_out: *c_int,
    y0_out: *c_int,
    x1_out: *c_int,
    y1_out: *c_int,
) void;
extern fn pbt_font_rasterize_glyph(
    info: *const anyopaque,
    glyph_index: c_int,
    scale: f32,
    output: [*]u8,
    output_width: c_int,
    output_height: c_int,
    output_stride: c_int,
) void;

pub const pixel_height_min: u32 = 8;
pub const pixel_height_max: u32 = 96;
pub const pixel_height_default: u32 = 24;

const font_info_storage_bytes: usize = 256;
const font_file_size_max: usize = 8 * 1024 * 1024;
const glyph_cache_entries_max: usize = 4096;

pub const Style = enum(u2) {
    regular = 0,
    bold = 1,
    italic = 2,
    bold_italic = 3,

    pub fn fromFlags(bold: bool, italic: bool) Style {
        if (bold) {
            if (italic) return .bold_italic;
            return .bold;
        } else {
            if (italic) return .italic;
            return .regular;
        }
    }
};

pub const Glyph = struct {
    x_offset: i32,
    y_offset: i32,
    width: u32,
    height: u32,
    pixels: []u8,
};

const GlyphKey = struct {
    codepoint: u21,
    style: Style,
};

const Face = struct {
    bytes: []u8,
    info_storage: [font_info_storage_bytes]u8 align(16),

    fn initInPlace(self: *Face, bytes: []u8) !void {
        std.debug.assert(bytes.len > 0);
        std.debug.assert(pbt_font_info_size() <= font_info_storage_bytes);
        std.debug.assert(pbt_font_info_align() <= 16);

        self.bytes = bytes;
        self.info_storage = @splat(0);

        const ok = pbt_font_init(&self.info_storage, bytes.ptr, 0);
        if (ok == 0) {
            return error.InvalidFontData;
        }
    }

    fn deinit(self: *Face, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
    }

    fn infoPtr(self: *const Face) *const anyopaque {
        return &self.info_storage;
    }
};

pub const FontFamily = struct {
    regular: Face,
    bold: ?Face,
    italic: ?Face,
    bold_italic: ?Face,
    pixel_height: u32,
    scale: f32,
    cell_width: u32,
    cell_height: u32,
    baseline_offset: i32,
    cache: std.AutoHashMapUnmanaged(GlyphKey, Glyph),

    pub fn initFromDirectory(
        self: *FontFamily,
        io: std.Io,
        gpa: std.mem.Allocator,
        directory_path: []const u8,
        pixel_height: u32,
    ) !void {
        std.debug.assert(directory_path.len > 0);
        std.debug.assert(pixel_height >= pixel_height_min);
        std.debug.assert(pixel_height <= pixel_height_max);

        const regular_bytes = readFontFile(io, gpa, directory_path, "LiberationMono-Regular.ttf") catch
            try readFontFile(io, gpa, directory_path, "LiberationMono.ttf");
        errdefer gpa.free(regular_bytes);

        self.* = .{
            .regular = undefined,
            .bold = null,
            .italic = null,
            .bold_italic = null,
            .pixel_height = pixel_height,
            .scale = 0,
            .cell_width = 0,
            .cell_height = 0,
            .baseline_offset = 0,
            .cache = .empty,
        };
        try self.regular.initInPlace(regular_bytes);

        self.loadOptionalFace(io, gpa, directory_path, "LiberationMono-Bold.ttf", &self.bold);
        self.loadOptionalFace(io, gpa, directory_path, "LiberationMono-Italic.ttf", &self.italic);
        self.loadOptionalFace(
            io,
            gpa,
            directory_path,
            "LiberationMono-BoldItalic.ttf",
            &self.bold_italic,
        );

        self.recomputeMetrics();
    }

    pub fn initDefault(
        self: *FontFamily,
        io: std.Io,
        gpa: std.mem.Allocator,
        pixel_height: u32,
    ) !void {
        const search_paths = [_][]const u8{
            "assets/fonts",
            "/ebrmain/fonts",
            "/ebrmain/share/fonts",
        };
        for (search_paths) |directory_path| {
            self.initFromDirectory(io, gpa, directory_path, pixel_height) catch continue;
            return;
        }
        return error.FontNotFound;
    }

    pub fn deinit(self: *FontFamily, gpa: std.mem.Allocator) void {
        self.clearCache(gpa);
        self.cache.deinit(gpa);
        self.regular.deinit(gpa);
        if (self.bold) |*face| face.deinit(gpa);
        if (self.italic) |*face| face.deinit(gpa);
        if (self.bold_italic) |*face| face.deinit(gpa);
    }

    pub fn setPixelHeight(self: *FontFamily, gpa: std.mem.Allocator, pixel_height: u32) void {
        const clamped = std.math.clamp(pixel_height, pixel_height_min, pixel_height_max);
        if (clamped == self.pixel_height) return;
        self.clearCache(gpa);
        self.pixel_height = clamped;
        self.recomputeMetrics();
    }

    pub fn glyph(
        self: *FontFamily,
        gpa: std.mem.Allocator,
        codepoint: u21,
        style: Style,
    ) !*const Glyph {
        const key: GlyphKey = .{
            .codepoint = codepoint,
            .style = style,
        };
        if (self.cache.getPtr(key)) |cached| {
            return cached;
        }

        if (self.cache.count() >= glyph_cache_entries_max) {
            self.clearCache(gpa);
        }

        const rasterized = try self.rasterizeGlyph(gpa, codepoint, style);
        errdefer if (rasterized.pixels.len > 0) gpa.free(rasterized.pixels);

        try self.cache.put(gpa, key, rasterized);
        return self.cache.getPtr(key).?;
    }

    fn loadOptionalFace(
        self: *FontFamily,
        io: std.Io,
        gpa: std.mem.Allocator,
        directory_path: []const u8,
        file_name: []const u8,
        slot: *?Face,
    ) void {
        _ = self;
        const bytes = readFontFile(io, gpa, directory_path, file_name) catch return;
        slot.* = @as(Face, undefined);
        slot.*.?.initInPlace(bytes) catch {
            gpa.free(bytes);
            slot.* = null;
        };
    }

    fn recomputeMetrics(self: *FontFamily) void {
        var scale: f32 = 0;
        var ascent_units: c_int = 0;
        var descent_units: c_int = 0;
        var line_gap_units: c_int = 0;
        var advance_units: c_int = 0;

        pbt_font_metrics(
            self.regular.infoPtr(),
            @floatFromInt(self.pixel_height),
            &scale,
            &ascent_units,
            &descent_units,
            &line_gap_units,
            &advance_units,
        );

        const ascent_px: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(ascent_units)) * scale));
        const descent_px: i32 = @intFromFloat(@floor(@as(f32, @floatFromInt(descent_units)) * scale));
        const line_gap_px: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(line_gap_units)) * scale));
        const advance_px: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(advance_units)) * scale));

        const total_height: i32 = ascent_px - descent_px + line_gap_px;
        std.debug.assert(advance_px > 0);
        std.debug.assert(total_height > 0);

        self.scale = scale;
        self.baseline_offset = ascent_px;
        self.cell_width = @intCast(advance_px);
        self.cell_height = @intCast(total_height);
    }

    fn clearCache(self: *FontFamily, gpa: std.mem.Allocator) void {
        var iterator = self.cache.valueIterator();
        while (iterator.next()) |entry| {
            if (entry.pixels.len > 0) {
                gpa.free(entry.pixels);
            }
        }
        self.cache.clearRetainingCapacity();
    }

    fn selectFace(self: *const FontFamily, style: Style) *const Face {
        return switch (style) {
            .regular => &self.regular,
            .bold => if (self.bold) |*face| face else &self.regular,
            .italic => if (self.italic) |*face| face else &self.regular,
            .bold_italic => if (self.bold_italic) |*face|
                face
            else if (self.bold) |*face|
                face
            else if (self.italic) |*face|
                face
            else
                &self.regular,
        };
    }

    fn rasterizeGlyph(
        self: *const FontFamily,
        gpa: std.mem.Allocator,
        codepoint: u21,
        style: Style,
    ) !Glyph {
        var face = self.selectFace(style);
        var glyph_index = pbt_font_find_glyph(face.infoPtr(), @intCast(codepoint));
        if (glyph_index == 0 and face != &self.regular) {
            face = &self.regular;
            glyph_index = pbt_font_find_glyph(face.infoPtr(), @intCast(codepoint));
        }
        if (glyph_index == 0 and codepoint != ' ') {
            glyph_index = pbt_font_find_glyph(face.infoPtr(), '?');
        }

        var x0: c_int = 0;
        var y0: c_int = 0;
        var x1: c_int = 0;
        var y1: c_int = 0;
        pbt_font_glyph_box(face.infoPtr(), glyph_index, self.scale, &x0, &y0, &x1, &y1);

        const width_signed: i32 = x1 - x0;
        const height_signed: i32 = y1 - y0;
        if (width_signed <= 0 or height_signed <= 0) {
            return .{
                .x_offset = x0,
                .y_offset = y0,
                .width = 0,
                .height = 0,
                .pixels = &.{},
            };
        }

        const width: u32 = @intCast(width_signed);
        const height: u32 = @intCast(height_signed);
        const pixel_count: usize = @as(usize, width) * @as(usize, height);
        const pixels = try gpa.alloc(u8, pixel_count);
        @memset(pixels, 0);

        pbt_font_rasterize_glyph(
            face.infoPtr(),
            glyph_index,
            self.scale,
            pixels.ptr,
            @intCast(width),
            @intCast(height),
            @intCast(width),
        );

        return .{
            .x_offset = x0,
            .y_offset = y0,
            .width = width,
            .height = height,
            .pixels = pixels,
        };
    }
};

fn readFontFile(
    io: std.Io,
    gpa: std.mem.Allocator,
    directory_path: []const u8,
    file_name: []const u8,
) ![]u8 {
    const full_path = try gpa.print("{s}/{s}", .{ directory_path, file_name });
    defer gpa.free(full_path);

    const file_descriptor = try std.posix.openat(
        std.posix.AT.FDCWD,
        full_path,
        .{ .ACCMODE = .RDONLY },
        0,
    );
    var file = std.Io.File{
        .handle = file_descriptor,
        .flags = .{ .nonblocking = false },
    };
    defer file.close(io);

    var buffer: std.ArrayList(u8) = .empty;
    errdefer buffer.deinit(gpa);

    var chunk: [16384]u8 = undefined;
    var iterations: u32 = 0;
    const iterations_max: u32 = @divCeil(font_file_size_max, chunk.len) + 1;
    while (iterations < iterations_max) : (iterations += 1) {
        const read_count = file.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (read_count == 0) continue;
        if (buffer.items.len + read_count > font_file_size_max) {
            return error.FontFileTooLarge;
        }
        try buffer.appendSlice(gpa, chunk[0..read_count]);
    }
    if (buffer.items.len == 0) {
        return error.EmptyFontFile;
    }
    return try buffer.toOwnedSlice(gpa);
}

test "loads Liberation Mono and rasterizes ASCII and Unicode glyphs" {
    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var fonts: FontFamily = undefined;
    try fonts.initFromDirectory(std.testing.io, allocator, "assets/fonts", 24);
    defer fonts.deinit(allocator);

    try std.testing.expect(fonts.cell_width > 0);
    try std.testing.expect(fonts.cell_height > 0);
    try std.testing.expect(fonts.bold != null);
    try std.testing.expect(fonts.italic != null);
    try std.testing.expect(fonts.bold_italic != null);

    const glyph_a = try fonts.glyph(allocator, 'A', .regular);
    try std.testing.expect(glyph_a.width > 0);
    try std.testing.expect(glyph_a.height > 0);

    const glyph_box = try fonts.glyph(allocator, '─', .bold);
    try std.testing.expect(glyph_box.width > 0);

    const old_height = fonts.cell_height;
    fonts.setPixelHeight(allocator, 36);
    try std.testing.expect(fonts.cell_height > old_height);
}
