//! Tolerant URL encoded form parsing.
const std = @import("std");

/// Parsed fields with the first value for each key retained.
pub const Form = struct {
    func: []const u8 = "",
    para: ?[]const u8 = null,
    y: ?[]const u8 = null,
    x: ?[]const u8 = null,
};

fn hex(c: u8) ?u8 {
    return if (c >= '0' and c <= '9') c - '0' else if (c >= 'a' and c <= 'f') c - 'a' + 10 else if (c >= 'A' and c <= 'F') c - 'A' + 10 else null;
}

fn decode(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        if (input[i] == '+') {
            try out.append(allocator, ' ');
        } else if (input[i] == '%' and i + 2 < input.len and hex(input[i + 1]) != null and hex(input[i + 2]) != null) {
            try out.append(allocator, hex(input[i + 1]).? * 16 + hex(input[i + 2]).?);
            i += 2;
        } else try out.append(allocator, input[i]);
    }
    return out.items;
}

/// Parses only fields used by the controller.
pub fn parse(allocator: std.mem.Allocator, body: []const u8) !Form {
    var result = Form{};
    var has_func = false;
    var has_para = false;
    var has_y = false;
    var has_x = false;
    var parts = std.mem.splitScalar(u8, body, '&');
    while (parts.next()) |part| {
        const at = std.mem.indexOfScalar(u8, part, '=') orelse part.len;
        const key = try decode(allocator, part[0..at]);
        const value = try decode(allocator, if (at < part.len) part[at + 1 ..] else "");
        if (std.mem.eql(u8, key, "func") and !has_func) {
            result.func = value;
            has_func = true;
        } else if (std.mem.eql(u8, key, "para") and !has_para) {
            result.para = value;
            has_para = true;
        } else if (std.mem.eql(u8, key, "y") and !has_y) {
            result.y = value;
            has_y = true;
        } else if (std.mem.eql(u8, key, "x") and !has_x) {
            result.x = value;
            has_x = true;
        }
    }
    return result;
}

test "decodes form fields and preserves the first duplicate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parse(arena.allocator(), "f%75nc=set%53etting&func=reset&para=a+b%21");
    try std.testing.expectEqualStrings("setSetting", parsed.func);
    try std.testing.expectEqualStrings("a b!", parsed.para.?);
}
