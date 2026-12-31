//! Sessions in memory.
//!
//! A restart loses them, and then the game comes back from its cookie. So may a
//! session that is idle for long or one too many.

const std = @import("std");
const Game = @import("../../domain.zig").Game;

const ttl: i96 = 24 * 60 * 60 * std.time.ns_per_s;
const sweep_interval: i96 = 60 * std.time.ns_per_s;
const limit = 10_000;

/// A game that its requests play one after another. The table and every request
/// that uses the session hold a reference, so it outlives its removal.
pub const Session = struct {
    id: [64]u8,
    /// Protects `game`. Never wait for it while holding the lock of the table.
    mutex: std.Io.Mutex = .init,
    game: Game,
    references: std.atomic.Value(usize) = .init(1),
    /// Protected by the lock of the table.
    last_used: i96 = 0,

    fn isLive(self: *const Session, now: i96) bool {
        return now - self.last_used < ttl;
    }
};

/// The stored sessions by ID. Times are nanoseconds of a monotonic clock.
pub const Sessions = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    /// The keys are the IDs inside the sessions.
    table: std.array_hash_map.String(*Session) = .empty,
    last_sweep: i96 = 0,

    /// Returns an empty table.
    pub fn init(gpa: std.mem.Allocator, io: std.Io) Sessions {
        return .{ .gpa = gpa, .io = io };
    }

    /// Frees all sessions. No request may be running.
    pub fn deinit(self: *Sessions) void {
        for (self.table.values()) |session| self.release(session);
        self.table.deinit(self.gpa);
    }

    /// Returns a session that has not expired. The caller must release it.
    pub fn find(self: *Sessions, id: []const u8, now: i96) ?*Session {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const session = self.table.get(id) orelse return null;
        if (!session.isLive(now)) return null;
        session.last_used = now;
        _ = session.references.fetchAdd(1, .monotonic);
        return session;
    }

    /// Creates a session that is not in the table yet. It never takes an ID from
    /// the browser, so that nobody can choose the session of another player.
    /// The caller must release it.
    pub fn create(self: *Sessions, game: Game) error{OutOfMemory}!*Session {
        var bytes: [32]u8 = undefined;
        self.io.random(&bytes);
        const session = try self.gpa.create(Session);
        session.* = .{ .id = std.fmt.bytesToHex(bytes, .lower), .game = game };
        return session;
    }

    /// Stores a session, or refreshes it if it is still stored. It pushes out the
    /// oldest session only to make room for another one.
    pub fn store(self: *Sessions, session: *Session, now: i96) error{OutOfMemory}!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        session.last_used = now;
        if (self.table.contains(&session.id)) return;
        // Going through all sessions for every request would be slow.
        if (now - self.last_sweep >= sweep_interval) self.sweep(now);
        if (self.table.count() >= limit) self.removeOldest();
        try self.table.put(self.gpa, &session.id, session);
        _ = session.references.fetchAdd(1, .monotonic);
    }

    /// Gives a session back, and frees it when nothing uses it any more.
    pub fn release(self: *Sessions, session: *Session) void {
        if (session.references.fetchSub(1, .acq_rel) == 1) self.gpa.destroy(session);
    }

    fn sweep(self: *Sessions, now: i96) void {
        self.last_sweep = now;
        var index = self.table.count();
        while (index > 0) {
            index -= 1;
            if (!self.table.values()[index].isLive(now)) self.removeAt(index);
        }
    }

    fn removeOldest(self: *Sessions) void {
        var oldest: usize = 0;
        for (self.table.values(), 0..) |session, index| {
            if (session.last_used < self.table.values()[oldest].last_used) oldest = index;
        }
        self.removeAt(oldest);
    }

    fn removeAt(self: *Sessions, index: usize) void {
        const session = self.table.values()[index];
        self.table.swapRemoveAt(index);
        self.release(session);
    }
};

const testing = std.testing;
const second = std.time.ns_per_s;

fn pickFirst(_: *anyopaque, _: usize) usize {
    return 0;
}

var no_context: u8 = 0;

/// Stores a new session and returns its ID.
fn insert(sessions: *Sessions, now: i96) ![64]u8 {
    const session = try sessions.create(.init(.{ .context = &no_context, .pickFn = pickFirst }));
    defer sessions.release(session);
    try sessions.store(session, now);
    return session.id;
}

fn isStored(sessions: *Sessions, id: []const u8, now: i96) bool {
    const session = sessions.find(id, now) orelse return false;
    sessions.release(session);
    return true;
}

test "a session expires a day after its last use" {
    var sessions: Sessions = .init(testing.allocator, testing.io);
    defer sessions.deinit();
    const start = 100 * second;
    const id = try insert(&sessions, start);
    const used = start + ttl - second;
    try testing.expect(isStored(&sessions, &id, used));
    try testing.expect(isStored(&sessions, &id, used + ttl - second));
    // Nothing has removed it yet, but it must not count as stored.
    try testing.expect(!isStored(&sessions, &id, used + 3 * ttl));
    try testing.expectEqual(1, sessions.table.count());
    const other = try insert(&sessions, used + 3 * ttl);
    try testing.expectEqual(1, sessions.table.count());
    try testing.expect(isStored(&sessions, &other, used + 3 * ttl));
}

test "only a new session pushes out the oldest" {
    var sessions: Sessions = .init(testing.allocator, testing.io);
    defer sessions.deinit();
    const start = 100 * second;
    const first = try insert(&sessions, start);
    const oldest = try insert(&sessions, start + 1);
    for (2..limit) |_| _ = try insert(&sessions, start + 2);
    const later = start + 3;
    const session = sessions.find(&first, later).?;
    defer sessions.release(session);
    try sessions.store(session, later);
    try testing.expect(sessions.table.contains(&oldest));
    try testing.expectEqual(limit, sessions.table.count());
    _ = try insert(&sessions, later);
    try testing.expectEqual(limit, sessions.table.count());
    try testing.expect(isStored(&sessions, &first, later));
    try testing.expect(!isStored(&sessions, &oldest, later));
}

test "a session that is in use outlives its removal and can be stored again" {
    var sessions: Sessions = .init(testing.allocator, testing.io);
    defer sessions.deinit();
    const id = try insert(&sessions, 0);
    const session = sessions.find(&id, 0).?;
    defer sessions.release(session);
    sessions.removeOldest();
    try testing.expect(!isStored(&sessions, &id, 0));
    try testing.expectEqualStrings(&id, &session.id);
    try sessions.store(session, 0);
    try testing.expect(isStored(&sessions, &id, 0));
}

test "an unknown ID has no game" {
    var sessions: Sessions = .init(testing.allocator, testing.io);
    defer sessions.deinit();
    try testing.expectEqual(null, sessions.find("", 0));
}
