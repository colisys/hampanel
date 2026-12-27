const std = @import("std");
const compat = @import("compat");
const catalog = @import("catalog.zig");
const exec = @import("shared").exec;
const engine_mod = @import("../runtime/engine.zig");
const template = @import("template.zig");
const firewall = @import("firewall.zig");

pub const Outcome = struct {
    ok: bool,
    output: []const u8,
};

pub const AppliedParam = struct {
    key: []const u8,
    value: []const u8,
    secret: bool,
};

pub const DeployResult = struct {
    ok: bool,
    output: []const u8,
    path: []const u8,
    params: []const AppliedParam,
};

pub fn composePath(allocator: std.mem.Allocator, data_dir: []const u8, app: *const catalog.App) ![]const u8 {
    return compat.path.join(allocator, &.{ data_dir, "apps", app.slug, "compose.yml" });
}

fn projectName(allocator: std.mem.Allocator, app: *const catalog.App) ![]const u8 {
    return std.fmt.allocPrint(allocator, "hampanel-{s}", .{app.slug});
}

pub fn installed(allocator: std.mem.Allocator, data_dir: []const u8, app: *const catalog.App) bool {
    const path = composePath(allocator, data_dir, app) catch return false;
    compat.cwd().access(path, .{}) catch return false;
    return true;
}

fn cleanupComposeFiles(allocator: std.mem.Allocator, data_dir: []const u8, app: *const catalog.App) void {
    const path = composePath(allocator, data_dir, app) catch return;
    compat.deleteFileAbsolute(path) catch {};
    if (compat.path.dirname(path)) |dir| {
        compat.deleteTreeAbsolute(dir) catch {};
    }
}

fn composeArgs(
    allocator: std.mem.Allocator,
    engine: engine_mod.Engine,
    socket: []const u8,
    data_dir: []const u8,
    app: *const catalog.App,
    extra: []const []const u8,
) ![]const []const u8 {
    const path = try composePath(allocator, data_dir, app);
    compat.cwd().access(path, .{}) catch return error.NotInstalled;
    const project = try projectName(allocator, app);

    var argv = std.array_list.Managed([]const u8).init(allocator);
    try argv.appendSlice(try engine_mod.composeCommand(allocator, engine, socket));
    try argv.appendSlice(&.{ "-f", path });
    if (compat.path.dirname(path)) |app_dir| {
        const override = try compat.path.join(allocator, &.{ app_dir, "compose.override.yml" });
        if (compat.cwd().access(override, .{})) |_| {
            try argv.appendSlice(&.{ "-f", override });
        } else |_| {}
    }
    try argv.appendSlice(&.{ "-p", project });
    try argv.appendSlice(extra);
    return argv.items;
}

pub fn status(allocator: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App) !Outcome {
    const argv = try composeArgs(allocator, engine, socket, data_dir, app, &.{"ps"});
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 2 * 1024 * 1024 }) catch return error.ComposeUnavailable;
    return .{ .ok = result.ok(), .output = try composeOutput(allocator, result, try projectName(allocator, app)) };
}

pub fn deploy(
    allocator: std.mem.Allocator,
    engine: engine_mod.Engine,
    socket: []const u8,
    data_dir: []const u8,
    app: *const catalog.App,
    provided: *const std.StringHashMap([]const u8),
) !DeployResult {
    var values = std.StringHashMap([]const u8).init(allocator);
    var applied = std.array_list.Managed(AppliedParam).init(allocator);

    const redeploy_hasura = std.mem.eql(u8, app.slug, "hasura") and installed(allocator, data_dir, app);
    for (app.params) |param| {
        var value = provided.get(param.key) orelse "";
        if (value.len == 0) value = param.default;
        if (value.len == 0 and param.kind == .password) {
            if (redeploy_hasura) return error.MissingParam;
            value = try randomPassword(allocator);
        }
        if (value.len == 0) return error.MissingParam;
        try validateValue(param, value);
        if (std.mem.eql(u8, app.slug, "hasura") and std.mem.eql(u8, param.key, "db_password")) {
            for (value) |ch| {
                if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "-_.~", ch) == null) return error.InvalidParam;
            }
        }
        try values.put(param.key, value);
        try applied.append(.{ .key = param.key, .value = value, .secret = param.secret });
    }

    // Resolve the compose provider before creating files. A failed deploy used
    // to leave compose.yml behind, making the app look installed forever.
    _ = engine_mod.composeCommand(allocator, engine, socket) catch return error.ComposeUnavailable;

    const wasInstalled = installed(allocator, data_dir, app);
    const rendered = try template.render(allocator, app.compose, app.params, &values);
    const path = try composePath(allocator, data_dir, app);
    var prelude: []const u8 = "";
    if (compat.path.dirname(path)) |dir| {
        try compat.cwd().makePath(dir);
        if (std.mem.eql(u8, app.slug, "nginx")) {
            try compat.cwd().makePath(try compat.path.join(allocator, &.{ dir, "sites-conf" }));
            const include = try compat.path.join(allocator, &.{ dir, "sites-include.conf" });
            var snippet = try compat.createFileAbsolute(include, .{ .truncate = true, .mode = 0o644 });
            defer snippet.close();
            try snippet.writeAll("include /etc/nginx/hampanel/*.conf;\n");
            try @import("../runtime/site_nginx_container.zig").prepare(allocator, data_dir);
        }
        const steps = runSteps(allocator, dir, app, &values) catch |err| {
            if (!wasInstalled) cleanupComposeFiles(allocator, data_dir, app);
            return err;
        };
        if (steps.failure) |failure| {
            if (!wasInstalled) cleanupComposeFiles(allocator, data_dir, app);
            return .{ .ok = false, .output = failure, .path = path, .params = applied.items };
        }
        prelude = steps.output;
    }

    var file = try compat.createFileAbsolute(path, .{ .truncate = true, .mode = 0o600 });
    defer file.close();
    try file.writeAll(rendered);

    const argv = try composeArgs(allocator, engine, socket, data_dir, app, &.{ "up", "-d" });
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 4 * 1024 * 1024 }) catch {
        if (!wasInstalled) cleanupComposeFiles(allocator, data_dir, app);
        return error.ComposeUnavailable;
    };

    // podman-compose can exit 0 even when image resolution or container
    // startup failed. Only report success when compose actually has a
    // running container; otherwise the app would look installed forever.
    var ok = result.ok();
    var output = try composeOutput(allocator, result, try projectName(allocator, app));
    if (prelude.len > 0) output = try appendNote(allocator, prelude, output);
    if (ok) {
        if (status(allocator, engine, socket, data_dir, app) catch null) |probe| {
            if (!probe.ok or std.mem.indexOf(u8, probe.output, "Up ") == null) {
                ok = false;
                if (probe.output.len > 0) {
                    output = try std.mem.concat(allocator, u8, &.{ output, "\n", probe.output });
                }
            }
        } else {
            ok = false;
        }
    }
    if (!ok and !wasInstalled) {
        cleanupComposeFiles(allocator, data_dir, app);
    }
    if (ok) {
        const note = firewall.reconcile(allocator, app, &values, rendered) catch "防火墙：同步失败";
        output = try appendNote(allocator, output, note);
    }

    return .{
        .ok = ok,
        .output = output,
        .path = path,
        .params = applied.items,
    };
}

const StepLog = struct {
    failure: ?[]const u8 = null,
    output: []const u8 = "",
};

fn runSteps(
    allocator: std.mem.Allocator,
    dir: []const u8,
    app: *const catalog.App,
    values: *const std.StringHashMap([]const u8),
) !StepLog {
    var log: []const u8 = "";
    for (app.steps) |step| switch (step) {
        .mkdir => |path_template| {
            const relative = try template.render(allocator, path_template, app.params, values);
            if (!catalog.isSafeRelativePath(relative)) return error.InvalidTemplate;
            const absolute = try compat.path.join(allocator, &.{ dir, relative });
            try compat.cwd().makePath(absolute);
        },
        .write_file => |spec| {
            const relative = try template.render(allocator, spec.path, app.params, values);
            if (!catalog.isSafeRelativePath(relative)) return error.InvalidTemplate;
            const content = try template.render(allocator, spec.content, app.params, values);
            const absolute = try compat.path.join(allocator, &.{ dir, relative });
            if (compat.path.dirname(absolute)) |parent| try compat.cwd().makePath(parent);
            var file = try compat.createFileAbsolute(absolute, .{ .truncate = true, .mode = spec.mode });
            defer file.close();
            try file.writeAll(content);
        },
        .run => |spec| {
            var argv = std.array_list.Managed([]const u8).init(allocator);
            for (spec.argv) |raw_arg| {
                const arg = try template.render(allocator, raw_arg, app.params, values);
                if (std.mem.indexOfScalar(u8, arg, 0) != null) return error.InvalidTemplate;
                try argv.append(arg);
            }
            if (argv.items.len == 0 or argv.items.len > 64 or argv.items[0].len == 0) return error.InvalidTemplate;
            var workdir = dir;
            if (spec.dir) |raw_dir| {
                const relative_dir = try template.render(allocator, raw_dir, app.params, values);
                if (!catalog.isSafeRelativePath(relative_dir)) return error.InvalidTemplate;
                workdir = try compat.path.join(allocator, &.{ dir, relative_dir });
                const header = try std.fmt.allocPrint(allocator, "步骤命令工作目录不存在：{s}", .{relative_dir});
                compat.cwd().access(workdir, .{}) catch return .{ .failure = try appendNote(allocator, header, log) };
            }
            const command_line = try std.mem.join(allocator, " ", argv.items);
            const result = exec.runWith(allocator, argv.items, .{ .max_output = 4 * 1024 * 1024, .cwd = workdir }) catch |err| {
                const header = try std.fmt.allocPrint(allocator, "步骤命令无法启动：{s}（{s}）", .{ command_line, @errorName(err) });
                return .{ .failure = try appendNote(allocator, header, log) };
            };
            var entry = std.array_list.Managed(u8).init(allocator);
            try entry.appendSlice("$ ");
            try entry.appendSlice(command_line);
            if (result.stdout.len > 0 or result.stderr.len > 0) {
                try entry.append('\n');
                try entry.appendSlice(result.stdout);
                try entry.appendSlice(result.stderr);
            }
            log = try appendNote(allocator, log, entry.items);
            if (!result.ok()) {
                const header = try std.fmt.allocPrint(allocator, "步骤命令失败（{s}，退出码 {d}）", .{ command_line, result.exit_code });
                return .{ .failure = try appendNote(allocator, header, log) };
            }
        },
    };
    return .{ .output = log };
}

test {
    _ = @import("template.zig");
    _ = @import("firewall.zig");
}

fn appendNote(allocator: std.mem.Allocator, output: []const u8, note: []const u8) ![]const u8 {
    if (note.len == 0) return output;
    if (output.len == 0) return note;
    return std.mem.concat(allocator, u8, &.{ output, "\n", note });
}

const ProjectHealth = struct {
    running: bool = false,
    stopped: bool = false,
};

/// One `ps` call annotates every installed app. A compose app counts as
/// running when it has a running container and none of its containers is
/// stopped or restarting.
pub fn composeHealth(
    allocator: std.mem.Allocator,
    engine: engine_mod.Engine,
    socket: []const u8,
) !std.StringHashMap(ProjectHealth) {
    const result = try engine_mod.run(allocator, engine, socket, &.{
        engine.name,
        "ps",
        "-a",
        "--format",
        // CLI table formatters may expand tabs; use a literal separator.
        if (engine.podman)
            "{{or (index .Labels \"com.docker.compose.project\") (index .Labels \"io.podman.compose.project\")}}|{{.State}}"
        else
            "{{.Label \"com.docker.compose.project\"}}|{{.State}}",
    }, .{ .max_output = 4 * 1024 * 1024 });
    if (!result.ok()) return error.HealthUnavailable;
    return parseComposeHealth(allocator, result.stdout);
}

/// A compose app is running only when every container of its project is up.
pub fn projectRunning(state: ?ProjectHealth) ?bool {
    const value = state orelse return null;
    return value.running and !value.stopped;
}

fn parseComposeHealth(
    allocator: std.mem.Allocator,
    raw: []const u8,
) !std.StringHashMap(ProjectHealth) {
    var health = std.StringHashMap(ProjectHealth).init(allocator);
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOfScalar(u8, line, '|') orelse continue;
        const project = std.mem.trim(u8, line[0..separator], " \r");
        if (project.len == 0) continue;
        const state = std.mem.trim(u8, line[separator + 1 ..], " \r");
        const entry = try health.getOrPut(project);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        if (std.ascii.eqlIgnoreCase(state, "running")) {
            entry.value_ptr.running = true;
        } else {
            entry.value_ptr.stopped = true;
        }
    }
    return health;
}

test "compose health marks partially stopped projects" {
    const raw =
        "hampanel-redis|Running\n" ++
        "hampanel-gitea|running\n" ++
        "hampanel-gitea|exited\n" ++
        "hampanel-minio|exited\n" ++
        "|running\n";
    var health = try parseComposeHealth(std.testing.allocator, raw);
    defer health.deinit();

    try std.testing.expectEqual(true, projectRunning(health.get("hampanel-redis")));
    try std.testing.expectEqual(false, projectRunning(health.get("hampanel-gitea")));
    try std.testing.expect(health.get("hampanel-gitea").?.running);
    try std.testing.expect(health.get("hampanel-gitea").?.stopped);
    try std.testing.expectEqual(false, projectRunning(health.get("hampanel-minio")));
    try std.testing.expectEqual(null, projectRunning(health.get("hampanel-absent")));
}

const legacy_nginx = @embedFile("catalog/nginx-legacy.yml");

pub fn legacyUpgradeAvailable(a: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App) bool {
    if (!std.mem.eql(u8, app.slug, "nginx")) return false;
    const path = composePath(a, data_dir, app) catch return false;
    defer a.free(path);
    const raw = compat.cwd().readFileAlloc(a, path, 16384) catch return false;
    defer a.free(raw);
    const port = legacyPort(raw) catch return false;
    const dir = compat.path.dirname(path) orelse return false;
    verifyLegacyContainer(a, engine, socket, dir, port) catch return false;
    return true;
}

fn legacyPort(raw: []const u8) ![]const u8 {
    const marker = "{{port}}";
    const at = comptime std.mem.indexOf(u8, legacy_nginx, marker).?;
    const suffix = legacy_nginx[at + marker.len ..];
    if (raw.len <= at + suffix.len or !std.mem.startsWith(u8, raw, legacy_nginx[0..at]) or !std.mem.endsWith(u8, raw, suffix)) return error.NotLegacyCatalogLayout;
    const port = raw[at .. raw.len - suffix.len];
    for (port) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidParam;
    if ((std.fmt.parseInt(u16, port, 10) catch return error.InvalidParam) == 0) return error.InvalidParam;
    return port;
}

// Only called by an explicit Store task. Never run down or change the project.
pub fn upgradeNginx(a: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App) !Outcome {
    if (!std.mem.eql(u8, app.slug, "nginx")) return error.InvalidParams;
    const argv = try composeArgs(a, engine, socket, data_dir, app, &.{ "up", "-d" });
    const path = try composePath(a, data_dir, app);
    const dir = compat.path.dirname(path).?;
    const backup = try compat.path.join(a, &.{ dir, "compose.pre-upgrade.yml" });
    const old = try compat.cwd().readFileAlloc(a, path, 16384);
    const port = try legacyPort(old);
    const updated = try template.replaceAll(a, app.compose, "{{port}}", port);
    // Never adopt a same-name project from another checkout or replace a
    // drifted mount / port, even if the manifest still matches the catalog.
    try verifyLegacyContainer(a, engine, socket, dir, port);
    // Exclusive files: refuse to overwrite backups or load pre-existing site snippets.
    try writeNew(backup, old, 0o600);
    errdefer compat.deleteFileAbsolute(backup) catch {};
    const sites = try compat.path.join(a, &.{ dir, "sites-conf" });
    try compat.makeDirAbsolute(sites, 0o755);
    errdefer std.Io.Dir.cwd().deleteDir(compat.io(), sites) catch {};
    const snippet = try compat.path.join(a, &.{ dir, "sites-include.conf" });
    try writeNew(snippet, "include /etc/nginx/hampanel/*.conf;\n", 0o644);
    errdefer compat.deleteFileAbsolute(snippet) catch {};
    const stage = try compat.path.join(a, &.{ dir, "compose.upgrading.yml" });
    try writeNew(stage, updated, 0o600);
    defer compat.deleteFileAbsolute(stage) catch {};
    try compat.renameAbsolute(stage, path);
    try @import("../runtime/site_nginx_container.zig").prepare(a, data_dir);
    // Once Compose has started, a provider failure can mean a partial apply.
    // Keep both manifests and mounts for explicit recovery; don't auto-recreate again.
    var result = engine_mod.run(a, engine, socket, argv, .{ .max_output = 4 * 1024 * 1024 }) catch return .{ .ok = false, .output = "Compose failed; review compose.yml and compose.pre-upgrade.yml" };
    if (!result.ok()) return .{ .ok = false, .output = textOf(result) };
    _ = @import("../runtime/site_nginx.zig").resolveContainer(a, data_dir, socket) catch return .{ .ok = false, .output = "Updated mounts not verified; review compose.yml and compose.pre-upgrade.yml" };
    var values = std.StringHashMap([]const u8).init(a);
    try values.put("port", port);
    const note = firewall.reconcile(a, app, &values, updated) catch "防火墙：同步失败";
    return .{ .ok = true, .output = try appendNote(a, textOf(result), note) };
}

fn verifyLegacyContainer(a: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, dir: []const u8, port: []const u8) !void {
    const lookup = try engine_mod.run(a, engine, socket, &.{ engine.name, "ps", "-a", "--no-trunc", "--filter", "label=com.docker.compose.project=hampanel-nginx", "--format", "{{.ID}}" }, .{});
    const id = std.mem.trim(u8, lookup.stdout, " \t\r\n");
    if (!lookup.ok() or id.len != 64) return error.LegacyContainerMismatch;
    for (id) |ch| if (!std.ascii.isHex(ch)) return error.LegacyContainerMismatch;
    const format = "{{index .Config.Labels \"com.docker.compose.project.working_dir\"}}\n{{index .Config.Labels \"com.docker.compose.service\"}}\n{{.Config.Image}}\n{{.HostConfig.Privileged}}\n{{range .Mounts}}{{.Type}} {{.Name}} {{.Destination}} {{.RW}}\n{{end}}{{range $p, $bindings := .HostConfig.PortBindings}}{{range $bindings}}{{$p}} {{.HostIp}} {{.HostPort}}\n{{end}}{{end}}";
    const inspected = try engine_mod.run(a, engine, socket, &.{ engine.name, "inspect", "--format", format, id }, .{});
    if (!inspected.ok() or !legacyRuntime(inspected.stdout, dir, port)) return error.LegacyContainerMismatch;
}

fn legacyRuntime(raw: []const u8, dir: []const u8, port: []const u8) bool {
    var lines = std.mem.tokenizeAny(u8, raw, "\r\n");
    for ([_][]const u8{ dir, "web", "docker.io/library/nginx:1.27-alpine", "false", "volume hampanel-nginx_html /usr/share/nginx/html true" }) |expected| {
        if (!std.mem.eql(u8, lines.next() orelse return false, expected)) return false;
    }
    const binding = lines.next() orelse return false;
    const prefix = "80/tcp  "; // no host-IP override
    return std.mem.startsWith(u8, binding, prefix) and std.mem.eql(u8, binding[prefix.len..], port) and lines.next() == null;
}

test "legacy runtime must match the project directory, volume and published binding" {
    const layout = "/apps/nginx\nweb\ndocker.io/library/nginx:1.27-alpine\nfalse\nvolume hampanel-nginx_html /usr/share/nginx/html true\n80/tcp  49101\n";
    try std.testing.expect(legacyRuntime(layout, "/apps/nginx", "49101"));
    try std.testing.expect(!legacyRuntime(layout, "/other/nginx", "49101"));
    try std.testing.expect(!legacyRuntime(layout, "/apps/nginx", "8080"));
    try std.testing.expect(!legacyRuntime(layout ++ "80/tcp 127.0.0.1 8080", "/apps/nginx", "49101"));
}

fn writeNew(path: []const u8, data: []const u8, mode: compat.File.Mode) !void {
    var f = try compat.createFileAbsolute(path, .{ .exclusive = true, .mode = mode });
    errdefer compat.deleteFileAbsolute(path) catch {};
    defer f.close();
    try f.writeAll(data);
}

test "nginx upgrade accepts only the exact legacy layout and preserves published port" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = try template.replaceAll(a, legacy_nginx, "{{port}}", "49101");
    try std.testing.expectEqualStrings("49101", try legacyPort(old));
    const updated = try template.replaceAll(a, catalog.find("nginx").?.compose, "{{port}}", "49101");
    try std.testing.expectError(error.NotLegacyCatalogLayout, legacyPort(updated));
    try std.testing.expectError(error.NotLegacyCatalogLayout, legacyPort(try template.replaceAll(a, old, "html:", "custom:")));
    try std.testing.expectError(error.InvalidParam, legacyPort(try template.replaceAll(a, old, "49101", "65536")));
}

pub fn start(allocator: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App) !Outcome {
    const argv = try composeArgs(allocator, engine, socket, data_dir, app, &.{"start"});
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 2 * 1024 * 1024 }) catch return error.ComposeUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

pub fn stop(allocator: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App) !Outcome {
    const argv = try composeArgs(allocator, engine, socket, data_dir, app, &.{"stop"});
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 2 * 1024 * 1024 }) catch return error.ComposeUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

pub fn logs(allocator: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App, lines: usize) !Outcome {
    const tail = try std.fmt.allocPrint(allocator, "{d}", .{lines});
    const argv = try composeArgs(allocator, engine, socket, data_dir, app, &.{ "logs", "--tail", tail });
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 4 * 1024 * 1024 }) catch return error.ComposeUnavailable;
    return .{
        .ok = result.ok(),
        .output = try std.mem.concat(allocator, u8, &.{ result.stdout, result.stderr }),
    };
}

pub fn remove(allocator: std.mem.Allocator, engine: engine_mod.Engine, socket: []const u8, data_dir: []const u8, app: *const catalog.App, volumes: bool) !Outcome {
    const extra: []const []const u8 = if (volumes) &.{ "down", "-v" } else &.{"down"};
    const argv = composeArgs(allocator, engine, socket, data_dir, app, extra) catch |err| {
        if (err == error.ComposeUnavailable or err == error.NotInstalled) {
            cleanupComposeFiles(allocator, data_dir, app);
            const note = firewall.release(allocator, app.slug) catch "";
            return .{
                .ok = true,
                .output = try appendNote(allocator, "compose provider unavailable; removed the managed compose file", note),
            };
        }
        return err;
    };
    var result = engine_mod.run(allocator, engine, socket, argv, .{ .max_output = 2 * 1024 * 1024 }) catch |err| {
        if (err == error.ComposeUnavailable) {
            // A provider may disappear between install checks. The managed
            // file is the only durable state for the app, so clean it up.
            cleanupComposeFiles(allocator, data_dir, app);
            const note = firewall.release(allocator, app.slug) catch "";
            return .{
                .ok = true,
                .output = try appendNote(allocator, "compose provider unavailable; removed the managed compose file", note),
            };
        }
        return err;
    };
    const ok = result.ok();
    var output = textOf(result);

    if (ok) {
        const note = firewall.release(allocator, app.slug) catch "";
        output = try appendNote(allocator, output, note);
        cleanupComposeFiles(allocator, data_dir, app);
    }
    return .{ .ok = ok, .output = output };
}

fn validateValue(param: catalog.Param, value: []const u8) !void {
    if (value.len == 0 or value.len > 128) return error.InvalidParam;
    switch (param.kind) {
        .port => {
            const port = std.fmt.parseInt(u16, value, 10) catch return error.InvalidParam;
            if (port == 0) return error.InvalidParam;
        },
        .text, .password => {
            for (value) |ch| {
                if (safeValueChar(ch)) continue;
                return error.InvalidParam;
            }
        },
    }
}

fn safeValueChar(ch: u8) bool {
    if (std.ascii.isAlphanumeric(ch)) return true;
    return std.mem.indexOfScalar(u8, "-_.~!@#%^&*+=:@,/", ch) != null;
}

test "store values allow CIDR and URL paths but reject YAML breakers" {
    const value: catalog.Param = .{ .key = "value", .label = "value" };
    try validateValue(value, "0.0.0.0/0");
    try validateValue(value, "https://panel.example.com:8443/admin");
    try std.testing.expectError(error.InvalidParam, validateValue(value, "a\"b"));
    try std.testing.expectError(error.InvalidParam, validateValue(value, "a\nb"));
    try std.testing.expectError(error.InvalidParam, validateValue(value, "a\\b"));
}

fn randomPassword(allocator: std.mem.Allocator) ![]const u8 {
    var raw: [16]u8 = undefined;
    compat.randomBytes(&raw);
    return std.fmt.allocPrint(allocator, "{s}", .{std.fmt.bytesToHex(raw, .lower)});
}

fn textOf(result: exec.Result) []const u8 {
    if (result.stderr.len > 0) return result.stderr;
    return result.stdout;
}

// Compose providers split their report across both streams: container state
// and names go to stdout, while podman-compose logs every command (including
// the harmless `volume inspect` miss that precedes `volume create`) to stderr.
// Both streams are needed to tell whether a deployment actually came up.
fn composeOutput(allocator: std.mem.Allocator, result: exec.Result, project: []const u8) ![]const u8 {
    const separator: []const u8 = if (result.stdout.len > 0 and result.stdout[result.stdout.len - 1] != '\n') "\n" else "";
    const raw = try std.mem.concat(allocator, u8, &.{ result.stdout, separator, result.stderr });
    defer allocator.free(raw);
    var out = std.array_list.Managed(u8).init(allocator);
    var wrote = false;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |line| {
        if (volumeProbeNoise(line, project)) continue;
        if (wrote) try out.append('\n');
        try out.appendSlice(line);
        wrote = true;
    }
    return out.toOwnedSlice();
}

// podman-compose probes named volumes with `volume inspect` before creating
// them, so a missing volume prints `Error: ... no such volume <project>_<name>`
// on a successful deploy. Never hide failures for other volumes.
fn volumeProbeNoise(line: []const u8, project: []const u8) bool {
    const trimmed = std.mem.trim(u8, line, " \t\r");
    return std.mem.startsWith(u8, trimmed, "Error:") and
        std.mem.indexOf(u8, trimmed, "no such volume") != null and
        std.mem.indexOf(u8, trimmed, project) != null;
}

test "compose output keeps both streams and drops volume probe noise" {
    const allocator = std.testing.allocator;
    const stdout = try allocator.dupe(u8, "container-id\n");
    defer allocator.free(stdout);
    const stderr = try allocator.dupe(u8, "podman volume inspect hampanel-nginx_html || podman volume create hampanel-nginx_html\n" ++
        "Error: inspecting object: no such volume hampanel-nginx_html\n" ++
        "Error: no such volume hampanel-nginx_html\n" ++
        "exit code: 0\n");
    defer allocator.free(stderr);
    const output = try composeOutput(
        allocator,
        .{ .stdout = stdout, .stderr = stderr, .exit_code = 0 },
        "hampanel-nginx",
    );
    defer allocator.free(output);
    try std.testing.expectEqualStrings(
        "container-id\npodman volume inspect hampanel-nginx_html || podman volume create hampanel-nginx_html\nexit code: 0\n",
        output,
    );
}

test "compose output never hides failures for unrelated volumes" {
    const allocator = std.testing.allocator;
    const stdout = try allocator.dupe(u8, "");
    defer allocator.free(stdout);
    const stderr = try allocator.dupe(u8, "Error: no such volume external-data\n");
    defer allocator.free(stderr);
    const output = try composeOutput(
        allocator,
        .{ .stdout = stdout, .stderr = stderr, .exit_code = 1 },
        "hampanel-nginx",
    );
    defer allocator.free(output);
    try std.testing.expectEqualStrings("Error: no such volume external-data\n", output);
}

test "steps create files and run commands inside the app directory" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    defer allocator.free(dir);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const params = [_]catalog.Param{.{ .key = "name", .label = "name", .default = "world" }};
    const argv = [_][]const u8{ "sh", "-c", "pwd -P > cwd.txt && cat hello.txt > ../out.txt" };
    const steps = [_]catalog.Step{
        .{ .mkdir = "sub" },
        .{ .write_file = .{ .path = "sub/hello.txt", .content = "hi {{name}}" } },
        .{ .run = .{ .argv = &argv, .dir = "sub" } },
    };
    const app = catalog.App{
        .slug = "steps",
        .name = "Steps",
        .description = "",
        .category = "",
        .icon = "",
        .compose = "",
        .params = &params,
        .steps = &steps,
    };
    var values = std.StringHashMap([]const u8).init(a);
    try values.put("name", "world");

    const result = try runSteps(a, dir, &app, &values);
    try std.testing.expect(result.failure == null);
    try std.testing.expect(std.mem.indexOf(u8, result.output, "$ sh -c") != null);

    const out_path = try compat.path.join(allocator, &.{ dir, "out.txt" });
    defer allocator.free(out_path);
    const out = try compat.cwd().readFileAlloc(allocator, out_path, 1024);
    defer allocator.free(out);
    try std.testing.expectEqualStrings("hi world", out);

    const cwd_path = try compat.path.join(allocator, &.{ dir, "sub", "cwd.txt" });
    defer allocator.free(cwd_path);
    const cwd_raw = try compat.cwd().readFileAlloc(allocator, cwd_path, 4096);
    defer allocator.free(cwd_raw);
    const expected_cwd = try compat.path.join(allocator, &.{ dir, "sub" });
    defer allocator.free(expected_cwd);
    try std.testing.expectEqualStrings(expected_cwd, std.mem.trim(u8, cwd_raw, " \t\r\n"));
}

test "failing run step reports exit code and captured output" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);
    defer allocator.free(dir);

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const no_params = [_]catalog.Param{};
    const argv = [_][]const u8{ "sh", "-c", "echo boom >&2; exit 3" };
    const steps = [_]catalog.Step{.{ .run = .{ .argv = &argv } }};
    const app = catalog.App{
        .slug = "steps",
        .name = "Steps",
        .description = "",
        .category = "",
        .icon = "",
        .compose = "",
        .params = &no_params,
        .steps = &steps,
    };
    var values = std.StringHashMap([]const u8).init(a);

    const result = try runSteps(a, dir, &app, &values);
    const failure = result.failure orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.indexOf(u8, failure, "退出码 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, failure, "boom") != null);
}
