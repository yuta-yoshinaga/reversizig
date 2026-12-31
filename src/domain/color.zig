//! Stone colors used by the board and page protocol.

/// A stone color; empty squares use null.
pub const Color = enum(u8) {
    black = 1,
    white = 2,

    /// Returns the opposing color.
    pub fn opponent(self: Color) Color {
        return if (self == .black) .white else .black;
    }

    /// Returns the page protocol number.
    pub fn number(self: Color) u8 {
        return @backingInt(self);
    }
};

test "page_numbers_and_opponents_match_protocol" {
    const testing = @import("std").testing;
    try testing.expectEqual(@as(u8, 1), Color.black.number());
    try testing.expectEqual(@as(u8, 2), Color.white.number());
    try testing.expectEqual(Color.white, Color.black.opponent());
    try testing.expectEqual(Color.black, Color.white.opponent());
}
