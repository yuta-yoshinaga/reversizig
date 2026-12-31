//! HTTP request routing and response construction.
const std = @import("std");
const web = @import("../../web.zig");
const domain = @import("../../domain.zig");
const controller = @import("../../adapter/controller.zig");
const assets = @import("assets.zig");
const form_parser = @import("form.zig");
const Sessions = @import("session.zig").Sessions;
const cookie = @import("game_cookie.zig");

const session_name = "cookie-name";
const game_name = "reversi-game";
const max_age = 2_592_000;

/// HTTP application state.
pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    files: []assets.Asset,
    picker: domain.Picker,
    sessions: Sessions,
    thinking: std.Io.Semaphore,
    /// Revision shown by GET /version.
    revision: []const u8 = "unknown",

    /// Loads static assets and creates session state.
    pub fn init(gpa: std.mem.Allocator, io: std.Io, public: std.Io.Dir, picker: domain.Picker) !App {
        const files = try assets.load(gpa, io, public);
        const cpus = std.Thread.getCpuCount() catch 1;
        return .{
            .gpa = gpa,
            .io = io,
            .files = files,
            .picker = picker,
            .sessions = Sessions.init(gpa, io),
            .thinking = .{ .permits = @max(1, cpus) },
        };
    }

    /// Releases application-owned memory.
    pub fn deinit(self: *App) void {
        self.sessions.deinit();
        for (self.files) |file| {
            self.gpa.free(file.path);
            self.gpa.free(file.body);
            self.gpa.free(file.etag);
        }
        self.gpa.free(self.files);
    }

    /// Handles one request without opening a socket.
    pub fn handle(self: *App, arena: std.mem.Allocator, request: web.Request) !web.Response {
        const target = request.target[0 .. std.mem.indexOfScalar(u8, request.target, '?') orelse request.target.len];
        if (request.method == .POST and std.mem.eql(u8, target, "/FrontController")) return self.front(arena, request);
        if ((request.method == .GET or request.method == .HEAD) and std.mem.eql(u8, target, "/version")) {
            return self.response(arena, .ok, try std.fmt.allocPrint(arena, "{s}\n", .{self.revision}), &.{ .{ .name = "content-type", .value = "text/plain; charset=utf-8" }, .{ .name = "cache-control", .value = "no-store" } }, request.method == .HEAD);
        }
        return self.static(arena, request, target);
    }

    fn front(self: *App, arena: std.mem.Allocator, request: web.Request) !web.Response {
        if (!sameSite(request.headers)) return self.response(arena, .forbidden, "", &.{}, false);
        const json: std.http.Header = .{ .name = "content-type", .value = "application/json" };
        const session_id = cookieValue(request.headers, session_name);
        const form = try form_parser.parse(arena, request.body);

        const stored = if (session_id) |id| self.sessions.find(id, self.now()) else null;
        var lost = false;
        const session = stored orelse create: {
            // The cookies outlive the stored game when the server restarts or removes it.
            const saved = cookieValue(request.headers, game_name);
            const restored = if (saved) |value| cookie.decode(arena, value, self.picker) catch null else null;
            lost = session_id != null and restored == null;
            break :create try self.sessions.create(restored orelse .init(self.picker));
        };
        defer self.sessions.release(session);

        session.mutex.lockUncancelable(self.io);
        defer session.mutex.unlock(self.io);
        const result = result: {
            // Wait for the game first: otherwise many requests for one game could
            // take every permit, and stop the games of all players.
            self.thinking.waitUncancelable(self.io);
            defer self.thinking.post(self.io);
            break :result try controller.execute(arena, form, &session.game, lost);
        };
        // The page then starts a new game, so there is nothing to store.
        if (result.status == .conflict) return self.response(arena, .conflict, result.body, &.{json}, false);

        // Others may have pushed the session out in the meantime.
        try self.sessions.store(session, self.now());
        const forwarded = header(request.headers, "x-forwarded-proto") orelse "";
        const secure = if (std.mem.eql(u8, forwarded, "https")) "; Secure" else "";
        const ended = session.game.ended();
        const status: std.http.Status = if (result.status == .ok) .ok else .bad_request;
        return self.response(arena, status, result.body, &.{
            json,
            .{ .name = "set-cookie", .value = try std.fmt.allocPrint(
                arena,
                session_name ++ "={s}; Path=/; Max-Age={d}; HttpOnly{s}; SameSite=Lax",
                .{ &session.id, max_age, secure },
            ) },
            // Without a game to continue, the cookie expires at once.
            .{ .name = "set-cookie", .value = try std.fmt.allocPrint(
                arena,
                game_name ++ "={s}; Path=/FrontController; Max-Age={d}; HttpOnly{s}; SameSite=Lax",
                .{
                    if (ended) "" else try cookie.encode(arena, &session.game),
                    @as(u32, if (ended) 0 else max_age),
                    secure,
                },
            ) },
        }, false);
    }

    fn now(self: *App) i96 {
        return std.Io.Clock.now(.awake, self.io).nanoseconds;
    }

    fn static(self: *App, arena: std.mem.Allocator, request: web.Request, path: []const u8) !web.Response {
        if (request.method != .GET and request.method != .HEAD) return self.response(arena, .not_found, "", &.{.{ .name = "cache-control", .value = "no-cache" }}, false);
        const name = if (std.mem.eql(u8, path, "/")) "/index.html" else path;
        const asset = assets.find(self.files, name) orelse return self.response(arena, .not_found, "", &.{.{ .name = "cache-control", .value = "no-cache" }}, false);
        const etags = header(request.headers, "if-none-match") orelse "";
        var matched = std.mem.eql(u8, etags, "*");
        var parts = std.mem.splitScalar(u8, etags, ',');
        while (parts.next()) |part| {
            const tag = std.mem.trim(u8, part, " \t");
            const bare = if (std.mem.startsWith(u8, tag, "W/")) tag[2..] else tag;
            if (std.mem.eql(u8, bare, asset.etag)) matched = true;
        }
        if (matched) return self.response(arena, .not_modified, "", &.{ .{ .name = "cache-control", .value = "no-cache" }, .{ .name = "etag", .value = asset.etag }, .{ .name = "content-type", .value = asset.content_type } }, false);
        var headers: std.ArrayList(std.http.Header) = .empty;
        try headers.appendSlice(arena, &.{ .{ .name = "cache-control", .value = "no-cache" }, .{ .name = "etag", .value = asset.etag }, .{ .name = "content-type", .value = asset.content_type } });
        if (request.method == .HEAD) try headers.append(arena, .{ .name = "content-length", .value = try std.fmt.allocPrint(arena, "{d}", .{asset.body.len}) });
        return self.response(arena, .ok, if (request.method == .HEAD) "" else asset.body, headers.items, false);
    }

    fn response(_: *App, arena: std.mem.Allocator, status: std.http.Status, body: []const u8, extra: []const std.http.Header, head: bool) !web.Response {
        var headers: std.ArrayList(std.http.Header) = .empty;
        try headers.appendSlice(arena, extra);
        try headers.appendSlice(arena, &.{ .{ .name = "x-content-type-options", .value = "nosniff" }, .{ .name = "referrer-policy", .value = "same-origin" } });
        if (head) try headers.append(arena, .{ .name = "content-length", .value = try std.fmt.allocPrint(arena, "{d}", .{body.len}) });
        return .{ .status = status, .headers = headers.items, .body = if (head) "" else body };
    }
};

fn header(headers: []const std.http.Header, name: []const u8) ?[]const u8 {
    for (headers) |item| if (std.ascii.eqlIgnoreCase(item.name, name)) return item.value;
    return null;
}

/// Reads a cookie. The first one of a name counts, because browsers send the one
/// with the most specific path first.
fn cookieValue(headers: []const std.http.Header, name: []const u8) ?[]const u8 {
    for (headers) |item| {
        if (!std.ascii.eqlIgnoreCase(item.name, "cookie")) continue;
        var parts = std.mem.splitScalar(u8, item.value, ';');
        while (parts.next()) |part| {
            const key, const value = std.mem.cutScalar(u8, std.mem.trim(u8, part, " \t"), '=') orelse continue;
            if (std.mem.eql(u8, key, name)) return value;
        }
    }
    return null;
}

fn sameSite(headers: []const std.http.Header) bool {
    if (header(headers, "sec-fetch-site")) |site| return std.mem.eql(u8, site, "same-origin") or std.mem.eql(u8, site, "none");
    const origin = header(headers, "origin") orelse return true;
    const host = header(headers, "host") orelse return false;
    const scheme = std.mem.indexOf(u8, origin, "://") orelse return false;
    const authority = origin[scheme + 3 ..];
    const end = std.mem.indexOfScalar(u8, authority, '/') orelse authority.len;
    return std.ascii.eqlIgnoreCase(authority[0..end], host);
}

test "cross_origin_decision_matches_browser_header_table" {
    const Case = struct { fetch: ?[]const u8, origin: ?[]const u8, host: ?[]const u8, allowed: bool };
    const cases = [_]Case{
        .{ .fetch = "same-origin", .origin = null, .host = null, .allowed = true },
        .{ .fetch = "none", .origin = null, .host = null, .allowed = true },
        .{ .fetch = "same-site", .origin = null, .host = null, .allowed = false },
        .{ .fetch = "cross-site", .origin = "https://evil.test", .host = "local.test", .allowed = false },
        .{ .fetch = null, .origin = null, .host = null, .allowed = true },
        .{ .fetch = null, .origin = "https://local.test:8443/path", .host = "local.test:8443", .allowed = true },
        .{ .fetch = null, .origin = "https://local.test", .host = "local.test:8443", .allowed = false },
    };
    for (cases) |case| {
        var headers: std.ArrayList(std.http.Header) = .empty;
        if (case.fetch) |value| try headers.append(std.testing.allocator, .{ .name = "sec-fetch-site", .value = value });
        if (case.origin) |value| try headers.append(std.testing.allocator, .{ .name = "origin", .value = value });
        if (case.host) |value| try headers.append(std.testing.allocator, .{ .name = "host", .value = value });
        defer headers.deinit(std.testing.allocator);
        try std.testing.expectEqual(case.allowed, sameSite(headers.items));
    }
}

fn pickFirst(_: *anyopaque, _: usize) usize {
    return 0;
}

fn redraw(app: *App, id: []const u8, answered: *std.atomic.Value(u32)) std.Io.Cancelable!void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cookies = std.fmt.allocPrint(arena.allocator(), session_name ++ "={s}", .{id}) catch return;
    const response = app.handle(arena.allocator(), .{
        .method = .POST,
        .target = "/FrontController",
        .headers = &.{.{ .name = "cookie", .value = cookies }},
        .body = "func=redraw",
    }) catch return;
    if (response.status == .ok) _ = answered.fetchAdd(1, .monotonic);
}

test "requests that wait for one game do not stop the others" {
    const io = std.testing.io;
    var context: u8 = 0;
    var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer public.close(io);
    var app = try App.init(std.testing.allocator, io, public, .{ .context = &context, .pickFn = pickFirst });
    defer app.deinit();
    app.thinking.permits = 1;
    const busy = try app.sessions.create(.init(app.picker));
    defer app.sessions.release(busy);
    try app.sessions.store(busy, app.now());
    const other = try app.sessions.create(.init(app.picker));
    defer app.sessions.release(other);
    try app.sessions.store(other, app.now());

    var waited: std.atomic.Value(u32) = .init(0);
    var waiting: std.Io.Group = .init;
    defer waiting.cancel(io);
    {
        busy.mutex.lockUncancelable(io);
        defer busy.mutex.unlock(io);
        for (0..64) |_| try waiting.concurrent(io, redraw, .{ &app, &busy.id, &waited });
        // All of them hold the session now, and wait for its game.
        for (0..500) |_| {
            if (busy.references.load(.monotonic) == 2 + 64) break;
            try std.Io.sleep(io, .fromMilliseconds(10), .awake);
        } else return error.RequestsDidNotStart;

        var answered: std.atomic.Value(u32) = .init(0);
        var group: std.Io.Group = .init;
        try group.concurrent(io, redraw, .{ &app, &other.id, &answered });
        for (0..500) |_| {
            if (answered.load(.monotonic) == 1) break;
            try std.Io.sleep(io, .fromMilliseconds(10), .awake);
        }
        try std.testing.expectEqual(1, answered.load(.monotonic));
        try group.await(io);
    }
    try waiting.await(io);
    try std.testing.expectEqual(64, waited.load(.monotonic));
}

test "a refused command stores no session" {
    const io = std.testing.io;
    var context: u8 = 0;
    var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer public.close(io);
    var app = try App.init(std.testing.allocator, io, public, .{ .context = &context, .pickFn = pickFirst });
    defer app.deinit();
    var answered: std.atomic.Value(u32) = .init(0);
    try redraw(&app, "unknown-session", &answered);
    try std.testing.expectEqual(0, answered.load(.monotonic));
    try std.testing.expectEqual(0, app.sessions.table.count());
}
