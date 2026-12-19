//! These are root options configured in "root.de_options" of Zig main
const builtin = @import("builtin");

application_type: type,
/// ie. "My Cool App 2: The Sqweequel"
application_name: [:0]const u8,
/// ie. 1.0.0beta5" or a git hash, or whatever makes sense
application_version: [:0]const u8,
/// ie. "com.example.mycoolapp2"
application_identifier: [:0]const u8,
window_constraint: WindowConstraint = .default,
renderer_type: RendererType = .default,
platform_type: PlatformType = .default,
imgui: ImGuiOptions = .{},
dev_tools: DeveloperToolOptions = .{},

pub const default: RootOptions = .{
    .application_type = void,
};

pub const RendererType = enum {
    default,
    prefer_software,
};

pub const PlatformType = enum {
    /// Use C-main entrypoint
    /// - Allows for esoteric platforms to 'just work', like Emscripten or PSP.
    sdl_callback,
    /// Use regular Zig main() entrypoint
    /// - Allows for 'wait_timeout' to be used for SDL_WaitEventTimeout power-saving behaviour
    sdl_zig,

    const default: PlatformType = .sdl_callback;
};

pub const WindowConstraint = enum(u1) {
    /// Prefer X11 behaviour as Wayland sucks for various reasons:
    /// - 2026-11-15: Default open window behaviour is underneath mouse on CachyOS/KDE, not primary monitor
    /// - 2026-11-15: Scaling of windows is just janky, especially when used ImGui
    prefer_x11,
    /// Use the SDL3 default behaviour
    sdl3_default,

    const default: WindowConstraint = .prefer_x11;
};

pub const ImGuiOptions = struct {
    default_font_size: u16 = 24,
};

pub const DeveloperToolOptions = struct {
    enable_profiling: bool = false,
    /// Enable and set to true to avoid getting logs on shutdown about memory leaks
    disable_memory_leak_detection: bool = false,
};

/// Alias for @import("root").de_options, if they are set.
pub const current: RootOptions = if (@hasDecl(@import("root"), "de_options"))
    @import("root").de_options
else
    .default;

const App = current.application_type;

const RootOptions = @This();
