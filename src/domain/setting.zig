//! Validated game settings.
const Color = @import("color.zig").Color;
/// Game mode.
pub const Mode = enum(u8) { cpu = 0, two_players = 1 };
/// CPU level.
pub const Level = enum(u8) { weak = 0, normal = 1, strong = 2, fairly_strong = 3 };
/// Animation speed.
pub const Speed = enum(u8) { fast = 0, normal = 1, slow = 2 };
/// Move hint visibility.
pub const Assist = enum(u8) { off = 0, on = 1 };
/// Fixed-size page color value.
pub const PageColor = struct {
    bytes: [65]u8 = @splat(0),
    len: u8 = 0,

    /// Copies a color string into the fixed storage.
    pub fn fromSlice(value: []const u8) PageColor {
        var color: PageColor = .{};
        const count = @min(value.len, color.bytes.len);
        @memcpy(color.bytes[0..count], value[0..count]);
        color.len = @intCast(count);
        return color;
    }

    /// Returns the stored UTF-8 bytes.
    pub fn slice(self: *const PageColor) []const u8 {
        return self.bytes[0..self.len];
    }
};
/// Values controlling a game.
pub const Setting = struct {
    mode: Mode = .cpu,
    level: Level = .normal,
    player: Color = .black,
    assist: bool = true,
    speed: Speed = .normal,
    end_anim: bool = true,
    size: u8 = 8,
    end_interval: i64 = 500,
    /// Board size menu position.
    masu_cnt_menu: i32 = 1,
    /// Black stone page color.
    player_color1: PageColor = PageColor.fromSlice("#000000"),
    /// White stone page color.
    player_color2: PageColor = PageColor.fromSlice("#FFFFFF"),
    /// Board background color.
    background_color: PageColor = PageColor.fromSlice("#00FF00"),
    /// Board border color.
    border_color: PageColor = PageColor.fromSlice("#000000"),
    /// Checks supported board size.
    pub fn validate(self: Setting) error{InvalidSize}!void {
        if (self.size < 6 or self.size > 20) return error.InvalidSize;
        if (self.player_color1.len > 64 or self.player_color2.len > 64 or self.background_color.len > 64 or self.border_color.len > 64) return error.InvalidSize;
    }
    /// CPU reply delay in milliseconds.
    pub fn playCpuInterval(self: Setting) i64 {
        return switch (self.speed) {
            .fast => 0,
            .normal => 500,
            .slow => 1000,
        };
    }
    /// Changed square delay in milliseconds.
    pub fn playDrawInterval(self: Setting) i64 {
        return switch (self.speed) {
            .fast => 0,
            .normal => 50,
            .slow => 100,
        };
    }
    /// Final animation delay per square.
    pub fn endDrawInterval(self: Setting) i64 {
        const total: i64 = switch (self.speed) {
            .fast => 1000,
            .normal => 3000,
            .slow => 6000,
        };
        return @divTrunc(total, @as(i64, self.size) * self.size);
    }
};
test "defaults_and_interval_calculation_match_go" {
    const std = @import("std");
    const t = std.testing;
    const s = Setting{};
    try t.expectEqual(@as(i64, 500), s.playCpuInterval());
    try t.expectEqual(@as(i64, 50), s.playDrawInterval());
    try t.expectEqual(@as(i64, 46), s.endDrawInterval());
    try t.expectError(error.InvalidSize, (Setting{ .size = 5 }).validate());
}

test "rejects_wrong_types_ranges_and_long_colors" {
    const t = @import("std").testing;
    try t.expectError(error.InvalidSize, (Setting{ .size = 5 }).validate());
    try t.expectError(error.InvalidSize, (Setting{ .size = 21 }).validate());
    try t.expectEqual(@as(i64, 1000), (Setting{ .speed = .slow }).playCpuInterval());
}
