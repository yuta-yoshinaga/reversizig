//! Maps form commands to game operations.
const std = @import("std");
const Game = @import("../domain/game.zig").Game;
const Setting = @import("../domain/setting.zig").Setting;
const Events = @import("../domain/event.zig").Events;
const Presenter = @import("presenter.zig").Presenter;
const Interactor = @import("../usecase/interactor.zig").Interactor;

/// Form values understood by the controller.
pub const Form = struct { func: []const u8, para: ?[]const u8 = null, y: ?[]const u8 = null, x: ?[]const u8 = null };
/// Response status.
pub const Status = enum { ok, bad_request, conflict };
/// Controller response.
pub const Response = struct { status: Status, body: []const u8 };

/// Executes one form command.
pub fn execute(arena: std.mem.Allocator, form: Form, game: *Game, lost: bool) !Response {
    var events = Events.init(arena);
    const presenter = Presenter{ .arena = arena };
    var candidate = game.*;
    var interactor = Interactor(Presenter).init(&candidate, presenter, &events);
    if (lost and (std.mem.eql(u8, form.func, "reset") or std.mem.eql(u8, form.func, "redraw") or std.mem.eql(u8, form.func, "reversiPlay") or std.mem.eql(u8, form.func, "undo"))) return .{ .status = .conflict, .body = try presenter.unknown() };
    if (std.mem.eql(u8, form.func, "setSetting") or std.mem.eql(u8, form.func, "resume")) {
        const value = parseSetting(arena, form.para) catch return .{ .status = .bad_request, .body = try presenter.unknown() };
        const body = if (std.mem.eql(u8, form.func, "resume")) interactor.resumeGame(value) catch return .{ .status = .bad_request, .body = try presenter.unknown() } else interactor.setSetting(value) catch return .{ .status = .bad_request, .body = try presenter.unknown() };
        game.* = candidate;
        return .{ .status = .ok, .body = body };
    }
    const body = if (std.mem.eql(u8, form.func, "reset")) try interactor.reset() else if (std.mem.eql(u8, form.func, "redraw")) try interactor.redraw() else if (std.mem.eql(u8, form.func, "reversiPlay")) try interactor.play(atoi(form.y), atoi(form.x)) else if (std.mem.eql(u8, form.func, "undo")) try interactor.undo() else try interactor.unknown();
    game.* = candidate;
    return .{ .status = .ok, .body = body };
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

fn parseSetting(arena: std.mem.Allocator, raw: ?[]const u8) !Setting {
    const input = raw orelse return error.InvalidSetting;
    if (std.mem.eql(u8, input, "null")) return .{};
    var parsed = std.json.parseFromSlice(std.json.Value, arena, input, .{ .allocate = .alloc_always, .max_value_len = 1 << 20 }) catch return error.InvalidSetting;
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidSetting;
    var result = Setting{};
    var seen = std.StringHashMap(void).init(arena);
    var it = parsed.value.object.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const v = entry.value_ptr.*;
        if (seen.contains(key)) return error.InvalidSetting;
        try seen.put(key, {});
        if (std.mem.eql(u8, key, "Mode")) result.mode = enumValue(@TypeOf(result.mode), v) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "Type")) result.level = enumValue(@TypeOf(result.level), v) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "Player")) result.player = enumValue(@TypeOf(result.player), v) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "Assist")) {
            const a = enumValue(@import("../domain/setting.zig").Assist, v) catch return error.InvalidSetting;
            result.assist = a == .on;
        } else if (std.mem.eql(u8, key, "GameSpd")) result.speed = enumValue(@TypeOf(result.speed), v) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "EndAnim")) {
            const n = integer(v, i32) catch return error.InvalidSetting;
            if (n != 0 and n != 1) return error.InvalidSetting;
            result.end_anim = n == 1;
        } else if (std.mem.eql(u8, key, "MasuCntMenu")) result.masu_cnt_menu = integer(v, i32) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "MasuCnt")) {
            const n = integer(v, u8) catch return error.InvalidSetting;
            result.size = n;
        } else if (std.mem.eql(u8, key, "EndInterVal")) result.end_interval = integer(v, i64) catch return error.InvalidSetting else if (std.mem.eql(u8, key, "PlayerColor1")) result.player_color1 = @import("../domain/setting.zig").PageColor.fromSlice(colorString(v) catch return error.InvalidSetting) else if (std.mem.eql(u8, key, "PlayerColor2")) result.player_color2 = @import("../domain/setting.zig").PageColor.fromSlice(colorString(v) catch return error.InvalidSetting) else if (std.mem.eql(u8, key, "BackGroundColor")) result.background_color = @import("../domain/setting.zig").PageColor.fromSlice(colorString(v) catch return error.InvalidSetting) else if (std.mem.eql(u8, key, "BorderColor")) result.border_color = @import("../domain/setting.zig").PageColor.fromSlice(colorString(v) catch return error.InvalidSetting);
    }
    result.validate() catch return error.InvalidSetting;
    return result;
}
fn colorString(v: std.json.Value) ![]const u8 {
    if (v != .string or v.string.len > 64) return error.InvalidSetting;
    return v.string;
}
fn integer(v: std.json.Value, comptime T: type) !T {
    if (v != .integer) return error.InvalidSetting;
    return std.math.cast(T, v.integer) orelse error.InvalidSetting;
}
fn enumValue(comptime T: type, v: std.json.Value) !T {
    const n = try integer(v, i32);
    return std.enums.fromInt(T, n) orelse error.InvalidSetting;
}

test "commands_bad_settings_lost_games_and_atoi_match_contract" {
    try std.testing.expectEqual(@as(i64, 0), atoi("1_000"));
    try std.testing.expectEqual(std.math.maxInt(i64), atoi("9223372036854775808"));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.InvalidSetting, parseSetting(arena.allocator(), "{\"MasuCnt\":8.0}"));
    try std.testing.expectError(error.InvalidSetting, parseSetting(arena.allocator(), "{\"Mode\":0,\"Mode\":1}"));
    for ([_][]const u8{
        "{",               "",                 "{\"MasuCnt\":\"8\"}",          "{\"MasuCnt\":null}",                    "{\"MasuCnt\":8.5}",       "{\"MasuCnt\":8.0}",                                                                        "{\"MasuCnt\":1e1}",
        "{\"MasuCnt\":0}", "{\"MasuCnt\":21}", "{\"Player\":0}",               "{\"Player\":3}",                        "{\"Mode\":2}",            "{\"Type\":4}",                                                                             "{\"Assist\":2}",
        "{\"GameSpd\":3}", "{\"EndAnim\":2}",  "{\"MasuCntMenu\":2147483648}", "{\"EndInterVal\":9223372036854775808}", "{\"PlayerColor1\":null}", "{\"PlayerColor1\":\"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"}", "null garbage",
    }) |bad| try std.testing.expectError(error.InvalidSetting, parseSetting(arena.allocator(), bad));
    try std.testing.expectEqual(@as(u8, 8), (try parseSetting(arena.allocator(), "null")).size);
    try std.testing.expectEqual(@as(u8, 8), (try parseSetting(arena.allocator(), "{\"Theme\":9,\"PlayCpuInterVal\":42}")).size);
}
