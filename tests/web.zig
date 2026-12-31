//! Checks what the server answers at its HTTP boundary, without a socket.

const std = @import("std");
const reversizig = @import("reversizig");

const Allocator = std.mem.Allocator;
const App = reversizig.web.App;
const Header = std.http.Header;
const Response = reversizig.web.Response;
const testing = std.testing;

const refusal = "そのマスには置けません。";
const empty_reply = "{\"Auth\":\"\",\"Callbacks\":{\"Funcs\":[]}}";
const two_players_8 = "func=setSetting&para=%7B%22Mode%22%3A1%2C%22MasuCnt%22%3A8%7D";
const session_name = "cookie-name";
const game_name = "reversi-game";

fn pickFirst(_: *anyopaque, _: usize) usize {
    return 0;
}

var no_context: u8 = 0;

fn openApp() !App {
    const io = testing.io;
    var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer public.close(io);
    return App.init(testing.allocator, io, public, .{ .context = &no_context, .pickFn = pickFirst });
}

fn headerOf(response: Response, name: []const u8) ?[]const u8 {
    for (response.headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, name)) return header.value;
    }
    return null;
}

fn expectStatus(want: u16, response: Response) !void {
    try testing.expectEqual(want, @as(u16, @intCast(@backingInt(response.status))));
}

fn expectHeader(want: []const u8, response: Response, name: []const u8) !void {
    try testing.expectEqualStrings(want, headerOf(response, name) orelse return error.MissingHeader);
}

fn contains(text: []const u8, part: []const u8) bool {
    return std.mem.find(u8, text, part) != null;
}

/// A browser with its cookies. Everything it allocates lives as long as it does.
const Client = struct {
    app: App,
    arena_state: std.heap.ArenaAllocator,
    cookies: std.array_hash_map.String([]const u8),

    fn init(self: *Client) !void {
        self.* = .{
            .app = try openApp(),
            .arena_state = .init(testing.allocator),
            .cookies = .empty,
        };
    }

    fn deinit(self: *Client) void {
        self.app.deinit();
        self.arena_state.deinit();
    }

    fn arena(self: *Client) Allocator {
        return self.arena_state.allocator();
    }

    fn setCookie(self: *Client, name: []const u8, value: []const u8) !void {
        try self.cookies.put(self.arena(), name, value);
    }

    fn cookieHeader(self: *Client) ![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        for (self.cookies.keys(), self.cookies.values()) |name, value| {
            if (text.items.len > 0) try text.appendSlice(self.arena(), "; ");
            try text.print(self.arena(), "{s}={s}", .{ name, value });
        }
        return text.items;
    }

    fn request(
        self: *Client,
        method: std.http.Method,
        target: []const u8,
        form: ?[]const u8,
        extra: []const Header,
    ) !Response {
        var headers: std.ArrayList(Header) = .empty;
        try headers.appendSlice(self.arena(), extra);
        if (form != null) {
            try headers.append(self.arena(), .{
                .name = "content-type",
                .value = "application/x-www-form-urlencoded",
            });
            if (self.cookies.count() > 0) {
                try headers.append(self.arena(), .{ .name = "cookie", .value = try self.cookieHeader() });
            }
        }
        const response = try self.app.handle(self.arena(), .{
            .method = method,
            .target = target,
            .headers = headers.items,
            .body = form orelse "",
        });
        for (response.headers) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
            const equals = std.mem.findScalar(u8, header.value, '=').?;
            const end = std.mem.findScalar(u8, header.value, ';').?;
            const name = header.value[0..equals];
            if (contains(header.value, "; Max-Age=0")) {
                _ = self.cookies.orderedRemove(name);
            } else {
                try self.setCookie(name, header.value[equals + 1 .. end]);
            }
        }
        return response;
    }

    fn post(self: *Client, form: []const u8) !Response {
        return self.request(.POST, "/FrontController", form, &.{});
    }

    fn get(self: *Client, target: []const u8) !Response {
        return self.request(.GET, target, null, &.{});
    }

    fn play(self: *Client, y: usize, x: usize) !Response {
        return self.post(try std.fmt.allocPrint(self.arena(), "func=reversiPlay&y={d}&x={d}", .{ y, x }));
    }

    fn startGame(self: *Client, size: usize) !void {
        const form = "func=setSetting&para=%7B%22Mode%22%3A1%2C%22MasuCnt%22%3A{d}%7D";
        try expectStatus(200, try self.post(try std.fmt.allocPrint(self.arena(), form, .{size})));
    }

    fn replaceSession(self: *Client) !void {
        try self.setCookie(session_name, "unknown-session");
    }

    /// The move list of a reply.
    fn moves(self: *Client, response: Response) ![]const u8 {
        const Reply = struct {
            Callbacks: struct { Funcs: []const struct { Function: []const u8, Param1: []const u8 } },
        };
        const reply = try std.json.parseFromSliceLeaky(Reply, self.arena(), response.body, .{
            .ignore_unknown_fields = true,
        });
        for (reply.Callbacks.Funcs) |event| {
            if (std.mem.eql(u8, event.Function, "Moves")) return event.Param1;
        }
        return error.NoMoves;
    }
};

test "cross-site requests are refused" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    const cases = [_]struct { []const Header, u16 }{
        .{ &.{.{ .name = "sec-fetch-site", .value = "same-origin" }}, 200 },
        .{ &.{.{ .name = "Sec-Fetch-Site", .value = "none" }}, 200 },
        .{ &.{
            .{ .name = "origin", .value = "http://local.test" },
            .{ .name = "host", .value = "local.test" },
        }, 200 },
        .{ &.{
            .{ .name = "origin", .value = "https://local.test:8443/path" },
            .{ .name = "host", .value = "local.test:8443" },
        }, 200 },
        .{ &.{}, 200 },
        .{ &.{.{ .name = "sec-fetch-site", .value = "same-site" }}, 403 },
        .{ &.{.{ .name = "sec-fetch-site", .value = "cross-site" }}, 403 },
        .{ &.{
            .{ .name = "origin", .value = "https://other.example" },
            .{ .name = "host", .value = "local.test" },
        }, 403 },
        .{ &.{
            .{ .name = "origin", .value = "https://local.test" },
            .{ .name = "host", .value = "local.test:8443" },
        }, 403 },
        .{ &.{.{ .name = "origin", .value = "https://local.test" }}, 403 },
        .{ &.{ .{ .name = "origin", .value = "null" }, .{ .name = "host", .value = "local.test" } }, 403 },
    };
    for (cases) |case| {
        const headers, const status = case;
        const reply = try client.request(.POST, "/FrontController", "func=reset", headers);
        try expectStatus(status, reply);
        try testing.expectEqual(status == 200, headerOf(reply, "set-cookie") != null);
    }
    const link = try client.request(.GET, "/FrontController?func=reset", null, &.{
        .{ .name = "sec-fetch-site", .value = "cross-site" },
    });
    try expectStatus(404, link);
}

test "every reply has the security headers" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    for ([_][]const u8{ "/", "/js/func.js", "/version", "/missing" }) |path| {
        const reply = try client.get(path);
        try expectHeader("nosniff", reply, "x-content-type-options");
        try expectHeader("same-origin", reply, "referrer-policy");
    }
    const denied = try client.request(.POST, "/FrontController", "func=reset", &.{
        .{ .name = "sec-fetch-site", .value = "cross-site" },
    });
    try expectStatus(403, denied);
    try expectHeader("nosniff", denied, "x-content-type-options");
    try expectHeader("same-origin", denied, "referrer-policy");
}

test "the page and the version are served" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    const home = try client.get("/");
    try expectStatus(200, home);
    try testing.expectEqual(null, headerOf(home, "set-cookie"));
    try testing.expect(contains(home.body, "func.js"));
    const unknown = try client.get("/version");
    try expectStatus(200, unknown);
    try expectHeader("no-store", unknown, "cache-control");
    try testing.expectEqualStrings("unknown\n", unknown.body);
    client.app.revision = "abc123";
    try testing.expectEqualStrings("abc123\n", (try client.get("/version")).body);
    const types = [_][2][]const u8{
        .{ "/", "text/html; charset=utf-8" },
        .{ "/?from=home", "text/html; charset=utf-8" },
        .{ "/js/func.js?v=1", "text/javascript; charset=utf-8" },
        .{ "/css/style.css", "text/css; charset=utf-8" },
        .{ "/manifest.json", "application/json; charset=utf-8" },
        .{ "/css/jquery.minicolors.png", "image/png" },
    };
    for (types) |case| {
        const reply = try client.get(case[0]);
        try expectStatus(200, reply);
        try expectHeader(case[1], reply, "content-type");
    }
    for ([_][]const u8{ "/../build.zig", "/%2e%2e/build.zig", "/js", "/js/", "//index.html", "" }) |path| {
        try expectStatus(404, try client.get(path));
    }
}

test "every public file has a known content type" {
    const io = testing.io;
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer public.close(io);
    var walker = try public.walk(testing.allocator);
    defer walker.deinit();
    var files: usize = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        files += 1;
        const reply = try client.get(try std.fmt.allocPrint(client.arena(), "/{s}", .{entry.path}));
        try expectStatus(200, reply);
        const content_type = headerOf(reply, "content-type") orelse return error.MissingHeader;
        if (std.mem.eql(u8, content_type, "application/octet-stream")) {
            std.debug.print("no content type for {s}\n", .{entry.path});
            return error.UnknownContentType;
        }
    }
    try testing.expect(files > 20);
}

test "static files are revalidated" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    for ([_][]const u8{ "/", "/js/func.js", "/css/style.css" }) |path| {
        const first = try client.get(path);
        try expectStatus(200, first);
        try expectHeader("no-cache", first, "cache-control");
        const etag = headerOf(first, "etag") orelse return error.MissingHeader;
        try testing.expect(etag.len > 2);
        const matching = [_][]const u8{
            etag,
            try std.fmt.allocPrint(client.arena(), "W/{s}", .{etag}),
            try std.fmt.allocPrint(client.arena(), "\"other\", {s}", .{etag}),
            "*",
        };
        for (matching) |tag| {
            const cached = try client.request(.GET, path, null, &.{.{ .name = "If-None-Match", .value = tag }});
            try expectStatus(304, cached);
            try testing.expectEqualStrings("", cached.body);
            try expectHeader(etag, cached, "etag");
        }
        const changed = try client.request(.GET, path, null, &.{
            .{ .name = "if-none-match", .value = "\"different\"" },
        });
        try expectStatus(200, changed);
        const head = try client.request(.HEAD, path, null, &.{});
        try expectStatus(200, head);
        try testing.expectEqualStrings("", head.body);
        var length: [20]u8 = undefined;
        try expectHeader(
            try std.fmt.bufPrint(&length, "{d}", .{first.body.len}),
            head,
            "content-length",
        );
    }
    try expectStatus(404, try client.request(.POST, "/", "", &.{}));
    try expectStatus(404, try client.request(.DELETE, "/js/func.js", null, &.{}));
}

test "a game continues without its session" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(8);
    try expectStatus(200, try client.play(2, 4));
    const before = try client.moves(try client.post("func=redraw"));
    try testing.expectEqualStrings("1e3", before);
    try client.replaceSession();
    const resumed = try client.post("func=redraw");
    try expectStatus(200, resumed);
    try testing.expectEqualStrings(before, try client.moves(resumed));
    const session = client.cookies.get(session_name).?;
    try testing.expect(!std.mem.eql(u8, session, "unknown-session"));
    try testing.expectEqual(64, session.len);
}

test "a lost game is reported" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.replaceSession();
    for ([_][]const u8{ "reset", "redraw", "undo", "reversiPlay" }) |command| {
        const reply = try client.post(try std.fmt.allocPrint(client.arena(), "func={s}", .{command}));
        try expectStatus(409, reply);
        try testing.expectEqualStrings(empty_reply, reply.body);
        try testing.expectEqual(null, headerOf(reply, "set-cookie"));
    }
    for ([_][]const u8{ "setSetting", "resume" }) |command| {
        const form = try std.fmt.allocPrint(client.arena(), "func={s}&para=null", .{command});
        try expectStatus(200, try client.post(form));
    }
}

test "a damaged game cookie is a lost game" {
    const damaged = [_][]const u8{
        "",
        "1.1.2.1.1.1.1.8.1.",
        &@as([2000]u8, @splat('x')),
        "2.1.2.1.1.1.1.5.1.",
        "2.1.2.1.1.1.1.21.1.",
        "2.1.9.1.1.1.1.8.1.",
        "2.-1.2.1.1.1.1.8.1.",
        "2.1.2.1.1.1.1.8.0.1",
        "2.1.2.1.1.1.1.8.0.99",
        "2.1.2.1.1.1.1.8.0.9999",
        "2.1.2.1.1.1.1.8.0.0000000000000000",
        "2.1.2.1.1.1.1.8.0.0é!",
        "2.0.2.2.1.1.1.8.0.",
        "2.1.2.1.1.1.1.8.0.0A",
        "2.0.1.2.1.1.1.8.0.",
        "2.1.1.1.1.1.1.16.0.7A",
        // Zig reads underscores in numbers, but the format has none.
        "2.1.2.1.1.1.1.1_0.0.",
    };
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    for (damaged) |value| {
        try client.replaceSession();
        try client.setCookie(game_name, value);
        const reply = try client.post("func=redraw");
        expectStatus(409, reply) catch |err| {
            std.debug.print("cookie {s}\n", .{value});
            return err;
        };
    }
}

test "the game cookie reaches base 36 and is read only in lower case" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(16);
    const cookie = search: for (0..256) |_| {
        for (0..16 * 16) |square| {
            const reply = try client.play(square / 16, square % 16);
            try expectStatus(200, reply);
            if (contains(reply.body, refusal)) continue;
            const cookie = client.cookies.get(game_name) orelse return error.GameEndedEarly;
            const state = cookie[std.mem.findScalarLast(u8, cookie, '.').? + 1 ..];
            for (state) |byte| if (std.ascii.isAlphabetic(byte)) break :search cookie;
        }
    } else return error.NoBase36Coordinate;
    const expected = try client.moves(try client.post("func=redraw"));

    try client.replaceSession();
    try client.setCookie(game_name, cookie);
    const resumed = try client.post("func=redraw");
    try expectStatus(200, resumed);
    try testing.expectEqualStrings(expected, try client.moves(resumed));

    try client.replaceSession();
    try client.setCookie(game_name, try std.ascii.allocUpperString(client.arena(), cookie));
    try expectStatus(409, try client.post("func=redraw"));
}

test "invalid settings change nothing" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(8);
    try expectStatus(200, try client.play(2, 4));
    const before = try client.post("func=redraw");
    try testing.expectEqualStrings("1e3", try client.moves(before));
    const bad = try client.post("func=setSetting&para=%7B%22Mode%22%3A1%2C%22MasuCnt%22%3A21%7D");
    try expectStatus(400, bad);
    try testing.expectEqualStrings(empty_reply, bad.body);
    try testing.expectEqualStrings(before.body, (try client.post("func=redraw")).body);
}

test "the game cookie ends with the game" {
    const size = 6;
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(size);
    const last = play: for (0..size * size) |_| {
        for (0..size * size) |square| {
            const reply = try client.play(square / size, square % size);
            if (contains(reply.body, "ゲーム終了")) break :play reply;
        }
    } else return error.GameDidNotEnd;
    var expired = false;
    for (last.headers) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
        if (!std.mem.startsWith(u8, header.value, "reversi-game=;")) continue;
        expired = contains(header.value, "; Max-Age=0");
    }
    try testing.expect(expired);
    const undo = try client.post("func=undo");
    try expectStatus(200, undo);
    try testing.expectEqualStrings(try client.moves(last), try client.moves(undo));
}

test "cookies are secure over HTTPS" {
    for ([_]struct { []const u8, bool }{ .{ "https", true }, .{ "http", false }, .{ "", false } }) |case| {
        var client: Client = undefined;
        try client.init();
        defer client.deinit();
        const reply = try client.request(.POST, "/FrontController", "func=reset", &.{
            .{ .name = "X-Forwarded-Proto", .value = case[0] },
        });
        var cookies: usize = 0;
        for (reply.headers) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
            cookies += 1;
            try testing.expectEqual(case[1], contains(header.value, "; Secure"));
            try testing.expect(contains(header.value, "; HttpOnly"));
            try testing.expect(contains(header.value, "; SameSite=Lax"));
        }
        try testing.expectEqual(2, cookies);
    }
}

const Attempt = struct {
    arena_state: std.heap.ArenaAllocator,
    status: u16 = 0,
    refused: bool = false,

    fn run(self: *Attempt, app: *App, cookies: []const u8) std.Io.Cancelable!void {
        const response = app.handle(self.arena_state.allocator(), .{
            .method = .POST,
            .target = "/FrontController",
            .headers = &.{.{ .name = "cookie", .value = cookies }},
            .body = "func=reversiPlay&y=2&x=4",
        }) catch return;
        self.status = @intCast(@backingInt(response.status));
        self.refused = contains(response.body, refusal);
    }
};

test "requests of one session run one after another" {
    const io = testing.io;
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try expectStatus(200, try client.post(two_players_8));
    const cookies = try client.cookieHeader();
    var attempts: [8]Attempt = undefined;
    for (&attempts) |*attempt| attempt.* = .{ .arena_state = .init(testing.allocator) };
    defer for (&attempts) |*attempt| attempt.arena_state.deinit();
    var group: std.Io.Group = .init;
    defer group.cancel(io);
    for (&attempts) |*attempt| try group.concurrent(io, Attempt.run, .{ attempt, &client.app, cookies });
    try group.await(io);
    var accepted: usize = 0;
    for (attempts) |attempt| {
        try testing.expectEqual(200, attempt.status);
        if (!attempt.refused) accepted += 1;
    }
    try testing.expectEqual(1, accepted);
    try testing.expectEqualStrings("1e3", try client.moves(try client.post("func=redraw")));
}

test "cookies that are not ASCII preserve the session" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(8);
    try expectStatus(200, try client.play(2, 4));
    const session = client.cookies.get(session_name).?;
    _ = client.cookies.orderedRemove(game_name);
    try client.setCookie("other-cookie", "日本語");
    const resumed = try client.post("func=redraw");
    try expectStatus(200, resumed);
    try testing.expectEqualStrings("1e3", try client.moves(resumed));
    try testing.expectEqualStrings(session, client.cookies.get(session_name).?);
}

test "the first cookie of a name is used" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    try client.startGame(8);
    const session = client.cookies.get(session_name).?;
    const cookies = try std.fmt.allocPrint(client.arena(), "cookie-name={s}; cookie-name=unknown", .{session});
    const reply = try client.app.handle(client.arena(), .{
        .method = .POST,
        .target = "/FrontController",
        .headers = &.{.{ .name = "cookie", .value = cookies }},
        .body = "func=redraw",
    });
    try expectStatus(200, reply);
}

test "damaged forms are answered" {
    var client: Client = undefined;
    try client.init();
    defer client.deinit();
    for ([_][]const u8{ "%", "func=%", "func=%zz&y=%4", "&&==&", "func=\xff\xfe", "func" }) |form| {
        const reply = try client.post(form);
        try expectStatus(200, reply);
        try testing.expectEqualStrings(empty_reply, reply.body);
    }
    // The first value of a name counts, and names and values are decoded.
    try expectStatus(200, try client.post("f%75nc=set%53etting&func=reset&para=null"));
}
