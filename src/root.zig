//! Root module for the reversizig library.
const std = @import("std");

/// Reversi domain types and rules.
pub const domain = @import("domain.zig");
/// Use case operations.
pub const usecase = @import("usecase/interactor.zig");
/// Boundary adapters.
pub const adapter = struct {
    /// JSON presenter.
    pub const presenter = @import("adapter/presenter.zig");
    /// Form command controller.
    pub const controller = @import("adapter/controller.zig");
};

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(@import("usecase/interactor.zig"));
    std.testing.refAllDecls(@import("adapter/presenter.zig"));
    std.testing.refAllDecls(@import("adapter/controller.zig"));
}
