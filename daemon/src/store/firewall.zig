const std = @import("std");
const catalog = @import("catalog.zig");
const platform = @import("../platform/mod.zig");
const template = @import("template.zig");

pub fn tagFor(allocator: std.mem.Allocator, slug: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "hampanel-app-{s}", .{slug});
}

/// Host ports that should be open for an installed app: Compose `ports:`
/// mappings plus explicit declarations for services not published through
/// Compose (such as host-network containers), deduplicated in order.
pub fn desiredPorts(
    allocator: std.mem.Allocator,
    app: *const catalog.App,
    values: *const std.StringHashMap([]const u8),
    compose: []const u8,
) ![]template.Port {
    const parsed = try template.parsePublishedPorts(allocator, compose);
    var ports = std.array_list.Managed(template.Port).init(allocator);
    var seen = std.AutoHashMap(u32, void).init(allocator);
    defer seen.deinit();
    for (parsed) |port| try appendUnique(&ports, &seen, port);
    for (app.firewall_ports) |extra| {
        const raw = try template.render(allocator, extra.port, app.params, values);
        const number = std.fmt.parseInt(u16, raw, 10) catch return error.InvalidFirewallPort;
        if (number == 0) return error.InvalidFirewallPort;
        try appendUnique(&ports, &seen, .{ .number = number, .protocol = extra.protocol });
    }
    return ports.toOwnedSlice();
}

fn appendUnique(
    ports: *std.array_list.Managed(template.Port),
    seen: *std.AutoHashMap(u32, void),
    port: template.Port,
) !void {
    const key = (@as(u32, port.number) << 1) | @as(u32, @intFromEnum(port.protocol));
    const entry = try seen.getOrPut(key);
    if (!entry.found_existing) try ports.append(port);
}

/// Syncs the firewall with the ports a rendered Compose template publishes
/// and the app declares explicitly. Existing administrator rules keep
/// precedence; only ports without any rule are opened and tagged with the app
/// so uninstall can take them back. Firewall problems are reported in the
/// returned note instead of failing the deployment itself.
pub fn reconcile(
    allocator: std.mem.Allocator,
    app: *const catalog.App,
    values: *const std.StringHashMap([]const u8),
    compose: []const u8,
) ![]const u8 {
    const ports = desiredPorts(allocator, app, values, compose) catch |err| {
        return std.fmt.allocPrint(allocator, "防火墙：模板端口解析失败（{s}），未自动放行", .{@errorName(err)});
    };
    const tag = try tagFor(allocator, app.slug);
    if (ports.len == 0) {
        _ = platform.firewall.removeTag(allocator, tag) catch {};
        return "";
    }

    const status = platform.firewall.status(allocator) catch |err| {
        return std.fmt.allocPrint(allocator, "防火墙：读取状态失败（{s}），未自动放行端口", .{@errorName(err)});
    };
    if (!status.available) return "防火墙：未检测到受支持的防火墙，未自动放行端口";

    _ = platform.firewall.removeTag(allocator, tag) catch {};

    var opened = std.array_list.Managed([]const u8).init(allocator);
    var failed = std.array_list.Managed([]const u8).init(allocator);
    for (ports) |port| {
        const spec = try std.fmt.allocPrint(allocator, "{d}/{s}", .{ port.number, port.protocol.name() });
        const outcome = platform.firewall.allowTagged(allocator, spec, tag) catch |err| {
            try failed.append(try std.fmt.allocPrint(allocator, "{s}（{s}）", .{ spec, @errorName(err) }));
            continue;
        };
        if (outcome.ok) {
            try opened.append(spec);
        } else {
            try failed.append(spec);
        }
    }

    const opened_text = try std.mem.join(allocator, "、", opened.items);
    const failed_text = try std.mem.join(allocator, "、", failed.items);
    if (failed.items.len == 0) return std.fmt.allocPrint(allocator, "防火墙：已放行 {s}", .{opened_text});
    if (opened.items.len == 0) return std.fmt.allocPrint(allocator, "防火墙：端口放行失败 {s}", .{failed_text});
    return std.fmt.allocPrint(allocator, "防火墙：已放行 {s}；放行失败 {s}", .{ opened_text, failed_text });
}

/// Removes every tagged rule owned by the app. Called after uninstall and
/// safe to run when the app never opened anything.
pub fn release(allocator: std.mem.Allocator, slug: []const u8) ![]const u8 {
    const tag = try tagFor(allocator, slug);
    const outcome = platform.firewall.removeTag(allocator, tag) catch return "";
    if (!outcome.ok) return "防火墙：端口规则清理失败";
    return "防火墙：已收回应用端口规则";
}

test "firewall ports merge compose mappings and explicit declarations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const params = [_]catalog.Param{
        .{ .key = "port", .label = "port", .kind = .port, .default = "8080" },
        .{ .key = "peer_port", .label = "peer", .kind = .port, .default = "11010" },
    };
    const extras = [_]catalog.FirewallPort{
        .{ .port = "{{peer_port}}", .protocol = .udp },
        .{ .port = "8080" },
    };
    const app = catalog.App{
        .slug = "test",
        .name = "Test",
        .description = "",
        .category = "",
        .icon = "",
        .compose = "",
        .params = &params,
        .firewall_ports = &extras,
    };
    var values = std.StringHashMap([]const u8).init(allocator);
    try values.put("port", "8080");
    try values.put("peer_port", "11010");
    const compose = "services:\n  web:\n    ports:\n      - \"8080:80\"\n";
    const ports = try desiredPorts(allocator, &app, &values, compose);
    try std.testing.expectEqual(@as(usize, 2), ports.len);
    try std.testing.expectEqual(template.Port{ .number = 8080, .protocol = .tcp }, ports[0]);
    try std.testing.expectEqual(template.Port{ .number = 11010, .protocol = .udp }, ports[1]);
}

test "explicit firewall ports must render to a valid port" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const params = [_]catalog.Param{
        .{ .key = "peer_port", .label = "peer", .kind = .port, .default = "11010" },
    };
    const extras = [_]catalog.FirewallPort{
        .{ .port = "{{peer_port}}" },
    };
    const app = catalog.App{
        .slug = "test",
        .name = "Test",
        .description = "",
        .category = "",
        .icon = "",
        .compose = "",
        .params = &params,
        .firewall_ports = &extras,
    };
    var values = std.StringHashMap([]const u8).init(allocator);
    try values.put("peer_port", "70000");
    try std.testing.expectError(error.InvalidFirewallPort, desiredPorts(allocator, &app, &values, ""));
}
