//! CPU move selection for all levels.
const Board = @import("board.zig").Board;
const Color = @import("color.zig").Color;
const Point = @import("board.zig").Point;
const Level = @import("setting.zig").Level;
const search = @import("search.zig");
/// Callback used to select a deterministic index.
pub const Picker = struct {
    context: *anyopaque,
    pickFn: *const fn (*anyopaque, usize) usize,
    /// Selects an index from 0..n.
    pub fn pick(self: Picker, n: usize) usize {
        return self.pickFn(self.context, n);
    }
};
/// Chooses a legal move without changing the board.
pub fn choose(board: *const Board, level: Level, color: Color, budget: i64, picker: Picker) ?Point {
    const moves = board.legalMoves(color);
    if (moves.len == 0) return null;
    const first = picker.pick(moves.len);
    if (level == .weak) return moves[first];
    if (level == .normal) {
        const opponent = board.stoneCount(color.opponent());
        var i = moves.len;
        while (i > 0) {
            i -= 1;
            if (board.captureCount(color, moves[i]) == opponent) return moves[i];
        }
        var near: [400]usize = undefined;
        var regular: [400]usize = undefined;
        var near_len: usize = 0;
        var regular_len: usize = 0;
        for (moves, 0..) |p, index| {
            if (board.edgeTier(p) == 1) {
                near[near_len] = index;
                near_len += 1;
            } else {
                regular[regular_len] = index;
                regular_len += 1;
            }
        }
        const candidates = if (regular_len > 0) regular[0..regular_len] else near[0..near_len];
        // Choose this even when a better square follows: the choice advances the random sequence.
        i = candidates.len;
        const fallback = while (i > 0) {
            i -= 1;
            if (board.mark(color, moves[candidates[i]]) == .best) break i;
        } else picker.pick(candidates.len);
        if (regular_len > 0) {
            for ([_]u8{ 0, 2, 3 }) |tier| {
                i = regular_len;
                while (i > 0) {
                    i -= 1;
                    const index = regular[i];
                    if (board.edgeTier(moves[index]) == tier) return moves[index];
                }
            }
        } else {
            i = near_len;
            while (i > 0) {
                i -= 1;
                const index = near[i];
                if (board.checkEdge(color, moves[index])) return moves[index];
            }
        }
        return moves[candidates[fallback]];
    }
    var out: [400]usize = undefined;
    const count = search.bestMoves(board, color, search.levelBudget(level, board.size(), budget), &out);
    if (count == 0) return moves[first];
    return moves[out[picker.pick(count)]];
}

const testing = @import("std").testing;

fn position(black: []const Point, white: []const Point) !Board {
    var board = try Board.init(8);
    for (0..8) |y| for (0..8) |x| {
        try board.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
    };
    for (black) |point| try board.setForcibly(.black, point);
    for (white) |point| try board.setForcibly(.white, point);
    try board.play(.black, .{ .y = 5, .x = 3 });
    return board;
}

fn expectNormal(board: *const Board, legal: []const Point, expected: Point) !void {
    try testing.expectEqualSlices(Point, legal, board.legalMoves(.black));
    var fixed: Fixed = .{ .value = 0 };
    try testing.expectEqual(expected, choose(board, .normal, .black, 1, fixed.picker()).?);
}

/// Picks a fixed index and records the sizes of the lists it picked from.
const Fixed = struct {
    value: usize,
    calls: [8]usize = undefined,
    count: usize = 0,

    fn picker(self: *Fixed) Picker {
        return .{ .context = self, .pickFn = pickFixed };
    }

    fn pickFixed(context: *anyopaque, n: usize) usize {
        const self: *Fixed = @ptrCast(@alignCast(context));
        self.calls[self.count] = n;
        self.count += 1;
        return @min(self.value, n - 1);
    }

    fn expectCalls(self: *const Fixed, want: []const usize) !void {
        try testing.expectEqualSlices(usize, want, self.calls[0..self.count]);
    }
};

test "the weak picker is called once, and never without moves" {
    var fixed: Fixed = .{ .value = 2 };
    var board = try Board.init(8);
    try testing.expectEqual(Point{ .y = 4, .x = 2 }, choose(&board, .weak, .black, 10, fixed.picker()).?);
    try fixed.expectCalls(&.{4});

    board = try Board.init(6);
    var color: Color = .black;
    var passes: usize = 0;
    while (passes < 2) {
        const moves = board.legalMoves(color);
        if (moves.len > 0) {
            try board.play(color, moves[0]);
            passes = 0;
        } else passes += 1;
        color = color.opponent();
    }
    var unused: Fixed = .{ .value = 0 };
    try testing.expectEqual(null, choose(&board, .weak, color, 10, unused.picker()));
    try unused.expectCalls(&.{});
}

test "the normal level takes the last best capture without another pick" {
    var fixed: Fixed = .{ .value = 0 };
    const board = try Board.init(8);
    try testing.expectEqual(Point{ .y = 5, .x = 3 }, choose(&board, .normal, .black, 1, fixed.picker()).?);
    try fixed.expectCalls(&.{4});
}

// The recorded games in tests/golden.zig never reach this position.
test "the normal level takes all opposing stones rather than a better square" {
    var fixed: Fixed = .{ .value = 0 };
    var board = try Board.init(8);
    for (0..8) |y| for (0..8) |x| {
        try board.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
    };
    try board.setForcibly(.black, .{ .y = 1, .x = 2 });
    try board.setForcibly(.black, .{ .y = 2, .x = 3 });
    try board.setForcibly(.white, .{ .y = 1, .x = 3 });
    try board.setForcibly(.white, .{ .y = 1, .x = 4 });
    // This move turns nothing here, but it refreshes the legal moves.
    try board.play(.black, .{ .y = 5, .x = 3 });
    try testing.expectEqualSlices(Point, &.{
        .{ .y = 0, .x = 3 }, .{ .y = 0, .x = 5 }, .{ .y = 1, .x = 5 },
    }, board.legalMoves(.black));
    try testing.expectEqual(Point{ .y = 1, .x = 5 }, choose(&board, .normal, .black, 1, fixed.picker()).?);
    try fixed.expectCalls(&.{3});
}

test "stronger levels pick from the search candidates after the initial pick" {
    var fixed: Fixed = .{ .value = 0 };
    const board = try Board.init(8);
    const selected = choose(&board, .strong, .black, 100_000, fixed.picker()).?;
    try testing.expect(board.mark(.black, selected) != .none);
    try fixed.expectCalls(&.{ 4, 4 });
}

test "normal_takes_a_corner_rather_than_more_stones" {
    const board = try position(&.{ .{ .y = 0, .x = 2 }, .{ .y = 2, .x = 6 } }, &.{ .{ .y = 0, .x = 1 }, .{ .y = 2, .x = 4 }, .{ .y = 2, .x = 5 } });
    try expectNormal(&board, &.{ .{ .y = 0, .x = 0 }, .{ .y = 2, .x = 3 } }, .{ .y = 0, .x = 0 });
}

test "normal_takes_an_edge_rather_than_more_stones" {
    const board = try position(&.{ .{ .y = 0, .x = 5 }, .{ .y = 2, .x = 6 } }, &.{ .{ .y = 0, .x = 4 }, .{ .y = 2, .x = 4 }, .{ .y = 2, .x = 5 } });
    try expectNormal(&board, &.{ .{ .y = 0, .x = 3 }, .{ .y = 2, .x = 3 } }, .{ .y = 0, .x = 3 });
}

test "normal_leaves_the_square_next_to_a_corner_for_an_inner_one" {
    const board = try position(&.{ .{ .y = 0, .x = 4 }, .{ .y = 2, .x = 6 } }, &.{ .{ .y = 0, .x = 2 }, .{ .y = 0, .x = 3 }, .{ .y = 2, .x = 5 } });
    try expectNormal(&board, &.{ .{ .y = 0, .x = 1 }, .{ .y = 2, .x = 4 } }, .{ .y = 2, .x = 4 });
}

test "normal_plays_next_to_a_corner_when_nothing_else_is_legal" {
    const board = try position(&.{.{ .y = 0, .x = 3 }}, &.{ .{ .y = 0, .x = 2 }, .{ .y = 7, .x = 7 } });
    try expectNormal(&board, &.{.{ .y = 0, .x = 1 }}, .{ .y = 0, .x = 1 });
}
