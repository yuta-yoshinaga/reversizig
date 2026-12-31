//! Static files held in memory.
const std = @import("std");

pub const Asset = struct { path: []const u8, body: []const u8, etag: []const u8, content_type: []const u8 };

fn contentType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    const base: []const u8 = if (std.mem.eql(u8, ext, ".html")) "text/html; charset=utf-8" else if (std.mem.eql(u8, ext, ".css")) "text/css; charset=utf-8" else if (std.mem.eql(u8, ext, ".js")) "text/javascript; charset=utf-8" else if (std.mem.eql(u8, ext, ".json")) "application/json; charset=utf-8" else if (std.mem.eql(u8, ext, ".png")) "image/png" else if (std.mem.eql(u8, ext, ".svg")) "image/svg+xml; charset=utf-8" else if (std.mem.eql(u8, ext, ".ico")) "image/x-icon" else if (std.mem.eql(u8, ext, ".woff")) "font/woff" else if (std.mem.eql(u8, ext, ".woff2")) "font/woff2" else if (std.mem.eql(u8, ext, ".ttf")) "font/ttf" else if (std.mem.eql(u8, ext, ".eot")) "application/vnd.ms-fontobject" else if (std.mem.eql(u8, ext, ".gif")) "image/gif" else if (std.mem.eql(u8, ext, ".jpg") or std.mem.eql(u8, ext, ".jpeg")) "image/jpeg" else if (std.mem.eql(u8, ext, ".map")) "application/json; charset=utf-8" else if (std.mem.eql(u8, ext, ".txt")) "text/plain; charset=utf-8" else "application/octet-stream";
    return base;
}

/// Loads every regular file under public.
pub fn load(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir) ![]Asset {
    var items: std.ArrayList(Asset) = .empty;
    var walker = try dir.walk(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const body = try dir.readFileAlloc(io, entry.path, gpa, .unlimited);
        const path = try std.fmt.allocPrint(gpa, "/{s}", .{entry.path});
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(body, &digest, .{});
        const etag = try std.fmt.allocPrint(gpa, "\"{s}\"", .{std.fmt.bytesToHex(digest, .lower)});
        try items.append(gpa, .{ .path = path, .body = body, .etag = etag, .content_type = contentType(path) });
    }
    return items.items;
}

/// Finds an asset by URL path.
pub fn find(items: []const Asset, path: []const u8) ?Asset {
    for (items) |asset| if (std.mem.eql(u8, asset.path, path)) return asset;
    return null;
}
