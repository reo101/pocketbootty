//! Minimal PNG decoder (RGBA8 output) for libghostty-vt Kitty Graphics Protocol.

const std = @import("std");
const ghostty = @import("ghostty-vt");

const png_signature = [_]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };
const max_dimension: u32 = 4096;
const max_rgba_bytes: usize = 32 * 1024 * 1024;

const ColorType = enum(u8) {
    grayscale = 0,
    rgb = 2,
    indexed = 3,
    grayscale_alpha = 4,
    rgba = 6,
};

const Header = struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: ColorType,
    interlace: u8,
};

/// Callback compatible with `ghostty.sys.DecodePngFn`.
pub fn decodeForGhostty(
    gpa: std.mem.Allocator,
    data: []const u8,
) ghostty.sys.DecodeError!ghostty.sys.Image {
    return decode(gpa, data);
}

/// Decode a PNG byte stream into tightly packed RGBA8 pixels.
pub fn decode(
    gpa: std.mem.Allocator,
    data: []const u8,
) ghostty.sys.DecodeError!ghostty.sys.Image {
    if (data.len < png_signature.len + 25) return error.InvalidData;
    if (!std.mem.eql(u8, data[0..8], &png_signature)) return error.InvalidData;

    var header: ?Header = null;
    var palette: [256][3]u8 = undefined;
    var palette_len: usize = 0;
    var trns_alpha: [256]u8 = @splat(255);
    var trns_gray: ?u16 = null;
    var trns_rgb: ?[3]u16 = null;

    var idat_bytes: std.ArrayList(u8) = .empty;
    defer idat_bytes.deinit(gpa);

    var cursor: usize = 8;
    var chunk_count: u32 = 0;
    const chunk_count_max: u32 = 4096;
    while (cursor + 12 <= data.len and chunk_count < chunk_count_max) : (chunk_count += 1) {
        const chunk_len = readU32Be(data[cursor .. cursor + 4]);
        const chunk_type = data[cursor + 4 .. cursor + 8];
        const payload_start = cursor + 8;
        const payload_end = std.math.add(usize, payload_start, chunk_len) catch
            return error.InvalidData;
        const next_cursor = std.math.add(usize, payload_end, 4) catch
            return error.InvalidData;
        if (next_cursor > data.len) return error.InvalidData;

        const payload = data[payload_start..payload_end];
        cursor = next_cursor;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (header != null or payload.len != 13) return error.InvalidData;
            header = try parseHeader(payload);
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            if (payload.len == 0 or payload.len % 3 != 0 or payload.len > 256 * 3) {
                return error.InvalidData;
            }
            palette_len = payload.len / 3;
            var idx: usize = 0;
            while (idx < palette_len) : (idx += 1) {
                palette[idx] = .{
                    payload[idx * 3],
                    payload[idx * 3 + 1],
                    payload[idx * 3 + 2],
                };
            }
        } else if (std.mem.eql(u8, chunk_type, "tRNS")) {
            const hdr = header orelse return error.InvalidData;
            switch (hdr.color_type) {
                .indexed => {
                    const count = @min(payload.len, trns_alpha.len);
                    @memcpy(trns_alpha[0..count], payload[0..count]);
                },
                .grayscale => {
                    if (payload.len >= 2) {
                        trns_gray = readU16Be(payload[0..2]);
                    }
                },
                .rgb => {
                    if (payload.len >= 6) {
                        trns_rgb = .{
                            readU16Be(payload[0..2]),
                            readU16Be(payload[2..4]),
                            readU16Be(payload[4..6]),
                        };
                    }
                },
                else => {},
            }
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            try idat_bytes.appendSlice(gpa, payload);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            break;
        }
    }

    const hdr = header orelse return error.InvalidData;
    if (idat_bytes.items.len == 0) return error.InvalidData;
    if (hdr.color_type == .indexed and palette_len == 0) return error.InvalidData;

    const pixel_count = std.math.mul(usize, hdr.width, hdr.height) catch
        return error.InvalidData;
    const rgba_len = std.math.mul(usize, pixel_count, 4) catch return error.InvalidData;
    if (rgba_len == 0 or rgba_len > max_rgba_bytes) return error.InvalidData;

    const raw_len = try expectedDecompressedSize(hdr);
    const inflated = try inflateZlib(gpa, idat_bytes.items, raw_len);
    defer gpa.free(inflated);

    const rgba = try gpa.alloc(u8, rgba_len);
    errdefer gpa.free(rgba);

    if (hdr.interlace == 0) {
        try decodePass(
            gpa,
            hdr,
            hdr.width,
            hdr.height,
            0,
            0,
            1,
            1,
            inflated,
            palette[0..palette_len],
            &trns_alpha,
            trns_gray,
            trns_rgb,
            rgba,
        );
    } else {
        try decodeAdam7(
            gpa,
            hdr,
            inflated,
            palette[0..palette_len],
            &trns_alpha,
            trns_gray,
            trns_rgb,
            rgba,
        );
    }

    return .{
        .width = hdr.width,
        .height = hdr.height,
        .data = rgba,
    };
}

fn parseHeader(payload: []const u8) ghostty.sys.DecodeError!Header {
    const width = readU32Be(payload[0..4]);
    const height = readU32Be(payload[4..8]);
    const bit_depth = payload[8];
    const color_raw = payload[9];
    const compression = payload[10];
    const filter = payload[11];
    const interlace = payload[12];

    if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) {
        return error.InvalidData;
    }
    if (compression != 0 or filter != 0 or interlace > 1) return error.InvalidData;

    const color_type: ColorType = switch (color_raw) {
        0 => .grayscale,
        2 => .rgb,
        3 => .indexed,
        4 => .grayscale_alpha,
        6 => .rgba,
        else => return error.InvalidData,
    };

    const valid_depth = switch (color_type) {
        .grayscale => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8 or bit_depth == 16,
        .indexed => bit_depth == 1 or bit_depth == 2 or bit_depth == 4 or bit_depth == 8,
        .rgb, .grayscale_alpha, .rgba => bit_depth == 8 or bit_depth == 16,
    };
    if (!valid_depth) return error.InvalidData;

    return .{
        .width = width,
        .height = height,
        .bit_depth = bit_depth,
        .color_type = color_type,
        .interlace = interlace,
    };
}

fn channelsForColorType(color_type: ColorType) usize {
    return switch (color_type) {
        .grayscale => 1,
        .rgb => 3,
        .indexed => 1,
        .grayscale_alpha => 2,
        .rgba => 4,
    };
}

fn scanlineBytes(width: u32, color_type: ColorType, bit_depth: u8) ghostty.sys.DecodeError!usize {
    const bits_per_pixel = channelsForColorType(color_type) * @as(usize, bit_depth);
    const total_bits = std.math.mul(usize, width, bits_per_pixel) catch return error.InvalidData;
    return (total_bits + 7) / 8;
}

fn expectedDecompressedSize(hdr: Header) ghostty.sys.DecodeError!usize {
    if (hdr.interlace == 0) {
        const row_bytes = try scanlineBytes(hdr.width, hdr.color_type, hdr.bit_depth);
        return std.math.mul(usize, hdr.height, row_bytes + 1) catch error.InvalidData;
    }

    const start_x = [_]u32{ 0, 4, 0, 2, 0, 1, 0 };
    const start_y = [_]u32{ 0, 0, 4, 0, 2, 0, 1 };
    const step_x = [_]u32{ 8, 8, 4, 4, 2, 2, 1 };
    const step_y = [_]u32{ 8, 8, 8, 4, 4, 2, 2 };

    var total: usize = 0;
    for (0..7) |pass| {
        if (hdr.width <= start_x[pass] or hdr.height <= start_y[pass]) continue;
        const pass_w = (hdr.width - start_x[pass] + step_x[pass] - 1) / step_x[pass];
        const pass_h = (hdr.height - start_y[pass] + step_y[pass] - 1) / step_y[pass];
        const row_bytes = try scanlineBytes(pass_w, hdr.color_type, hdr.bit_depth);
        const pass_bytes = std.math.mul(usize, pass_h, row_bytes + 1) catch
            return error.InvalidData;
        total = std.math.add(usize, total, pass_bytes) catch return error.InvalidData;
    }
    return total;
}

fn inflateZlib(
    gpa: std.mem.Allocator,
    compressed: []const u8,
    expected_len: usize,
) ghostty.sys.DecodeError![]u8 {
    if (expected_len > max_rgba_bytes * 2) return error.InvalidData;

    const window_buf = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window_buf);

    var input_reader: std.Io.Reader = .fixed(compressed);
    var decompressor: std.compress.flate.Decompress = .init(&input_reader, .zlib, window_buf);

    const output = try gpa.alloc(u8, expected_len);
    errdefer gpa.free(output);

    var filled: usize = 0;
    while (filled < expected_len) {
        const read_n = decompressor.reader.readSliceShort(output[filled..]) catch
            return error.InvalidData;
        if (read_n == 0) break;
        filled += read_n;
    }
    if (filled < expected_len) return error.InvalidData;
    return output;
}

fn decodeAdam7(
    gpa: std.mem.Allocator,
    hdr: Header,
    inflated: []const u8,
    palette: []const [3]u8,
    trns_alpha: *const [256]u8,
    trns_gray: ?u16,
    trns_rgb: ?[3]u16,
    rgba: []u8,
) ghostty.sys.DecodeError!void {
    const start_x = [_]u32{ 0, 4, 0, 2, 0, 1, 0 };
    const start_y = [_]u32{ 0, 0, 4, 0, 2, 0, 1 };
    const step_x = [_]u32{ 8, 8, 4, 4, 2, 2, 1 };
    const step_y = [_]u32{ 8, 8, 8, 4, 4, 2, 2 };

    var offset: usize = 0;
    for (0..7) |pass| {
        if (hdr.width <= start_x[pass] or hdr.height <= start_y[pass]) continue;
        const pass_w = (hdr.width - start_x[pass] + step_x[pass] - 1) / step_x[pass];
        const pass_h = (hdr.height - start_y[pass] + step_y[pass] - 1) / step_y[pass];
        const row_bytes = try scanlineBytes(pass_w, hdr.color_type, hdr.bit_depth);
        const pass_len = pass_h * (row_bytes + 1);
        if (offset + pass_len > inflated.len) return error.InvalidData;

        try decodePass(
            gpa,
            hdr,
            pass_w,
            pass_h,
            start_x[pass],
            start_y[pass],
            step_x[pass],
            step_y[pass],
            inflated[offset .. offset + pass_len],
            palette,
            trns_alpha,
            trns_gray,
            trns_rgb,
            rgba,
        );
        offset += pass_len;
    }
}

fn decodePass(
    gpa: std.mem.Allocator,
    hdr: Header,
    pass_width: u32,
    pass_height: u32,
    origin_x: u32,
    origin_y: u32,
    step_x: u32,
    step_y: u32,
    pass_data: []const u8,
    palette: []const [3]u8,
    trns_alpha: *const [256]u8,
    trns_gray: ?u16,
    trns_rgb: ?[3]u16,
    rgba: []u8,
) ghostty.sys.DecodeError!void {
    const row_bytes = try scanlineBytes(pass_width, hdr.color_type, hdr.bit_depth);
    const filter_bpp: usize = @max(1, (channelsForColorType(hdr.color_type) * @as(usize, hdr.bit_depth)) / 8);

    const prev_row = try gpa.alloc(u8, row_bytes);
    defer gpa.free(prev_row);
    @memset(prev_row, 0);

    const curr_row = try gpa.alloc(u8, row_bytes);
    defer gpa.free(curr_row);

    var y: u32 = 0;
    while (y < pass_height) : (y += 1) {
        const src_offset = @as(usize, y) * (row_bytes + 1);
        if (src_offset + 1 + row_bytes > pass_data.len) return error.InvalidData;
        const filter_type = pass_data[src_offset];
        const filtered = pass_data[src_offset + 1 .. src_offset + 1 + row_bytes];

        try unfilterRow(filter_type, filter_bpp, filtered, prev_row, curr_row);

        const dst_y = origin_y + y * step_y;
        var x: u32 = 0;
        while (x < pass_width) : (x += 1) {
            const dst_x = origin_x + x * step_x;
            const pixel = try samplePixel(hdr, curr_row, x, palette, trns_alpha, trns_gray, trns_rgb);
            const out_offset = (@as(usize, dst_y) * @as(usize, hdr.width) + @as(usize, dst_x)) * 4;
            rgba[out_offset] = pixel[0];
            rgba[out_offset + 1] = pixel[1];
            rgba[out_offset + 2] = pixel[2];
            rgba[out_offset + 3] = pixel[3];
        }

        @memcpy(prev_row, curr_row);
    }
}

fn unfilterRow(
    filter_type: u8,
    bpp: usize,
    src: []const u8,
    prev: []const u8,
    dst: []u8,
) ghostty.sys.DecodeError!void {
    switch (filter_type) {
        0 => @memcpy(dst, src),
        1 => {
            for (0..src.len) |i| {
                const left: u8 = if (i >= bpp) dst[i - bpp] else 0;
                dst[i] = src[i] +% left;
            }
        },
        2 => {
            for (0..src.len) |i| {
                dst[i] = src[i] +% prev[i];
            }
        },
        3 => {
            for (0..src.len) |i| {
                const left: u16 = if (i >= bpp) dst[i - bpp] else 0;
                const up: u16 = prev[i];
                dst[i] = src[i] +% @as(u8, @intCast((left + up) / 2));
            }
        },
        4 => {
            for (0..src.len) |i| {
                const a: i32 = if (i >= bpp) dst[i - bpp] else 0;
                const b: i32 = prev[i];
                const c: i32 = if (i >= bpp) prev[i - bpp] else 0;
                dst[i] = src[i] +% paethPredictor(a, b, c);
            }
        },
        else => return error.InvalidData,
    }
}

fn paethPredictor(a: i32, b: i32, c: i32) u8 {
    const p = a + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return @intCast(a);
    if (pb <= pc) return @intCast(b);
    return @intCast(c);
}

fn samplePixel(
    hdr: Header,
    row: []const u8,
    x: u32,
    palette: []const [3]u8,
    trns_alpha: *const [256]u8,
    trns_gray: ?u16,
    trns_rgb: ?[3]u16,
) ghostty.sys.DecodeError![4]u8 {
    switch (hdr.color_type) {
        .grayscale => {
            if (hdr.bit_depth == 16) {
                const offset = @as(usize, x) * 2;
                const val16 = readU16Be(row[offset .. offset + 2]);
                const g: u8 = @truncate(val16 >> 8);
                const a: u8 = if (trns_gray != null and trns_gray.? == val16) 0 else 255;
                return .{ g, g, g, a };
            }
            const raw = readSubByteSample(row, x, hdr.bit_depth);
            const scaled = scaleSampleToU8(raw, hdr.bit_depth);
            const a: u8 = if (trns_gray != null and trns_gray.? == raw) 0 else 255;
            return .{ scaled, scaled, scaled, a };
        },
        .indexed => {
            const idx = readSubByteSample(row, x, hdr.bit_depth);
            if (idx >= palette.len) return error.InvalidData;
            const rgb = palette[idx];
            return .{ rgb[0], rgb[1], rgb[2], trns_alpha[idx] };
        },
        .rgb => {
            if (hdr.bit_depth == 16) {
                const offset = @as(usize, x) * 6;
                const r16 = readU16Be(row[offset .. offset + 2]);
                const g16 = readU16Be(row[offset + 2 .. offset + 4]);
                const b16 = readU16Be(row[offset + 4 .. offset + 6]);
                const transparent = if (trns_rgb) |t|
                    t[0] == r16 and t[1] == g16 and t[2] == b16
                else
                    false;
                return .{
                    @truncate(r16 >> 8),
                    @truncate(g16 >> 8),
                    @truncate(b16 >> 8),
                    if (transparent) 0 else 255,
                };
            }
            const offset = @as(usize, x) * 3;
            const r = row[offset];
            const g = row[offset + 1];
            const b = row[offset + 2];
            const transparent = if (trns_rgb) |t|
                t[0] == r and t[1] == g and t[2] == b
            else
                false;
            return .{ r, g, b, if (transparent) 0 else 255 };
        },
        .grayscale_alpha => {
            if (hdr.bit_depth == 16) {
                const offset = @as(usize, x) * 4;
                const g = row[offset];
                const a = row[offset + 2];
                return .{ g, g, g, a };
            }
            const offset = @as(usize, x) * 2;
            const g = row[offset];
            const a = row[offset + 1];
            return .{ g, g, g, a };
        },
        .rgba => {
            if (hdr.bit_depth == 16) {
                const offset = @as(usize, x) * 8;
                return .{ row[offset], row[offset + 2], row[offset + 4], row[offset + 6] };
            }
            const offset = @as(usize, x) * 4;
            return .{ row[offset], row[offset + 1], row[offset + 2], row[offset + 3] };
        },
    }
}

fn readSubByteSample(row: []const u8, x: u32, bit_depth: u8) u8 {
    if (bit_depth == 8) return row[x];
    const samples_per_byte: u32 = 8 / @as(u32, bit_depth);
    const byte = row[x / samples_per_byte];
    const index_in_byte: u3 = @intCast(x % samples_per_byte);
    const shift: u3 = @intCast(8 - @as(u32, bit_depth) * (@as(u32, index_in_byte) + 1));
    const mask: u8 = (@as(u8, 1) << @intCast(bit_depth)) - 1;
    return (byte >> shift) & mask;
}

fn scaleSampleToU8(sample: u8, bit_depth: u8) u8 {
    return switch (bit_depth) {
        1 => if (sample != 0) 255 else 0,
        2 => sample * 85,
        4 => sample * 17,
        8 => sample,
        else => sample,
    };
}

fn readU32Be(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .big);
}

fn readU16Be(bytes: []const u8) u16 {
    return std.mem.readInt(u16, bytes[0..2], .big);
}

test "decode 1x1 red RGBA PNG" {
    // 1x1 RGBA PNG with pixel (255, 0, 0, 255).
    const red_1x1_png = [_]u8{
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
        0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4,
        0x89, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0xf0,
        0x1f, 0x00, 0x05, 0x00, 0x01, 0xff, 0x89, 0x99,
        0x3d, 0x1d, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
        0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
    };

    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    const image = try decode(allocator, &red_1x1_png);
    defer allocator.free(image.data);

    try std.testing.expectEqual(@as(u32, 1), image.width);
    try std.testing.expectEqual(@as(u32, 1), image.height);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, image.data);
}
