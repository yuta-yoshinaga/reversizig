//! Compares the replies with those of reversigo, byte for byte.
//!
//! `tests/golden/generate.sh` recorded `cpu_games.jsonl` from reversigo, with `Sequence` in
//! place of its random numbers. The two `.golden` files are copies from reversigo.

const std = @import("std");
const reversizig = @import("reversizig");

const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const App = reversizig.web.App;
const Picker = reversizig.domain.Picker;
const testing = std.testing;

/// The fixed sequence that `tests/golden/pick.go.txt` also implements.
const Sequence = struct {
    state: u64,

    fn picker(self: *Sequence) Picker {
        return .{ .context = self, .pickFn = pick };
    }

    fn pick(context: *anyopaque, n: usize) usize {
        const self: *Sequence = @ptrCast(@alignCast(context));
        self.state = self.state *% 6_364_136_223_846_793_005 +% 1_442_695_040_888_963_407;
        return @intCast((self.state >> 33) % n);
    }
};

const Reply = struct {
    status: u16,
    content_type: []const u8,
    body: []const u8,
    /// The whole `Set-Cookie` line of the game, or empty.
    game_cookie: []const u8,
};

/// A client that keeps cookies the way a browser does.
const Player = struct {
    sequence: Sequence,
    app: App,
    session: ?[]const u8 = null,
    game: ?[]const u8 = null,
    /// Holds the cookies, which outlive the arena of a request.
    cookies: std.heap.ArenaAllocator,

    fn init(self: *Player, gpa: Allocator, seed: u64) !void {
        self.* = .{
            .sequence = .{ .state = seed },
            .app = undefined,
            .cookies = .init(gpa),
        };
        errdefer self.cookies.deinit();
        const io = testing.io;
        var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
        defer public.close(io);
        self.app = try App.init(gpa, io, public, self.sequence.picker());
    }

    fn deinit(self: *Player) void {
        self.app.deinit();
        self.cookies.deinit();
    }

    fn send(self: *Player, arena: Allocator, form: []const u8) !Reply {
        var headers: std.ArrayList(std.http.Header) = .empty;
        try headers.append(arena, .{
            .name = "Content-Type",
            .value = "application/x-www-form-urlencoded",
        });
        var cookies: std.ArrayList([]const u8) = .empty;
        if (self.session) |value| {
            try cookies.append(arena, try std.fmt.allocPrint(arena, "cookie-name={s}", .{value}));
        }
        if (self.game) |value| {
            try cookies.append(arena, try std.fmt.allocPrint(arena, "reversi-game={s}", .{value}));
        }
        if (cookies.items.len > 0) try headers.append(arena, .{
            .name = "Cookie",
            .value = try std.mem.join(arena, "; ", cookies.items),
        });
        const response = try self.app.handle(arena, .{
            .method = .POST,
            .target = "/FrontController",
            .headers = headers.items,
            .body = form,
        });
        var reply: Reply = .{
            .status = @intCast(@backingInt(response.status)),
            .content_type = "",
            .body = response.body,
            .game_cookie = "",
        };
        for (response.headers) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, "content-type")) {
                reply.content_type = header.value;
            }
            if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
            const line = header.value;
            const equals = std.mem.findScalar(u8, line, '=').?;
            const end = std.mem.findScalar(u8, line, ';') orelse line.len;
            const is_game = std.mem.eql(u8, line[0..equals], "reversi-game");
            if (is_game) reply.game_cookie = line;
            const slot = if (is_game) &self.game else &self.session;
            const removed = std.mem.find(u8, line, "; Max-Age=0") != null;
            slot.* = if (removed) null else try self.cookies.allocator().dupe(u8, line[equals + 1 .. end]);
        }
        return reply;
    }

    fn text(self: *Player, arena: Allocator, form: []const u8) ![]const u8 {
        const reply = try self.send(arena, form);
        try testing.expectEqual(200, reply.status);
        try testing.expectEqualStrings("application/json", reply.content_type);
        return reply.body;
    }
};

/// The start of the SHA-256 of `text`, as `generate_test.go.txt` writes it.
fn digest(text: []const u8) [16]u8 {
    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(text, &hash, .{});
    return std.fmt.bytesToHex(hash[0..8].*, .lower);
}

fn twoPlayers(comptime size: []const u8) []const u8 {
    // `{"Mode":1,"MasuCnt":<size>}`; the other fields take their defaults.
    return "func=setSetting&para=%7B%22Mode%22%3A1%2C%22MasuCnt%22%3A" ++ size ++ "%7D";
}

test "two player replies match reversigo" {
    var player: Player = undefined;
    try player.init(testing.allocator, 1);
    defer player.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const steps = [_][2][]const u8{
        .{ "no command", "" },
        .{ "unknown command", "func=unknown" },
        .{ "setSetting", twoPlayers("8") },
        .{ "black 2,4", "func=reversiPlay&y=2&x=4" },
        .{ "white 2,5", "func=reversiPlay&y=2&x=5" },
        .{ "illegal 0,0", "func=reversiPlay&y=0&x=0" },
        .{ "off board 8,0", "func=reversiPlay&y=8&x=0" },
        .{ "reset", "func=reset" },
    };
    var want = std.mem.splitScalar(u8, @embedFile("golden/two_player.golden"), '\n');
    for (steps) |step| {
        const name, const form = step;
        try testing.expectEqualStrings(name, want.next().?["== ".len..]);
        try testing.expectEqualStrings(want.next().?, try player.text(arena.allocator(), form));
    }
    try testing.expectEqualStrings("", want.rest());
}

test "a full game matches reversigo" {
    const size = 6;
    var player: Player = undefined;
    try player.init(testing.allocator, 1);
    defer player.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var hash: Sha256 = .init(.{});
    hash.update(try player.text(arena.allocator(), twoPlayers("6")));
    var moves: usize = 0;
    var ended = false;
    var progressed = true;
    while (progressed and !ended) {
        progressed = false;
        for (0..size * size) |square| {
            _ = arena.reset(.retain_capacity);
            const form = try std.fmt.allocPrint(
                arena.allocator(),
                "func=reversiPlay&y={d}&x={d}",
                .{ square / size, square % size },
            );
            const body = try player.text(arena.allocator(), form);
            hash.update(body);
            if (std.mem.find(u8, body, "そのマスには置けません。") == null) {
                moves += 1;
                progressed = true;
                // A broken server could accept moves for ever.
                try testing.expect(moves <= size * size);
            }
            if (std.mem.find(u8, body, "ゲーム終了") != null) {
                ended = true;
                break;
            }
        }
    }
    try testing.expect(ended);
    var buffer: [128]u8 = undefined;
    const got = try std.fmt.bufPrint(&buffer, "moves={d} sha256={s}\n", .{
        moves, &std.fmt.bytesToHex(hash.finalResult(), .lower),
    });
    try testing.expectEqualStrings(@embedFile("golden/full_game.golden"), got);
}

const Game = struct {
    name: []const u8,
    seed: u64,
    steps: []const Step,
};

const Step = struct {
    form: []const u8,
    drop_session: bool = false,
    status: u16,
    body: []const u8,
    cookie: []const u8,
};

/// Replays the recorded games of one CPU level, and of two players for `mode1`.
fn replay(kind: []const u8, want_games: usize) !void {
    const gpa = testing.allocator;
    var games: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, @embedFile("golden/cpu_games.jsonl"), '\n');
    while (lines.next()) |line| {
        const parsed = try std.json.parseFromSlice(Game, gpa, line, .{});
        defer parsed.deinit();
        const game = parsed.value;
        if (!std.mem.startsWith(u8, game.name, kind)) continue;
        games += 1;
        var player: Player = undefined;
        try player.init(gpa, game.seed);
        defer player.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        for (game.steps, 0..) |step, index| {
            _ = arena.reset(.retain_capacity);
            if (step.drop_session) player.session = null;
            const reply = try player.send(arena.allocator(), step.form);
            const body_matches = std.mem.eql(u8, step.body, &digest(reply.body));
            const cookie_matches = if (reply.game_cookie.len == 0)
                step.cookie.len == 0
            else
                std.mem.eql(u8, step.cookie, &digest(reply.game_cookie));
            if (reply.status == step.status and body_matches and cookie_matches) continue;
            std.debug.print(
                "{s} step {d} ({s}) differs from reversigo\n" ++
                    "status: got {d}, want {d}; body matches: {}; cookie matches: {}\n" ++
                    "cookie: {s}\nbody: {s}\n",
                .{
                    game.name,      index,             step.form,
                    reply.status,   step.status,       body_matches,
                    cookie_matches, reply.game_cookie, reply.body[0..@min(reply.body.len, 2000)],
                },
            );
            return error.DiffersFromReversigo;
        }
    }
    try testing.expectEqual(want_games, games);
}

test "the weak CPU matches reversigo" {
    try replay("mode0-type0-", 24);
}

test "the normal CPU matches reversigo" {
    try replay("mode0-type1-", 24);
}

test "the strong CPU matches reversigo" {
    try replay("mode0-type2-", 24);
}

test "the fairly strong CPU matches reversigo" {
    try replay("mode0-type3-", 24);
}

test "two players match reversigo" {
    try replay("mode1-", 6);
}
