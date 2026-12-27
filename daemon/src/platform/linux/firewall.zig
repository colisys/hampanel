const std = @import("std");
const exec = @import("shared").exec;
const validate = @import("shared").validate;

pub const Rule = struct {
    id: []const u8,
    to: []const u8,
    action: []const u8,
    from: []const u8,
    raw: []const u8,
};

pub const Status = struct {
    available: bool,
    active: bool,
    rules: []const Rule,
    output: []const u8,
};

pub const Outcome = struct {
    ok: bool,
    output: []const u8,
};

pub fn status(allocator: std.mem.Allocator) !Status {
    const result = exec.run(allocator, &.{ "ufw", "status", "numbered" }, 1024 * 1024) catch {
        return .{ .available = false, .active = false, .rules = &.{}, .output = "ufw not installed" };
    };

    if (!result.ok()) {
        return .{ .available = false, .active = false, .rules = &.{}, .output = textOf(result) };
    }

    const active = std.mem.indexOf(u8, result.stdout, "Status: active") != null;
    var rules = std.array_list.Managed(Rule).init(allocator);

    var lines = std.mem.splitScalar(u8, result.stdout, '\n');
    while (lines.next()) |raw_line| {
        var line = std.mem.trim(u8, raw_line, " \t\r");
        if (!std.mem.startsWith(u8, line, "[")) continue;
        const close = std.mem.indexOfScalar(u8, line, ']') orelse continue;
        const number = std.fmt.parseInt(u32, std.mem.trim(u8, line[1..close], " "), 10) catch continue;
        line = std.mem.trimStart(u8, line[close + 1 ..], " ");
        if (line.len == 0) continue;

        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        const to = tokens.next() orelse continue;
        var action: []const u8 = "";
        var from: []const u8 = "";
        while (tokens.next()) |token| {
            if (action.len == 0 and (std.mem.eql(u8, token, "ALLOW") or
                std.mem.eql(u8, token, "DENY") or
                std.mem.eql(u8, token, "REJECT") or
                std.mem.eql(u8, token, "LIMIT")))
            {
                action = token;
                continue;
            }
            if (action.len > 0 and std.mem.eql(u8, token, "IN")) continue;
            if (action.len > 0 and from.len == 0) {
                from = token;
                break;
            }
        }
        if (from.len == 0) from = "Anywhere";

        try rules.append(.{
            .id = try std.fmt.allocPrint(allocator, "{d}", .{number}),
            .to = to,
            .action = action,
            .from = from,
            .raw = line,
        });
    }

    return .{
        .available = true,
        .active = active,
        .rules = rules.items,
        .output = result.stdout,
    };
}

pub fn add(
    allocator: std.mem.Allocator,
    action: []const u8,
    port: []const u8,
    from: []const u8,
    comment: []const u8,
) !Outcome {
    var argv = std.array_list.Managed([]const u8).init(allocator);
    try argv.append("ufw");
    try argv.append(action);

    if (from.len > 0) {
        try argv.append("from");
        try argv.append(from);
        try argv.append("to");
        try argv.append("any");
        try argv.append("port");

        var parts = std.mem.splitScalar(u8, port, '/');
        try argv.append(parts.next().?);
        if (parts.next()) |proto| {
            try argv.append("proto");
            try argv.append(proto);
        }
    } else {
        try argv.append(port);
    }
    if (comment.len > 0) {
        try argv.append("comment");
        try argv.append(comment);
    }

    const result = exec.run(allocator, argv.items, 1024 * 1024) catch
        return error.UfwUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

pub fn remove(allocator: std.mem.Allocator, id: []const u8) !Outcome {
    const number = std.fmt.parseInt(u32, id, 10) catch return error.InvalidRuleId;
    if (number == 0 or number > 100000) return error.InvalidRuleId;
    const number_raw = try std.fmt.allocPrint(allocator, "{d}", .{number});

    const result = exec.run(allocator, &.{ "ufw", "--force", "delete", number_raw }, 1024 * 1024) catch
        return error.UfwUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

/// Adds an inbound allow rule tagged with a comment. An existing rule that
/// already targets the port is left untouched so the app never widens or
/// clobbers a restriction the administrator set up by hand.
pub fn allowTagged(allocator: std.mem.Allocator, port: []const u8, tag: []const u8) !Outcome {
    if (!validate.isPortSpec(port) or tag.len == 0) return error.InvalidRule;
    const current = try status(allocator);
    if (!current.available) return error.UfwUnavailable;
    if (coversPort(current.rules, port)) return .{ .ok = true, .output = "already allowed" };
    return add(allocator, "allow", port, "", tag);
}

/// Removes one tagged allow rule. A missing rule counts as success so
/// cleanup stays idempotent after manual edits in the firewall page.
pub fn removeTagged(allocator: std.mem.Allocator, port: []const u8, tag: []const u8) !Outcome {
    if (!validate.isPortSpec(port)) return error.InvalidRule;
    var argv = std.array_list.Managed([]const u8).init(allocator);
    try argv.appendSlice(&.{ "ufw", "--force", "delete", "allow", port });
    if (tag.len > 0) try argv.appendSlice(&.{ "comment", tag });
    const result = exec.run(allocator, argv.items, 1024 * 1024) catch return error.UfwUnavailable;
    const missing = contains(result, "Could not delete non-existent rule");
    return .{ .ok = result.ok() or missing, .output = textOf(result) };
}

/// Deletes every rule carrying the app tag, including rules left behind by
/// an earlier template version. Used when an app is uninstalled.
pub fn removeTag(allocator: std.mem.Allocator, tag: []const u8) !Outcome {
    if (tag.len == 0 or tag.len > 128 or std.mem.indexOfScalar(u8, tag, '\'') != null) return error.InvalidRule;
    const result = exec.run(allocator, &.{ "ufw", "show", "added" }, 1024 * 1024) catch return error.UfwUnavailable;
    if (!result.ok()) return .{ .ok = false, .output = textOf(result) };

    var ok = true;
    var output = std.array_list.Managed(u8).init(allocator);
    var lines = std.mem.splitScalar(u8, result.stdout, '\n');
    while (lines.next()) |line| {
        const port = taggedRulePort(line, tag) orelse continue;
        const outcome = removeTagged(allocator, port, tag) catch |err| {
            ok = false;
            try appendLine(&output, @errorName(err));
            continue;
        };
        if (!outcome.ok) ok = false;
        if (outcome.output.len > 0) try appendLine(&output, outcome.output);
    }
    return .{ .ok = ok, .output = try output.toOwnedSlice() };
}

fn appendLine(list: *std.array_list.Managed(u8), line: []const u8) !void {
    if (list.items.len > 0) try list.append('\n');
    try list.appendSlice(line);
}

fn contains(result: exec.Result, needle: []const u8) bool {
    return std.mem.indexOf(u8, result.stdout, needle) != null or
        std.mem.indexOf(u8, result.stderr, needle) != null;
}

/// `ufw show added` prints one `ufw <action> <port> comment '<tag>'` command
/// per stored rule. Only short-syntax allow rules created for apps match.
fn taggedRulePort(line_raw: []const u8, tag: []const u8) ?[]const u8 {
    const line = std.mem.trim(u8, line_raw, " \t\r");
    if (!std.mem.startsWith(u8, line, "ufw ")) return null;
    if (!hasComment(line, tag)) return null;
    var tokens = std.mem.tokenizeAny(u8, line, " \t");
    _ = tokens.next() orelse return null;
    const action = tokens.next() orelse return null;
    if (!std.mem.eql(u8, action, "allow")) return null;
    const port = tokens.next() orelse return null;
    if (!validate.isPortSpec(port)) return null;
    return port;
}

fn hasComment(line: []const u8, tag: []const u8) bool {
    const marker = "comment '";
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, line, cursor, marker)) |index| {
        const rest = line[index + marker.len ..];
        if (std.mem.startsWith(u8, rest, tag) and rest.len > tag.len and rest[tag.len] == '\'') return true;
        cursor = index + marker.len;
    }
    return false;
}

/// Whether an existing rule already covers the requested port. Any explicit
/// rule (allow, limit or deny) keeps precedence over automatic opening.
fn coversPort(rules: []const Rule, port: []const u8) bool {
    var parts = std.mem.splitScalar(u8, port, '/');
    const number = parts.next() orelse return false;
    const proto = parts.next();
    for (rules) |rule| {
        if (rule.action.len == 0) continue;
        if (ruleTargets(rule.to, number, proto)) return true;
    }
    return false;
}

fn ruleTargets(to_raw: []const u8, number: []const u8, proto: ?[]const u8) bool {
    const to = std.mem.trim(u8, to_raw, " \t");
    if (to.len == 0) return false;
    var parts = std.mem.splitScalar(u8, to, '/');
    const ports = parts.next() orelse return false;
    if (parts.next()) |rule_proto| {
        if (proto) |wanted| {
            if (!std.ascii.eqlIgnoreCase(rule_proto, wanted)) return false;
        }
    }
    var ranges = std.mem.splitScalar(u8, ports, ',');
    const wanted_number = std.fmt.parseInt(u16, number, 10) catch return false;
    while (ranges.next()) |range| {
        if (std.mem.indexOfScalar(u8, range, ':')) |colon| {
            const start = std.fmt.parseInt(u16, range[0..colon], 10) catch continue;
            const end = std.fmt.parseInt(u16, range[colon + 1 ..], 10) catch continue;
            if (wanted_number >= start and wanted_number <= end) return true;
        } else if (std.mem.eql(u8, range, number)) {
            return true;
        }
    }
    return false;
}

test "tagged rule parsing only matches the app comment" {
    const line = "ufw allow 21116/tcp comment 'hampanel-app-nndesk'";
    try std.testing.expectEqualStrings("21116/tcp", taggedRulePort(line, "hampanel-app-nndesk").?);
    try std.testing.expect(taggedRulePort(line, "hampanel-app-nndesk-extra") == null);
    try std.testing.expect(taggedRulePort("ufw deny 21116/tcp comment 'hampanel-app-nndesk'", "hampanel-app-nndesk") == null);
    try std.testing.expect(taggedRulePort("ufw allow 22/tcp comment 'OpenSSH'", "hampanel-app-nndesk") == null);
}

test "existing rules cover matching ports regardless of action" {
    const rules = [_]Rule{
        .{ .id = "1", .to = "22/tcp", .action = "ALLOW", .from = "Anywhere", .raw = "" },
        .{ .id = "2", .to = "3306", .action = "LIMIT", .from = "Anywhere", .raw = "" },
        .{ .id = "3", .to = "8000:8010/udp", .action = "DENY", .from = "Anywhere", .raw = "" },
    };
    try std.testing.expect(coversPort(&rules, "22/tcp"));
    try std.testing.expect(coversPort(&rules, "3306/tcp"));
    try std.testing.expect(coversPort(&rules, "3306/udp"));
    try std.testing.expect(coversPort(&rules, "8005/udp"));
    try std.testing.expect(!coversPort(&rules, "8005/tcp"));
    try std.testing.expect(!coversPort(&rules, "8080/tcp"));
}

/// Denies everything from one address. Used by scan sensing and brute-force
/// containment; IPv4 and IPv6 both go through the same `ufw` invocation because
/// ufw already routes v6 to ufw6 when IPV6=yes.
pub fn denySource(allocator: std.mem.Allocator, source: []const u8) !Outcome {
    if (!validSource(source)) return error.InvalidSource;
    // `ufw insert` rejects IPv6 targets ("invalid position"), so v6 rules are
    // appended; v4 keeps the insert so a new ban outranks existing allows.
    const is_v6 = std.mem.indexOfScalar(u8, source, ':') != null;
    const argv: []const []const u8 = if (is_v6)
        &.{ "ufw", "deny", "from", source }
    else
        &.{ "ufw", "insert", "1", "deny", "from", source };
    const result = exec.run(allocator, argv, 1024 * 1024) catch
        return error.UfwUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

pub fn allowSource(allocator: std.mem.Allocator, source: []const u8) !Outcome {
    if (!validSource(source)) return error.InvalidSource;
    const result = exec.run(allocator, &.{ "ufw", "--force", "delete", "deny", "from", source }, 1024 * 1024) catch
        return error.UfwUnavailable;
    return .{ .ok = result.ok(), .output = textOf(result) };
}

/// Only literal addresses reach ufw: a hostname or a half-built string would be
/// interpreted by ufw as something else entirely.
fn validSource(source: []const u8) bool {
    if (source.len == 0 or source.len > 45) return false;
    _ = std.Io.net.IpAddress.parse(source, 0) catch return false;
    return true;
}

fn textOf(result: exec.Result) []const u8 {
    if (result.stderr.len > 0) return result.stderr;
    return result.stdout;
}
