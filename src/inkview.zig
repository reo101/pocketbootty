//! Runtime-loaded PocketBook InkView display, input, and lifecycle backend.

const std = @import("std");
const render = @import("render.zig");

const RTLD_LAZY: c_int = 1;

extern "c" fn dlopen(filename: [*:0]const u8, flags: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
extern "c" fn dlclose(handle: *anyopaque) c_int;

pub const Canvas = extern struct {
    width: c_int,
    height: c_int,
    scanline: c_int,
    depth: c_int,
    clipx1: c_int,
    clipx2: c_int,
    clipy1: c_int,
    clipy2: c_int,
    addr: [*]u8,
};

pub const HandlerFn = *const fn (c_int, c_int, c_int) callconv(.c) c_int;
pub const KeyboardHandlerFn = *const fn (?[*:0]u8) callconv(.c) void;

// InkView event numbers (firmware 6.x).
pub const EVT_INIT: c_int = 21;
pub const EVT_EXIT: c_int = 22;
pub const EVT_SHOW: c_int = 23;
pub const EVT_HIDE: c_int = 24;
pub const EVT_KEYPRESS: c_int = 25;
pub const EVT_KEYRELEASE: c_int = 26;
pub const EVT_KEYREPEAT: c_int = 28;
pub const EVT_POINTERUP: c_int = 29;
pub const EVT_POINTERDOWN: c_int = 30;
pub const EVT_POINTERMOVE: c_int = 31;
pub const EVT_ORIENTATION: c_int = 32;
pub const EVT_REPAINT: c_int = 43;
pub const EVT_FOREGROUND: c_int = 151;
pub const EVT_BACKGROUND: c_int = 152;
pub const EVT_KEYPRESS_EXT: c_int = 40;
pub const EVT_KEYREPEAT_EXT: c_int = 41;

// InkView key codes.
pub const IV_KEY_OK: c_int = 10;
pub const IV_KEY_UP: c_int = 17;
pub const IV_KEY_DOWN: c_int = 18;
pub const IV_KEY_LEFT: c_int = 19;
pub const IV_KEY_RIGHT: c_int = 20;
pub const IV_KEY_MENU: c_int = 23;
pub const IV_KEY_PREV: c_int = 24;
pub const IV_KEY_NEXT: c_int = 25;
pub const IV_KEY_HOME: c_int = 26;
pub const IV_KEY_BACK: c_int = 27;
pub const IV_KEY_PREV2: c_int = 28;
pub const IV_KEY_NEXT2: c_int = 29;

pub const PANEL_DISABLED: c_int = 0;

pub const Key = enum {
    prev_page,
    next_page,
    home,
    back,
    menu,
    ok,
    up,
    down,
    left,
    right,
    other,

    pub fn fromInkView(code: c_int) Key {
        return switch (code) {
            IV_KEY_PREV, IV_KEY_PREV2 => .prev_page,
            IV_KEY_NEXT, IV_KEY_NEXT2 => .next_page,
            IV_KEY_HOME => .home,
            IV_KEY_BACK => .back,
            IV_KEY_MENU => .menu,
            IV_KEY_OK => .ok,
            IV_KEY_UP => .up,
            IV_KEY_DOWN => .down,
            IV_KEY_LEFT => .left,
            IV_KEY_RIGHT => .right,
            else => .other,
        };
    }
};

pub const Point = struct {
    x: i32,
    y: i32,
};

pub const Orientation = enum(c_int) {
    portrait = 0,
    landscape_ccw = 1,
    landscape_cw = 2,
    portrait_inverted = 3,

    pub fn fromInkView(value: c_int) Orientation {
        return switch (value) {
            1 => .landscape_ccw,
            2 => .landscape_cw,
            3 => .portrait_inverted,
            else => .portrait,
        };
    }
};

pub const Event = union(enum) {
    key_press: Key,
    key_repeat: Key,
    pointer_down: Point,
    pointer_move: Point,
    pointer_up: Point,
    orientation: Orientation,
    foreground: void,
    background: void,
    repaint: void,
    exit: void,
    native_text: usize,
};

pub const RefreshMode = enum {
    partial,
    fast,
    full,
};

const event_queue_capacity: usize = 64;

var global_queue_items: [event_queue_capacity]Event = undefined;
var global_queue_head: usize = 0;
var global_queue_tail: usize = 0;
var global_queue_count: usize = 0;
var global_set_panel_type: ?*const fn (c_int) callconv(.c) void = null;
var global_keyboard_buffer: [256]u8 = @splat(0);
var global_native_text_buffer: [256]u8 = @splat(0);
fn pushGlobalEvent(event: Event) void {
    if (global_queue_count >= event_queue_capacity) {
        // Drop the oldest event so input never blocks.
        global_queue_head = (global_queue_head + 1) % event_queue_capacity;
        global_queue_count -= 1;
    }
    global_queue_items[global_queue_tail] = event;
    global_queue_tail = (global_queue_tail + 1) % event_queue_capacity;
    global_queue_count += 1;
}

fn popGlobalEvent() ?Event {
    if (global_queue_count == 0) return null;
    const event = global_queue_items[global_queue_head];
    global_queue_head = (global_queue_head + 1) % event_queue_capacity;
    global_queue_count -= 1;
    return event;
}

fn clearGlobalQueue() void {
    global_queue_head = 0;
    global_queue_tail = 0;
    global_queue_count = 0;
}

fn inkViewCallback(event_type: c_int, par1: c_int, par2: c_int) callconv(.c) c_int {
    switch (event_type) {
        EVT_INIT => {
            if (global_set_panel_type) |set_panel| {
                set_panel(PANEL_DISABLED);
            }
        },
        EVT_KEYPRESS => pushGlobalEvent(.{ .key_press = Key.fromInkView(par1) }),
        EVT_KEYREPEAT => pushGlobalEvent(.{ .key_repeat = Key.fromInkView(par1) }),
        EVT_POINTERDOWN => pushGlobalEvent(.{ .pointer_down = .{ .x = par1, .y = par2 } }),
        EVT_POINTERMOVE => pushGlobalEvent(.{ .pointer_move = .{ .x = par1, .y = par2 } }),
        EVT_POINTERUP => pushGlobalEvent(.{ .pointer_up = .{ .x = par1, .y = par2 } }),
        EVT_ORIENTATION => pushGlobalEvent(.{ .orientation = Orientation.fromInkView(par1) }),
        EVT_FOREGROUND, EVT_SHOW => pushGlobalEvent(.{ .foreground = {} }),
        EVT_BACKGROUND, EVT_HIDE => pushGlobalEvent(.{ .background = {} }),
        EVT_REPAINT => pushGlobalEvent(.{ .repaint = {} }),
        EVT_EXIT => pushGlobalEvent(.{ .exit = {} }),
        else => {},
    }
    return 0;
}

fn nativeKeyboardCallback(text_ptr: ?[*:0]const u8) callconv(.c) void {
    const raw_ptr = text_ptr orelse {
        pushGlobalEvent(.{ .native_text = 0 });
        return;
    };
    const slice = std.mem.span(raw_ptr);
    const copy_len = @min(slice.len, global_native_text_buffer.len);
    if (copy_len > 0) {
        @memcpy(global_native_text_buffer[0..copy_len], slice[0..copy_len]);
    }
    pushGlobalEvent(.{ .native_text = copy_len });
}

pub const Library = struct {
    handle: *anyopaque,
    open_screen: *const fn () callconv(.c) void,
    get_current_task: *const fn () callconv(.c) c_int,
    get_task_framebuffer: *const fn (c_int) callconv(.c) ?*Canvas,
    full_update: *const fn () callconv(.c) void,
    partial_update: *const fn (c_int, c_int, c_int, c_int) callconv(.c) void,
    dynamic_update: *const fn (c_int, c_int, c_int, c_int) callconv(.c) void,
    wait_for_update_complete: *const fn () callconv(.c) void,
    prepare_for_loop: *const fn (HandlerFn) callconv(.c) void,
    process_event_loop: *const fn () callconv(.c) void,
    clear_on_exit: *const fn () callconv(.c) void,
    set_panel_type: ?*const fn (c_int) callconv(.c) void,
    set_orientation: ?*const fn (c_int) callconv(.c) void,
    get_orientation: ?*const fn () callconv(.c) c_int,
    open_keyboard: ?*const fn ([*:0]const u8, [*]u8, c_int, c_int, KeyboardHandlerFn) callconv(.c) void,
    close_keyboard: ?*const fn () callconv(.c) void,
    close_app: ?*const fn () callconv(.c) void,
    canvas: *Canvas,

    pub fn open() !Library {
        const handle = dlopen("libinkview.so", RTLD_LAZY) orelse
            dlopen("/usr/lib/libinkview.so", RTLD_LAZY) orelse
            return error.InkViewUnavailable;
        errdefer _ = dlclose(handle);

        const open_screen = try loadRequired(fn () callconv(.c) void, handle, "OpenScreen");
        const get_current_task = try loadRequired(fn () callconv(.c) c_int, handle, "GetCurrentTask");
        const get_task_framebuffer = try loadRequired(
            fn (c_int) callconv(.c) ?*Canvas,
            handle,
            "GetTaskFramebuffer",
        );
        const full_update = try loadRequired(fn () callconv(.c) void, handle, "FullUpdate");
        const partial_update = try loadRequired(
            fn (c_int, c_int, c_int, c_int) callconv(.c) void,
            handle,
            "PartialUpdate",
        );
        const dynamic_update = try loadRequired(
            fn (c_int, c_int, c_int, c_int) callconv(.c) void,
            handle,
            "DynamicUpdate",
        );
        const wait_for_update_complete = try loadRequired(
            fn () callconv(.c) void,
            handle,
            "WaitForUpdateComplete",
        );
        const prepare_for_loop = try loadRequired(
            fn (HandlerFn) callconv(.c) void,
            handle,
            "PrepareForLoop",
        );
        const process_event_loop = try loadRequired(
            fn () callconv(.c) void,
            handle,
            "ProcessEventLoop",
        );
        const clear_on_exit = try loadRequired(fn () callconv(.c) void, handle, "ClearOnExit");

        const set_panel_type = loadOptional(fn (c_int) callconv(.c) void, handle, "SetPanelType");
        const set_orientation = loadOptional(fn (c_int) callconv(.c) void, handle, "SetOrientation");
        const get_orientation = loadOptional(fn () callconv(.c) c_int, handle, "GetOrientation");
        const open_keyboard = loadOptional(
            fn ([*:0]const u8, [*]u8, c_int, c_int, KeyboardHandlerFn) callconv(.c) void,
            handle,
            "OpenKeyboard",
        );
        const close_keyboard = loadOptional(fn () callconv(.c) void, handle, "CloseKeyboard");
        const close_app = loadOptional(fn () callconv(.c) void, handle, "CloseApp");

        clearGlobalQueue();
        global_set_panel_type = set_panel_type;

        open_screen();
        if (set_panel_type) |set_panel| {
            set_panel(PANEL_DISABLED);
        }
        prepare_for_loop(inkViewCallback);

        const task_id = get_current_task();
        const canvas = get_task_framebuffer(task_id) orelse return error.InkViewNoCanvas;
        if (canvas.width <= 0 or canvas.height <= 0 or canvas.scanline <= 0) {
            return error.InkViewInvalidCanvas;
        }

        return .{
            .handle = handle,
            .open_screen = open_screen,
            .get_current_task = get_current_task,
            .get_task_framebuffer = get_task_framebuffer,
            .full_update = full_update,
            .partial_update = partial_update,
            .dynamic_update = dynamic_update,
            .wait_for_update_complete = wait_for_update_complete,
            .prepare_for_loop = prepare_for_loop,
            .process_event_loop = process_event_loop,
            .clear_on_exit = clear_on_exit,
            .set_panel_type = set_panel_type,
            .set_orientation = set_orientation,
            .get_orientation = get_orientation,
            .open_keyboard = open_keyboard,
            .close_keyboard = close_keyboard,
            .close_app = close_app,
            .canvas = canvas,
        };
    }

    pub fn close(self: *Library) void {
        self.clear_on_exit();
        clearGlobalQueue();
        global_set_panel_type = null;
        _ = dlclose(self.handle);
    }

    pub fn width(self: *const Library) u32 {
        std.debug.assert(self.canvas.width > 0);
        return @intCast(self.canvas.width);
    }

    pub fn height(self: *const Library) u32 {
        std.debug.assert(self.canvas.height > 0);
        return @intCast(self.canvas.height);
    }

    pub fn refreshCanvas(self: *Library) void {
        const task_id = self.get_current_task();
        if (self.get_task_framebuffer(task_id)) |canvas| {
            if (canvas.width > 0 and canvas.height > 0 and canvas.scanline > 0) {
                self.canvas = canvas;
            }
        }
    }

    pub fn setOrientation(self: *Library, orientation: Orientation) void {
        if (self.set_orientation) |set_fn| {
            set_fn(@backingInt(orientation));
            self.refreshCanvas();
        }
    }

    pub fn pollEvents(self: *Library) void {
        self.process_event_loop();
    }

    pub fn nextEvent(self: *Library) ?Event {
        _ = self;
        return popGlobalEvent();
    }

    pub fn present(
        self: *Library,
        framebuffer: *const render.FrameBuffer,
        mode: RefreshMode,
    ) void {
        blitGrayscaleToCanvas(framebuffer, self.canvas);
        switch (mode) {
            .full => self.full_update(),
            .partial => self.partial_update(0, 0, self.canvas.width, self.canvas.height),
            .fast => self.dynamic_update(0, 0, self.canvas.width, self.canvas.height),
        }
    }

    pub fn waitForUpdate(self: *Library) void {
        self.wait_for_update_complete();
    }

    pub fn openNativeKeyboard(self: *Library, title: [*:0]const u8) bool {
        const open_fn = self.open_keyboard orelse return false;
        @memset(&global_keyboard_buffer, 0);
        open_fn(
            title,
            &global_keyboard_buffer,
            @intCast(global_keyboard_buffer.len - 1),
            0,
            nativeKeyboardCallback,
        );
        return true;
    }

    pub fn nativeTextSlice(len: usize) []const u8 {
        const bounded = @min(len, global_native_text_buffer.len);
        return global_native_text_buffer[0..bounded];
    }
};

fn loadRequired(comptime FnType: type, handle: *anyopaque, name: [*:0]const u8) !*const FnType {
    const raw = dlsym(handle, name) orelse return error.InkViewMissingSymbol;
    return @ptrCast(@alignCast(raw));
}

fn loadOptional(comptime FnType: type, handle: *anyopaque, name: [*:0]const u8) ?*const FnType {
    const raw = dlsym(handle, name) orelse return null;
    return @ptrCast(@alignCast(raw));
}

pub fn blitGrayscaleToCanvas(framebuffer: *const render.FrameBuffer, canvas: *Canvas) void {
    std.debug.assert(canvas.width > 0);
    std.debug.assert(canvas.height > 0);
    std.debug.assert(canvas.scanline > 0);

    const copy_width: u32 = @min(framebuffer.width, @as(u32, @intCast(canvas.width)));
    const copy_height: u32 = @min(framebuffer.height, @as(u32, @intCast(canvas.height)));
    const stride: usize = @intCast(canvas.scanline);

    var y: u32 = 0;
    while (y < copy_height) : (y += 1) {
        const src_row = framebuffer.pixels[@as(usize, y) * @as(usize, framebuffer.width) ..][0..copy_width];
        const dst_row = canvas.addr[@as(usize, y) * stride ..];

        switch (canvas.depth) {
            8 => {
                @memcpy(dst_row[0..copy_width], src_row);
            },
            16 => {
                var x: u32 = 0;
                while (x < copy_width) : (x += 1) {
                    const g = src_row[x];
                    const r5: u16 = @as(u16, g >> 3) << 11;
                    const g6: u16 = @as(u16, g >> 2) << 5;
                    const b5: u16 = @as(u16, g >> 3);
                    const rgb565: u16 = r5 | g6 | b5;
                    const offset = @as(usize, x) * 2;
                    dst_row[offset] = @truncate(rgb565);
                    dst_row[offset + 1] = @truncate(rgb565 >> 8);
                }
            },
            24 => {
                var x: u32 = 0;
                while (x < copy_width) : (x += 1) {
                    const g = src_row[x];
                    const offset = @as(usize, x) * 3;
                    dst_row[offset] = g;
                    dst_row[offset + 1] = g;
                    dst_row[offset + 2] = g;
                }
            },
            32 => {
                var x: u32 = 0;
                while (x < copy_width) : (x += 1) {
                    const g = src_row[x];
                    const offset = @as(usize, x) * 4;
                    dst_row[offset] = g;
                    dst_row[offset + 1] = g;
                    dst_row[offset + 2] = g;
                    dst_row[offset + 3] = 255;
                }
            },
            else => {
                @memcpy(dst_row[0..copy_width], src_row);
            },
        }
    }
}

test "blitGrayscaleToCanvas handles 8-bit and 32-bit depths" {
    var gpa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
    defer std.debug.assert(gpa.deinit() == 0);
    const allocator = gpa.allocator();

    var fb = try render.FrameBuffer.init(allocator, 2, 2);
    defer fb.deinit(allocator);
    fb.setPixel(0, 0, 10);
    fb.setPixel(1, 0, 200);
    fb.setPixel(0, 1, 50);
    fb.setPixel(1, 1, 255);

    var buf8: [8]u8 = @splat(0);
    var canvas8: Canvas = .{
        .width = 2,
        .height = 2,
        .scanline = 4,
        .depth = 8,
        .clipx1 = 0,
        .clipx2 = 2,
        .clipy1 = 0,
        .clipy2 = 2,
        .addr = &buf8,
    };
    blitGrayscaleToCanvas(&fb, &canvas8);
    try std.testing.expectEqual(@as(u8, 10), buf8[0]);
    try std.testing.expectEqual(@as(u8, 200), buf8[1]);
    try std.testing.expectEqual(@as(u8, 50), buf8[4]);
    try std.testing.expectEqual(@as(u8, 255), buf8[5]);

    var buf32: [16]u8 = @splat(0);
    var canvas32: Canvas = .{
        .width = 2,
        .height = 2,
        .scanline = 8,
        .depth = 32,
        .clipx1 = 0,
        .clipx2 = 2,
        .clipy1 = 0,
        .clipy2 = 2,
        .addr = &buf32,
    };
    blitGrayscaleToCanvas(&fb, &canvas32);
    try std.testing.expectEqual(@as(u8, 200), buf32[4]);
    try std.testing.expectEqual(@as(u8, 255), buf32[7]);
    try std.testing.expectEqual(@as(u8, 50), buf32[8]);
}

test "Key.fromInkView maps PocketBook buttons" {
    try std.testing.expectEqual(Key.prev_page, Key.fromInkView(IV_KEY_PREV));
    try std.testing.expectEqual(Key.next_page, Key.fromInkView(IV_KEY_NEXT));
    try std.testing.expectEqual(Key.home, Key.fromInkView(IV_KEY_HOME));
    try std.testing.expectEqual(Key.back, Key.fromInkView(IV_KEY_BACK));
}
