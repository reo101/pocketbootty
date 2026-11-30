//! Public domain 8x8 bitmap font.

const std = @import("std");
const basic = @import("font8x8.zig").basic;

pub const glyph_width: u32 = 8;
pub const glyph_height: u32 = 8;

comptime {
    std.debug.assert(glyph_width == 8);
    std.debug.assert(glyph_height == 8);
}

/// Return the bitmap for one codepoint. Unknown codepoints use '?'.
pub fn glyph(codepoint: u21) [8]u8 {
    if (codepoint < 128) {
        return basic[@intCast(codepoint)];
    }
    return basic['?'];
}

test "ASCII glyphs are present" {
    try std.testing.expect(glyph('A')[0] != 0);
    try std.testing.expect(glyph(' ')[0] == 0);
}
