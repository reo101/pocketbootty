//! Pseudoterminal setup with raw Linux syscalls.

const std = @import("std");
const linux = std.os.linux;

const TIOCSPTLCK: u32 = 0x40045431;
const TIOCGPTN: u32 = 0x80045430;
const TIOCSCTTY: u32 = 0x540E;
const TIOCSWINSZ: u32 = 0x5414;

pub const Pty = struct {
    master: std.posix.fd_t,
    child: linux.pid_t,
    columns: u16,
    rows: u16,
    reaped: bool = false,
    status: i32 = 0,

    /// Start an interactive /bin/sh or `/bin/sh -lc COMMAND` on a new pseudoterminal.
    pub fn spawn(
        gpa: std.mem.Allocator,
        command: ?[]const u8,
        columns: u16,
        rows: u16,
    ) !Pty {
        std.debug.assert(columns > 0);
        std.debug.assert(rows > 0);

        const command_z: ?[:0]u8 = if (command) |cmd|
            try gpa.printSentinel("{s}", .{cmd}, 0)
        else
            null;
        defer if (command_z) |buf| gpa.free(buf);

        const shell = try gpa.printSentinel("{s}", .{"/bin/sh"}, 0);
        defer gpa.free(shell);

        const term = try gpa.printSentinel("{s}", .{"TERM=xterm-256color"}, 0);
        defer gpa.free(term);

        const path = try gpa.printSentinel(
            "{s}",
            .{"PATH=/usr/bin:/bin:/usr/sbin:/sbin:/mnt/ext1/bin"},
            0,
        );
        defer gpa.free(path);

        const home_dir = resolveHomeDirectory();
        const home = try gpa.printSentinel("HOME={s}", .{home_dir}, 0);
        defer gpa.free(home);

        // Open the master side. The slave side is created by the kernel.
        const master = try std.posix.openat(std.posix.AT.FDCWD, "/dev/ptmx", .{
            .ACCMODE = .RDWR,
            .NOCTTY = true,
        }, 0);
        errdefer closeChecked(master);

        // Unlock the slave and read its number.
        var unlock: u32 = 0;
        try ioctlChecked(master, TIOCSPTLCK, @intFromPtr(&unlock));

        var number: u32 = 0;
        try ioctlChecked(master, TIOCGPTN, @intFromPtr(&number));

        var slave_buffer: [32]u8 = undefined;
        const slave = try std.fmt.bufPrint(&slave_buffer, "/dev/pts/{d}", .{number});
        std.debug.assert(slave.len < slave_buffer.len);
        slave_buffer[slave.len] = 0;
        const slave_z: [:0]u8 = slave_buffer[0..slave.len :0];

        // Set the window size before the child starts.
        var window = std.posix.winsize{
            .row = rows,
            .col = columns,
            .xpixel = 0,
            .ypixel = 0,
        };
        try ioctlChecked(master, TIOCSWINSZ, @intFromPtr(&window));

        const pid = linux.fork();
        switch (std.posix.errno(pid)) {
            .SUCCESS => {},
            else => return error.ForkFailed,
        }
        if (pid == 0) {
            childExec(slave_z, shell, command_z, term, path, home);
        }

        // The parent reads with poll, so the master must not block.
        const flags = std.posix.O{ .NONBLOCK = true };
        const result = linux.fcntl(master, linux.F.SETFL, @as(u32, @bitCast(flags)));
        switch (std.posix.errno(result)) {
            .SUCCESS => {},
            else => return error.FcntlFailed,
        }

        return .{
            .master = master,
            .child = @intCast(pid),
            .columns = columns,
            .rows = rows,
        };
    }

    /// Update the pty window size and notify the foreground process group (SIGWINCH).
    pub fn resize(self: *Pty, columns: u16, rows: u16) !void {
        std.debug.assert(columns > 0);
        std.debug.assert(rows > 0);
        var window = std.posix.winsize{
            .row = rows,
            .col = columns,
            .xpixel = 0,
            .ypixel = 0,
        };
        try ioctlChecked(self.master, TIOCSWINSZ, @intFromPtr(&window));
        self.columns = columns;
        self.rows = rows;
    }

    /// Read available bytes. Return 0 when no bytes are ready.
    pub fn read(self: *Pty, buffer: []u8) !usize {
        return std.posix.read(self.master, buffer) catch |err| switch (err) {
            error.WouldBlock, error.InputOutput => 0,
            else => return err,
        };
    }

    pub fn write(self: *Pty, io: std.Io, bytes: []const u8) !void {
        var file = std.Io.File{
            .handle = self.master,
            .flags = .{ .nonblocking = true },
        };
        try file.writeStreamingAll(io, bytes);
    }

    /// Return true when the child has exited and was reaped.
    pub fn childExited(self: *Pty) !bool {
        var status: i32 = 0;
        const result = linux.wait4(self.child, &status, std.posix.W.NOHANG, null);
        switch (std.posix.errno(result)) {
            .SUCCESS => {
                if (result != 0) {
                    self.status = status;
                    self.reaped = true;
                    return true;
                }
                return false;
            },
            else => return error.WaitFailed,
        }
    }

    pub fn deinit(self: *Pty) void {
        closeChecked(self.master);
        if (!self.reaped) {
            var status: i32 = 0;
            const result = linux.wait4(self.child, &status, 0, null);
            switch (std.posix.errno(result)) {
                .SUCCESS => {
                    self.status = status;
                    self.reaped = true;
                },
                else => std.log.warn("wait4 failed for child {d}", .{self.child}),
            }
        }
    }
};

fn resolveHomeDirectory() []const u8 {
    // Prefer /mnt/secure on PocketBook when present, otherwise /tmp.
    const candidates = [_][:0]const u8{
        "/mnt/secure",
        "/mnt/ext1",
        "/tmp",
    };
    for (candidates) |candidate| {
        const fd = std.posix.openat(
            std.posix.AT.FDCWD,
            candidate,
            .{ .ACCMODE = .RDONLY, .DIRECTORY = true },
            0,
        ) catch continue;
        closeChecked(fd);
        return candidate;
    }
    return "/tmp";
}

fn childExec(
    slave: [:0]const u8,
    shell: [:0]const u8,
    command: ?[:0]const u8,
    term: [:0]const u8,
    path: [:0]const u8,
    home: [:0]const u8,
) noreturn {
    // The child must own the slave as its controlling terminal.
    if (std.posix.errno(linux.setsid()) != .SUCCESS) {
        std.process.exit(127);
    }

    const slave_fd = std.posix.openat(std.posix.AT.FDCWD, slave, .{
        .ACCMODE = .RDWR,
        .NOCTTY = true,
    }, 0) catch std.process.exit(127);

    if (std.posix.errno(linux.ioctl(slave_fd, TIOCSCTTY, 0)) != .SUCCESS) {
        std.process.exit(127);
    }
    if (std.posix.errno(linux.dup2(slave_fd, 0)) != .SUCCESS) {
        std.process.exit(127);
    }
    if (std.posix.errno(linux.dup2(slave_fd, 1)) != .SUCCESS) {
        std.process.exit(127);
    }
    if (std.posix.errno(linux.dup2(slave_fd, 2)) != .SUCCESS) {
        std.process.exit(127);
    }
    if (slave_fd > 2) {
        if (std.posix.errno(linux.close(slave_fd)) != .SUCCESS) {
            std.process.exit(127);
        }
    }

    var envp: [4]?[*:0]const u8 = .{ term.ptr, path.ptr, home.ptr, null };
    if (command) |cmd| {
        var argv: [4]?[*:0]const u8 = .{ shell.ptr, "-lc", cmd.ptr, null };
        const result = linux.execve(shell.ptr, @ptrCast(&argv), @ptrCast(&envp));
        std.log.err("execve failed: {d}", .{result});
    } else {
        var argv: [3]?[*:0]const u8 = .{ shell.ptr, "-l", null };
        const result = linux.execve(shell.ptr, @ptrCast(&argv), @ptrCast(&envp));
        std.log.err("execve failed: {d}", .{result});
    }
    std.process.exit(127);
}

fn ioctlChecked(fd: std.posix.fd_t, request: u32, argument: usize) !void {
    const result = linux.ioctl(fd, request, argument);
    switch (std.posix.errno(result)) {
        .SUCCESS => return,
        else => return error.IoctlFailed,
    }
}

fn closeChecked(fd: std.posix.fd_t) void {
    const result = linux.close(fd);
    switch (std.posix.errno(result)) {
        .SUCCESS => return,
        else => std.log.warn("close failed for fd {d}", .{fd}),
    }
}
