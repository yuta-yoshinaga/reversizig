//! Root module for the reversizig library.
const std = @import("std");

/// Reversi domain types and rules.
pub const domain = @import("domain.zig");
/// Use case operations.
pub const usecase = @import("usecase/interactor.zig");
/// HTTP application boundary.
pub const web = @import("web.zig");
/// HTTP socket server.
pub const server = @import("infrastructure/web/server.zig");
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
    std.testing.refAllDecls(@import("web.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/app.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/assets.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/form.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/game_cookie.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/session.zig"));
    std.testing.refAllDecls(@import("infrastructure/web/server.zig"));
}
