//! Allocation-free budgeted alpha-beta search.
const std = @import("std");
const Color = @import("color.zig").Color;
const board_mod = @import("board.zig");
const Board = board_mod.Board;
const Point = board_mod.Point;
const Level = @import("setting.zig").Level;
/// Full strong search work budget.
pub const SEARCH_BUDGET: i64 = 300000;
const max_flips = 396 * 144;
const stone_value: i32 = 100000;
const Square = struct { at: usize, value: i32, corner: ?usize };
const Search = struct {
    board: [484]?Color = @splat(null),
    width: usize,
    squares: [400]Square = undefined,
    count: usize = 0,
    flipped: [max_flips]u16 = undefined,
    flips_len: usize = 0,
    budget: i64,
    exhausted: bool = false,
    fn init(self: *Search, b: *const Board, budget: i64) void {
        self.* = .{ .width = @as(usize, b.size()) + 2, .budget = budget };
        const s = self;
        for (0..b.size()) |y| for (0..b.size()) |x| {
            const at = (y + 1) * s.width + x + 1;
            s.board[at] = b.cells[y * @as(usize, b.size()) + x];
            s.squares[s.count] = square(y, x, b.size(), s.width);
            s.count += 1;
        };
        for (1..s.count) |i| {
            const item = s.squares[i];
            var j = i;
            while (j > 0 and s.squares[j - 1].value < item.value) : (j -= 1) s.squares[j] = s.squares[j - 1];
            s.squares[j] = item;
        }
    }
    fn square(y: usize, x: usize, n: u8, w: usize) Square {
        const size: usize = n;
        const dy = @min(y, size - 1 - y);
        const dx = @min(x, size - 1 - x);
        const near = @min(dy, dx);
        const far = @max(dy, dx);
        const at = (y + 1) * w + x + 1;
        var corner: ?usize = null;
        const value: i32 = if (far == 0) 100 else if (far == 1) blk: {
            const cy = if (y > dy) size - 1 else 0;
            const cx = if (x > dx) size - 1 else 0;
            corner = (cy + 1) * w + cx + 1;
            break :blk if (near == 1) -50 else -25;
        } else if (near == 0) 8 else if (near == 1) -2 else 1;
        return .{ .at = at, .value = value, .corner = corner };
    }
    fn legal(s: *const Search, at: usize, c: Color) bool {
        for ([_]isize{ -1, 0, 1 }) |dy| for ([_]isize{ -1, 0, 1 }) |dx| {
            if (dy == 0 and dx == 0) continue;
            const step = dy * @as(isize, @intCast(s.width)) + dx;
            var i: usize = @intCast(@as(isize, @intCast(at)) + step);
            if (s.board[i] != c.opponent()) continue;
            while (s.board[i] == c.opponent()) i = @intCast(@as(isize, @intCast(i)) + step);
            if (s.board[i] == c) return true;
        };
        return false;
    }
    fn play(s: *Search, at: usize, c: Color) bool {
        const mark = s.flips_len;
        for ([_]isize{ -1, 0, 1 }) |dy| for ([_]isize{ -1, 0, 1 }) |dx| {
            if (dy == 0 and dx == 0) continue;
            const step = dy * @as(isize, @intCast(s.width)) + dx;
            var i: usize = @intCast(@as(isize, @intCast(at)) + step);
            while (s.board[i] == c.opponent()) i = @intCast(@as(isize, @intCast(i)) + step);
            if (s.board[i] != c) continue;
            i = @intCast(@as(isize, @intCast(i)) - step);
            while (i != at) {
                std.debug.assert(s.flips_len < s.flipped.len);
                s.board[i] = c;
                s.flipped[s.flips_len] = @intCast(i);
                s.flips_len += 1;
                i = @intCast(@as(isize, @intCast(i)) - step);
            }
        };
        if (s.flips_len == mark) return false;
        s.board[at] = c;
        return true;
    }
    fn undo(s: *Search, at: usize, c: Color, mark: usize) void {
        for (s.flipped[mark..s.flips_len]) |i| s.board[i] = c.opponent();
        s.flips_len = mark;
        s.board[at] = null;
    }
    fn estimate(s: *Search, c: Color) i32 {
        s.budget -= @intCast(s.count);
        s.exhausted = s.exhausted or s.budget < 0;
        var v: i32 = 0;
        var own: i32 = 0;
        var other: i32 = 0;
        for (s.squares[0..s.count]) |sq| {
            if (s.board[sq.at]) |stone| {
                if (stone == c) v += s.squareValue(sq) else v -= s.squareValue(sq);
            } else {
                own += @intFromBool(s.legal(sq.at, c));
                other += @intFromBool(s.legal(sq.at, c.opponent()));
            }
        }
        if (own == 0 and other == 0) return s.stones(c) * stone_value;
        return v + 6 * (own - other);
    }
    fn search(s: *Search, c: Color, depth: usize, alpha0: i32, beta: i32) i32 {
        if (depth == 0) return s.estimate(c);
        s.budget -= @intCast(s.count);
        if (s.budget < 0) {
            s.exhausted = true;
            return 0;
        }
        var alpha = alpha0;
        var value: i32 = -(1 << 30);
        var moved = false;
        for (s.squares[0..s.count]) |sq| {
            if (s.board[sq.at] != null) continue;
            const m = s.flips_len;
            if (!s.play(sq.at, c)) continue;
            moved = true;
            value = @max(value, -s.search(c.opponent(), depth - 1, -beta, -alpha));
            s.undo(sq.at, c, m);
            if (s.exhausted) return 0;
            alpha = @max(alpha, value);
            if (alpha >= beta) break;
        }
        if (moved) return value;
        if (s.canMove(c.opponent())) return -s.search(c.opponent(), depth, -beta, -alpha);
        return s.stones(c) * stone_value;
    }
    fn squareValue(s: *const Search, sq: Square) i32 {
        if (sq.corner) |at| if (s.board[at] != null) return 8;
        return sq.value;
    }
    fn stones(s: *const Search, c: Color) i32 {
        var total: i32 = 0;
        for (s.squares[0..s.count]) |sq| {
            if (s.board[sq.at]) |stone| {
                if (stone == c) total += 1 else total -= 1;
            }
        }
        return total;
    }
    fn canMove(s: *const Search, c: Color) bool {
        for (s.squares[0..s.count]) |sq| if (s.board[sq.at] == null and s.legal(sq.at, c)) return true;
        return false;
    }
};
/// Moves the best candidates to the front.
fn reorder(order: []usize, best: []const usize) void {
    // The others keep their previous order, because ties and cut-offs depend on it.
    var old: [400]usize = undefined;
    @memcpy(old[0..order.len], order);
    @memcpy(order[0..best.len], best);
    var next = best.len;
    for (old[0..order.len]) |index| {
        if (std.mem.findScalar(usize, best, index) != null) continue;
        order[next] = index;
        next += 1;
    }
}

/// Search candidate move indexes, preserving square order on equal values.
pub fn bestMoves(b: *const Board, c: Color, budget: i64, out: *[400]usize) usize {
    var s: Search = undefined;
    s.init(b, budget);
    var moves: [400]usize = undefined;
    const legal = b.legalMoves(c);
    for (legal, 0..) |p, i| moves[i] = (@as(usize, p.y) + 1) * s.width + p.x + 1;
    var best_count: usize = 0;
    var order: [400]usize = undefined;
    for (0..legal.len) |i| order[i] = i;
    var empty: usize = 0;
    for (s.squares[0..s.count]) |sq| if (s.board[sq.at] == null) {
        empty += 1;
    };
    for (0..empty) |depth| {
        var equal: [400]usize = undefined;
        var n: usize = 0;
        var value: i32 = -(1 << 30);
        for (order[0..legal.len]) |index| {
            const at = moves[index];
            const mark = s.flips_len;
            if (!s.play(at, c)) continue;
            const score = -s.search(c.opponent(), depth, -(1 << 30), -(value - 1));
            s.undo(at, c, mark);
            if (s.exhausted and depth > 0) return best_count;
            if (score > value) {
                value = score;
                n = 0;
            }
            if (score == value) {
                equal[n] = index;
                n += 1;
            }
        }
        @memcpy(out[0..n], equal[0..n]);
        best_count = n;
        reorder(order[0..legal.len], equal[0..n]);
        if (s.exhausted) break;
    }
    return best_count;
}
/// Per-move diminishing CPU budget.
pub fn cpuBudget(move_number: usize) i64 {
    return SEARCH_BUDGET >> @min(move_number, 62);
}
/// Level-specific search budget.
pub fn levelBudget(level: Level, size: u8, budget: i64) i64 {
    return if (level == .fairly_strong) @min(budget, 100 * @as(i64, size) * size) else budget;
}

const testing = std.testing;

const Stone = struct { u8, u8, Color };

fn position(size: u8, stones: []const Stone) !Board {
    var board = try Board.init(size);
    for (0..size) |y| for (0..size) |x| {
        try board.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
    };
    for (stones) |stone| try board.setForcibly(stone[2], .{ .y = stone[0], .x = stone[1] });
    return board;
}

test "budgets and opening ties match Go" {
    try testing.expectEqual(SEARCH_BUDGET, cpuBudget(0));
    var total: i64 = 0;
    for (0..400) |number| total += cpuBudget(number);
    try testing.expect(total <= 2 * SEARCH_BUDGET);
    try testing.expectEqual(6_400, levelBudget(.fairly_strong, 8, SEARCH_BUDGET));
    const board = try Board.init(8);
    var out: [400]usize = undefined;
    try testing.expectEqual(4, bestMoves(&board, .black, 100_000, &out));
}

test "level caps match Go values" {
    try testing.expectEqual(3_600, levelBudget(.fairly_strong, 6, SEARCH_BUDGET));
    try testing.expectEqual(25_600, levelBudget(.fairly_strong, 16, SEARCH_BUDGET));
    try testing.expectEqual(1_000, levelBudget(.fairly_strong, 16, 1_000));
    try testing.expectEqual(SEARCH_BUDGET, levelBudget(.strong, 8, SEARCH_BUDGET));
}

test "squares of equal value keep their row-major order" {
    const board = try Board.init(8);
    var s: Search = undefined;
    s.init(&board, 0);
    for (s.squares[0 .. s.count - 1], s.squares[1..s.count]) |previous, current| {
        try testing.expect(previous.value >= current.value);
        if (previous.value == current.value) try testing.expect(previous.at < current.at);
    }
}

test "the fast rules match the moves of the board, and undo restores the position" {
    const board = try Board.init(8);
    var s: Search = undefined;
    s.init(&board, 0);
    const before = s.board;
    for ([_]Color{ .black, .white }) |color| for (0..8) |y| for (0..8) |x| {
        const point: Point = .{ .y = @intCast(y), .x = @intCast(x) };
        const at = (y + 1) * s.width + x + 1;
        const expected = board.mark(color, point) != .none;
        // The caller skips occupied squares, which these rules do not check.
        if (board.stone(point) == null) try testing.expectEqual(expected, s.legal(at, color));
        if (!expected) continue;
        const mark = s.flips_len;
        try testing.expect(s.play(at, color));
        try testing.expectEqual(board.captureCount(color, point).?, s.flips_len - mark);
        s.undo(at, color, mark);
        try testing.expectEqualSlices(?Color, &before, &s.board);
    };
}

test "the estimate prefers the reference positions of Go and is symmetric" {
    const pairs = [_][2][]const Stone{
        .{
            &.{ .{ 3, 2, .white }, .{ 3, 3, .black }, .{ 3, 4, .white }, .{ 5, 5, .black } },
            &.{ .{ 3, 2, .black }, .{ 3, 3, .white }, .{ 3, 4, .black }, .{ 5, 5, .white } },
        },
        .{
            &.{ .{ 2, 5, .black }, .{ 4, 3, .black }, .{ 4, 4, .white } },
            &.{ .{ 1, 1, .black }, .{ 4, 3, .black }, .{ 4, 4, .white } },
        },
        .{
            &.{ .{ 0, 0, .white }, .{ 1, 1, .black }, .{ 4, 3, .black }, .{ 4, 4, .white } },
            &.{ .{ 0, 0, .white }, .{ 1, 6, .black }, .{ 4, 3, .black }, .{ 4, 4, .white } },
        },
    };
    for (pairs) |pair| {
        var values: [2]i32 = undefined;
        for (pair, &values) |stones, *value| {
            const board = try position(8, stones);
            var s: Search = undefined;
            s.init(&board, SEARCH_BUDGET);
            value.* = s.estimate(.black);
            try testing.expectEqual(-value.*, s.estimate(.white));
        }
        try testing.expect(values[0] > values[1]);
    }
}

test "a shallow search takes a corner from both sides on every board size" {
    for ([_]u8{ 6, 8, 16 }) |size| {
        const last = size - 1;
        const cases = [_]struct { Point, [2]Stone }{
            .{ .{ .y = 0, .x = 0 }, .{ .{ 0, 1, .black }, .{ 0, 2, .white } } },
            .{ .{ .y = last, .x = last }, .{ .{ last - 1, last, .black }, .{ last - 2, last, .white } } },
        };
        for (cases) |case| {
            var board = try position(size, &case[1]);
            board.recalculate();
            var out: [400]usize = undefined;
            try testing.expectEqual(1, bestMoves(&board, .white, 1, &out));
            try testing.expectEqual(case[0], board.legalMoves(.white)[out[0]]);
        }
    }
}

test "a search whose budget ends early keeps the order of the last full depth" {
    // Both passes over the moves matter: the second must start with the best of the
    // first, and keep the others in their previous order.
    var order = [_]usize{ 2, 0, 3, 1 };
    reorder(&order, &.{3});
    try testing.expectEqualSlices(usize, &.{ 3, 2, 0, 1 }, &order);
    reorder(&order, &.{ 2, 1 });
    try testing.expectEqualSlices(usize, &.{ 2, 1, 3, 0 }, &order);
}

fn finalDifference(board: *const Board, turn: Color) i32 {
    const legal = board.legalMoves(turn);
    if (legal.len == 0) {
        if (board.legalMoves(turn.opponent()).len == 0) return @as(i32, board.stoneCount(turn)) - @as(i32, board.stoneCount(turn.opponent()));
        return -finalDifference(board, turn.opponent());
    }
    var best: i32 = std.math.minInt(i32);
    for (legal) |point| {
        var next = board.*;
        next.play(turn, point) catch unreachable;
        best = @max(best, -finalDifference(&next, turn.opponent()));
    }
    return best;
}

test "exact_endgame_search_returns_only_moves_with_maximum_final_stone_difference" {
    var board = try Board.init(6);
    var turn: Color = .black;
    while (board.size() * board.size() - board.stoneCount(.black) - board.stoneCount(.white) > 5) {
        const legal = board.legalMoves(turn);
        if (legal.len > 0) try board.play(turn, legal[0]);
        turn = turn.opponent();
    }
    if (board.legalMoves(turn).len == 0) turn = turn.opponent();
    const moves = board.legalMoves(turn);
    try testing.expect(moves.len > 0);
    var values: [400]i32 = undefined;
    var best: i32 = std.math.minInt(i32);
    for (moves, 0..) |point, i| {
        var next = board;
        try next.play(turn, point);
        values[i] = -finalDifference(&next, turn.opponent());
        best = @max(best, values[i]);
    }
    var lower = false;
    var expected: [400]usize = undefined;
    var expected_len: usize = 0;
    for (values[0..moves.len], 0..) |value, i| {
        if (value < best) lower = true;
        if (value == best) {
            expected[expected_len] = i;
            expected_len += 1;
        }
    }
    try testing.expect(lower);
    var got: [400]usize = undefined;
    const got_len = bestMoves(&board, turn, SEARCH_BUDGET, &got);
    try testing.expectEqualSlices(usize, expected[0..expected_len], got[0..got_len]);
}
