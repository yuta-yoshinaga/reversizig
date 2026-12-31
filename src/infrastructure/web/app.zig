//! HTTP request routing and response construction.
const std = @import("std");
const web = @import("../../web.zig");
const domain = @import("../../domain.zig");
const controller = @import("../../adapter/controller.zig");
const assets = @import("assets.zig");
const form_parser = @import("form.zig");
const sessions_mod = @import("session.zig");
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
    sessions: sessions_mod.Sessions,
    thinking: std.Io.Semaphore,
    /// Revision shown by GET /version.
    revision: []const u8 = "unknown",

    /// Loads static assets and creates session state.
    pub fn init(gpa: std.mem.Allocator, io: std.Io, public: std.Io.Dir, picker: domain.Picker) !App {
        const files = try assets.load(gpa, io, public);
        const cpus = std.Thread.getCpuCount() catch 1;
        return .{ .gpa = gpa, .io = io, .files = files, .picker = picker, .sessions = sessions_mod.Sessions.init(gpa, io), .thinking = .{ .permits = @max(1, cpus) } };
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
        const secure = header(request.headers, "x-forwarded-proto") != null and std.mem.eql(u8, header(request.headers, "x-forwarded-proto").?, "https");
        const cookies = header(request.headers, "cookie") orelse "";
        var sid = cookieValue(cookies, session_name);
        const saved = cookieValue(cookies, game_name);
        const form = try form_parser.parse(arena, request.body);
        const now = std.Io.Clock.now(.awake, self.io).nanoseconds;
        var shared: ?*sessions_mod.Shared = if (sid) |id| self.sessions.find(id, now) else null;
        var lost = false;
        if (shared == null) {
            const restored = if (saved) |value| cookie.decode(arena, value, self.picker) catch null else null;
            lost = sid != null and restored == null;
            const game = restored orelse domain.Game.init(self.picker);
            const inserted = try self.sessions.insert(game, now);
            shared = inserted.shared;
            sid = inserted.id;
        }
        const current = shared.?;
        defer self.sessions.release(current);
        current.mutex.lockUncancelable(self.io);
        defer current.mutex.unlock(self.io);
        self.thinking.waitUncancelable(self.io);
        defer self.thinking.post(self.io);
        const result = try controller.execute(arena, .{ .func = form.func, .para = form.para, .y = form.y, .x = form.x }, &current.game, lost);
        const status: std.http.Status = switch (result.status) {
            .ok => .ok,
            .bad_request => .bad_request,
            .conflict => .conflict,
        };
        if (status == .conflict) return self.response(arena, status, result.body, &.{.{ .name = "content-type", .value = "application/json" }}, false);
        const saved_game = if (current.game.ended()) null else try cookie.encode(arena, &current.game);
        const id = sid orelse findSessionId(&self.sessions, current) orelse "";
        const line1 = try std.fmt.allocPrint(arena, "{s}={s}; Path=/; Max-Age={d}; HttpOnly{s}; SameSite=Lax", .{ session_name, id, max_age, if (secure) "; Secure" else "" });
        const line2 = try std.fmt.allocPrint(arena, "{s}={s}; Path=/FrontController; Max-Age={d}; HttpOnly{s}; SameSite=Lax", .{ game_name, saved_game orelse "", if (saved_game == null) @as(i64, 0) else max_age, if (secure) "; Secure" else "" });
        return self.response(arena, status, result.body, &.{ .{ .name = "content-type", .value = "application/json" }, .{ .name = "set-cookie", .value = line1 }, .{ .name = "set-cookie", .value = line2 } }, false);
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

fn cookieValue(text: []const u8, name: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, text, ';');
    while (parts.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t\r\n");
        const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse continue;
        if (std.mem.eql(u8, trimmed[0..eq], name)) return trimmed[eq + 1 ..];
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

fn findSessionId(sessions: *sessions_mod.Sessions, shared: *sessions_mod.Shared) ?[]const u8 {
    for (sessions.entries.items) |entry| if (entry.shared == shared) return entry.id;
    return null;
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
