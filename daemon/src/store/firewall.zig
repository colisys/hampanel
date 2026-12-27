const std = @import("std");
const platform = @import("../platform/mod.zig");
const template = @import("template.zig");

pub fn tagFor(allocator: std.mem.Allocator, slug: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "hampanel-app-{s}", .{slug});
}

/// Syncs the firewall with the ports a rendered Compose template publishes.
/// Existing administrator rules keep precedence; only ports without any rule
/// are opened and tagged with the app so uninstall can take them back.
/// Firewall problems are reported in the returned note instead of failing the
/// deployment itself.
pub fn reconcile(allocator: std.mem.Allocator, slug: []const u8, compose: []const u8) ![]const u8 {
    const ports = template.parsePublishedPorts(allocator, compose) catch |err| {
        return std.fmt.allocPrint(allocator, "防火墙：模板端口解析失败（{s}），未自动放行", .{@errorName(err)});
    };
    const tag = try tagFor(allocator, slug);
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
