//! Pure HTTP application boundary.
const std = @import("std");

/// An HTTP request without a socket.
pub const Request = struct {
    method: std.http.Method,
    target: []const u8,
    headers: []const std.http.Header = &.{},
    body: []const u8 = "",
};

/// An HTTP response whose storage belongs to the caller or application.
pub const Response = struct {
    status: std.http.Status,
    headers: []const std.http.Header,
    body: []const u8,
};

/// Stateful web application. Static files are loaded during initialization.
pub const App = @import("infrastructure/web/app.zig").App;
