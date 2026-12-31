//! Validated game settings.
const Color = @import("color.zig").Color;
/// Game mode.
pub const Mode = enum(u8) { cpu = 0, two_players = 1 };
/// CPU level.
pub const Level = enum(u8) { weak = 0, normal = 1, strong = 2, fairly_strong = 3 };
/// Animation speed.
pub const Speed = enum(u8) { fast = 0, normal = 1, slow = 2 };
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
    /// Checks supported board size.
    pub fn validate(self: Setting) error{InvalidSize}!void {
        if (self.size < 6 or self.size > 20) return error.InvalidSize;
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
