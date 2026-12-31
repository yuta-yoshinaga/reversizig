//! Domain events emitted for page drawing and game summaries.
const std = @import("std");
const Color = @import("color.zig").Color;
const board = @import("board.zig");
const Point = board.Point;
const Mark = board.Mark;
const Level = @import("setting.zig").Level;
/// One page event.
pub const Event = union(enum) {
    /// Draws a changed square.
    draw_single: struct {
        /// Square to draw.
        point: Point,
        /// Stone on the square.
        stone: ?Color,
        /// Legal move marker.
        mark: Mark,
        /// Number of stones captured by the move.
        count: u16,
    },
    /// Displays whose turn it is.
    turn_message: []const u8,
    /// Displays game status.
    status_message: []const u8,
    /// Displays a dialog.
    dialog: struct {
        /// Dialog title.
        title: []const u8,
        /// Dialog message.
        text: []const u8,
    },
    /// Waits before the next event.
    wait: i64,
    /// Identifies the last move.
    last_move: ?Point,
    /// Reports the game result.
    game_result: struct {
        /// Winning color, if any.
        winner: ?Color,
        /// Player color for tracked CPU games.
        player: ?Color,
        /// CPU level for tracked games.
        level: ?Level,
    },
    /// Reports move history availability.
    moves: struct {
        /// Formatted move sequence.
        text: []const u8,
        /// Whether undo can remove a move.
        can_undo: bool,
    },
};
/// Arena owned event list.
pub const Events = struct {
    arena: std.mem.Allocator,
    list: std.ArrayList(Event) = .empty,
    /// Initializes an event collection.
    pub fn init(arena: std.mem.Allocator) Events {
        return .{ .arena = arena };
    }

    /// Appends an event.
    pub fn append(self: *Events, event: Event) !void {
        try self.list.append(self.arena, event);
    }
    /// Formats a string in the event arena.
    pub fn print(self: *Events, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return try std.fmt.allocPrint(self.arena, fmt, args);
    }
};
