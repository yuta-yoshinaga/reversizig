//! Static files held in memory.
const std = @import("std");

/// A file of the shared page, ready to serve.
pub const Asset = struct { path: []const u8, body: []const u8, etag: []const u8, content_type: []const u8 };

const types = std.StaticStringMap([]const u8).initComptime(.{
    .{ ".html", "text/html; charset=utf-8" },       .{ ".css", "text/css; charset=utf-8" },
    .{ ".js", "text/javascript; charset=utf-8" },   .{ ".json", "application/json; charset=utf-8" },
    .{ ".png", "image/png" },                       .{ ".svg", "image/svg+xml; charset=utf-8" },
    .{ ".ico", "image/x-icon" },                    .{ ".woff", "font/woff" },
    .{ ".woff2", "font/woff2" },                    .{ ".ttf", "font/ttf" },
    .{ ".eot", "application/vnd.ms-fontobject" },   .{ ".gif", "image/gif" },
    .{ ".jpg", "image/jpeg" },                      .{ ".jpeg", "image/jpeg" },
    .{ ".map", "application/json; charset=utf-8" }, .{ ".txt", "text/plain; charset=utf-8" },
});

fn contentType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    return types.get(ext) orelse "application/octet-stream";
}

/// Loads every regular file under public.
pub fn load(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) ![]Asset {
    var items: std.ArrayList(Asset) = .empty;
    errdefer {
        for (items.items) |item| freeAsset(gpa, item);
        items.deinit(gpa);
    }
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const body = try dir.readFileAlloc(io, entry.path, gpa, .unlimited);
        errdefer gpa.free(body);
        const path = try std.fmt.allocPrint(gpa, "/{s}", .{entry.path});
        errdefer gpa.free(path);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(body, &digest, .{});
        const etag = try std.fmt.allocPrint(gpa, "\"{s}\"", .{std.fmt.bytesToHex(digest, .lower)});
        errdefer gpa.free(etag);
        try items.append(gpa, .{ .path = path, .body = body, .etag = etag, .content_type = contentType(path) });
    }
    return try items.toOwnedSlice(gpa);
}

fn freeAsset(gpa: std.mem.Allocator, item: Asset) void {
    gpa.free(item.path);
    gpa.free(item.body);
    gpa.free(item.etag);
}

/// Finds an asset by URL path.
pub fn find(items: []const Asset, path: []const u8) ?Asset {
    for (items) |asset| if (std.mem.eql(u8, asset.path, path)) return asset;
    return null;
}

fn allocationProbe(allocator: std.mem.Allocator, io: std.Io) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, "public", .{ .iterate = true });
    defer dir.close(io);
    const loaded = try load(allocator, io, dir);
    for (loaded) |item| freeAsset(allocator, item);
    allocator.free(loaded);
}

test "asset loading cleans every allocation on failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationProbe, .{std.testing.io});
}
