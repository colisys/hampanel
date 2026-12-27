const std = @import("std");
const builtin = @import("builtin");
const compat = @import("compat");

pub const Result = struct {
    stdout: []u8,
    stderr: []u8,
    exit_code: u8,

    pub fn ok(self: Result) bool {
        return self.exit_code == 0;
    }
};

pub const RunError = error{
    SpawnFailed,
    OutOfMemory,
    StreamTooLong,
};

pub const Options = struct {
    environ_map: ?*const std.process.Environ.Map = null,
    stdin: ?[]const u8 = null,
    max_output: usize = 1024 * 1024,
    cwd: ?[]const u8 = null,
};

pub fn run(allocator: std.mem.Allocator, argv: []const []const u8, max_output: usize) RunError!Result {
    return runWith(allocator, argv, .{ .max_output = max_output });
}

pub fn commandExists(allocator: std.mem.Allocator, name: []const u8) bool {
    const found = executable(allocator, name) catch return false;
    const exists = found != null;
    if (found) |path| allocator.free(path);
    return exists;
}

/// Resolves a bare command to an absolute path. Windows services get the
/// system PATH, which omits Docker Desktop's CLI directory, and CreateProcess
/// only searches the parent's PATH, so detection and spawning must both use
/// the resolved path.
pub fn executable(allocator: std.mem.Allocator, name: []const u8) !?[]u8 {
    if (name.len == 0) return null;
    if (std.mem.indexOfAny(u8, name, "/\\") != null) {
        if (!fileExists(name)) return null;
        return try allocator.dupe(u8, name);
    }
    if (compat.getEnv("PATH")) |path| {
        const separator: u8 = if (builtin.os.tag == .windows) ';' else ':';
        var iterator = std.mem.splitScalar(u8, path, separator);
        while (iterator.next()) |dir| {
            if (dir.len == 0) continue;
            if (try searchDir(allocator, dir, name)) |found| return found;
        }
    }
    if (builtin.os.tag == .windows) {
        const program_files = compat.getEnv("ProgramFiles") orelse "C:\\Program Files";
        for ([_][]const u8{
            "Docker\\Docker\\resources\\bin",
            "Docker\\Docker\\resources\\cli-plugins",
            "RedHat\\Podman",
        }) |suffix| {
            const dir = try std.fs.path.join(allocator, &.{ program_files, suffix });
            defer allocator.free(dir);
            if (try searchDir(allocator, dir, name)) |found| return found;
        }
    }
    if (builtin.os.tag == .macos) {
        for ([_][]const u8{
            "/Applications/Docker.app/Contents/Resources/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/local/bin",
        }) |dir| {
            if (try searchDir(allocator, dir, name)) |found| return found;
        }
    }
    return null;
}

fn searchDir(allocator: std.mem.Allocator, dir: []const u8, name: []const u8) !?[]u8 {
    const full = try std.fs.path.join(allocator, &.{ dir, name });
    errdefer allocator.free(full);
    if (fileExists(full)) return full;
    if (builtin.os.tag == .windows) {
        const exe = try std.fmt.allocPrint(allocator, "{s}.exe", .{full});
        if (fileExists(exe)) return exe;
        allocator.free(exe);
    }
    allocator.free(full);
    return null;
}

fn fileExists(path: []const u8) bool {
    var file = compat.openFileAbsolute(path, .{}) catch return false;
    file.close();
    return true;
}

pub fn runWith(allocator: std.mem.Allocator, argv: []const []const u8, options: Options) RunError!Result {
    if (argv.len == 0) return error.SpawnFailed;
    const resolved = (try executable(allocator, argv[0])) orelse return error.SpawnFailed;
    defer allocator.free(resolved);
    var command = argv;
    var owned: ?[]const []const u8 = null;
    if (!std.mem.eql(u8, resolved, argv[0])) {
        const copy = try allocator.alloc([]const u8, argv.len);
        @memcpy(copy, argv);
        copy[0] = resolved;
        command = copy;
        owned = copy;
    }
    defer if (owned) |slice| allocator.free(slice);
    const io = compat.io();
    var child = std.process.spawn(io, .{
        .argv = command,
        .environ_map = options.environ_map,
        .cwd = if (options.cwd) |dir| .{ .path = dir } else .inherit,
        .stdin = if (options.stdin != null) .pipe else .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.SpawnFailed,
    };
    defer child.kill(io);

    if (options.stdin) |input| {
        const stdin = child.stdin orelse return error.SpawnFailed;
        stdin.writeStreamingAll(io, input) catch return error.SpawnFailed;
        stdin.close(io);
        child.stdin = null;
    }

    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var multi: std.Io.File.MultiReader = undefined;
    multi.init(allocator, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi.deinit();

    const stdout_reader = multi.reader(0);
    const stderr_reader = multi.reader(1);
    while (multi.fill(64, .none)) |_| {
        if (stdout_reader.buffered().len > options.max_output) return error.StreamTooLong;
        if (stderr_reader.buffered().len > options.max_output) return error.StreamTooLong;
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return error.SpawnFailed,
    }
    multi.checkAnyError() catch return error.SpawnFailed;

    const term = child.wait(io) catch return error.SpawnFailed;
    const stdout = multi.toOwnedSlice(0) catch return error.OutOfMemory;
    errdefer allocator.free(stdout);
    const stderr = multi.toOwnedSlice(1) catch return error.OutOfMemory;

    const code: u8 = switch (term) {
        .exited => |exit_code| exit_code,
        else => 255,
    };

    return .{
        .stdout = stdout,
        .stderr = stderr,
        .exit_code = code,
    };
}

test "bare commands resolve to an absolute path" {
    const a = std.testing.allocator;
    const found = try executable(a, "sh");
    if (found) |resolved| {
        defer a.free(resolved);
        try std.testing.expect(std.fs.path.isAbsolute(resolved));
        try std.testing.expect(std.mem.indexOf(u8, resolved, "sh") != null);
    } else if (builtin.os.tag != .windows) {
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(try executable(a, "hampanel-absent-command") == null);
    try std.testing.expect(commandExists(a, "sh") == (builtin.os.tag != .windows));
}
