//! Root module for the reversizig library.
const std = @import("std");

/// Reversi domain types and rules.
pub const domain = @import("domain.zig");

test {
    std.testing.refAllDecls(@This());
}
