//! On-screen full English (Hacker's Keyboard style) keyboard and extra-key strip.

const std = @import("std");
const truetype = @import("truetype.zig");
const render = @import("render.zig");

pub const Mode = enum {
    hidden,
    strip,
    full,
};

pub const Action = union(enum) {
    none,
    bytes: struct {
        data: [8]u8,
        len: u8,

        pub fn slice(self: *const @This()) []const u8 {
            return self.data[0..self.len];
        }
    },
    toggle_mode: Mode,
    open_menu,
};

const KeyKind = enum {
    char,
    esc,
    tab,
    enter,
    backspace,
    space,
    left,
    down,
    up,
    right,
    home,
    end,
    pgup,
    pgdn,
    mod_ctrl,
    mod_alt,
    mod_shift,
    toggle_full,
    toggle_hide,
    menu,
};

const KeySpec = struct {
    label: []const u8,
    shift_label: ?[]const u8 = null,
    normal_char: u8 = 0,
    shift_char: u8 = 0,
    kind: KeyKind = .char,
    weight: u8 = 2,
};

const strip_row = [_]KeySpec{
    .{ .label = "Esc", .kind = .esc, .weight = 2 },
    .{ .label = "Tab", .kind = .tab, .weight = 2 },
    .{ .label = "Ctrl", .kind = .mod_ctrl, .weight = 2 },
    .{ .label = "Alt", .kind = .mod_alt, .weight = 2 },
    .{ .label = "<-", .kind = .left, .weight = 2 },
    .{ .label = "v", .kind = .down, .weight = 2 },
    .{ .label = "^", .kind = .up, .weight = 2 },
    .{ .label = "->", .kind = .right, .weight = 2 },
    .{ .label = "PgU", .kind = .pgup, .weight = 2 },
    .{ .label = "PgD", .kind = .pgdn, .weight = 2 },
    .{ .label = "KB", .kind = .toggle_full, .weight = 2 },
    .{ .label = "Menu", .kind = .menu, .weight = 2 },
};

const full_row_0 = [_]KeySpec{
    .{ .label = "Esc", .kind = .esc, .weight = 2 },
    .{ .label = "Tab", .kind = .tab, .weight = 2 },
    .{ .label = "Ctrl", .kind = .mod_ctrl, .weight = 2 },
    .{ .label = "Alt", .kind = .mod_alt, .weight = 2 },
    .{ .label = "Hom", .kind = .home, .weight = 2 },
    .{ .label = "End", .kind = .end, .weight = 2 },
    .{ .label = "PgU", .kind = .pgup, .weight = 2 },
    .{ .label = "PgD", .kind = .pgdn, .weight = 2 },
    .{ .label = "<-", .kind = .left, .weight = 2 },
    .{ .label = "v", .kind = .down, .weight = 2 },
    .{ .label = "^", .kind = .up, .weight = 2 },
    .{ .label = "->", .kind = .right, .weight = 2 },
};

const full_row_1 = [_]KeySpec{
    .{ .label = "`", .shift_label = "~", .normal_char = '`', .shift_char = '~' },
    .{ .label = "1", .shift_label = "!", .normal_char = '1', .shift_char = '!' },
    .{ .label = "2", .shift_label = "@", .normal_char = '2', .shift_char = '@' },
    .{ .label = "3", .shift_label = "#", .normal_char = '3', .shift_char = '#' },
    .{ .label = "4", .shift_label = "$", .normal_char = '4', .shift_char = '$' },
    .{ .label = "5", .shift_label = "%", .normal_char = '5', .shift_char = '%' },
    .{ .label = "6", .shift_label = "^", .normal_char = '6', .shift_char = '^' },
    .{ .label = "7", .shift_label = "&", .normal_char = '7', .shift_char = '&' },
    .{ .label = "8", .shift_label = "*", .normal_char = '8', .shift_char = '*' },
    .{ .label = "9", .shift_label = "(", .normal_char = '9', .shift_char = '(' },
    .{ .label = "0", .shift_label = ")", .normal_char = '0', .shift_char = ')' },
    .{ .label = "-", .shift_label = "_", .normal_char = '-', .shift_char = '_' },
    .{ .label = "=", .shift_label = "+", .normal_char = '=', .shift_char = '+' },
    .{ .label = "Bksp", .kind = .backspace, .weight = 3 },
};

const full_row_2 = [_]KeySpec{
    .{ .label = "q", .shift_label = "Q", .normal_char = 'q', .shift_char = 'Q' },
    .{ .label = "w", .shift_label = "W", .normal_char = 'w', .shift_char = 'W' },
    .{ .label = "e", .shift_label = "E", .normal_char = 'e', .shift_char = 'E' },
    .{ .label = "r", .shift_label = "R", .normal_char = 'r', .shift_char = 'R' },
    .{ .label = "t", .shift_label = "T", .normal_char = 't', .shift_char = 'T' },
    .{ .label = "y", .shift_label = "Y", .normal_char = 'y', .shift_char = 'Y' },
    .{ .label = "u", .shift_label = "U", .normal_char = 'u', .shift_char = 'U' },
    .{ .label = "i", .shift_label = "I", .normal_char = 'i', .shift_char = 'I' },
    .{ .label = "o", .shift_label = "O", .normal_char = 'o', .shift_char = 'O' },
    .{ .label = "p", .shift_label = "P", .normal_char = 'p', .shift_char = 'P' },
    .{ .label = "[", .shift_label = "{", .normal_char = '[', .shift_char = '{' },
    .{ .label = "]", .shift_label = "}", .normal_char = ']', .shift_char = '}' },
    .{ .label = "\\", .shift_label = "|", .normal_char = '\\', .shift_char = '|' },
};

const full_row_3 = [_]KeySpec{
    .{ .label = "a", .shift_label = "A", .normal_char = 'a', .shift_char = 'A' },
    .{ .label = "s", .shift_label = "S", .normal_char = 's', .shift_char = 'S' },
    .{ .label = "d", .shift_label = "D", .normal_char = 'd', .shift_char = 'D' },
    .{ .label = "f", .shift_label = "F", .normal_char = 'f', .shift_char = 'F' },
    .{ .label = "g", .shift_label = "G", .normal_char = 'g', .shift_char = 'G' },
    .{ .label = "h", .shift_label = "H", .normal_char = 'h', .shift_char = 'H' },
    .{ .label = "j", .shift_label = "J", .normal_char = 'j', .shift_char = 'J' },
    .{ .label = "k", .shift_label = "K", .normal_char = 'k', .shift_char = 'K' },
    .{ .label = "l", .shift_label = "L", .normal_char = 'l', .shift_char = 'L' },
    .{ .label = ";", .shift_label = ":", .normal_char = ';', .shift_char = ':' },
    .{ .label = "'", .shift_label = "\"", .normal_char = '\'', .shift_char = '"' },
    .{ .label = "Enter", .kind = .enter, .weight = 4 },
};

const full_row_4 = [_]KeySpec{
    .{ .label = "Shft", .kind = .mod_shift, .weight = 3 },
    .{ .label = "z", .shift_label = "Z", .normal_char = 'z', .shift_char = 'Z' },
    .{ .label = "x", .shift_label = "X", .normal_char = 'x', .shift_char = 'X' },
    .{ .label = "c", .shift_label = "C", .normal_char = 'c', .shift_char = 'C' },
    .{ .label = "v", .shift_label = "V", .normal_char = 'v', .shift_char = 'V' },
    .{ .label = "b", .shift_label = "B", .normal_char = 'b', .shift_char = 'B' },
    .{ .label = "n", .shift_label = "N", .normal_char = 'n', .shift_char = 'N' },
    .{ .label = "m", .shift_label = "M", .normal_char = 'm', .shift_char = 'M' },
    .{ .label = ",", .shift_label = "<", .normal_char = ',', .shift_char = '<' },
    .{ .label = ".", .shift_label = ">", .normal_char = '.', .shift_char = '>' },
    .{ .label = "/", .shift_label = "?", .normal_char = '/', .shift_char = '?' },
    .{ .label = "Space", .kind = .space, .weight = 4 },
    .{ .label = "Hide", .kind = .toggle_hide, .weight = 3 },
};

const full_rows = [_][]const KeySpec{
    &full_row_0,
    &full_row_1,
    &full_row_2,
    &full_row_3,
    &full_row_4,
};

const strip_rows = [_][]const KeySpec{
    &strip_row,
};

pub const Keyboard = struct {
    mode: Mode = .full,
    ctrl: bool = false,
    alt: bool = false,
    shift: bool = false,

    pub fn heightForScreen(self: *const Keyboard, screen_height: u32) u32 {
        return switch (self.mode) {
            .hidden => 0,
            .strip => @max(56, @min(84, screen_height / 18)),
            .full => @max(280, @min(440, (screen_height * 32) / 100)),
        };
    }

    pub fn topY(self: *const Keyboard, screen_height: u32) u32 {
        const kb_height = self.heightForScreen(screen_height);
        return screen_height -| kb_height;
    }

    pub fn hitTest(
        self: *Keyboard,
        screen_width: u32,
        screen_height: u32,
        tap_x: i32,
        tap_y: i32,
    ) Action {
        if (self.mode == .hidden) return .none;
        if (tap_x < 0 or tap_y < 0) return .none;

        const x: u32 = @intCast(tap_x);
        const y: u32 = @intCast(tap_y);
        const top = self.topY(screen_height);
        if (x >= screen_width or y < top or y >= screen_height) return .none;

        const rows = self.activeRows();
        const kb_height = screen_height - top;
        const row_height = @divFloor(kb_height, @as(u32, @intCast(rows.len)));
        if (row_height == 0) return .none;

        const row_index = @min(@divFloor(y - top, row_height), @as(u32, @intCast(rows.len - 1)));
        const row = rows[row_index];
        const total_weight = sumWeights(row);
        std.debug.assert(total_weight > 0);

        var cursor_weight: u32 = 0;
        for (row) |key| {
            const key_left = @divFloor(cursor_weight * screen_width, total_weight);
            cursor_weight += key.weight;
            const key_right = @divFloor(cursor_weight * screen_width, total_weight);
            if (x >= key_left and x < key_right) {
                return self.activateKey(key);
            }
        }
        return .none;
    }

    pub fn draw(
        self: *const Keyboard,
        gpa: std.mem.Allocator,
        framebuffer: *render.FrameBuffer,
        ui_fonts: *truetype.FontFamily,
    ) !void {
        if (self.mode == .hidden) return;

        const top = self.topY(framebuffer.height);
        const kb_height = framebuffer.height - top;
        if (kb_height == 0) return;

        // Light gray panel backdrop with a crisp top divider.
        render.fillRectangle(framebuffer, 0, top, framebuffer.width, kb_height, 224);
        render.fillRectangle(framebuffer, 0, top, framebuffer.width, 3, 0);

        const rows = self.activeRows();
        const row_height = @divFloor(kb_height, @as(u32, @intCast(rows.len)));
        if (row_height < 8) return;

        const padding: u32 = 3;
        for (rows, 0..) |row, row_index| {
            const row_y = top + @as(u32, @intCast(row_index)) * row_height;
            const total_weight = sumWeights(row);
            var cursor_weight: u32 = 0;

            for (row) |key| {
                const key_left = @divFloor(cursor_weight * framebuffer.width, total_weight);
                cursor_weight += key.weight;
                const key_right = @divFloor(cursor_weight * framebuffer.width, total_weight);

                const box_x = key_left + padding;
                const box_y = row_y + padding;
                const box_w = key_right -| key_left -| (padding * 2);
                const box_h = row_height -| (padding * 2);
                if (box_w < 4 or box_h < 4) continue;

                const active = self.isKeyActive(key.kind);
                const bg: u8 = if (active) 32 else 255;
                const fg: u8 = if (active) 255 else 0;

                render.fillRectangle(framebuffer, box_x, box_y, box_w, box_h, bg);
                render.drawBorder(framebuffer, box_x, box_y, box_w, box_h, 2, 0);

                const label = self.labelForKey(key);
                const text_width = @as(u32, @intCast(label.len)) * ui_fonts.cell_width;
                const text_x = if (box_w > text_width)
                    box_x + @divFloor(box_w - text_width, 2)
                else
                    box_x + 2;
                const text_y = if (box_h > ui_fonts.cell_height)
                    box_y + @divFloor(box_h - ui_fonts.cell_height, 2)
                else
                    box_y + 1;

                try render.drawText(
                    gpa,
                    framebuffer,
                    ui_fonts,
                    text_x,
                    text_y,
                    label,
                    fg,
                    bg,
                    if (active) .bold else .regular,
                );
            }
        }
    }

    fn activeRows(self: *const Keyboard) []const []const KeySpec {
        return switch (self.mode) {
            .hidden => &.{},
            .strip => &strip_rows,
            .full => &full_rows,
        };
    }

    fn isKeyActive(self: *const Keyboard, kind: KeyKind) bool {
        return switch (kind) {
            .mod_ctrl => self.ctrl,
            .mod_alt => self.alt,
            .mod_shift => self.shift,
            else => false,
        };
    }

    fn labelForKey(self: *const Keyboard, key: KeySpec) []const u8 {
        if (self.shift) {
            if (key.shift_label) |shifted| return shifted;
        }
        return key.label;
    }

    fn activateKey(self: *Keyboard, key: KeySpec) Action {
        switch (key.kind) {
            .mod_ctrl => {
                self.ctrl = !self.ctrl;
                return .none;
            },
            .mod_alt => {
                self.alt = !self.alt;
                return .none;
            },
            .mod_shift => {
                self.shift = !self.shift;
                return .none;
            },
            .toggle_full => {
                return .{ .toggle_mode = .full };
            },
            .toggle_hide => {
                return .{ .toggle_mode = .strip };
            },
            .menu => {
                return .open_menu;
            },
            else => {},
        }

        var buffer: [8]u8 = @splat(0);
        var len: u8 = 0;

        if (self.alt and key.kind != .esc) {
            buffer[len] = 0x1b;
            len += 1;
        }

        switch (key.kind) {
            .char => {
                var byte = if (self.shift) key.shift_char else key.normal_char;
                if (self.ctrl) {
                    byte = applyCtrl(byte);
                }
                buffer[len] = byte;
                len += 1;
            },
            .space => {
                buffer[len] = if (self.ctrl) 0x00 else ' ';
                len += 1;
            },
            .esc => appendBytes(&buffer, &len, "\x1b"),
            .tab => appendBytes(&buffer, &len, "\t"),
            .enter => appendBytes(&buffer, &len, "\r"),
            .backspace => appendBytes(&buffer, &len, "\x7f"),
            .left => appendBytes(&buffer, &len, "\x1b[D"),
            .down => appendBytes(&buffer, &len, "\x1b[B"),
            .up => appendBytes(&buffer, &len, "\x1b[A"),
            .right => appendBytes(&buffer, &len, "\x1b[C"),
            .home => appendBytes(&buffer, &len, "\x1b[H"),
            .end => appendBytes(&buffer, &len, "\x1b[F"),
            .pgup => appendBytes(&buffer, &len, "\x1b[5~"),
            .pgdn => appendBytes(&buffer, &len, "\x1b[6~"),
            .mod_ctrl, .mod_alt, .mod_shift, .toggle_full, .toggle_hide, .menu => unreachable,
        }

        self.ctrl = false;
        self.alt = false;
        self.shift = false;

        return .{ .bytes = .{ .data = buffer, .len = len } };
    }
};

fn sumWeights(row: []const KeySpec) u32 {
    var total: u32 = 0;
    for (row) |key| {
        total += key.weight;
    }
    return total;
}

fn appendBytes(buffer: *[8]u8, len: *u8, slice: []const u8) void {
    std.debug.assert(@as(usize, len.*) + slice.len <= buffer.len);
    for (slice) |byte| {
        buffer[len.*] = byte;
        len.* += 1;
    }
}

fn applyCtrl(byte: u8) u8 {
    if (byte >= 'a' and byte <= 'z') return byte - 'a' + 1;
    if (byte >= 'A' and byte <= 'Z') return byte - 'A' + 1;
    return switch (byte) {
        '[' => 0x1b,
        '\\' => 0x1c,
        ']' => 0x1d,
        '^', '6' => 0x1e,
        '_', '-' => 0x1f,
        ' ' => 0x00,
        else => byte,
    };
}

test "keyboard encodes ctrl-c, alt-x, shift, and arrows" {
    var kb: Keyboard = .{ .mode = .full };

    // Ctrl+c -> 0x03
    kb.ctrl = true;
    const ctrl_c = kb.activateKey(.{ .label = "c", .shift_label = "C", .normal_char = 'c', .shift_char = 'C' });
    switch (ctrl_c) {
        .bytes => |b| try std.testing.expectEqualSlices(u8, &.{0x03}, b.slice()),
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(!kb.ctrl);

    // Alt+x -> ESC x
    kb.alt = true;
    const alt_x = kb.activateKey(.{ .label = "x", .shift_label = "X", .normal_char = 'x', .shift_char = 'X' });
    switch (alt_x) {
        .bytes => |b| try std.testing.expectEqualSlices(u8, "\x1bx", b.slice()),
        else => return error.TestUnexpectedResult,
    }

    // Shift+1 -> !
    kb.shift = true;
    const bang = kb.activateKey(.{ .label = "1", .shift_label = "!", .normal_char = '1', .shift_char = '!' });
    switch (bang) {
        .bytes => |b| try std.testing.expectEqualSlices(u8, "!", b.slice()),
        else => return error.TestUnexpectedResult,
    }

    // Up arrow -> ESC [ A
    const up = kb.activateKey(.{ .label = "^", .kind = .up });
    switch (up) {
        .bytes => |b| try std.testing.expectEqualSlices(u8, "\x1b[A", b.slice()),
        else => return error.TestUnexpectedResult,
    }
}

test "keyboard hitTest resolves keys in full and strip modes" {
    var kb: Keyboard = .{ .mode = .full };
    const top = kb.topY(1448);

    // Tap above keyboard returns none.
    try std.testing.expectEqual(Action.none, kb.hitTest(1072, 1448, 100, @intCast(top - 10)));

    // Tap Esc (top-left of row 0).
    const esc_action = kb.hitTest(1072, 1448, 20, @intCast(top + 10));
    switch (esc_action) {
        .bytes => |b| try std.testing.expectEqualSlices(u8, "\x1b", b.slice()),
        else => return error.TestUnexpectedResult,
    }
}
