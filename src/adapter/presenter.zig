//! Compact page protocol JSON presenter.
const std = @import("std");
const Event = @import("../domain/event.zig").Event;
const Mark = @import("../domain/board.zig").Mark;

/// Encodes domain events as compact JSON.
pub const Presenter = struct {
    arena: std.mem.Allocator,

    /// Formats events in protocol field order.
    pub fn output(self: Presenter, events: []const Event) ![]const u8 {
        var allocating: std.Io.Writer.Allocating = .init(self.arena);
        const w = &allocating.writer;
        writeOutput(w, events) catch return error.OutOfMemory;
        return allocating.written();
    }

    /// Formats an unknown command.
    pub fn unknown(self: Presenter) ![]const u8 {
        _ = self;
        return "{\"Auth\":\"\",\"Callbacks\":{\"Funcs\":[]}}";
    }
};

fn writeOutput(w: *std.Io.Writer, events: []const Event) error{WriteFailed}!void {
    w.writeAll("{\"Auth\":\"[SUCCESS]\",\"Callbacks\":{\"Funcs\":[") catch return error.WriteFailed;
    for (events, 0..) |event, i| {
        if (i != 0) w.writeByte(',') catch return error.WriteFailed;
        writeEvent(w, event) catch return error.WriteFailed;
    }
    w.writeAll("]}}") catch return error.WriteFailed;
}

fn string(w: anytype, value: []const u8) !void {
    try w.writeByte('"');
    for (value) |byte| switch (byte) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        else => try w.writeByte(byte),
    };
    try w.writeByte('"');
}

fn writeEvent(w: anytype, event: Event) !void {
    var function: []const u8 = "";
    var p: [5][]const u8 = .{ "", "", "", "", "" };
    var numbers: [5]?i64 = .{ null, null, null, null, null };
    switch (event) {
        .draw_single => |e| {
            function = "DrawSingle";
            numbers[0] = e.point.y;
            numbers[1] = e.point.x;
            numbers[2] = if (e.stone) |c| c.number() else 0;
            numbers[3] = switch (e.mark) {
                .none => 0,
                .legal => 1,
                .best => 2,
            };
            numbers[4] = if (e.mark == .none) 0 else e.count;
        },
        .turn_message => |v| {
            function = "CurColMsg";
            p[0] = v;
        },
        .status_message => |v| {
            function = "CurStsMsg";
            p[0] = v;
        },
        .dialog => |v| {
            function = "ViewMsgDlg";
            p[0] = v.title;
            p[1] = v.text;
        },
        .wait => |v| {
            function = "Wait";
            numbers[0] = v;
        },
        .last_move => |v| {
            function = "LastMove";
            numbers[0] = if (v) |q| q.y else -1;
            numbers[1] = if (v) |q| q.x else -1;
        },
        .game_result => |v| {
            function = "GameResult";
            numbers[0] = if (v.winner) |c| c.number() else 0;
            numbers[1] = if (v.player) |c| c.number() else 0;
            numbers[2] = if (v.level) |l| @backingInt(l) else 0;
        },
        .moves => |v| {
            function = "Moves";
            p[0] = v.text;
            if (v.can_undo) numbers[1] = 1;
        },
    }
    try w.writeAll("{\"Function\":");
    try string(w, function);
    inline for (0..5) |i| {
        try w.print(",\"Param{d}\":", .{i + 1});
        if (numbers[i]) |n| {
            var buffer: [32]u8 = undefined;
            const value = try std.fmt.bufPrint(&buffer, "{d}", .{n});
            try string(w, value);
        } else try string(w, p[i]);
    }
    try w.writeByte('}');
}

test "output_preserves_field_order_string_numbers_and_defaults" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const presenter = Presenter{ .arena = arena.allocator() };
    const got = try presenter.output(&.{ .{ .dialog = .{ .title = "t", .text = "m" } }, .{ .draw_single = .{ .point = .{ .y = 1, .x = 2 }, .stone = .white, .mark = .best, .count = 3 } }, .{ .last_move = null }, .{ .game_result = .{ .winner = null, .player = null, .level = null } }, .{ .game_result = .{ .winner = .black, .player = .white, .level = .strong } } });
    try std.testing.expectEqualStrings("{\"Auth\":\"[SUCCESS]\",\"Callbacks\":{\"Funcs\":[{\"Function\":\"ViewMsgDlg\",\"Param1\":\"t\",\"Param2\":\"m\",\"Param3\":\"\",\"Param4\":\"\",\"Param5\":\"\"},{\"Function\":\"DrawSingle\",\"Param1\":\"1\",\"Param2\":\"2\",\"Param3\":\"2\",\"Param4\":\"2\",\"Param5\":\"3\"},{\"Function\":\"LastMove\",\"Param1\":\"-1\",\"Param2\":\"-1\",\"Param3\":\"\",\"Param4\":\"\",\"Param5\":\"\"},{\"Function\":\"GameResult\",\"Param1\":\"0\",\"Param2\":\"0\",\"Param3\":\"0\",\"Param4\":\"\",\"Param5\":\"\"},{\"Function\":\"GameResult\",\"Param1\":\"1\",\"Param2\":\"2\",\"Param3\":\"2\",\"Param4\":\"\",\"Param5\":\"\"}]}}", got);
    try std.testing.expectEqualStrings("{\"Auth\":\"\",\"Callbacks\":{\"Funcs\":[]}}", try presenter.unknown());
}

test "output maps allocating writer failure to out of memory" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    const presenter = Presenter{ .arena = failing.allocator() };
    try std.testing.expectError(error.OutOfMemory, presenter.output(&.{.{ .wait = 1 }}));
}
