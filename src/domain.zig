//! Public domain API.
const std = @import("std");

/// Stone colors.
pub const Color = @import("domain/color.zig").Color;
/// Board coordinates.
pub const Point = @import("domain/board.zig").Point;
/// Legal move marker.
pub const Mark = @import("domain/board.zig").Mark;
/// Reversi board.
pub const Board = @import("domain/board.zig").Board;
/// Match mode.
pub const Mode = @import("domain/setting.zig").Mode;
/// CPU strength.
pub const Level = @import("domain/setting.zig").Level;
/// Animation speed.
pub const Speed = @import("domain/setting.zig").Speed;
/// Game settings.
pub const Setting = @import("domain/setting.zig").Setting;
/// Domain event.
pub const Event = @import("domain/event.zig").Event;
/// One recorded move.
pub const Move = @import("domain/game.zig").Move;
/// Game state and commands.
pub const Game = @import("domain/game.zig").Game;
/// Event collection backed by an arena.
pub const Events = @import("domain/event.zig").Events;
/// Deterministic index picker.
pub const Picker = @import("domain/cpu.zig").Picker;
/// CPU move selection.
pub const cpu = @import("domain/cpu.zig");
/// Search internals used by CPU selection.
pub const search = @import("domain/search.zig");

test {
    std.testing.refAllDecls(@import("domain/board.zig"));
    std.testing.refAllDecls(@import("domain/color.zig"));
    std.testing.refAllDecls(@import("domain/cpu.zig"));
    std.testing.refAllDecls(@import("domain/search.zig"));
    std.testing.refAllDecls(@import("domain/setting.zig"));
}
