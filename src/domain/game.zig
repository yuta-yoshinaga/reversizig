//! Allocation-free game state and event-producing commands.
const std = @import("std");
const board_mod = @import("board.zig");
const Board = board_mod.Board;
const Point = board_mod.Point;
const Mark = board_mod.Mark;
const Color = @import("color.zig").Color;
const settings = @import("setting.zig");
const Setting = settings.Setting;
const Mode = settings.Mode;
const Level = settings.Level;
const Events = @import("event.zig").Events;
const Event = @import("event.zig").Event;
const cpu = @import("cpu.zig");
const search = @import("search.zig");

/// One stone that was placed.
pub const Move = struct { color: Color, point: Point };

/// Game state. Commands write events to the supplied collection.
pub const Game = struct {
    board: Board,
    setting_value: Setting = .{},
    turn: Color = .black,
    move_list: [400]Move = undefined,
    move_count: usize = 0,
    ended_value: bool = false,
    undone_value: bool = false,
    picker: cpu.Picker,

    /// Creates an initial game without events.
    pub fn init(picker: cpu.Picker) Game {
        return .{ .board = Board.init(8) catch unreachable, .picker = picker };
    }

    /// Rebuilds an unfinished game from move points.
    pub fn replay(value: Setting, points: []const Point, was_undone: bool, picker: cpu.Picker) error{ InvalidSize, IllegalMove, CpuToMove, GameOver }!Game {
        try value.validate();
        var game = Game{ .board = try Board.init(value.size), .setting_value = value, .picker = picker };
        game.turn = try game.replayMoves(points);
        if (value.mode == .cpu and game.turn != value.player) return error.CpuToMove;
        if (!game.canMove(game.turn)) return error.GameOver;
        game.undone_value = was_undone;
        return game;
    }

    /// Current settings.
    pub fn setting(self: *const Game) Setting {
        return self.setting_value;
    }
    /// Recorded moves.
    pub fn moves(self: *const Game) []const Move {
        return self.move_list[0..self.move_count];
    }
    /// Whether an undo occurred.
    pub fn undone(self: *const Game) bool {
        return self.undone_value;
    }
    /// Whether the result was announced.
    pub fn ended(self: *const Game) bool {
        return self.ended_value;
    }

    /// Starts a game with the supplied settings.
    pub fn start(self: *Game, out: *Events, value: Setting) error{ InvalidSize, OutOfMemory }!void {
        try value.validate();
        self.setting_value = value;
        try self.reset(out);
    }

    /// Resets and draws the current game.
    pub fn reset(self: *Game, out: *Events) error{OutOfMemory}!void {
        self.board = Board.init(self.setting_value.size) catch unreachable;
        self.move_count = 0;
        self.ended_value = false;
        self.undone_value = false;
        self.turn = if (self.setting_value.mode == .cpu) self.setting_value.player else .black;
        if (self.turn == .white) {
            const legal = self.board.legalMoves(.black);
            self.place(.black, legal[self.picker.pick(legal.len)]);
        }
        try self.drawGame(out, self.setting_value.assist);
    }

    /// Continues a compatible unfinished game.
    pub fn continueWith(self: *Game, out: *Events, value: Setting) error{OutOfMemory}!bool {
        const old = self.setting_value;
        if (self.ended_value or old.mode != value.mode or old.level != value.level or old.player != value.player or old.size != value.size) return false;
        self.setting_value = value;
        try self.redraw(out);
        return true;
    }

    /// Redraws the board and, when ended, the result.
    pub fn redraw(self: *Game, out: *Events) error{OutOfMemory}!void {
        if (self.ended_value) {
            try self.drawGame(out, false);
            try self.showResult(out);
        } else try self.drawGame(out, self.setting_value.assist);
    }

    /// Plays a move for the current player and any CPU replies.
    pub fn play(self: *Game, out: *Events, y: i64, x: i64) error{OutOfMemory}!void {
        if (!self.ended_value) {
            if (y >= 0 and x >= 0 and y < self.board.size() and x < self.board.size() and self.board.mark(self.turn, .{ .y = @intCast(y), .x = @intCast(x) }) != .none) {
                try self.playLegal(out, .{ .y = @intCast(y), .x = @intCast(x) });
            } else try self.message(out, "エラー", "そのマスには置けません。");
        }
        try self.showMoves(out);
    }

    /// Takes back the most recent player turn and redraws.
    pub fn undo(self: *Game, out: *Events) error{OutOfMemory}!void {
        if (self.movesToKeep()) |keep| {
            var points: [400]Point = undefined;
            for (self.move_list[0..keep], 0..) |move, i| points[i] = move.point;
            self.turn = self.replayMoves(points[0..keep]) catch unreachable;
            self.undone_value = true;
        }
        try self.redraw(out);
    }

    fn playLegal(self: *Game, out: *Events, point: Point) error{OutOfMemory}!void {
        self.place(self.turn, point);
        if (self.setting_value.assist) try self.drawAll(out, false);
        try self.showMove(out, point);
        const other = self.turn.opponent();
        var cpu_moves = false;
        if (self.isOver()) try self.end(out) else if (!self.canMove(other)) {
            try self.showPass(out, other);
            if (self.setting_value.assist) try self.drawAll(out, true);
        } else if (self.setting_value.mode == .cpu) cpu_moves = true else {
            self.turn = other;
            if (self.setting_value.assist) try self.drawAll(out, true);
            try self.drawChanges(out);
        }
        try out.append(.{ .wait = if (cpu_moves) self.setting_value.playCpuInterval() else 0 });
        if (cpu_moves) try self.playCpu(out, other);
    }

    fn playCpu(self: *Game, out: *Events, color: Color) error{OutOfMemory}!void {
        var number: usize = 0;
        while (true) : (number += 1) {
            const point = cpu.choose(&self.board, self.setting_value.level, color, search.cpuBudget(number), self.picker) orelse return;
            self.place(color, point);
            try self.showMove(out, point);
            if (self.setting_value.assist) try self.drawAll(out, true);
            if (self.isOver()) {
                try self.end(out);
                return;
            }
            if (self.canMove(self.turn)) return;
            try self.showPass(out, self.turn);
        }
    }

    fn end(self: *Game, out: *Events) error{OutOfMemory}!void {
        self.ended_value = true;
        if (self.setting_value.end_anim) try self.animateEnd(out);
        try out.append(.{ .wait = 0 });
        try self.showResult(out);
        if (self.setting_value.end_anim) try self.showTurnAndScore(out);
    }

    fn animateEnd(self: *Game, out: *Events) error{OutOfMemory}!void {
        var black = self.board.stoneCount(.black);
        var white = self.board.stoneCount(.white);
        try out.append(.{ .turn_message = "" });
        try out.append(.{ .status_message = "" });
        try out.append(.{ .wait = self.setting_value.end_interval });
        for (0..self.board.size()) |y| for (0..self.board.size()) |x| self.replace(null, .{ .y = @intCast(y), .x = @intCast(x) });
        try self.drawAll(out, false);
        try self.showLastMove(out);
        const last = self.board.size() - 1;
        for (0..self.board.size()) |y| for (0..self.board.size()) |x| {
            if (black == 0 and white == 0) break;
            const point: Point = .{ .y = @intCast(y), .x = @intCast(x) };
            if (black > 0) {
                black -= 1;
                self.replace(.black, point);
                try self.draw(out, point);
            }
            if (white > 0) {
                white -= 1;
                const mirrored = Point{ .y = last - point.y, .x = last - point.x };
                self.replace(.white, mirrored);
                try self.draw(out, mirrored);
            }
            try out.append(.{ .wait = self.setting_value.endDrawInterval() });
        };
    }

    fn place(self: *Game, color: Color, point: Point) void {
        std.debug.assert(self.move_count < self.move_list.len);
        self.board.play(color, point) catch unreachable;
        self.move_list[self.move_count] = .{ .color = color, .point = point };
        self.move_count += 1;
    }

    fn replayMoves(self: *Game, points: []const Point) error{IllegalMove}!Color {
        self.board = Board.init(self.setting_value.size) catch unreachable;
        self.move_count = 0;
        var turn: Color = .black;
        for (points, 0..) |point, index| {
            turn = self.colorToMove(turn);
            if (self.board.mark(turn, point) == .none or index >= self.move_list.len) return error.IllegalMove;
            self.place(turn, point);
            turn = turn.opponent();
        }
        return self.colorToMove(turn);
    }
    fn replace(self: *Game, stone: ?Color, point: Point) void {
        self.board.setForcibly(stone, point) catch unreachable;
    }
    fn canMove(self: *const Game, color: Color) bool {
        return self.board.legalMoves(color).len != 0;
    }
    fn isOver(self: *const Game) bool {
        return !self.canMove(.black) and !self.canMove(.white);
    }
    fn colorToMove(self: *const Game, color: Color) Color {
        return if (self.canMove(color)) color else color.opponent();
    }
    fn movesToKeep(self: *const Game) ?usize {
        if (self.ended_value) return null;
        var i = self.move_count;
        while (i > 0) {
            i -= 1;
            if (self.setting_value.mode == .two_players or self.move_list[i].color == self.turn) return i;
        }
        return null;
    }
    fn draw(self: *Game, out: *Events, point: Point) error{OutOfMemory}!void {
        try out.append(.{ .draw_single = .{ .point = point, .stone = self.board.stone(point), .mark = self.board.mark(self.turn, point), .count = self.board.captureCount(self.turn, point) orelse 0 } });
    }
    fn drawAll(self: *Game, out: *Events, marks: bool) error{OutOfMemory}!void {
        for (0..self.board.size()) |y| for (0..self.board.size()) |x| {
            const point: Point = .{ .y = @intCast(y), .x = @intCast(x) };
            if (marks) try self.draw(out, point) else try out.append(.{ .draw_single = .{ .point = point, .stone = self.board.stone(point), .mark = .none, .count = 0 } });
        };
    }
    fn drawGame(self: *Game, out: *Events, assist: bool) error{OutOfMemory}!void {
        try self.drawAll(out, true);
        try self.drawAll(out, assist);
        try self.showLastMove(out);
        try self.showMoves(out);
        try self.showTurnAndScore(out);
    }
    fn showMove(self: *Game, out: *Events, point: Point) error{OutOfMemory}!void {
        try self.draw(out, point);
        try self.showLastMove(out);
        try self.drawChanges(out);
    }
    fn drawChanges(self: *Game, out: *Events) error{OutOfMemory}!void {
        for (0..self.board.size()) |y| for (0..self.board.size()) |x| {
            const p: Point = .{ .y = @intCast(y), .x = @intCast(x) };
            if (self.board.stone(p) != self.board.oldStone(p)) {
                try out.append(.{ .wait = self.setting_value.playDrawInterval() });
                try self.draw(out, p);
            }
        };
        try self.showTurnAndScore(out);
    }
    fn score(self: *const Game, out: *Events) error{OutOfMemory}![]const u8 {
        return std.fmt.allocPrint(out.arena, "プレイヤー1 = {d} プレイヤー2 = {d}", .{ self.board.stoneCount(.black), self.board.stoneCount(.white) });
    }
    fn showTurnAndScore(self: *Game, out: *Events) error{OutOfMemory}!void {
        const number: u8 = self.turn.number();
        const msg = if (self.setting_value.mode == .cpu) try out.print("あなたはプレイヤー{d}です ", .{number}) else try out.print("プレイヤー{d}の番です ", .{number});
        try out.append(.{ .turn_message = msg });
        try out.append(.{ .status_message = try self.score(out) });
    }
    fn showLastMove(self: *Game, out: *Events) error{OutOfMemory}!void {
        const sorted = self.ended_value and self.setting_value.end_anim;
        try out.append(.{ .last_move = if (self.move_count == 0 or sorted) null else self.move_list[self.move_count - 1].point });
    }
    fn showMoves(self: *Game, out: *Events) error{OutOfMemory}!void {
        var text: std.ArrayList(u8) = .empty;
        for (self.moves(), 0..) |move, i| {
            if (i > 0) try text.append(out.arena, ' ');
            try text.append(out.arena, '0' + move.color.number());
            try text.append(out.arena, 'a' + move.point.x);
            const digits = try std.fmt.allocPrint(out.arena, "{d}", .{@as(u16, move.point.y) + 1});
            try text.appendSlice(out.arena, digits);
        }
        try out.append(.{ .moves = .{ .text = text.items, .can_undo = self.movesToKeep() != null } });
    }
    fn showPass(self: *Game, out: *Events, color: Color) error{OutOfMemory}!void {
        const text = if (self.setting_value.mode == .cpu and color == self.turn) "あなたはパスです。" else if (self.setting_value.mode == .cpu) "CPUはパスです。" else try out.print("プレイヤー{d}はパスです。", .{color.number()});
        try self.message(out, "", text);
    }
    fn message(_: *Game, out: *Events, title: []const u8, text: []const u8) error{OutOfMemory}!void {
        try out.append(.{ .dialog = .{ .title = title, .text = text } });
    }
    fn showResult(self: *Game, out: *Events) error{OutOfMemory}!void {
        const black = self.board.stoneCount(.black);
        const white = self.board.stoneCount(.white);
        const winner: ?Color = if (black > white) .black else if (white > black) .white else null;
        const against_cpu = self.setting_value.mode == .cpu;
        var text: []const u8 = if (winner == null) "引き分けです。" else if (!against_cpu) try out.print("プレイヤー{d}の勝ちです。", .{winner.?.number()}) else if (winner.? == self.turn) "あなたの勝ちです。" else "あなたの負けです。";
        if (against_cpu and self.undone_value) text = try std.fmt.allocPrint(out.arena, "{s}\n待ったを使ったので、戦績には数えません。", .{text});
        try out.append(.{ .game_result = .{ .winner = winner, .player = if (against_cpu and !self.undone_value) self.turn else null, .level = if (against_cpu and !self.undone_value) self.setting_value.level else null } });
        try self.message(out, "ゲーム終了", try std.fmt.allocPrint(out.arena, "{s}\n{s}", .{ try self.score(out), text }));
    }
};

const FirstPicker = struct {
    fn pick(_: *anyopaque, _: usize) usize {
        return 0;
    }
};

fn hasMoves(events: []const Event, expected: []const u8, can_undo: bool) bool {
    for (events) |event| if (event == .moves and std.mem.eql(u8, event.moves.text, expected) and event.moves.can_undo == can_undo) return true;
    return false;
}

fn prepareFinalMove(game: *Game, setting: Setting) !Point {
    game.setting_value = setting;
    game.board = try Board.init(setting.size);
    const point = Point{ .y = 2, .x = 2 };
    for (0..setting.size) |y| for (0..setting.size) |x| {
        try game.board.setForcibly(.black, .{ .y = @intCast(y), .x = @intCast(x) });
    };
    try game.board.setForcibly(.white, .{ .y = 2, .x = 3 });
    try game.board.setForcibly(.white, .{ .y = setting.size - 1, .x = setting.size - 1 });
    try game.board.setForcibly(null, point);
    game.board.recalculate();
    game.turn = .black;
    game.move_count = 0;
    game.ended_value = false;
    game.undone_value = false;
    return point;
}

fn hasDialog(events: []const Event, title: []const u8, body_part: []const u8) bool {
    for (events) |event| {
        if (event == .dialog and std.mem.eql(u8, event.dialog.title, title) and std.mem.indexOf(u8, event.dialog.text, body_part) != null) return true;
    }
    return false;
}

fn hasExactEvent(events: []const Event, expected: Event) bool {
    for (events) |event| if (std.meta.eql(event, expected)) return true;
    return false;
}

fn hasExactDialog(events: []const Event, title: []const u8, text: []const u8) bool {
    for (events) |event| if (event == .dialog and std.mem.eql(u8, event.dialog.title, title) and std.mem.eql(u8, event.dialog.text, text)) return true;
    return false;
}

test "moves_event_tracks_play_illegal_move_and_undo" {
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    try game.start(&events, .{ .mode = .two_players });
    try std.testing.expect(hasMoves(events.list.items, "", false));
    events.list.clearRetainingCapacity();
    try game.play(&events, 2, 4);
    try std.testing.expect(hasMoves(events.list.items, "1e3", true));
    events.list.clearRetainingCapacity();
    try game.play(&events, 2, 5);
    try std.testing.expect(hasMoves(events.list.items, "1e3 2f3", true));
    events.list.clearRetainingCapacity();
    try game.play(&events, 0, 0);
    try std.testing.expect(hasMoves(events.list.items, "1e3 2f3", true));
    events.list.clearRetainingCapacity();
    try game.undo(&events);
    try std.testing.expect(hasMoves(events.list.items, "1e3", true));
}

test "replay_rejects_invalid_sequences_and_restores_valid_moves" {
    var context: usize = 0;
    const picker = cpu.Picker{ .context = &context, .pickFn = FirstPicker.pick };
    try std.testing.expectError(error.IllegalMove, Game.replay(.{ .mode = .two_players }, &.{.{ .y = 0, .x = 0 }}, false, picker));
    const restored = try Game.replay(.{ .mode = .two_players }, &.{.{ .y = 2, .x = 4 }}, false, picker);
    try std.testing.expectEqualSlices(Move, &.{.{ .color = .black, .point = .{ .y = 2, .x = 4 } }}, restored.moves());
    try std.testing.expectEqual(Color.white, restored.turn);
    try std.testing.expectEqual(@as(usize, 1), restored.move_count);
}

test "ended_redraw_finishes_with_result_and_undo_keeps_moves" {
    const t = std.testing;
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    const point = try prepareFinalMove(&game, .{ .mode = .two_players, .size = 6, .end_anim = false });
    try game.play(&events, point.y, point.x);
    events.list.clearRetainingCapacity();
    try game.redraw(&events);
    try t.expect(events.list.items.len > 0);
    const last = events.list.items[events.list.items.len - 1];
    try t.expect(last == .dialog);
    try t.expectEqualStrings("ゲーム終了", last.dialog.title);
    var before: [400]Move = undefined;
    @memcpy(before[0..game.moves().len], game.moves());
    const before_count = game.moves().len;
    try game.undo(&events);
    try t.expectEqualSlices(Move, before[0..before_count], game.moves());
}

test "cpu_result_excludes_undone_games_from_tracking" {
    const t = std.testing;
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    const point = try prepareFinalMove(&game, .{ .mode = .cpu, .size = 6, .player = .black, .end_anim = false });
    game.undone_value = true;
    try game.play(&events, point.y, point.x);
    var result: ?Event = null;
    for (events.list.items) |event| if (event == .game_result) {
        result = event;
    };
    try t.expect(result != null);
    try t.expectEqual(Color.black, result.?.game_result.winner);
    try t.expectEqual(@as(?Color, null), result.?.game_result.player);
    try t.expectEqual(@as(?Level, null), result.?.game_result.level);
    const text = try std.fmt.allocPrint(
        arena.allocator(),
        "プレイヤー1 = {d} プレイヤー2 = {d}\nあなたの勝ちです。\n待ったを使ったので、戦績には数えません。",
        .{ game.board.stoneCount(.black), game.board.stoneCount(.white) },
    );
    try t.expect(hasExactDialog(events.list.items, "ゲーム終了", text));

    events.list.clearRetainingCapacity();
    const point2 = try prepareFinalMove(&game, .{ .mode = .cpu, .size = 6, .player = .black, .end_anim = false });
    try game.play(&events, point2.y, point2.x);
    result = null;
    for (events.list.items) |event| if (event == .game_result) {
        result = event;
    };
    try t.expect(result != null);
    try t.expectEqual(@as(?Color, .black), result.?.game_result.player);
    try t.expectEqual(@as(?Level, .normal), result.?.game_result.level);
    try t.expect(!hasDialog(events.list.items, "ゲーム終了", "待ったを使ったので"));
}

test "pass_dialog_text_matches_each_mode" {
    const t = std.testing;
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    game.setting_value.mode = .cpu;
    game.turn = .black;
    try game.showPass(&events, .black);
    try t.expectEqual(1, events.list.items.len);
    try t.expect(hasExactDialog(events.list.items, "", "あなたはパスです。"));
    try t.expectEqual(Color.black, game.turn);
    events.list.clearRetainingCapacity();
    try game.showPass(&events, .white);
    try t.expectEqual(1, events.list.items.len);
    try t.expect(hasExactDialog(events.list.items, "", "CPUはパスです。"));
    try t.expectEqual(Color.black, game.turn);
    events.list.clearRetainingCapacity();
    game.setting_value.mode = .two_players;
    try game.showPass(&events, .white);
    try t.expectEqual(1, events.list.items.len);
    try t.expect(hasExactDialog(events.list.items, "", "プレイヤー2はパスです。"));
    try t.expectEqual(Color.black, game.turn);
}

test "end_animation_sorts_board_and_hides_last_move" {
    const t = std.testing;
    var context: usize = 0;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());

    var animated = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    const point = try prepareFinalMove(&animated, .{ .mode = .two_players, .size = 6, .end_anim = true });
    try animated.play(&events, point.y, point.x);
    try t.expectEqual(@as(u16, 35), animated.board.stoneCount(.black));
    try t.expectEqual(@as(u16, 1), animated.board.stoneCount(.white));
    try t.expectEqual(@as(?Color, .black), animated.board.stone(.{ .y = 0, .x = 0 }));
    try t.expectEqual(@as(?Color, .black), animated.board.stone(.{ .y = 5, .x = 4 }));
    try t.expectEqual(@as(?Color, .white), animated.board.stone(.{ .y = 5, .x = 5 }));
    var found_null_last = false;
    for (events.list.items) |event| if (event == .last_move and event.last_move == null) {
        found_null_last = true;
    };
    try t.expect(found_null_last);

    events.list.clearRetainingCapacity();
    var plain = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    const final_point = try prepareFinalMove(&plain, .{ .mode = .two_players, .size = 6, .end_anim = false });
    try plain.play(&events, final_point.y, final_point.x);
    try t.expectEqual(@as(u16, 35), plain.board.stoneCount(.black));
    try t.expectEqual(@as(?Color, .black), plain.board.stone(.{ .y = 0, .x = 0 }));
    try t.expectEqual(@as(?Color, .white), plain.board.stone(.{ .y = 5, .x = 5 }));
    var found_last = false;
    for (events.list.items) |event| if (event == .last_move and event.last_move != null and std.meta.eql(event.last_move.?, final_point)) {
        found_last = true;
    };
    try t.expect(found_last);
}

test "undo_against_the_cpu_takes_back_the_move_and_the_answer" {
    const t = std.testing;
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    try game.play(&events, 2, 4);
    try t.expect(game.moves().len >= 2);
    events.list.clearRetainingCapacity();
    try game.undo(&events);
    try t.expectEqual(Color.black, game.turn);
    try t.expect(game.moves().len == 0);
    try t.expect(game.undone());

    var fresh = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    try fresh.undo(&events);
    try t.expect(fresh.moves().len == 0);
    try t.expect(!fresh.undone());
}

test "undo_does_not_change_an_ended_game" {
    const t = std.testing;
    var context: usize = 0;
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    _ = try prepareFinalMove(&game, .{ .end_anim = false });
    try game.end(&events);
    events.list.clearRetainingCapacity();
    try game.undo(&events);
    try t.expect(game.ended());
    try t.expect(game.moves().len == 0);
    try t.expect(hasExactEvent(events.list.items, .{ .game_result = .{ .winner = .black, .player = .black, .level = .normal } }));
}

test "continue_with_rejects_identity_changes_and_keeps_display_preferences" {
    const t = std.testing;
    var context: usize = 0;
    const base = Setting{ .mode = .two_players };
    const altered = [_]Setting{
        .{ .mode = .cpu, .level = base.level, .player = base.player, .size = base.size },
        .{ .mode = base.mode, .level = .strong, .player = base.player, .size = base.size },
        .{ .mode = base.mode, .level = base.level, .player = .white, .size = base.size },
        .{ .mode = base.mode, .level = base.level, .player = base.player, .size = 10 },
    };
    for (altered) |value| {
        var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
        game.setting_value = base;
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var events = Events.init(arena.allocator());
        try t.expect(!try game.continueWith(&events, value));
        try t.expectEqual(base.mode, game.setting().mode);
        try t.expectEqual(@as(usize, 0), events.list.items.len);
    }
    var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
    game.setting_value = base;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    try t.expect(try game.continueWith(&events, .{ .mode = .two_players, .assist = false, .speed = .slow, .end_anim = false }));
    try t.expect(!game.setting().assist);
    try t.expectEqual(settings.Speed.slow, game.setting().speed);
    try t.expect(!game.setting().end_anim);
}

test "replay_restores_cpu_position_and_rejects_wrong_turn_outside_and_finished_games" {
    const t = std.testing;
    var context: usize = 0;
    const picker = cpu.Picker{ .context = &context, .pickFn = FirstPicker.pick };
    const setting = Setting{ .level = .weak, .end_anim = false };
    var original = Game.init(picker);
    original.setting_value = setting;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var events = Events.init(arena.allocator());
    try original.start(&events, setting);
    try original.play(&events, 2, 4);
    var points: [400]Point = undefined;
    for (original.moves(), 0..) |move, i| points[i] = move.point;
    const restored = try Game.replay(setting, points[0..original.moves().len], false, picker);
    try t.expectEqualSlices(?Color, original.board.cells[0..], restored.board.cells[0..]);
    try t.expectEqual(original.turn, restored.turn);
    try t.expectEqualSlices(Move, original.moves(), restored.moves());
    try t.expectError(error.CpuToMove, Game.replay(setting, &.{.{ .y = 2, .x = 4 }}, false, picker));
    try t.expectError(error.IllegalMove, Game.replay(setting, &.{.{ .y = 9, .x = 9 }}, false, picker));

    var finished = Game.init(picker);
    const finished_setting = Setting{ .mode = .two_players, .size = 6, .end_anim = false };
    try finished.start(&events, finished_setting);
    while (!finished.ended()) {
        const point = finished.board.legalMoves(finished.turn)[0];
        try finished.play(&events, point.y, point.x);
    }
    var final_points: [400]Point = undefined;
    for (finished.moves(), 0..) |move, i| final_points[i] = move.point;
    const count = finished.moves().len;
    try t.expectError(error.GameOver, Game.replay(finished.setting(), final_points[0..count], false, picker));
    const unfinished = try Game.replay(finished.setting(), final_points[0 .. count - 2], false, picker);
    try t.expectEqual(count - 2, unfinished.moves().len);
}

test "result_text_and_record_fields_match_go_for_cpu_and_two_player_outcomes" {
    const Case = struct { mode: settings.Mode, black: u16, white: u16, player: Color, winner: ?Color, text: []const u8, record: bool };
    const cases = [_]Case{
        .{ .mode = .two_players, .black = 3, .white = 1, .player = .black, .winner = .black, .text = "プレイヤー1の勝ちです。", .record = false },
        .{ .mode = .two_players, .black = 1, .white = 3, .player = .black, .winner = .white, .text = "プレイヤー2の勝ちです。", .record = false },
        .{ .mode = .two_players, .black = 2, .white = 2, .player = .black, .winner = null, .text = "引き分けです。", .record = false },
        .{ .mode = .cpu, .black = 3, .white = 1, .player = .black, .winner = .black, .text = "あなたの勝ちです。", .record = true },
        .{ .mode = .cpu, .black = 1, .white = 3, .player = .black, .winner = .white, .text = "あなたの負けです。", .record = true },
        .{ .mode = .cpu, .black = 1, .white = 3, .player = .white, .winner = .white, .text = "あなたの勝ちです。", .record = true },
        .{ .mode = .cpu, .black = 2, .white = 2, .player = .black, .winner = null, .text = "引き分けです。", .record = true },
    };
    for (cases) |case| {
        var context: usize = 0;
        var game = Game.init(.{ .context = &context, .pickFn = FirstPicker.pick });
        game.setting_value = .{ .mode = case.mode, .size = 6, .end_anim = false };
        game.turn = case.player;
        game.board = try Board.init(6);
        for (0..6) |y| for (0..6) |x| {
            const index = y * 6 + x;
            const stone: ?Color = if (index < case.black) .black else if (index < case.black + case.white) .white else null;
            try game.board.setForcibly(stone, .{ .y = @intCast(y), .x = @intCast(x) });
        };
        game.board.recalculate();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var events = Events.init(arena.allocator());
        try game.end(&events);
        const expected = try std.fmt.allocPrint(arena.allocator(), "プレイヤー1 = {d} プレイヤー2 = {d}\n{s}", .{ case.black, case.white, case.text });
        try std.testing.expect(hasExactEvent(events.list.items, .{ .game_result = .{ .winner = case.winner, .player = if (case.record) case.player else null, .level = if (case.record) .normal else null } }));
        try std.testing.expect(hasExactDialog(events.list.items, "ゲーム終了", expected));
    }
}
