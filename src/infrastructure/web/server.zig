//! Serves the application on a socket.
//!
//! Every connection has its own task. One more task watches their deadlines, and
//! shuts down the sockets of clients that are too slow, however they are slow.

const std = @import("std");
const web = @import("../../web.zig");

const http = std.http;
const Io = std.Io;
const log = std.log.scoped(.server);

const max_head = 16 * 1024;
const max_body = 1024 * 1024;

/// Limits of the server. No client can hold a connection longer than these.
pub const Options = struct {
    /// Between two requests of a connection.
    idle_timeout: Io.Duration = .fromSeconds(180),
    /// From the first byte of a request to the end of its headers.
    header_timeout: Io.Duration = .fromSeconds(10),
    body_timeout: Io.Duration = .fromSeconds(30),
    write_timeout: Io.Duration = .fromSeconds(60),
    /// How long requests may go on after the listener was shut down.
    shutdown_grace: Io.Duration = .fromSeconds(5),
    /// How often the deadlines are checked.
    watch_interval: Io.Duration = .fromMilliseconds(500),
    max_connections: usize = 512,
};

const Connection = struct {
    stream: Io.net.Stream,
    node: std.DoublyLinkedList.Node = .{},
    /// The time at which the socket is shut down, or `never`.
    deadline: i96,
    /// Waits for a request, so that a server that stops need not wait for it.
    idle: bool = true,

    const never = std.math.maxInt(i96);
};

const Server = struct {
    io: Io,
    gpa: std.mem.Allocator,
    app: *web.App,
    options: Options,
    /// Protects the fields below and those of the connections. A socket is closed
    /// under it, so that nobody shuts down another one that got the same number.
    mutex: Io.Mutex = .init,
    connections: std.DoublyLinkedList = .{},
    count: usize = 0,
    stopping: bool = false,

    fn now(self: *Server) i96 {
        return Io.Clock.now(.awake, self.io).nanoseconds;
    }

    /// Registers a connection, unless there are too many.
    fn open(self: *Server, connection: *Connection) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.count >= self.options.max_connections) return false;
        self.count += 1;
        self.connections.append(&connection.node);
        return true;
    }

    fn close(self: *Server, connection: *Connection) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.connections.remove(&connection.node);
        self.count -= 1;
        connection.stream.close(self.io);
    }

    fn setDeadline(self: *Server, connection: *Connection, timeout: ?Io.Duration) void {
        const deadline = if (timeout) |duration| self.now() + duration.nanoseconds else Connection.never;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        connection.deadline = deadline;
    }

    /// Marks the start or the end of a request. Returns false if the server stops.
    fn setIdle(self: *Server, connection: *Connection, idle: bool) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        connection.idle = idle;
        return !self.stopping;
    }

    fn isStopping(self: *Server) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.stopping;
    }

    /// Shuts down the sockets that `which` selects. Their tasks then close them.
    fn shutDown(self: *Server, which: enum { late, idle, all }) void {
        const time = self.now();
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var next = self.connections.first;
        while (next) |node| : (next = node.next) {
            const connection: *Connection = @alignCast(@fieldParentPtr("node", node));
            const selected = switch (which) {
                .late => connection.deadline <= time,
                .idle => connection.idle,
                .all => true,
            };
            if (selected) connection.stream.shutdown(self.io, .both) catch {};
        }
    }

    fn watch(self: *Server) Io.Cancelable!void {
        while (true) {
            try Io.sleep(self.io, self.options.watch_interval, .awake);
            self.shutDown(.late);
        }
    }

    fn stop(self: *Server) void {
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.stopping = true;
        }
        self.shutDown(.idle);
        const end = self.now() + self.options.shutdown_grace.nanoseconds;
        while (self.now() < end) {
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                if (self.count == 0) return;
            }
            Io.sleep(self.io, .fromMilliseconds(10), .awake) catch break;
        }
        self.shutDown(.all);
    }

    fn serveConnection(self: *Server, connection: *Connection) Io.Cancelable!void {
        defer {
            self.close(connection);
            self.gpa.destroy(connection);
        }
        var read_buffer: [max_head]u8 = undefined;
        var write_buffer: [8 * 1024]u8 = undefined;
        var reader = connection.stream.reader(self.io, &read_buffer);
        var writer = connection.stream.writer(self.io, &write_buffer);
        const out = &writer.interface;
        var parser: http.Server = .init(&reader.interface, out);
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        while (true) {
            _ = arena.reset(.{ .retain_with_limit = 256 * 1024 });
            reader.interface.fill(1) catch return;
            if (!self.setIdle(connection, false)) return;
            self.setDeadline(connection, self.options.header_timeout);
            const keep_alive = self.serveRequest(connection, &parser, arena.allocator()) catch |err| {
                const status: http.Status = switch (err) {
                    error.HttpHeadersOversize => .request_header_fields_too_large,
                    error.StreamTooLong => .payload_too_large,
                    error.UnknownHttpMethod => .not_implemented,
                    error.HttpExpectationFailed => .expectation_failed,
                    // The client has gone, or was too slow.
                    error.ReadFailed, error.WriteFailed, error.HttpConnectionClosing => return,
                    error.OutOfMemory, error.InvalidHeader => internal: {
                        log.err("answer a request: {t}", .{err});
                        break :internal .internal_server_error;
                    },
                    else => .bad_request,
                };
                self.setDeadline(connection, self.options.header_timeout);
                writeResponse(out, false, false, .{ .status = status, .headers = &security_headers, .body = "" }) catch return;
                // Closing a socket with unread bytes can destroy the answer on its way.
                connection.stream.shutdown(self.io, .send) catch return;
                _ = reader.interface.discardRemaining() catch {};
                return;
            };
            if (!keep_alive) return;
            // Bytes that are already here belong to the next request.
            self.setDeadline(connection, self.options.idle_timeout);
            if (!self.setIdle(connection, true)) return;
        }
    }

    /// Answers one request. Returns whether the connection can serve another one.
    fn serveRequest(self: *Server, connection: *Connection, parser: *http.Server, arena: std.mem.Allocator) !bool {
        const head_buffer = try parser.reader.receiveHead();
        var request: http.Server.Request = .{
            .server = parser,
            .head_buffer = head_buffer,
            .head = try .parse(head_buffer),
        };
        // Reading the body overwrites the head, so copy what is needed from it.
        const head = request.head;
        const target = try arena.dupe(u8, head.target);
        var headers: std.ArrayList(http.Header) = .empty;
        var iterator: http.HeaderIterator = .init(head_buffer);
        while (iterator.next()) |header| try headers.append(arena, .{
            .name = try arena.dupe(u8, header.name),
            .value = try arena.dupe(u8, header.value),
        });

        self.setDeadline(connection, self.options.body_timeout);
        const has_body = head.transfer_encoding != .none or (head.content_length orelse 0) > 0;
        // The parser never reads such a body, and would take it for the next request.
        if (head.method == .HEAD and has_body) return error.HttpHeadersInvalid;
        if ((head.content_length orelse 0) > max_body) return error.StreamTooLong;
        var body_buffer: [4096]u8 = undefined;
        const body_reader = try request.readerExpectContinue(&body_buffer);
        const body = try body_reader.allocRemaining(arena, .limited(max_body));

        // The request may have to wait for its game or for the CPU player.
        self.setDeadline(connection, null);
        const response = try self.app.handle(arena, .{
            .method = head.method,
            .target = target,
            .headers = headers.items,
            .body = body,
        });
        for (response.headers) |header| {
            if (std.mem.findAny(u8, header.value, "\r\n") != null) return error.InvalidHeader;
        }
        self.setDeadline(connection, self.options.write_timeout);
        const keep_alive = head.keep_alive and !self.isStopping();
        try writeResponse(parser.out, keep_alive, head.method == .HEAD, response);
        return keep_alive;
    }
};

const security_headers = [_]http.Header{
    .{ .name = "x-content-type-options", .value = "nosniff" },
    .{ .name = "referrer-policy", .value = "same-origin" },
};

/// Writes a response. The application gives the length itself for a HEAD request.
fn writeResponse(out: *Io.Writer, keep_alive: bool, is_head: bool, response: web.Response) Io.Writer.Error!void {
    try out.print("HTTP/1.1 {d} {s}\r\n", .{ @backingInt(response.status), response.status.phrase() orelse "" });
    try out.print("connection: {s}\r\n", .{if (keep_alive) "keep-alive" else "close"});
    var has_length = response.status == .not_modified;
    for (response.headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "content-length")) has_length = true;
        try out.print("{s}: {s}\r\n", .{ header.name, header.value });
    }
    if (!has_length) try out.print("content-length: {d}\r\n", .{response.body.len});
    try out.writeAll("\r\n");
    if (!is_head) try out.writeAll(response.body);
    try out.flush();
}

/// Serves connections until the listener is shut down, and then ends the open ones.
pub fn serve(io: Io, gpa: std.mem.Allocator, app: *web.App, listener: *Io.net.Server, options: Options) !void {
    var server: Server = .{ .io = io, .gpa = gpa, .app = app, .options = options };
    var watching: Io.Group = .init;
    try watching.concurrent(io, Server.watch, .{&server});
    defer watching.cancel(io);
    var serving: Io.Group = .init;
    while (true) {
        const stream = listener.accept(io) catch |err| switch (err) {
            error.SocketNotListening, error.Canceled => break,
            error.ConnectionAborted => continue,
            else => {
                // Such as too many open files: other connections have to end first.
                log.warn("accept a connection: {t}", .{err});
                Io.sleep(io, .fromMilliseconds(100), .awake) catch break;
                continue;
            },
        };
        const connection = gpa.create(Connection) catch {
            stream.close(io);
            continue;
        };
        connection.* = .{ .stream = stream, .deadline = server.now() + options.header_timeout.nanoseconds };
        if (!server.open(connection)) {
            stream.close(io);
            gpa.destroy(connection);
            continue;
        }
        serving.concurrent(io, Server.serveConnection, .{ &server, connection }) catch |err| {
            log.warn("start a connection: {t}", .{err});
            server.close(connection);
            gpa.destroy(connection);
        };
    }
    server.stop();
    try serving.await(io);
}

const testing = std.testing;

fn pickFirst(_: *anyopaque, _: usize) usize {
    return 0;
}

/// A server on a free port of this computer.
const TestServer = struct {
    context: u8 = 0,
    app: web.App,
    listener: Io.net.Server,
    group: Io.Group = .init,
    failed: std.atomic.Value(bool) = .init(false),

    fn start(self: *TestServer, options: Options) !void {
        const io = testing.io;
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var listener = address.listen(io, .{ .reuse_address = true }) catch |err| {
            // A sandbox may refuse sockets, but CI must not lose these tests unnoticed.
            std.debug.print("cannot listen: {t}\n", .{err});
            return error.SkipZigTest;
        };
        errdefer listener.deinit(io);
        var public = try Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
        defer public.close(io);
        self.* = .{
            .app = try .init(testing.allocator, io, public, .{ .context = &self.context, .pickFn = pickFirst }),
            .listener = listener,
        };
        errdefer self.app.deinit();
        try self.group.concurrent(io, run, .{ self, options });
    }

    fn run(self: *TestServer, options: Options) Io.Cancelable!void {
        serve(testing.io, testing.allocator, &self.app, &self.listener, options) catch self.failed.store(true, .release);
    }

    /// Stops the server as the signal handler does.
    fn stop(self: *TestServer) !void {
        const io = testing.io;
        _ = std.os.linux.shutdown(self.listener.socket.handle, std.os.linux.SHUT.RDWR);
        try self.group.await(io);
        self.listener.deinit(io);
        self.app.deinit();
        try testing.expect(!self.failed.load(.acquire));
    }

    fn connect(self: *TestServer) !Client {
        return .{ .stream = try self.listener.socket.address.connect(testing.io, .{ .mode = .stream }) };
    }

    /// Sends `request` on its own connection and returns everything until its end.
    fn exchange(self: *TestServer, request: []const u8) ![]u8 {
        var client = try self.connect();
        defer client.close();
        try client.send(request);
        return client.readAll();
    }
};

const Client = struct {
    stream: Io.net.Stream,

    fn close(self: *Client) void {
        self.stream.close(testing.io);
    }

    fn send(self: *Client, bytes: []const u8) !void {
        var writer = self.stream.writer(testing.io, &.{});
        try writer.interface.writeAll(bytes);
    }

    fn readAll(self: *Client) ![]u8 {
        var buffer: [4096]u8 = undefined;
        var reader = self.stream.reader(testing.io, &buffer);
        return reader.interface.allocRemaining(testing.allocator, .limited(1 << 24));
    }
};

fn count(text: []const u8, part: []const u8) usize {
    return std.mem.count(u8, text, part);
}

fn expectAnswer(server: *TestServer, want: []const u8, request: []const u8) !void {
    const answer = try server.exchange(request);
    defer testing.allocator.free(answer);
    if (std.mem.startsWith(u8, answer, want)) return;
    std.debug.print("want {s}, got {s}\n", .{ want, answer[0..@min(answer.len, 200)] });
    return error.UnexpectedAnswer;
}

test "one connection serves several requests" {
    var server: TestServer = undefined;
    try server.start(.{});
    var etag: []const u8 = "";
    var length: usize = 0;
    for (server.app.files) |file| if (std.mem.eql(u8, file.path, "/index.html")) {
        etag = file.etag;
        length = file.body.len;
    };
    const request = try std.fmt.allocPrint(testing.allocator, "HEAD / HTTP/1.1\r\n\r\n" ++
        "GET / HTTP/1.1\r\nIf-None-Match: {s}\r\n\r\n" ++
        "POST /FrontController HTTP/1.1\r\nContent-Length: 10\r\n\r\nfunc=reset" ++
        "POST /FrontController HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nfunc=\r\n5\r\nreset\r\n0\r\n\r\n" ++
        "GET /version HTTP/1.1\r\nConnection: close\r\n\r\n", .{etag});
    defer testing.allocator.free(request);
    const answer = try server.exchange(request);
    defer testing.allocator.free(answer);
    var answers = std.mem.splitSequence(u8, answer, "HTTP/1.1 ");
    try testing.expectEqualStrings("", answers.next().?);

    const head = answers.next().?;
    var buffer: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&buffer, "content-length: {d}\r\n", .{length});
    try testing.expect(std.mem.startsWith(u8, head, "200 OK\r\n"));
    try testing.expectEqual(1, count(head, want));
    try testing.expectEqual(1, count(head, "content-length:"));
    try testing.expect(std.mem.endsWith(u8, head, "\r\n\r\n"));

    const not_modified = answers.next().?;
    try testing.expect(std.mem.startsWith(u8, not_modified, "304 Not Modified\r\n"));
    try testing.expectEqual(0, count(not_modified, "content-length:"));
    try testing.expect(std.mem.endsWith(u8, not_modified, "\r\n\r\n"));

    for (0..2) |_| {
        const played = answers.next().?;
        try testing.expect(std.mem.startsWith(u8, played, "200 OK\r\n"));
        try testing.expectEqual(2, count(played, "set-cookie: "));
        try testing.expectEqual(1, count(played, "[SUCCESS]"));
    }
    const version = answers.next().?;
    try testing.expect(std.mem.endsWith(u8, version, "\r\n\r\nunknown\n"));
    try testing.expectEqual(1, count(version, "connection: close\r\n"));
    try testing.expectEqual(null, answers.next());
    try server.stop();
}

test "requests that are too large or damaged are refused" {
    var server: TestServer = undefined;
    // An accepted request must fail the test, not stop it.
    try server.start(.{ .idle_timeout = .fromSeconds(1), .watch_interval = .fromMilliseconds(100) });
    try expectAnswer(&server, "HTTP/1.1 400 ", "NOPE\r\n\r\n");
    try expectAnswer(&server, "HTTP/1.1 501 ", "BREW /pot HTTP/1.1\r\n\r\n");
    try expectAnswer(&server, "HTTP/1.1 400 ", "HEAD / HTTP/1.1\r\nContent-Length: 4\r\n\r\nGET ");
    try expectAnswer(&server, "HTTP/1.1 413 ", "POST /FrontController HTTP/1.1\r\nContent-Length: 1048577\r\nConnection: close\r\n\r\n");
    const long: [max_head]u8 = @splat('a');
    try expectAnswer(&server, "HTTP/1.1 431 ", "GET / HTTP/1.1\r\nX-Long: " ++ long ++ "\r\n\r\n");
    // The size of a chunked body is known only at its end.
    const body = try testing.allocator.alloc(u8, max_body + 1);
    defer testing.allocator.free(body);
    @memset(body, 'a');
    const chunked = try std.fmt.allocPrint(
        testing.allocator,
        "POST /FrontController HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n{x}\r\n{s}\r\n0\r\n\r\n",
        .{ body.len, body },
    );
    defer testing.allocator.free(chunked);
    try expectAnswer(&server, "HTTP/1.1 413 ", chunked);
    try server.stop();
}

test "a client that sends one byte after another is cut off" {
    var server: TestServer = undefined;
    try server.start(.{ .header_timeout = .fromMilliseconds(200), .watch_interval = .fromMilliseconds(20) });
    var client = try server.connect();
    defer client.close();
    // Each byte comes long before the deadline, but the deadline does not move.
    const cut = for (0..100) |_| {
        client.send("G") catch break true;
        try Io.sleep(testing.io, .fromMilliseconds(20), .awake);
    } else false;
    try testing.expect(cut);
    try server.stop();
}

test "a connection without a request is cut off" {
    var server: TestServer = undefined;
    try server.start(.{ .idle_timeout = .fromMilliseconds(100), .watch_interval = .fromMilliseconds(20) });
    const answer = try server.exchange("GET /version HTTP/1.1\r\n\r\n");
    defer testing.allocator.free(answer);
    try testing.expect(std.mem.endsWith(u8, answer, "unknown\n"));
    try server.stop();
}

test "a server that stops does not wait for idle connections" {
    var server: TestServer = undefined;
    try server.start(.{ .shutdown_grace = .fromSeconds(30) });
    var client = try server.connect();
    defer client.close();
    try client.send("GET /version HTTP/1.1\r\n\r\n");
    var buffer: [4096]u8 = undefined;
    var reader = client.stream.reader(testing.io, &buffer);
    while (std.mem.find(u8, reader.interface.buffered(), "unknown\n") == null) try reader.interface.fillMore();
    const start = Io.Clock.now(.awake, testing.io);
    try server.stop();
    const elapsed = start.durationTo(Io.Clock.now(.awake, testing.io));
    try testing.expect(elapsed.toSeconds() < 5);
}

test "connections over the limit are closed" {
    var server: TestServer = undefined;
    try server.start(.{ .max_connections = 1 });
    var first = try server.connect();
    defer first.close();
    // The answer shows that the server has registered the connection.
    try first.send("GET /version HTTP/1.1\r\n\r\n");
    var buffer: [4096]u8 = undefined;
    var reader = first.stream.reader(testing.io, &buffer);
    while (std.mem.find(u8, reader.interface.buffered(), "unknown\n") == null) try reader.interface.fillMore();
    var second = try server.connect();
    defer second.close();
    const answer = try second.readAll();
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("", answer);
    try server.stop();
}
