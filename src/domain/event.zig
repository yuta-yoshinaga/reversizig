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
    draw_single: struct { point: Point, stone: ?Color, mark: Mark, count: u16 },
    /// Displays whose turn it is.
    turn_message: []const u8,
    /// Displays game status.
    status_message: []const u8,
    /// Displays a dialog.
    dialog: struct { title: []const u8, text: []const u8 },
    /// Waits before the next event.
    wait: i64,
    /// Identifies the last move.
    last_move: ?Point,
    /// Reports the game result.
    game_result: struct { winner: ?Color, player: ?Color, level: ?Level },
    /// Reports move history availability.
    moves: struct { text: []const u8, can_undo: bool },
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
