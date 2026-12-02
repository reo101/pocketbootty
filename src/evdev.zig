//! Linux evdev keyboard reader for external Bluetooth and USB HID keyboards.

const std = @import("std");
const linux = std.os.linux;

const event_device_count_max: u32 = 32;
const open_keyboard_count_max: usize = 4;
const key_bitmask_bytes: usize = 96; // Covers Linux KEY_MAX (767).
const ev_bitmask_bytes: usize = 4; // Covers Linux EV_MAX (31).

const EV_KEY: u16 = 0x01;

// Linux input-event-codes.h key constants.
pub const KEY_ESC: u16 = 1;
pub const KEY_1: u16 = 2;
pub const KEY_2: u16 = 3;
pub const KEY_3: u16 = 4;
pub const KEY_4: u16 = 5;
pub const KEY_5: u16 = 6;
pub const KEY_6: u16 = 7;
pub const KEY_7: u16 = 8;
pub const KEY_8: u16 = 9;
pub const KEY_9: u16 = 10;
pub const KEY_0: u16 = 11;
pub const KEY_MINUS: u16 = 12;
pub const KEY_EQUAL: u16 = 13;
pub const KEY_BACKSPACE: u16 = 14;
pub const KEY_TAB: u16 = 15;
pub const KEY_Q: u16 = 16;
pub const KEY_W: u16 = 17;
pub const KEY_E: u16 = 18;
pub const KEY_R: u16 = 19;
pub const KEY_T: u16 = 20;
pub const KEY_Y: u16 = 21;
pub const KEY_U: u16 = 22;
pub const KEY_I: u16 = 23;
pub const KEY_O: u16 = 24;
pub const KEY_P: u16 = 25;
pub const KEY_LEFTBRACE: u16 = 26;
pub const KEY_RIGHTBRACE: u16 = 27;
pub const KEY_ENTER: u16 = 28;
pub const KEY_LEFTCTRL: u16 = 29;
pub const KEY_A: u16 = 30;
pub const KEY_S: u16 = 31;
pub const KEY_D: u16 = 32;
pub const KEY_F: u16 = 33;
pub const KEY_G: u16 = 34;
pub const KEY_H: u16 = 35;
pub const KEY_J: u16 = 36;
pub const KEY_K: u16 = 37;
pub const KEY_L: u16 = 38;
pub const KEY_SEMICOLON: u16 = 39;
pub const KEY_APOSTROPHE: u16 = 40;
pub const KEY_GRAVE: u16 = 41;
pub const KEY_LEFTSHIFT: u16 = 42;
pub const KEY_BACKSLASH: u16 = 43;
pub const KEY_Z: u16 = 44;
pub const KEY_X: u16 = 45;
pub const KEY_C: u16 = 46;
pub const KEY_V: u16 = 47;
pub const KEY_B: u16 = 48;
pub const KEY_N: u16 = 49;
pub const KEY_M: u16 = 50;
pub const KEY_COMMA: u16 = 51;
pub const KEY_DOT: u16 = 52;
pub const KEY_SLASH: u16 = 53;
pub const KEY_RIGHTSHIFT: u16 = 54;
pub const KEY_KPASTERISK: u16 = 55;
pub const KEY_LEFTALT: u16 = 56;
pub const KEY_SPACE: u16 = 57;
pub const KEY_CAPSLOCK: u16 = 58;
pub const KEY_F1: u16 = 59;
pub const KEY_F2: u16 = 60;
pub const KEY_F3: u16 = 61;
pub const KEY_F4: u16 = 62;
pub const KEY_F5: u16 = 63;
pub const KEY_F6: u16 = 64;
pub const KEY_F7: u16 = 65;
pub const KEY_F8: u16 = 66;
pub const KEY_F9: u16 = 67;
pub const KEY_F10: u16 = 68;
pub const KEY_KP7: u16 = 71;
pub const KEY_KP8: u16 = 72;
pub const KEY_KP9: u16 = 73;
pub const KEY_KPMINUS: u16 = 74;
pub const KEY_KP4: u16 = 75;
pub const KEY_KP5: u16 = 76;
pub const KEY_KP6: u16 = 77;
pub const KEY_KPPLUS: u16 = 78;
pub const KEY_KP1: u16 = 79;
pub const KEY_KP2: u16 = 80;
pub const KEY_KP3: u16 = 81;
pub const KEY_KP0: u16 = 82;
pub const KEY_KPDOT: u16 = 83;
pub const KEY_F11: u16 = 87;
pub const KEY_F12: u16 = 88;
pub const KEY_KPENTER: u16 = 96;
pub const KEY_RIGHTCTRL: u16 = 97;
pub const KEY_KPSLASH: u16 = 98;
pub const KEY_RIGHTALT: u16 = 100;
pub const KEY_HOME: u16 = 102;
pub const KEY_UP: u16 = 103;
pub const KEY_PAGEUP: u16 = 104;
pub const KEY_LEFT: u16 = 105;
pub const KEY_RIGHT: u16 = 106;
pub const KEY_END: u16 = 107;
pub const KEY_DOWN: u16 = 108;
pub const KEY_PAGEDOWN: u16 = 109;
pub const KEY_INSERT: u16 = 110;
pub const KEY_DELETE: u16 = 111;

/// Matches Linux kernel `struct input_event` on both 32-bit ARM (kernel 3.10) and 64-bit Linux.
pub const InputEvent = extern struct {
    tv_sec: isize,
    tv_usec: isize,
    type: u16,
    code: u16,
    value: i32,
};

comptime {
    if (@sizeOf(usize) == 4) {
        std.debug.assert(@sizeOf(InputEvent) == 16);
    } else if (@sizeOf(usize) == 8) {
        std.debug.assert(@sizeOf(InputEvent) == 24);
    }
}

pub const EncodedBytes = struct {
    data: [8]u8 = @splat(0),
    len: u8 = 0,

    pub fn slice(self: *const EncodedBytes) []const u8 {
        return self.data[0..self.len];
    }
};

pub const Modifiers = struct {
    left_shift: bool = false,
    right_shift: bool = false,
    left_ctrl: bool = false,
    right_ctrl: bool = false,
    left_alt: bool = false,
    right_alt: bool = false,
    caps_lock: bool = false,

    pub fn shift(self: *const Modifiers) bool {
        return self.left_shift or self.right_shift;
    }

    pub fn ctrl(self: *const Modifiers) bool {
        return self.left_ctrl or self.right_ctrl;
    }

    pub fn alt(self: *const Modifiers) bool {
        return self.left_alt or self.right_alt;
    }
};

const KeyPair = struct {
    normal: u8,
    shifted: u8,
    letter: bool = false,
};

pub const KeyDecoder = struct {
    modifiers: Modifiers = .{},

    /// Translate one Linux evdev event into VT bytes. Returns len == 0 when no bytes are produced.
    pub fn processEvent(self: *KeyDecoder, event: InputEvent) EncodedBytes {
        if (event.type != EV_KEY) return .{};

        const pressed = event.value != 0;
        const is_initial_press = event.value == 1;

        switch (event.code) {
            KEY_LEFTSHIFT => {
                self.modifiers.left_shift = pressed;
                return .{};
            },
            KEY_RIGHTSHIFT => {
                self.modifiers.right_shift = pressed;
                return .{};
            },
            KEY_LEFTCTRL => {
                self.modifiers.left_ctrl = pressed;
                return .{};
            },
            KEY_RIGHTCTRL => {
                self.modifiers.right_ctrl = pressed;
                return .{};
            },
            KEY_LEFTALT => {
                self.modifiers.left_alt = pressed;
                return .{};
            },
            KEY_RIGHTALT => {
                self.modifiers.right_alt = pressed;
                return .{};
            },
            KEY_CAPSLOCK => {
                if (is_initial_press) {
                    self.modifiers.caps_lock = !self.modifiers.caps_lock;
                }
                return .{};
            },
            else => {},
        }

        // Ignore key release events for non-modifier keys.
        if (!pressed) return .{};

        return self.encodeKey(event.code);
    }

    fn encodeKey(self: *const KeyDecoder, code: u16) EncodedBytes {
        var result: EncodedBytes = .{};
        const alt_active = self.modifiers.alt();
        const ctrl_active = self.modifiers.ctrl();
        const shift_active = self.modifiers.shift();

        if (alt_active and code != KEY_ESC) {
            appendBytes(&result, "\x1b");
        }

        if (printableKey(code)) |pair| {
            const use_shift = if (pair.letter)
                shift_active != self.modifiers.caps_lock
            else
                shift_active;
            var byte = if (use_shift) pair.shifted else pair.normal;
            if (ctrl_active) {
                byte = applyCtrl(byte);
            }
            appendByte(&result, byte);
            return result;
        }

        switch (code) {
            KEY_ESC => appendBytes(&result, "\x1b"),
            KEY_ENTER, KEY_KPENTER => appendBytes(&result, "\r"),
            KEY_TAB => {
                if (shift_active) {
                    appendBytes(&result, "\x1b[Z");
                } else {
                    appendBytes(&result, "\t");
                }
            },
            KEY_BACKSPACE => {
                if (ctrl_active) {
                    appendByte(&result, 0x08);
                } else {
                    appendByte(&result, 0x7f);
                }
            },
            KEY_SPACE => {
                if (ctrl_active) {
                    appendByte(&result, 0x00);
                } else {
                    appendByte(&result, ' ');
                }
            },
            KEY_UP => appendBytes(&result, "\x1b[A"),
            KEY_DOWN => appendBytes(&result, "\x1b[B"),
            KEY_RIGHT => appendBytes(&result, "\x1b[C"),
            KEY_LEFT => appendBytes(&result, "\x1b[D"),
            KEY_HOME => appendBytes(&result, "\x1b[H"),
            KEY_END => appendBytes(&result, "\x1b[F"),
            KEY_INSERT => appendBytes(&result, "\x1b[2~"),
            KEY_DELETE => appendBytes(&result, "\x1b[3~"),
            KEY_PAGEUP => appendBytes(&result, "\x1b[5~"),
            KEY_PAGEDOWN => appendBytes(&result, "\x1b[6~"),
            KEY_F1 => appendBytes(&result, "\x1bOP"),
            KEY_F2 => appendBytes(&result, "\x1bOQ"),
            KEY_F3 => appendBytes(&result, "\x1bOR"),
            KEY_F4 => appendBytes(&result, "\x1bOS"),
            KEY_F5 => appendBytes(&result, "\x1b[15~"),
            KEY_F6 => appendBytes(&result, "\x1b[17~"),
            KEY_F7 => appendBytes(&result, "\x1b[18~"),
            KEY_F8 => appendBytes(&result, "\x1b[19~"),
            KEY_F9 => appendBytes(&result, "\x1b[20~"),
            KEY_F10 => appendBytes(&result, "\x1b[21~"),
            KEY_F11 => appendBytes(&result, "\x1b[23~"),
            KEY_F12 => appendBytes(&result, "\x1b[24~"),
            else => {
                // Undo the Alt prefix if the key itself is unrecognized.
                result.len = 0;
            },
        }
        return result;
    }
};

const OpenDevice = struct {
    index: u32,
    fd: std.posix.fd_t,
    decoder: KeyDecoder = .{},
};

pub const KeyboardManager = struct {
    devices: [open_keyboard_count_max]?OpenDevice = @splat(null),

    pub fn init() KeyboardManager {
        var manager: KeyboardManager = .{};
        manager.rescan();
        return manager;
    }

    pub fn deinit(self: *KeyboardManager) void {
        for (&self.devices) |*slot| {
            if (slot.*) |device| {
                closeFd(device.fd);
                slot.* = null;
            }
        }
    }

    /// Scan `/dev/input/event0..31` and open any newly attached full keyboards.
    pub fn rescan(self: *KeyboardManager) void {
        var device_index: u32 = 0;
        while (device_index < event_device_count_max) : (device_index += 1) {
            if (self.isDeviceOpen(device_index)) continue;
            const free_slot = self.findFreeSlot() orelse return;

            const fd = openKeyboardDevice(device_index) orelse continue;
            self.devices[free_slot] = .{
                .index = device_index,
                .fd = fd,
            };
        }
    }

    /// Fill `out_fds` with open keyboard file descriptors for `poll()`. Returns count written.
    pub fn collectPollFds(self: *const KeyboardManager, out_fds: []std.posix.pollfd) usize {
        var count: usize = 0;
        for (self.devices) |slot| {
            if (count >= out_fds.len) break;
            if (slot) |device| {
                out_fds[count] = .{
                    .fd = device.fd,
                    .events = std.posix.POLL.IN,
                    .revents = 0,
                };
                count += 1;
            }
        }
        return count;
    }

    /// Read available key events from all open keyboards into `out_bytes`.
    /// Disconnects devices that report ENODEV or EOF.
    pub fn readBytes(self: *KeyboardManager, out_bytes: []u8) usize {
        var written: usize = 0;
        for (&self.devices) |*slot| {
            if (slot.*) |*device| {
                var iterations: u32 = 0;
                const iterations_max: u32 = 64;
                while (iterations < iterations_max) : (iterations += 1) {
                    if (written + 8 > out_bytes.len) return written;

                    var raw_bytes: [@sizeOf(InputEvent)]u8 = undefined;
                    const read_count = std.posix.read(device.fd, &raw_bytes) catch |err| switch (err) {
                        error.WouldBlock => break,
                        else => {
                            closeFd(device.fd);
                            slot.* = null;
                            break;
                        },
                    };
                    if (read_count == 0) {
                        closeFd(device.fd);
                        slot.* = null;
                        break;
                    }
                    if (read_count < @sizeOf(InputEvent)) break;

                    const event_ptr: *align(1) const InputEvent = @ptrCast(&raw_bytes);
                    const encoded = device.decoder.processEvent(event_ptr.*);
                    if (encoded.len > 0) {
                        const slice = encoded.slice();
                        @memcpy(out_bytes[written .. written + slice.len], slice);
                        written += slice.len;
                    }
                }
            }
        }
        return written;
    }

    pub fn openCount(self: *const KeyboardManager) usize {
        var count: usize = 0;
        for (self.devices) |slot| {
            if (slot != null) count += 1;
        }
        return count;
    }

    fn isDeviceOpen(self: *const KeyboardManager, device_index: u32) bool {
        for (self.devices) |slot| {
            if (slot) |device| {
                if (device.index == device_index) return true;
            }
        }
        return false;
    }

    fn findFreeSlot(self: *const KeyboardManager) ?usize {
        for (self.devices, 0..) |slot, idx| {
            if (slot == null) return idx;
        }
        return null;
    }
};

fn eviocgbit(event_type: u8, byte_len: u16) u32 {
    const dir_read: u32 = 2;
    return (dir_read << 30) | (@as(u32, byte_len) << 16) | (@as(u32, 'E') << 8) | (0x20 + @as(u32, event_type));
}

comptime {
    std.debug.assert(eviocgbit(0, ev_bitmask_bytes) == 0x80044520);
    std.debug.assert(eviocgbit(@intCast(EV_KEY), key_bitmask_bytes) == 0x80604521);
}

fn bitIsSet(mask: []const u8, bit_index: u16) bool {
    const byte_index: usize = bit_index / 8;
    const bit_offset: u3 = @intCast(bit_index % 8);
    if (byte_index >= mask.len) return false;
    return (mask[byte_index] & (@as(u8, 1) << bit_offset)) != 0;
}

/// Return true when the evdev capability masks describe a full QWERTY keyboard
/// rather than PocketBook's hardware buttons, power key, or touchscreen.
pub fn isFullKeyboardBitmask(ev_mask: []const u8, key_mask: []const u8) bool {
    if (!bitIsSet(ev_mask, EV_KEY)) return false;

    const required_keys = [_]u16{
        KEY_Q,
        KEY_W,
        KEY_E,
        KEY_A,
        KEY_S,
        KEY_D,
        KEY_Z,
        KEY_ENTER,
        KEY_SPACE,
    };
    for (required_keys) |code| {
        if (!bitIsSet(key_mask, code)) return false;
    }
    return true;
}

fn openKeyboardDevice(device_index: u32) ?std.posix.fd_t {
    var path_buffer: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/dev/input/event{d}", .{device_index}) catch return null;
    if (path.len >= path_buffer.len) return null;
    path_buffer[path.len] = 0;
    const path_z: [:0]const u8 = path_buffer[0..path.len :0];

    const fd = std.posix.openat(std.posix.AT.FDCWD, path_z, .{
        .ACCMODE = .RDONLY,
        .NONBLOCK = true,
        .CLOEXEC = true,
    }, 0) catch return null;

    var ev_mask: [ev_bitmask_bytes]u8 = @splat(0);
    const ev_res = linux.ioctl(fd, eviocgbit(0, ev_bitmask_bytes), @intFromPtr(&ev_mask));
    if (std.posix.errno(ev_res) != .SUCCESS) {
        closeFd(fd);
        return null;
    }

    var key_mask: [key_bitmask_bytes]u8 = @splat(0);
    const key_res = linux.ioctl(fd, eviocgbit(@intCast(EV_KEY), key_bitmask_bytes), @intFromPtr(&key_mask));
    if (std.posix.errno(key_res) != .SUCCESS) {
        closeFd(fd);
        return null;
    }

    if (!isFullKeyboardBitmask(&ev_mask, &key_mask)) {
        closeFd(fd);
        return null;
    }

    return fd;
}

fn closeFd(fd: std.posix.fd_t) void {
    _ = linux.close(fd);
}

fn appendByte(out: *EncodedBytes, byte: u8) void {
    std.debug.assert(out.len < out.data.len);
    out.data[out.len] = byte;
    out.len += 1;
}

fn appendBytes(out: *EncodedBytes, slice: []const u8) void {
    std.debug.assert(@as(usize, out.len) + slice.len <= out.data.len);
    for (slice) |byte| {
        out.data[out.len] = byte;
        out.len += 1;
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

fn printableKey(code: u16) ?KeyPair {
    return switch (code) {
        KEY_1 => .{ .normal = '1', .shifted = '!' },
        KEY_2 => .{ .normal = '2', .shifted = '@' },
        KEY_3 => .{ .normal = '3', .shifted = '#' },
        KEY_4 => .{ .normal = '4', .shifted = '$' },
        KEY_5 => .{ .normal = '5', .shifted = '%' },
        KEY_6 => .{ .normal = '6', .shifted = '^' },
        KEY_7 => .{ .normal = '7', .shifted = '&' },
        KEY_8 => .{ .normal = '8', .shifted = '*' },
        KEY_9 => .{ .normal = '9', .shifted = '(' },
        KEY_0 => .{ .normal = '0', .shifted = ')' },
        KEY_MINUS => .{ .normal = '-', .shifted = '_' },
        KEY_EQUAL => .{ .normal = '=', .shifted = '+' },
        KEY_Q => .{ .normal = 'q', .shifted = 'Q', .letter = true },
        KEY_W => .{ .normal = 'w', .shifted = 'W', .letter = true },
        KEY_E => .{ .normal = 'e', .shifted = 'E', .letter = true },
        KEY_R => .{ .normal = 'r', .shifted = 'R', .letter = true },
        KEY_T => .{ .normal = 't', .shifted = 'T', .letter = true },
        KEY_Y => .{ .normal = 'y', .shifted = 'Y', .letter = true },
        KEY_U => .{ .normal = 'u', .shifted = 'U', .letter = true },
        KEY_I => .{ .normal = 'i', .shifted = 'I', .letter = true },
        KEY_O => .{ .normal = 'o', .shifted = 'O', .letter = true },
        KEY_P => .{ .normal = 'p', .shifted = 'P', .letter = true },
        KEY_LEFTBRACE => .{ .normal = '[', .shifted = '{' },
        KEY_RIGHTBRACE => .{ .normal = ']', .shifted = '}' },
        KEY_A => .{ .normal = 'a', .shifted = 'A', .letter = true },
        KEY_S => .{ .normal = 's', .shifted = 'S', .letter = true },
        KEY_D => .{ .normal = 'd', .shifted = 'D', .letter = true },
        KEY_F => .{ .normal = 'f', .shifted = 'F', .letter = true },
        KEY_G => .{ .normal = 'g', .shifted = 'G', .letter = true },
        KEY_H => .{ .normal = 'h', .shifted = 'H', .letter = true },
        KEY_J => .{ .normal = 'j', .shifted = 'J', .letter = true },
        KEY_K => .{ .normal = 'k', .shifted = 'K', .letter = true },
        KEY_L => .{ .normal = 'l', .shifted = 'L', .letter = true },
        KEY_SEMICOLON => .{ .normal = ';', .shifted = ':' },
        KEY_APOSTROPHE => .{ .normal = '\'', .shifted = '"' },
        KEY_GRAVE => .{ .normal = '`', .shifted = '~' },
        KEY_BACKSLASH => .{ .normal = '\\', .shifted = '|' },
        KEY_Z => .{ .normal = 'z', .shifted = 'Z', .letter = true },
        KEY_X => .{ .normal = 'x', .shifted = 'X', .letter = true },
        KEY_C => .{ .normal = 'c', .shifted = 'C', .letter = true },
        KEY_V => .{ .normal = 'v', .shifted = 'V', .letter = true },
        KEY_B => .{ .normal = 'b', .shifted = 'B', .letter = true },
        KEY_N => .{ .normal = 'n', .shifted = 'N', .letter = true },
        KEY_M => .{ .normal = 'm', .shifted = 'M', .letter = true },
        KEY_COMMA => .{ .normal = ',', .shifted = '<' },
        KEY_DOT => .{ .normal = '.', .shifted = '>' },
        KEY_SLASH => .{ .normal = '/', .shifted = '?' },
        KEY_KPASTERISK => .{ .normal = '*', .shifted = '*' },
        KEY_KPMINUS => .{ .normal = '-', .shifted = '-' },
        KEY_KPPLUS => .{ .normal = '+', .shifted = '+' },
        KEY_KPSLASH => .{ .normal = '/', .shifted = '/' },
        KEY_KPDOT => .{ .normal = '.', .shifted = '.' },
        KEY_KP0 => .{ .normal = '0', .shifted = '0' },
        KEY_KP1 => .{ .normal = '1', .shifted = '1' },
        KEY_KP2 => .{ .normal = '2', .shifted = '2' },
        KEY_KP3 => .{ .normal = '3', .shifted = '3' },
        KEY_KP4 => .{ .normal = '4', .shifted = '4' },
        KEY_KP5 => .{ .normal = '5', .shifted = '5' },
        KEY_KP6 => .{ .normal = '6', .shifted = '6' },
        KEY_KP7 => .{ .normal = '7', .shifted = '7' },
        KEY_KP8 => .{ .normal = '8', .shifted = '8' },
        KEY_KP9 => .{ .normal = '9', .shifted = '9' },
        else => null,
    };
}

fn setBit(mask: []u8, bit_index: u16) void {
    const byte_index: usize = bit_index / 8;
    const bit_offset: u3 = @intCast(bit_index % 8);
    mask[byte_index] |= (@as(u8, 1) << bit_offset);
}

test "isFullKeyboardBitmask distinguishes full keyboards from button devices" {
    var ev_mask: [ev_bitmask_bytes]u8 = @splat(0);
    var key_mask: [key_bitmask_bytes]u8 = @splat(0);

    // Hardware button device (only EV_KEY + Enter/Space) must not match.
    setBit(&ev_mask, EV_KEY);
    setBit(&key_mask, KEY_ENTER);
    setBit(&key_mask, KEY_SPACE);
    try std.testing.expect(!isFullKeyboardBitmask(&ev_mask, &key_mask));

    // Adding QWERTY letter keys matches a full keyboard.
    for ([_]u16{ KEY_Q, KEY_W, KEY_E, KEY_A, KEY_S, KEY_D, KEY_Z }) |code| {
        setBit(&key_mask, code);
    }
    try std.testing.expect(isFullKeyboardBitmask(&ev_mask, &key_mask));
}

test "KeyDecoder handles shift, capslock, ctrl, alt, arrows, and key releases" {
    var decoder: KeyDecoder = .{};

    // Plain 'a' press and release.
    const a_press = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_A, .value = 1 });
    try std.testing.expectEqualSlices(u8, "a", a_press.slice());
    const a_release = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_A, .value = 0 });
    try std.testing.expectEqual(@as(u8, 0), a_release.len);

    // Shift + 1 -> '!', Shift + a -> 'A'.
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTSHIFT, .value = 1 });
    const bang = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_1, .value = 1 });
    try std.testing.expectEqualSlices(u8, "!", bang.slice());
    const upper_a = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_A, .value = 1 });
    try std.testing.expectEqualSlices(u8, "A", upper_a.slice());
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTSHIFT, .value = 0 });

    // CapsLock toggles letters only, not digits.
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_CAPSLOCK, .value = 1 });
    const caps_b = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_B, .value = 1 });
    try std.testing.expectEqualSlices(u8, "B", caps_b.slice());
    const caps_1 = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_1, .value = 1 });
    try std.testing.expectEqualSlices(u8, "1", caps_1.slice());
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_CAPSLOCK, .value = 1 });

    // Ctrl + c -> 0x03.
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTCTRL, .value = 1 });
    const ctrl_c = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_C, .value = 1 });
    try std.testing.expectEqualSlices(u8, &.{0x03}, ctrl_c.slice());
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTCTRL, .value = 0 });

    // Alt + x -> ESC x.
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTALT, .value = 1 });
    const alt_x = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_X, .value = 1 });
    try std.testing.expectEqualSlices(u8, "\x1bx", alt_x.slice());
    _ = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_LEFTALT, .value = 0 });

    // Up arrow repeat (value == 2) -> ESC [ A.
    const up_repeat = decoder.processEvent(.{ .tv_sec = 0, .tv_usec = 0, .type = EV_KEY, .code = KEY_UP, .value = 2 });
    try std.testing.expectEqualSlices(u8, "\x1b[A", up_repeat.slice());
}
