//! Starts the server.
const std = @import("std");
const reversizig = @import("reversizig");
const server = reversizig.server;

var listener_fd: std.atomic.Value(i32) = .init(-1);
fn stopSignal(_: std.posix.SIG) callconv(.c) void {
    const fd = listener_fd.load(.acquire);
    if (fd >= 0) _ = std.os.linux.shutdown(fd, std.os.linux.SHUT.RDWR);
}

fn pick(context: *anyopaque, upper: usize) usize {
    var random: std.Random = .{ .ptr = context, .fillFn = fillRandom };
    return random.intRangeLessThan(usize, 0, upper);
}

fn fillRandom(context: *anyopaque, buffer: []u8) void {
    const io: *std.Io = @ptrCast(@alignCast(context));
    io.random(buffer);
}

/// Starts the reversizig application.
pub fn main(init: std.process.Init) void {
    run(init) catch |err| {
        std.debug.print("server: {t}\n", .{err});
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const io = init.io;
    const raw_port = init.environ_map.get("PORT") orelse "80";
    const port = if (raw_port.len == 0) 80 else std.fmt.parseInt(u16, raw_port, 10) catch {
        std.debug.print("invalid PORT '{s}': expected a number from 0 to 65535\n", .{raw_port});
        std.process.exit(1);
    };
    var public = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer public.close(io);
    var io_context = io;
    const picker = reversizig.domain.Picker{ .context = &io_context, .pickFn = pick };
    var app = try reversizig.web.App.init(init.gpa, io, public, picker);
    defer app.deinit();
    app.revision = init.environ_map.get("RENDER_GIT_COMMIT") orelse "unknown";
    const addr: std.Io.net.IpAddress = .{ .ip4 = .unspecified(port) };
    var listener = try addr.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    listener_fd.store(listener.socket.handle, .release);
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = stopSignal }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.TERM, &action, null);
    std.posix.sigaction(.INT, &action, null);
    const ignore_pipe: std.posix.Sigaction = .{ .handler = .{ .handler = std.os.linux.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.PIPE, &ignore_pipe, null);
    std.debug.print("Listening on port {d}\n", .{listener.socket.address.ip4.port});
    try server.serve(io, init.gpa, &app, &listener, .{});
}
