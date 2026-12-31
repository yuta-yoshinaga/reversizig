//! Encoding and validation for the saved game cookie.
const std = @import("std");
const domain = @import("../../domain.zig");

/// Encodes an unfinished game using the browser cookie format.
pub fn encode(allocator: std.mem.Allocator, game: *const domain.Game) ![]const u8 {
    const setting = game.setting();
    var moves: std.ArrayList(u8) = .empty;
    const digits = "0123456789abcdefghijklmnopqrstuvwxyz";
    for (game.moves()) |movement| {
        try moves.append(allocator, digits[movement.point.y]);
        try moves.append(allocator, digits[movement.point.x]);
    }
    return std.fmt.allocPrint(allocator, "2.{d}.{d}.{d}.{d}.{d}.{d}.{d}.{d}.{s}", .{
        @backingInt(setting.mode),    @backingInt(setting.level),  @backingInt(setting.player),
        @intFromBool(setting.assist), @backingInt(setting.speed),  @intFromBool(setting.end_anim),
        setting.size,                 @intFromBool(game.undone()), moves.items,
    });
}

/// Restores a saved game and rejects malformed or impossible moves.
pub fn decode(allocator: std.mem.Allocator, value: []const u8, picker: domain.Picker) !domain.Game {
    if (value.len > 864 or !std.unicode.utf8ValidateSlice(value)) return error.InvalidCookie;
    var fields = std.mem.splitScalar(u8, value, '.');
    var field: [10][]const u8 = undefined;
    for (&field) |*slot| slot.* = fields.next() orelse return error.InvalidCookie;
    if (fields.next() != null or !std.mem.eql(u8, field[0], "2")) return error.InvalidCookie;
    const mode_n = try number(field[1]);
    const level_n = try number(field[2]);
    const player_n = try number(field[3]);
    const assist_n = try number(field[4]);
    const speed_n = try number(field[5]);
    const anim_n = try number(field[6]);
    const size_n = try number(field[7]);
    const undone_n = try number(field[8]);
    const mode = std.enums.fromInt(domain.Mode, mode_n) orelse return error.InvalidCookie;
    const level = std.enums.fromInt(domain.Level, level_n) orelse return error.InvalidCookie;
    const player = std.enums.fromInt(domain.Color, player_n) orelse return error.InvalidCookie;
    const speed = std.enums.fromInt(domain.Speed, speed_n) orelse return error.InvalidCookie;
    if ((assist_n != 0 and assist_n != 1) or (anim_n != 0 and anim_n != 1) or (undone_n != 0 and undone_n != 1)) return error.InvalidCookie;
    const size = std.math.cast(u8, size_n) orelse return error.InvalidCookie;
    if (field[9].len % 2 != 0 or field[9].len / 2 > 400) return error.InvalidCookie;
    var points: std.ArrayList(domain.Point) = .empty;
    var i: usize = 0;
    while (i < field[9].len) : (i += 2) {
        const y = try digit(field[9][i]);
        const x = try digit(field[9][i + 1]);
        try points.append(allocator, .{ .y = y, .x = x });
    }
    const setting: domain.Setting = .{ .mode = mode, .level = level, .player = player, .assist = assist_n == 1, .speed = speed, .end_anim = anim_n == 1, .size = size };
    const result = domain.Game.replay(setting, points.items, undone_n == 1, picker) catch return error.InvalidCookie;
    return result;
}

fn number(value: []const u8) !i32 {
    if (std.mem.indexOfScalar(u8, value, '_') != null) return error.InvalidCookie;
    return std.fmt.parseInt(i32, value, 10) catch error.InvalidCookie;
}

fn digit(value: u8) !u8 {
    return if (value >= '0' and value <= '9') value - '0' else if (value >= 'a' and value <= 'z') value - 'a' + 10 else error.InvalidCookie;
}

test "cookie_round_trips_and_rejects_bad_state" {
    const testing = std.testing;
    var context: usize = 0;
    const picker = domain.Picker{ .context = &context, .pickFn = struct {
        fn pick(_: *anyopaque, _: usize) usize {
            return 0;
        }
    }.pick };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var game = domain.Game.init(picker);
    var events = domain.Events.init(arena.allocator());
    try game.start(&events, .{ .mode = .two_players, .size = 8 });
    try game.play(&events, 2, 4);
    const saved = try encode(arena.allocator(), &game);
    const restored = try decode(arena.allocator(), saved, picker);
    try testing.expectEqualStrings(saved, try encode(arena.allocator(), &restored));
    for ([_][]const u8{ "1.0.1.1.1.1.1.8.0.", "2.0.1.1.1.1.1.8.0.2z", "2.0.1.1.1.1.1.8.2." }) |invalid| {
        try testing.expectError(error.InvalidCookie, decode(arena.allocator(), invalid, picker));
    }
    try testing.expectError(error.InvalidCookie, decode(arena.allocator(), "2.1.2.1.-1.1.1.8.0.", picker));
    try testing.expectError(error.InvalidCookie, decode(arena.allocator(), "2.1.2.1.1.1.-1.8.0.", picker));
    try testing.expectError(error.InvalidCookie, decode(arena.allocator(), "2.1.2.1.1.1.1.8.-1.", picker));
}
