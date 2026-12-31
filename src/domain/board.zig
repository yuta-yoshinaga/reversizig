//! Reversi board, legal move cache, scores, and corner edge helpers.

const std = @import("std");
const Color = @import("color.zig").Color;

/// Board coordinate in row then column order.
pub const Point = struct { y: u8, x: u8 };
/// Legal move marker including capture count ties.
pub const Mark = enum { none, legal, best };
const max_squares = 400;
const directions = [_][2]isize{ .{ -1, -1 }, .{ -1, 0 }, .{ -1, 1 }, .{ 0, -1 }, .{ 0, 1 }, .{ 1, -1 }, .{ 1, 0 }, .{ 1, 1 } };

/// Allocation-free board value with cached legal moves and counts.
pub const Board = struct {
    size_value: u8,
    cells: [max_squares]?Color = @splat(null),
    old: [max_squares]?Color = @splat(null),
    marks_black: [max_squares]Mark = @splat(.none),
    marks_white: [max_squares]Mark = @splat(.none),
    counts_black: [max_squares]u16 = @splat(0),
    counts_white: [max_squares]u16 = @splat(0),
    moves_black: [max_squares]Point = undefined,
    moves_white: [max_squares]Point = undefined,
    len_black: usize = 0,
    len_white: usize = 0,
    black_stones: u16 = 0,
    white_stones: u16 = 0,

    /// Creates a board of size 6 through 20 with four starting stones.
    pub fn init(board_size: u8) error{InvalidSize}!Board {
        if (board_size < 6 or board_size > 20) return error.InvalidSize;
        var b: Board = .{ .size_value = board_size };
        const c: usize = board_size / 2;
        b.cells[(c - 1) * board_size + c - 1] = .black;
        b.cells[(c - 1) * board_size + c] = .white;
        b.cells[c * board_size + c - 1] = .white;
        b.cells[c * board_size + c] = .black;
        b.recalculate();
        b.old = b.cells;
        return b;
    }

    /// Board side length.
    pub fn size(self: *const Board) u8 {
        return self.size_value;
    }
    /// Stone at a square, or null off board/empty.
    pub fn stone(self: *const Board, p: Point) ?Color {
        const i = self.index(p) orelse return null;
        return self.cells[i];
    }
    /// Stone at a square before the last board change.
    pub fn oldStone(self: *const Board, p: Point) ?Color {
        const i = self.index(p) orelse return null;
        return self.old[i];
    }
    /// Move marker at a square.
    pub fn mark(self: *const Board, color: Color, p: Point) Mark {
        const i = self.index(p) orelse return .none;
        return self.marks(color)[i];
    }
    /// Capture count at a square, or null off board.
    pub fn captureCount(self: *const Board, color: Color, p: Point) ?u16 {
        const i = self.index(p) orelse return null;
        return self.counts(color)[i];
    }
    /// Legal moves in row-major order.
    pub fn legalMoves(self: *const Board, color: Color) []const Point {
        return if (color == .black) self.moves_black[0..self.len_black] else self.moves_white[0..self.len_white];
    }
    /// Number of stones of a color.
    pub fn stoneCount(self: *const Board, color: Color) u16 {
        return if (color == .black) self.black_stones else self.white_stones;
    }

    /// Places a legal stone and updates caches.
    pub fn play(self: *Board, color: Color, p: Point) error{ OutsideBoard, IllegalMove }!void {
        const i = self.index(p) orelse return error.OutsideBoard;
        if (self.marks(color)[i] == .none) return error.IllegalMove;
        self.old = self.cells;
        self.cells[i] = color;
        for (directions) |d| {
            var y: isize = @intCast(p.y);
            var x: isize = @intCast(p.x);
            y += d[0];
            x += d[1];
            var run: [20]usize = undefined;
            var n: usize = 0;
            while (self.inBounds(y, x) and self.cells[@as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x))] == color.opponent()) : ({
                y += d[0];
                x += d[1];
            }) {
                run[n] = @as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x));
                n += 1;
            }
            if (n > 0 and self.inBounds(y, x) and self.cells[@as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x))] == color) for (run[0..n]) |at| {
                self.cells[at] = color;
            };
        }
        self.recalculate();
    }
    /// Replaces one square without refreshing cached moves or counts.
    pub fn setForcibly(self: *Board, stone_value: ?Color, p: Point) error{OutsideBoard}!void {
        const i = self.index(p) orelse return error.OutsideBoard;
        self.old = self.cells;
        self.cells[i] = stone_value;
    }
    /// Reports whether a corner edge has a safe uninterrupted line.
    pub fn checkEdge(self: *const Board, color: Color, p: Point) bool {
        const n: isize = self.size_value;
        const y0: isize = p.y;
        const x0: isize = p.x;
        const cases = [_]struct { y: isize, x: isize, dy: isize, dx: isize }{
            .{ .y = 0, .x = 1, .dy = 0, .dx = 1 },          .{ .y = 1, .x = 0, .dy = 1, .dx = 0 },          .{ .y = 1, .x = 1, .dy = 1, .dx = 1 },
            .{ .y = 0, .x = n - 2, .dy = 0, .dx = -1 },     .{ .y = 1, .x = n - 1, .dy = 1, .dx = 0 },      .{ .y = 1, .x = n - 2, .dy = 1, .dx = -1 },
            .{ .y = n - 2, .x = 0, .dy = -1, .dx = 0 },     .{ .y = n - 1, .x = 1, .dy = 0, .dx = 1 },      .{ .y = n - 2, .x = 1, .dy = -1, .dx = 1 },
            .{ .y = n - 2, .x = n - 1, .dy = -1, .dx = 0 }, .{ .y = n - 1, .x = n - 2, .dy = 0, .dx = -1 }, .{ .y = n - 2, .x = n - 2, .dy = -1, .dx = -1 },
        };
        for (cases) |c| {
            if (y0 != c.y or x0 != c.x) continue;
            var y = y0;
            var x = x0;
            var own = false;
            var other = false;
            while (self.inBounds(y, x)) : ({
                y += c.dy;
                x += c.dx;
            }) {
                const s = self.cells[@as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x))];
                if (s == color) own = true else if (s == null and own) break else if (s != null and own) other = true;
            }
            if (own and !other) return true;
        }
        return false;
    }
    /// Returns a corner distance tier, or null for interior squares.
    pub fn edgeTier(self: *const Board, p: Point) ?u8 {
        const n = self.size_value;
        const y = p.y;
        const x = p.x;
        if (y >= n or x >= n) return null;
        if ((y == 0 or y == n - 1) and (x == 0 or x == n - 1)) return 0;
        if (((y == 0 or y == n - 1) and (x == 1 or x == n - 2)) or ((x == 0 or x == n - 1) and (y == 1 or y == n - 2)) or ((y == 1 or y == n - 2) and (x == 1 or x == n - 2))) return 1;
        if (((y == 0 or y == n - 1) and (x == 2 or x == n - 3)) or ((x == 0 or x == n - 1) and (y == 2 or y == n - 3)) or ((y == 2 or y == n - 3) and (x == 2 or x == n - 3))) return 2;
        if (((y == 0 or y == n - 1) and x >= 3 and x <= n - 4) or ((x == 0 or x == n - 1) and y >= 3 and y <= n - 4)) return 3;
        return null;
    }
    fn index(self: *const Board, p: Point) ?usize {
        if (p.y >= self.size_value or p.x >= self.size_value) return null;
        return @as(usize, p.y) * self.size_value + p.x;
    }
    fn inBounds(self: *const Board, y: isize, x: isize) bool {
        return y >= 0 and x >= 0 and y < self.size_value and x < self.size_value;
    }
    fn marks(self: *const Board, color: Color) *const [max_squares]Mark {
        return if (color == .black) &self.marks_black else &self.marks_white;
    }
    fn counts(self: *const Board, color: Color) *const [max_squares]u16 {
        return if (color == .black) &self.counts_black else &self.counts_white;
    }
    fn flips(self: *const Board, p: Point, color: Color) u16 {
        const i = self.index(p) orelse return 0;
        if (self.cells[i] != null) return 0;
        var total: u16 = 0;
        for (directions) |d| {
            var y: isize = @intCast(p.y);
            var x: isize = @intCast(p.x);
            y += d[0];
            x += d[1];
            var count: u16 = 0;
            while (self.inBounds(y, x) and self.cells[@as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x))] == color.opponent()) : ({
                y += d[0];
                x += d[1];
            }) count += 1;
            if (count > 0 and self.inBounds(y, x) and self.cells[@as(usize, @intCast(y)) * self.size_value + @as(usize, @intCast(x))] == color) total += count;
        }
        return total;
    }
    /// Refreshes the cached moves and counts after forced changes.
    pub fn recalculate(self: *Board) void {
        @memset(&self.marks_black, .none);
        @memset(&self.marks_white, .none);
        @memset(&self.counts_black, 0);
        @memset(&self.counts_white, 0);
        self.len_black = 0;
        self.len_white = 0;
        self.black_stones = 0;
        self.white_stones = 0;
        var max = [_]u16{ 0, 0 };
        const side = @as(usize, self.size_value);
        for (0..side) |y| for (0..side) |x| {
            const i = y * side + x;
            if (self.cells[i]) |c| {
                if (c == .black) self.black_stones += 1 else self.white_stones += 1;
            } else for ([_]Color{ .black, .white }, 0..) |c, slot| {
                const count = self.flips(.{ .y = @intCast(y), .x = @intCast(x) }, c);
                if (count == 0) continue;
                if (c == .black) {
                    self.marks_black[i] = .legal;
                    self.counts_black[i] = count;
                    self.moves_black[self.len_black] = .{ .y = @intCast(y), .x = @intCast(x) };
                    self.len_black += 1;
                } else {
                    self.marks_white[i] = .legal;
                    self.counts_white[i] = count;
                    self.moves_white[self.len_white] = .{ .y = @intCast(y), .x = @intCast(x) };
                    self.len_white += 1;
                }
                max[slot] = @max(max[slot], count);
            }
        };
        const square_count = @as(usize, self.size_value) * self.size_value;
        for (0..square_count) |i| {
            if (self.marks_black[i] != .none and self.counts_black[i] == max[0]) self.marks_black[i] = .best;
            if (self.marks_white[i] != .none and self.counts_white[i] == max[1]) self.marks_white[i] = .best;
        }
    }
};

test "opening legal moves, play caches, and fixed forced changes" {
    const testing = std.testing;
    var b = try Board.init(8);
    try testing.expectEqual(@as(usize, 4), b.legalMoves(.black).len);
    try testing.expectEqual(Point{ .y = 2, .x = 4 }, b.legalMoves(.black)[0]);
    try b.play(.black, .{ .y = 2, .x = 4 });
    try testing.expectEqual(@as(u16, 4), b.stoneCount(.black));
    try testing.expectEqual(@as(u16, 1), b.stoneCount(.white));
    const before = b.legalMoves(.white).len;
    try b.setForcibly(.black, .{ .y = 0, .x = 0 });
    try testing.expectEqual(before, b.legalMoves(.white).len);
}

test "initial_moves_marks_and_counts_match_go_for_even_and_odd_sizes" {
    const t = std.testing;
    const cases = .{
        .{ @as(u8, 6), [_]Point{ .{ .y = 1, .x = 3 }, .{ .y = 2, .x = 4 }, .{ .y = 3, .x = 1 }, .{ .y = 4, .x = 2 } } },
        .{ @as(u8, 7), [_]Point{ .{ .y = 1, .x = 3 }, .{ .y = 2, .x = 4 }, .{ .y = 3, .x = 1 }, .{ .y = 4, .x = 2 } } },
        .{ @as(u8, 8), [_]Point{ .{ .y = 2, .x = 4 }, .{ .y = 3, .x = 5 }, .{ .y = 4, .x = 2 }, .{ .y = 5, .x = 3 } } },
    };
    inline for (cases) |case| {
        const b = try Board.init(case[0]);
        const expected: [4]Point = case[1];
        try t.expectEqualSlices(Point, expected[0..], b.legalMoves(.black));
        try t.expectEqual(@as(u16, 2), b.stoneCount(.black));
        try t.expectEqual(@as(u16, 2), b.stoneCount(.white));
        for (case[1]) |p| {
            try t.expectEqual(Mark.best, b.mark(.black, p));
            try t.expectEqual(@as(?u16, 1), b.captureCount(.black, p));
        }
    }
    for ([_]u8{ 6, 8, 16, 20 }) |size| {
        var b = try Board.init(size);
        try b.play(.black, b.legalMoves(.black)[0]);
        try t.expectEqual(@as(u16, 4), b.stoneCount(.black));
    }
}

test "only_moves_with_the_maximum_capture_count_are_best" {
    const t = std.testing;
    var b = try Board.init(8);
    for (0..8) |y| for (0..8) |x| try b.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
    const setup = [_]struct { u8, u8, Color }{
        .{ 3, 3, .black }, .{ 3, 4, .white }, .{ 5, 2, .black }, .{ 5, 3, .white },
        .{ 5, 4, .white }, .{ 2, 2, .black }, .{ 2, 3, .white }, .{ 2, 4, .white },
    };
    for (setup) |v| try b.setForcibly(v[2], .{ .y = v[0], .x = v[1] });
    b.recalculate();
    try t.expectEqual(@as(?u16, 1), b.captureCount(.black, .{ .y = 3, .x = 5 }));
    try t.expectEqual(Mark.legal, b.mark(.black, .{ .y = 3, .x = 5 }));
    try t.expectEqual(@as(?u16, 2), b.captureCount(.black, .{ .y = 5, .x = 5 }));
    try t.expectEqual(Mark.best, b.mark(.black, .{ .y = 5, .x = 5 }));
    try t.expectEqual(Mark.best, b.mark(.black, .{ .y = 2, .x = 5 }));
    try t.expectEqual(@as(?u16, 2), b.captureCount(.black, .{ .y = 2, .x = 5 }));
}

test "move_updates_old_board_and_white_legal_cache" {
    const t = std.testing;
    var b = try Board.init(8);
    try b.play(.black, .{ .y = 2, .x = 4 });
    const expected = [_]Point{ .{ .y = 2, .x = 3 }, .{ .y = 2, .x = 5 }, .{ .y = 4, .x = 5 } };
    try t.expectEqualSlices(Point, &expected, b.legalMoves(.white));
    try t.expectEqual(Mark.best, b.mark(.white, .{ .y = 2, .x = 3 }));
    try t.expectEqual(Mark.best, b.mark(.white, .{ .y = 2, .x = 5 }));
    try t.expectEqual(Mark.best, b.mark(.white, .{ .y = 4, .x = 5 }));
    try t.expectEqual(@as(u16, 4), b.stoneCount(.black));
    try t.expectEqual(@as(u16, 1), b.stoneCount(.white));
    try t.expectEqual(@as(?Color, null), b.oldStone(.{ .y = 2, .x = 4 }));
    try t.expectEqual(@as(?Color, .white), b.oldStone(.{ .y = 3, .x = 4 }));
}

test "outside_move_is_rejected_and_forced_change_keeps_caches" {
    const t = std.testing;
    var b = try Board.init(8);
    try t.expectError(error.OutsideBoard, b.play(.black, .{ .y = 8, .x = 0 }));
    var before: [4]Point = undefined;
    @memcpy(&before, b.legalMoves(.black));
    try b.setForcibly(.black, .{ .y = 0, .x = 0 });
    try t.expectEqualSlices(Point, &before, b.legalMoves(.black));
    try t.expectEqual(@as(u16, 2), b.stoneCount(.black));
}

test "all_edge_tiers_match_go_map" {
    const b = try Board.init(8);
    const rows = [_][]const u8{ "01233210", "11....11", "2.2..2.2", "3......3", "3......3", "2.2..2.2", "11....11", "01233210" };
    for (rows, 0..) |row, y| for (row, 0..) |expected, x| {
        const tier = b.edgeTier(.{ .y = @intCast(y), .x = @intCast(x) });
        if (expected == '.') try std.testing.expect(tier == null) else try std.testing.expectEqual(expected - '0', tier.?);
    };
}

test "check_edge_covers_each_corner_direction" {
    const cases = [_]struct { Point, isize, isize }{
        .{ .{ .y = 0, .x = 1 }, 0, 1 },  .{ .{ .y = 1, .x = 0 }, 1, 0 },  .{ .{ .y = 1, .x = 1 }, 1, 1 },
        .{ .{ .y = 0, .x = 6 }, 0, -1 }, .{ .{ .y = 1, .x = 7 }, 1, 0 },  .{ .{ .y = 1, .x = 6 }, 1, -1 },
        .{ .{ .y = 6, .x = 0 }, -1, 0 }, .{ .{ .y = 7, .x = 1 }, 0, 1 },  .{ .{ .y = 6, .x = 1 }, -1, 1 },
        .{ .{ .y = 6, .x = 7 }, -1, 0 }, .{ .{ .y = 7, .x = 6 }, 0, -1 }, .{ .{ .y = 6, .x = 6 }, -1, -1 },
    };
    for (cases) |case| {
        var b = try Board.init(8);
        for (0..8) |y| for (0..8) |x| try b.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
        var y: isize = case[0].y;
        var x: isize = case[0].x;
        while (y + case[1] >= 0 and x + case[2] >= 0 and y + case[1] < 8 and x + case[2] < 8) {
            y += case[1];
            x += case[2];
        }
        try b.setForcibly(.black, .{ .y = @intCast(y), .x = @intCast(x) });
        try std.testing.expect(b.checkEdge(.black, case[0]));
        try b.setForcibly(null, .{ .y = @intCast(y), .x = @intCast(x) });
        const end_y = y;
        const end_x = x;
        const prev_y = end_y - case[1];
        const prev_x = end_x - case[2];
        try b.setForcibly(.black, .{ .y = @intCast(prev_y), .x = @intCast(prev_x) });
        try b.setForcibly(.white, .{ .y = @intCast(end_y), .x = @intCast(end_x) });
        try std.testing.expect(!b.checkEdge(.black, case[0]));
    }
}
