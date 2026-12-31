//! Coordinates domain operations and presentation.
const Game = @import("../domain/game.zig").Game;
const Setting = @import("../domain/setting.zig").Setting;
const Events = @import("../domain/event.zig").Events;

/// Applies game commands and forwards their events to a presenter.
pub fn Interactor(comptime Presenter: type) type {
    return struct {
        game: *Game,
        presenter: Presenter,
        events: *Events,

        /// Creates an interactor for one game and presenter.
        pub fn init(game: *Game, presenter: Presenter, events: *Events) @This() {
            return .{ .game = game, .presenter = presenter, .events = events };
        }
        /// Starts with validated settings.
        pub fn setSetting(self: *@This(), value: Setting) ![]const u8 {
            try self.game.start(self.events, value);
            return self.output();
        }
        /// Continues a compatible game or starts a new one.
        pub fn resumeGame(self: *@This(), value: Setting) ![]const u8 {
            try value.validate();
            if (!try self.game.continueWith(self.events, value)) try self.game.start(self.events, value);
            return self.output();
        }
        /// Resets the current game.
        pub fn reset(self: *@This()) ![]const u8 {
            try self.game.reset(self.events);
            return self.output();
        }
        /// Redraws the current game.
        pub fn redraw(self: *@This()) ![]const u8 {
            try self.game.redraw(self.events);
            return self.output();
        }
        /// Plays at row and column.
        pub fn play(self: *@This(), y: i64, x: i64) ![]const u8 {
            try self.game.play(self.events, y, x);
            return self.output();
        }
        /// Undoes the previous turn.
        pub fn undo(self: *@This()) ![]const u8 {
            try self.game.undo(self.events);
            return self.output();
        }
        /// Formats an unknown command.
        pub fn unknown(self: *@This()) ![]const u8 {
            return self.presenter.unknown();
        }
        fn output(self: *@This()) ![]const u8 {
            const body = try self.presenter.output(self.events.list.items);
            self.events.list.clearRetainingCapacity();
            return body;
        }
    };
}

test "commands_forward_events_and_invalid_settings_leave_game_alone" {
    const std = @import("std");
    const Capture = struct {
        calls: *usize,
        fn output(self: @This(), _: []const @import("../domain/event.zig").Event) ![]const u8 {
            self.calls.* += 1;
            return "ok";
        }
        fn unknown(_: @This()) ![]const u8 {
            return "unknown";
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = struct {
        fn pick(_: *anyopaque, _: usize) usize {
            return 0;
        }
    }.pick });
    var events = @import("../domain/event.zig").Events.init(arena.allocator());
    var calls: usize = 0;
    var interactor = Interactor(Capture).init(&game, .{ .calls = &calls }, &events);
    try std.testing.expectEqualStrings("ok", try interactor.setSetting(.{}));
    const before = interactor.game.setting().size;
    try std.testing.expectError(error.InvalidSize, interactor.setSetting(.{ .size = 21 }));
    try std.testing.expectEqual(before, interactor.game.setting().size);
    try std.testing.expectEqualStrings("unknown", try interactor.unknown());
    try std.testing.expectEqual(@as(usize, 1), calls);
}

test "resume_reset_redraw_play_and_undo_forward_their_events" {
    const std = @import("std");
    const Capture = struct {
        calls: *usize,
        fn output(self: @This(), _: []const @import("../domain/event.zig").Event) ![]const u8 {
            self.calls.* += 1;
            return "ok";
        }
        fn unknown(_: @This()) ![]const u8 {
            return "unknown";
        }
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = struct {
        fn pick(_: *anyopaque, _: usize) usize {
            return 0;
        }
    }.pick });
    var events = @import("../domain/event.zig").Events.init(arena.allocator());
    var calls: usize = 0;
    var interactor = Interactor(Capture).init(&game, .{ .calls = &calls }, &events);
    try std.testing.expectEqualStrings("ok", try interactor.resumeGame(.{}));
    try std.testing.expectEqualStrings("ok", try interactor.resumeGame(.{}));
    try std.testing.expectEqualStrings("ok", try interactor.reset());
    try std.testing.expectEqualStrings("ok", try interactor.redraw());
    try std.testing.expectEqualStrings("ok", try interactor.play(2, 4));
    try std.testing.expectEqualStrings("ok", try interactor.undo());
    try std.testing.expectEqual(@as(usize, 6), calls);
}
