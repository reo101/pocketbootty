//! Modal terminal menu overlay opened by the Home button or Menu key.

const std = @import("std");
const truetype = @import("truetype.zig");
const render = @import("render.zig");

pub const Item = enum {
    zoom_in,
    zoom_out,
    rotate,
    cycle_keyboard,
    native_keyboard,
    full_refresh,
    scroll_bottom,
    root_shell,
    close_menu,
    quit,
};

const Entry = struct {
    item: Item,
    label: []const u8,
};

const entries = [_]Entry{
    .{ .item = .zoom_in, .label = "Zoom In (+4 px)" },
    .{ .item = .zoom_out, .label = "Zoom Out (-4 px)" },
    .{ .item = .rotate, .label = "Rotate Portrait / Landscape" },
    .{ .item = .cycle_keyboard, .label = "Keyboard: Full / Strip / Hide" },
    .{ .item = .native_keyboard, .label = "Native PocketBook Keyboard" },
    .{ .item = .full_refresh, .label = "Full E-Ink Refresh" },
    .{ .item = .scroll_bottom, .label = "Jump to Live Bottom" },
    .{ .item = .root_shell, .label = "Elevate Root (su)" },
    .{ .item = .close_menu, .label = "Resume Terminal" },
    .{ .item = .quit, .label = "Quit pocketbootty" },
};

const Rect = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
};

pub const Menu = struct {
    open: bool = false,

    pub fn panelRect(screen_width: u32, screen_height: u32) Rect {
        const panel_w = @min(screen_width -| 40, 560);
        const row_h = rowHeight(screen_height);
        const header_h = row_h;
        const total_h = @min(screen_height -| 40, header_h + row_h * @as(u32, entries.len) + 16);
        const x = @divFloor(screen_width -| panel_w, 2);
        const y = @divFloor(screen_height -| total_h, 2);
        return .{ .x = x, .y = y, .width = panel_w, .height = total_h };
    }

    pub fn hitTest(
        self: *const Menu,
        screen_width: u32,
        screen_height: u32,
        tap_x: i32,
        tap_y: i32,
    ) ?Item {
        if (!self.open) return null;
        if (tap_x < 0 or tap_y < 0) return .close_menu;

        const x: u32 = @intCast(tap_x);
        const y: u32 = @intCast(tap_y);
        const rect = panelRect(screen_width, screen_height);
        if (x < rect.x or x >= rect.x + rect.width or y < rect.y or y >= rect.y + rect.height) {
            return .close_menu;
        }

        const row_h = rowHeight(screen_height);
        const list_top = rect.y + row_h + 8;
        if (y < list_top) return null;

        const index = @divFloor(y - list_top, row_h);
        if (index >= entries.len) return null;
        return entries[index].item;
    }

    pub fn draw(
        self: *const Menu,
        gpa: std.mem.Allocator,
        framebuffer: *render.FrameBuffer,
        ui_fonts: *truetype.FontFamily,
    ) !void {
        if (!self.open) return;

        const rect = panelRect(framebuffer.width, framebuffer.height);
        const row_h = rowHeight(framebuffer.height);

        render.fillRectangle(framebuffer, rect.x, rect.y, rect.width, rect.height, 255);
        render.drawBorder(framebuffer, rect.x, rect.y, rect.width, rect.height, 4, 0);

        // Inverted title bar.
        render.fillRectangle(framebuffer, rect.x, rect.y, rect.width, row_h, 0);
        const title_y = rect.y + @divFloor(row_h -| ui_fonts.cell_height, 2);
        try render.drawText(
            gpa,
            framebuffer,
            ui_fonts,
            rect.x + 20,
            title_y,
            "pocketbootty menu",
            255,
            0,
            .bold,
        );

        const list_top = rect.y + row_h + 8;
        for (entries, 0..) |entry, index| {
            const item_y = list_top + @as(u32, @intCast(index)) * row_h;
            if (item_y + row_h > rect.y + rect.height) break;

            if (index > 0) {
                render.fillRectangle(framebuffer, rect.x + 12, item_y, rect.width -| 24, 1, 160);
            }

            const text_y = item_y + @divFloor(row_h -| ui_fonts.cell_height, 2);
            try render.drawText(
                gpa,
                framebuffer,
                ui_fonts,
                rect.x + 24,
                text_y,
                entry.label,
                0,
                255,
                .regular,
            );
        }
    }
};

fn rowHeight(screen_height: u32) u32 {
    return @max(52, @min(76, @divFloor(screen_height, 16)));
}

test "menu hitTest resolves items and outside taps close menu" {
    const menu: Menu = .{ .open = true };
    const rect = Menu.panelRect(1072, 1448);
    const row_h = rowHeight(1448);

    // Outside tap dismisses the menu.
    try std.testing.expectEqual(@as(?Item, .close_menu), menu.hitTest(1072, 1448, 5, 5));

    // First item is zoom_in.
    const first_y: i32 = @intCast(rect.y + row_h + 12);
    const mid_x: i32 = @intCast(rect.x + rect.width / 2);
    try std.testing.expectEqual(@as(?Item, .zoom_in), menu.hitTest(1072, 1448, mid_x, first_y));
}
