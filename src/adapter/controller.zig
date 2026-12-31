//! Maps form commands to game operations.
const std = @import("std");
const Game = @import("../domain/game.zig").Game;
const Setting = @import("../domain/setting.zig").Setting;
const Events = @import("../domain/event.zig").Events;
const Presenter = @import("presenter.zig").Presenter;
const Interactor = @import("../usecase/interactor.zig").Interactor;

const Command = enum { setSetting, @"resume", reset, redraw, reversiPlay, undo };
const Field = enum { Mode, Type, Player, Assist, GameSpd, EndAnim, MasuCntMenu, MasuCnt, EndInterVal, PlayerColor1, PlayerColor2, BackGroundColor, BorderColor };

/// Form values understood by the controller.
pub const Form = struct { func: []const u8 = "", para: ?[]const u8 = null, y: ?[]const u8 = null, x: ?[]const u8 = null };
/// Response status.
pub const Status = enum { ok, bad_request, conflict };
/// Controller response.
pub const Response = struct { status: Status, body: []const u8 };

/// Executes one form command.
pub fn execute(arena: std.mem.Allocator, form: Form, game: *Game, lost: bool) error{OutOfMemory}!Response {
    var events = Events.init(arena);
    const presenter = Presenter{ .arena = arena };
    var candidate = game.*;
    var interactor = Interactor(Presenter).init(&candidate, presenter, &events);
    const command = std.meta.stringToEnum(Command, form.func);
    if (lost and isLostCommand(command)) return .{ .status = .conflict, .body = try onlyOutOfMemory([]const u8, presenter.unknown()) };

    if (command == .setSetting or command == .@"resume") {
        const value = parseSetting(arena, form.para) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .status = .bad_request, .body = presenter.unknown() catch return error.OutOfMemory },
        };
        const body = if (command == .@"resume")
            interactor.resumeGame(value) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return .{ .status = .bad_request, .body = presenter.unknown() catch return error.OutOfMemory },
            }
        else
            interactor.setSetting(value) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return .{ .status = .bad_request, .body = presenter.unknown() catch return error.OutOfMemory },
            };
        game.* = candidate;
        return .{ .status = .ok, .body = body };
    }

    const body = switch (command orelse {
        game.* = candidate;
        return .{ .status = .ok, .body = try onlyOutOfMemory([]const u8, interactor.unknown()) };
    }) {
        .setSetting, .@"resume" => unreachable,
        .reset => try onlyOutOfMemory([]const u8, interactor.reset()),
        .redraw => try onlyOutOfMemory([]const u8, interactor.redraw()),
        .reversiPlay => try onlyOutOfMemory([]const u8, interactor.play(atoi(form.y), atoi(form.x))),
        .undo => try onlyOutOfMemory([]const u8, interactor.undo()),
    };
    game.* = candidate;
    return .{ .status = .ok, .body = body };
}

fn onlyOutOfMemory(comptime T: type, result: anyerror!T) error{OutOfMemory}!T {
    return result catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable,
    };
}

fn isLostCommand(command: ?Command) bool {
    return switch (command orelse return false) {
        .reset, .redraw, .reversiPlay, .undo => true,
        .setSetting, .@"resume" => false,
    };
}

fn atoi(value: ?[]const u8) i64 {
    const text = value orelse return 0;
    if (text.len == 0) return 0;
    var i: usize = 0;
    var negative = false;
    if (text[0] == '-' or text[0] == '+') {
        negative = text[0] == '-';
        i = 1;
    }
    if (i == text.len) return 0;
    var result: u64 = 0;
    const limit: u64 = if (negative) 9223372036854775808 else 9223372036854775807;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c < '0' or c > '9') return 0;
        const digit: u64 = c - '0';
        if (result > (limit - digit) / 10) return if (negative) std.math.minInt(i64) else std.math.maxInt(i64);
        result = result * 10 + digit;
    }
    if (negative and result == 9223372036854775808) return std.math.minInt(i64);
    return if (negative) -@as(i64, @intCast(result)) else @intCast(result);
}

fn parseSetting(arena: std.mem.Allocator, raw: ?[]const u8) error{ InvalidSetting, OutOfMemory }!Setting {
    const input = raw orelse return error.InvalidSetting;
    if (std.mem.eql(u8, input, "null")) return .{};
    var parsed = std.json.parseFromSlice(std.json.Value, arena, input, .{ .allocate = .alloc_always, .max_value_len = 1 << 20 }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidSetting,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidSetting;
    var result = Setting{};
    var it = parsed.value.object.iterator();
    while (it.next()) |entry| {
        const field = std.meta.stringToEnum(Field, entry.key_ptr.*) orelse continue;
        const value = entry.value_ptr.*;
        switch (field) {
            .Mode => result.mode = enumValue(@TypeOf(result.mode), value) catch return error.InvalidSetting,
            .Type => result.level = enumValue(@TypeOf(result.level), value) catch return error.InvalidSetting,
            .Player => result.player = enumValue(@TypeOf(result.player), value) catch return error.InvalidSetting,
            .Assist => {
                const enabled = integer(value, i32) catch return error.InvalidSetting;
                if (enabled != 0 and enabled != 1) return error.InvalidSetting;
                result.assist = enabled == 1;
            },
            .GameSpd => result.speed = enumValue(@TypeOf(result.speed), value) catch return error.InvalidSetting,
            .EndAnim => {
                const number = integer(value, i32) catch return error.InvalidSetting;
                if (number != 0 and number != 1) return error.InvalidSetting;
                result.end_anim = number == 1;
            },
            .MasuCntMenu => _ = integer(value, i32) catch return error.InvalidSetting,
            .MasuCnt => result.size = integer(value, u8) catch return error.InvalidSetting,
            .EndInterVal => result.end_interval = integer(value, i64) catch return error.InvalidSetting,
            .PlayerColor1, .PlayerColor2, .BackGroundColor, .BorderColor => try validateColor(value),
        }
    }
    result.validate() catch return error.InvalidSetting;
    return result;
}

fn validateColor(value: std.json.Value) error{InvalidSetting}!void {
    if (value != .string or value.string.len > 64) return error.InvalidSetting;
}

fn integer(value: std.json.Value, comptime T: type) error{InvalidSetting}!T {
    if (value != .integer) return error.InvalidSetting;
    return std.math.cast(T, value.integer) orelse error.InvalidSetting;
}

fn enumValue(comptime T: type, value: std.json.Value) error{InvalidSetting}!T {
    const number = try integer(value, i32);
    return std.enums.fromInt(T, number) orelse error.InvalidSetting;
}

test "commands_bad_settings_lost_games_and_atoi_match_contract" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = struct {
        fn pick(_: *anyopaque, _: usize) usize {
            return 0;
        }
    }.pick });
    const unknown = try execute(arena.allocator(), .{ .func = "nonesuch" }, &game, false);
    try testing.expectEqual(Status.ok, unknown.status);
    try testing.expectEqualStrings("{\"Auth\":\"\",\"Callbacks\":{\"Funcs\":[]}}", unknown.body);
    for ([_][]const u8{ "reset", "redraw", "undo", "reversiPlay" }) |name| {
        const response = try execute(arena.allocator(), .{ .func = name }, &game, true);
        try testing.expectEqual(Status.conflict, response.status);
        try testing.expectEqualStrings("{\"Auth\":\"\",\"Callbacks\":{\"Funcs\":[]}}", response.body);
    }
    for ([_]struct { input: []const u8, expected: i64 }{
        .{ .input = "bad", .expected = 0 },
        .{ .input = "9223372036854775808", .expected = std.math.maxInt(i64) },
        .{ .input = "-9223372036854775809", .expected = std.math.minInt(i64) },
        .{ .input = "+12", .expected = 12 },
    }) |case| try testing.expectEqual(case.expected, atoi(case.input));
    for ([_][]const u8{ "{", "", "{\"MasuCnt\":\"8\"}", "{\"MasuCnt\":0}", "{\"MasuCnt\":21}", "{\"Player\":0}", "{\"Player\":3}", "{\"Mode\":2}" }) |para| {
        const before_size = game.setting().size;
        const bad = try execute(arena.allocator(), .{ .func = "setSetting", .para = para }, &game, false);
        try testing.expectEqual(Status.bad_request, bad.status);
        try testing.expectEqual(before_size, game.setting().size);
    }
    const null_response = try execute(arena.allocator(), .{ .func = "setSetting", .para = "null" }, &game, false);
    try testing.expectEqual(Status.ok, null_response.status);
    const resumed = try execute(arena.allocator(), .{ .func = "resume", .para = "{\"Mode\":1,\"MasuCnt\":6}" }, &game, false);
    try testing.expectEqual(Status.ok, resumed.status);
    try testing.expectEqual(@as(u8, 6), game.setting().size);
}

test "duplicate_setting_fields_are_rejected_by_std_json" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.InvalidSetting, parseSetting(arena.allocator(), "{\"MasuCnt\":8,\"MasuCnt\":6}"));
}

test "malformed_setting_values_are_rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "{\"MasuCnt\":null}",
        "{\"MasuCnt\":8.5}",
        "{\"MasuCnt\":8.0}",
        "{\"MasuCnt\":1e1}",
        "{\"Type\":4}",
        "{\"Assist\":2}",
        "{\"GameSpd\":3}",
        "{\"EndAnim\":2}",
        "{\"MasuCntMenu\":2147483648}",
        "{\"EndInterVal\":9223372036854775808}",
        "{\"PlayerColor1\":null}",
        "{\"PlayerColor1\":\"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"}",
        "null garbage",
    }) |input| try std.testing.expectError(error.InvalidSetting, parseSetting(arena.allocator(), input));
    try std.testing.expectEqual(@as(u8, 8), (try parseSetting(arena.allocator(), "null")).size);
    try std.testing.expectEqual(@as(u8, 8), (try parseSetting(arena.allocator(), "{\"Theme\":9,\"PlayCpuInterVal\":42}")).size);
}

test "setting_parse_allocation_failure_propagates" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = struct {
        fn pick(_: *anyopaque, _: usize) usize {
            return 0;
        }
    }.pick });
    try std.testing.expectError(
        error.OutOfMemory,
        execute(failing.allocator(), .{ .func = "setSetting", .para = "{}" }, &game, false),
    );
}
