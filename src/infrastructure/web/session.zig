//! In-memory session storage.
const std = @import("std");
const domain = @import("../../domain.zig");

pub const ttl_ns: i96 = 24 * 60 * 60 * std.time.ns_per_s;
pub const limit = 10_000;

pub const Shared = struct {
    refs: std.atomic.Value(usize) = .init(1),
    mutex: std.Io.Mutex = .init,
    game: domain.Game,
    last: i96,
};

pub const Entry = struct { id: []const u8, shared: *Shared };

/// Session table. The table lock is released before a game lock is acquired.
pub const Sessions = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    entries: std.ArrayList(Entry) = .empty,
    last_sweep: i96 = 0,

    /// Initializes an empty session table.
    pub fn init(gpa: std.mem.Allocator, io: std.Io) Sessions {
        return .{ .gpa = gpa, .io = io };
    }

    /// Gets a live game and retains it for the caller.
    pub fn find(self: *Sessions, id: []const u8, now: i96) ?*Shared {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (now - self.last_sweep >= 60 * std.time.ns_per_s) {
            var i: usize = 0;
            while (i < self.entries.items.len) {
                const entry = self.entries.items[i];
                if (now - entry.shared.last >= ttl_ns) {
                    self.removeAt(i);
                } else i += 1;
            }
            self.last_sweep = now;
        }
        for (self.entries.items) |entry| if (std.mem.eql(u8, entry.id, id)) {
            if (now - entry.shared.last >= ttl_ns) return null;
            entry.shared.last = now;
            _ = entry.shared.refs.fetchAdd(1, .monotonic);
            return entry.shared;
        };
        return null;
    }

    /// Creates a random session ID and stores a game.
    pub fn insert(self: *Sessions, game: domain.Game, now: i96) !struct { id: []const u8, shared: *Shared } {
        var bytes: [32]u8 = undefined;
        self.io.random(&bytes);
        const id = try self.gpa.alloc(u8, 64);
        const hex = std.fmt.bytesToHex(bytes, .lower);
        @memcpy(id, &hex);
        const shared = try self.gpa.create(Shared);
        shared.* = .{ .game = game, .last = now };
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.entries.items.len >= limit) self.removeOldest();
        try self.entries.append(self.gpa, .{ .id = id, .shared = shared });
        _ = shared.refs.fetchAdd(1, .monotonic);
        return .{ .id = id, .shared = shared };
    }

    /// Refreshes a previously issued session entry.
    pub fn store(self: *Sessions, id: []const u8, shared: *Shared, now: i96) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.entries.items) |*entry| if (std.mem.eql(u8, entry.id, id)) {
            entry.shared = shared;
            shared.last = now;
            return;
        };
        if (self.entries.items.len >= limit) self.removeOldest();
        try self.entries.append(self.gpa, .{ .id = try self.gpa.dupe(u8, id), .shared = shared });
    }

    /// Releases a request reference.
    pub fn release(self: *Sessions, shared: *Shared) void {
        if (shared.refs.fetchSub(1, .release) == 1) {
            _ = shared.refs.load(.acquire);
            self.gpa.destroy(shared);
        }
    }

    fn removeAt(self: *Sessions, index: usize) void {
        const old = self.entries.orderedRemove(index);
        self.gpa.free(old.id);
        self.release(old.shared);
    }

    fn removeOldest(self: *Sessions) void {
        if (self.entries.items.len == 0) return;
        var oldest: usize = 0;
        for (self.entries.items[1..], 1..) |entry, index| {
            if (entry.shared.last < self.entries.items[oldest].shared.last) oldest = index;
        }
        self.removeAt(oldest);
    }

    /// Frees all retained sessions.
    pub fn deinit(self: *Sessions) void {
        for (self.entries.items) |entry| {
            self.gpa.free(entry.id);
            self.release(entry.shared);
        }
        self.entries.deinit(self.gpa);
    }
};

const TestPicker = struct {
    fn pick(_: *anyopaque, _: usize) usize {
        return 0;
    }
};

fn testGame() domain.Game {
    var context: usize = 0;
    return domain.Game.init(.{ .context = &context, .pickFn = TestPicker.pick });
}

test "an_unknown_id_has_no_game" {
    var sessions = Sessions.init(std.testing.allocator, std.testing.io);
    defer sessions.deinit();
    try std.testing.expect(sessions.find("", 0) == null);
}

test "a_session_expires_a_day_after_its_last_use" {
    var sessions = Sessions.init(std.testing.allocator, std.testing.io);
    defer sessions.deinit();
    const start: i96 = 100;
    const inserted = try sessions.insert(testGame(), start);
    defer sessions.release(inserted.shared);
    const used = start + ttl_ns - std.time.ns_per_s;
    const live = sessions.find(inserted.id, used).?;
    sessions.release(live);
    const live_again = sessions.find(inserted.id, used + ttl_ns - std.time.ns_per_s).?;
    sessions.release(live_again);
    try std.testing.expect(sessions.find(inserted.id, used + 3 * ttl_ns) == null);
}

test "only_a_new_session_pushes_out_the_oldest" {
    var sessions = Sessions.init(std.testing.allocator, std.testing.io);
    defer sessions.deinit();
    const start: i96 = 100;
    const first = try sessions.insert(testGame(), start);
    defer sessions.release(first.shared);
    const second = try sessions.insert(testGame(), start + 1);
    defer sessions.release(second.shared);
    for (2..limit) |index| {
        const inserted = try sessions.insert(testGame(), start + @as(i96, @intCast(index + 1)));
        sessions.release(inserted.shared);
    }
    const touched = sessions.find(first.id, start + 20_000);
    try std.testing.expect(touched != null);
    sessions.release(touched.?);
    try sessions.store(first.id, first.shared, start + 20_000);
    var second_exists = false;
    for (sessions.entries.items) |entry| if (std.mem.eql(u8, entry.id, second.id)) {
        second_exists = true;
        break;
    };
    try std.testing.expect(second_exists);
    const added = try sessions.insert(testGame(), start + 20_000);
    defer sessions.release(added.shared);
    const still_first = sessions.find(first.id, start + 20_000);
    try std.testing.expect(still_first != null);
    sessions.release(still_first.?);
    try std.testing.expect(sessions.find(second.id, start + 20_000) == null);
}
