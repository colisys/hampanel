const std = @import("std");
const catalog = @import("catalog.zig");

pub const Protocol = enum {
    tcp,
    udp,

    pub fn name(self: Protocol) []const u8 {
        return switch (self) {
            .tcp => "tcp",
            .udp => "udp",
        };
    }

    pub fn parse(raw: []const u8) ?Protocol {
        if (std.ascii.eqlIgnoreCase(raw, "tcp")) return .tcp;
        if (std.ascii.eqlIgnoreCase(raw, "udp")) return .udp;
        return null;
    }
};

pub const Port = struct {
    number: u16,
    protocol: Protocol = .tcp,
};

pub const ParseError = error{
    UnsupportedPortSyntax,
    InvalidPort,
    UnsupportedProtocol,
    OutOfMemory,
};

pub fn render(
    allocator: std.mem.Allocator,
    source: []const u8,
    params: []const catalog.Param,
    values: *const std.StringHashMap([]const u8),
) ![]u8 {
    var output = try allocator.dupe(u8, source);
    for (params) |param| {
        const value = values.get(param.key) orelse return error.MissingParam;
        const needle = try std.fmt.allocPrint(allocator, "{{{{{s}}}}}", .{param.key});
        output = try replaceAll(allocator, output, needle, value);
    }
    if (std.mem.indexOf(u8, output, "{{") != null) return error.TemplateError;
    return output;
}

pub fn replaceAll(allocator: std.mem.Allocator, input: []const u8, needle: []const u8, replacement: []const u8) ![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, input, cursor, needle)) |index| {
        try out.appendSlice(input[cursor..index]);
        try out.appendSlice(replacement);
        cursor = index + needle.len;
    }
    try out.appendSlice(input[cursor..]);
    return out.toOwnedSlice();
}

/// Extracts the host ports a rendered Compose template publishes to the
/// network. Bindings limited to loopback stay closed on purpose; they are the
/// template's way of saying the service is only reachable from this host.
/// Container-only entries (random host ports) and mapping-style syntax are
/// rejected so the catalog cannot silently lose firewall coverage.
pub fn parsePublishedPorts(allocator: std.mem.Allocator, compose: []const u8) ParseError![]Port {
    var ports = std.array_list.Managed(Port).init(allocator);
    var seen = std.AutoHashMap(u32, void).init(allocator);
    defer seen.deinit();

    var in_ports = false;
    var ports_indent: usize = 0;
    var lines = std.mem.splitScalar(u8, compose, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const trimmed = std.mem.trim(u8, line, " \t");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        const indent = indentation(line);
        if (in_ports and indent <= ports_indent) in_ports = false;

        if (!in_ports) {
            if (!std.mem.startsWith(u8, trimmed, "ports:")) continue;
            const after = trimmed["ports:".len..];
            if (after.len > 0 and after[0] != ' ' and after[0] != '\t') continue;
            const rest = std.mem.trim(u8, stripComment(after), " \t");
            if (rest.len == 0) {
                in_ports = true;
                ports_indent = indent;
            } else {
                try parseInlineList(&ports, &seen, rest);
            }
            continue;
        }

        if (trimmed[0] != '-') return error.UnsupportedPortSyntax;
        const item_raw = std.mem.trim(u8, trimmed[1..], " \t");
        if (item_raw.len == 0) continue;
        const item = unquote(std.mem.trim(u8, stripComment(item_raw), " \t"));
        if (item.len == 0) continue;
        if (hasMappingSeparator(item)) return error.UnsupportedPortSyntax;
        try parseMapping(&ports, &seen, item);
    }
    return ports.toOwnedSlice();
}

fn indentation(line: []const u8) usize {
    var count: usize = 0;
    while (count < line.len and line[count] == ' ') : (count += 1) {}
    return count;
}

/// Long Compose port syntax starts `- target: 80`; those need a mapping
/// parser that this catalog does not use.
fn hasMappingSeparator(item: []const u8) bool {
    for (item, 0..) |ch, index| {
        if (ch != ':') continue;
        if (index + 1 == item.len or item[index + 1] == ' ') return true;
    }
    return false;
}

fn stripComment(input: []const u8) []const u8 {
    var quote: u8 = 0;
    for (input, 0..) |ch, index| {
        if (quote != 0) {
            if (ch == quote) quote = 0;
            continue;
        }
        if (ch == '"' or ch == '\'') {
            quote = ch;
            continue;
        }
        if (ch == '#' and (index == 0 or input[index - 1] == ' ' or input[index - 1] == '\t')) {
            return input[0..index];
        }
    }
    return input;
}

fn unquote(value: []const u8) []const u8 {
    if (value.len < 2) return value;
    const first = value[0];
    if ((first != '"' and first != '\'') or value[value.len - 1] != first) return value;
    return value[1 .. value.len - 1];
}

fn parseInlineList(
    ports: *std.array_list.Managed(Port),
    seen: *std.AutoHashMap(u32, void),
    raw: []const u8,
) ParseError!void {
    if (raw.len < 2 or raw[0] != '[' or raw[raw.len - 1] != ']') return error.UnsupportedPortSyntax;
    var items = std.mem.splitScalar(u8, raw[1 .. raw.len - 1], ',');
    while (items.next()) |raw_item| {
        const item = unquote(std.mem.trim(u8, stripComment(raw_item), " \t"));
        if (item.len == 0) continue;
        if (hasMappingSeparator(item)) return error.UnsupportedPortSyntax;
        try parseMapping(ports, seen, item);
    }
}

fn parseMapping(
    ports: *std.array_list.Managed(Port),
    seen: *std.AutoHashMap(u32, void),
    item: []const u8,
) ParseError!void {
    var body = item;
    var protocol: Protocol = .tcp;
    if (std.mem.lastIndexOfScalar(u8, body, '/')) |slash| {
        protocol = Protocol.parse(body[slash + 1 ..]) orelse return error.UnsupportedProtocol;
        body = body[0..slash];
    }

    var host: []const u8 = "";
    var published: []const u8 = "";
    if (body.len > 0 and body[0] == '[') {
        const close = std.mem.indexOfScalar(u8, body, ']') orelse return error.UnsupportedPortSyntax;
        host = body[1..close];
        const rest = body[close + 1 ..];
        if (rest.len == 0 or rest[0] != ':') return error.UnsupportedPortSyntax;
        var parts = std.mem.splitScalar(u8, rest[1..], ':');
        published = parts.next() orelse return error.UnsupportedPortSyntax;
        const target = parts.next() orelse return error.UnsupportedPortSyntax;
        if (target.len == 0 or parts.next() != null) return error.UnsupportedPortSyntax;
    } else {
        var parts = std.mem.splitScalar(u8, body, ':');
        const first = parts.next() orelse return error.UnsupportedPortSyntax;
        const second = parts.next() orelse return;
        if (parts.next()) |third| {
            if (parts.next() != null) return error.UnsupportedPortSyntax;
            host = first;
            published = second;
            if (third.len == 0) return error.UnsupportedPortSyntax;
        } else {
            published = first;
        }
    }
    if (published.len == 0 or loopbackHost(host)) return;
    try appendRange(ports, seen, published, protocol);
}

fn loopbackHost(host_raw: []const u8) bool {
    const host = std.mem.trimEnd(u8, host_raw, ".");
    if (host.len == 0) return false;
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    if (std.mem.eql(u8, host, "::1") or std.mem.startsWith(u8, host, "::ffff:127.") or std.mem.startsWith(u8, host, "127.")) return true;
    return false;
}

fn appendRange(
    ports: *std.array_list.Managed(Port),
    seen: *std.AutoHashMap(u32, void),
    raw: []const u8,
    protocol: Protocol,
) ParseError!void {
    var start: u16 = undefined;
    var end: u16 = undefined;
    if (std.mem.indexOfScalar(u8, raw, '-')) |dash| {
        start = try parsePortNumber(raw[0..dash]);
        end = try parsePortNumber(raw[dash + 1 ..]);
        if (end < start or end - start > 256) return error.InvalidPort;
    } else {
        start = try parsePortNumber(raw);
        end = start;
    }
    var number = start;
    while (number <= end) : (number += 1) {
        const port = Port{ .number = number, .protocol = protocol };
        const key = (@as(u32, number) << 1) | @as(u32, @intFromEnum(protocol));
        const entry = try seen.getOrPut(key);
        if (!entry.found_existing) try ports.append(port);
        if (number == std.math.maxInt(u16)) break;
    }
}

fn parsePortNumber(raw: []const u8) ParseError!u16 {
    const trimmed = std.mem.trim(u8, raw, " \t");
    if (trimmed.len == 0) return error.InvalidPort;
    for (trimmed) |ch| {
        if (!std.ascii.isDigit(ch)) return error.InvalidPort;
    }
    const number = std.fmt.parseInt(u16, trimmed, 10) catch return error.InvalidPort;
    if (number == 0) return error.InvalidPort;
    return number;
}

test "published ports parse bindings, protocols and loopback rules" {
    const allocator = std.testing.allocator;
    const compose =
        \\services:
        \\  web:
        \\    image: example
        \\    environment:
        \\      LISTEN: "0.0.0.0:80"
        \\    ports:
        \\      - "8080:80"
        \\      - '127.0.0.1:9000:9000'
        \\      - "21116:21116/tcp"
        \\      - "8000-8002:80-82/udp"
        \\  dns:
        \\    ports: ["53:53/udp", "[::1]:8443:443", "[::]:53:53"]
        \\    environment:
        \\      PORTS: ignored
        \\
    ;
    const ports = try parsePublishedPorts(allocator, compose);
    defer allocator.free(ports);

    try std.testing.expectEqual(@as(usize, 7), ports.len);
    try std.testing.expectEqual(Port{ .number = 8080, .protocol = .tcp }, ports[0]);
    try std.testing.expectEqual(Port{ .number = 21116, .protocol = .tcp }, ports[1]);
    try std.testing.expectEqual(Port{ .number = 8000, .protocol = .udp }, ports[2]);
    try std.testing.expectEqual(Port{ .number = 8001, .protocol = .udp }, ports[3]);
    try std.testing.expectEqual(Port{ .number = 8002, .protocol = .udp }, ports[4]);
    try std.testing.expectEqual(Port{ .number = 53, .protocol = .udp }, ports[5]);
    try std.testing.expectEqual(Port{ .number = 53, .protocol = .tcp }, ports[6]);
}

test "container-only and unsupported port syntax are rejected" {
    const allocator = std.testing.allocator;
    const ports = try parsePublishedPorts(allocator, "services:\n  a:\n    ports:\n      - \"80\"\n");
    defer allocator.free(ports);
    try std.testing.expectEqual(@as(usize, 0), ports.len);

    try std.testing.expectError(error.UnsupportedProtocol, parsePublishedPorts(allocator, "services:\n  a:\n    ports:\n      - \"8080:80/sctp\"\n"));
    try std.testing.expectError(error.InvalidPort, parsePublishedPorts(allocator, "services:\n  a:\n    ports:\n      - \"0:80\"\n"));
    try std.testing.expectError(error.UnsupportedPortSyntax, parsePublishedPorts(allocator, "services:\n  a:\n    ports:\n      - target: 80\n        published: 8080\n"));
}

test "every catalog compose template renders and publishes valid ports" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    for (&catalog.apps) |*app| {
        var values = std.StringHashMap([]const u8).init(allocator);
        for (app.params) |param| {
            const value = if (param.default.len > 0) param.default else "generated-value";
            try values.put(param.key, value);
        }
        const rendered = try render(allocator, app.compose, app.params, &values);
        _ = try parsePublishedPorts(allocator, rendered);
    }
}

test "nndesk template opens HTTP, QAD and both STUN ports" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const app = catalog.find("nndesk").?;
    var values = std.StringHashMap([]const u8).init(allocator);
    for (app.params) |param| {
        try values.put(param.key, if (param.default.len > 0) param.default else "generated-value");
    }
    const rendered = try render(allocator, app.compose, app.params, &values);
    const ports = try parsePublishedPorts(allocator, rendered);
    try std.testing.expectEqual(@as(usize, 4), ports.len);
    try std.testing.expectEqual(Port{ .number = 21116, .protocol = .tcp }, ports[0]);
    try std.testing.expectEqual(Port{ .number = 7842, .protocol = .udp }, ports[1]);
    try std.testing.expectEqual(Port{ .number = 3478, .protocol = .udp }, ports[2]);
    try std.testing.expectEqual(Port{ .number = 3479, .protocol = .udp }, ports[3]);
}
