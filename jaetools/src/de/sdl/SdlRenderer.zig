const mem = @import("std").mem;
const de = @import("../de.zig");
const builtin = @import("builtin");
const build_options = @import("../build_options.zig");
const Window = @import("SdlWindow.zig");
const Allocator = @import("std").mem.Allocator;
const SdlPlatform = @import("../platform.zig").Platform;

const sdl = @import("sdl");
const root_options = @import("../RootOptions.zig").current;

internal: *sdl.SDL_Renderer,

pub const InitRendererError = SdlPlatform.Error || Allocator.Error;

pub fn init(window: *Window) InitRendererError!SdlRenderer {
    const renderer: *sdl.SDL_Renderer = sdl.SDL_CreateRenderer(window.internal, null) orelse
        return error.SdlFailed;
    errdefer sdl.SDL_DestroyRenderer(renderer);

    // Handle window flicker
    //
    // However, SDL might need to recreate your window at that point, which may cause the window to appear briefly, and then
    // flicker as it is recreated. The correct approach to this is to create the window with the
    // SDL_PROP_WINDOW_CREATE_HIDDEN_BOOLEAN property set to true, then create the renderer, then show the window with SDL_ShowWindow().
    //
    // From docs: https://wiki.libsdl.org/SDL3/SDL_CreateWindowWithProperties
    if (!window.internal.ShowWindow()) {
        return error.SdlFailed;
    }

    return .{
        .internal = renderer,
    };
}

pub fn deinit(r: *SdlRenderer) void {
    sdl.SDL_DestroyRenderer(r.internal);
}

const Vsync = union(enum) {
    disabled: void, // SDL_RENDERER_VSYNC_DISABLED
    /// 1 to synchronize present with every vertical refresh
    /// 2 to synchronize present with every second vertical refresh
    interval: u16,
    /// For late swap tearing (adaptive vsync)
    adaptive: void, // SDL_RENDERER_VSYNC_ADAPTIVE
};

pub fn setVsync(renderer: *SdlRenderer, vsync: Vsync) error{SdlFailed}!void {
    const value: c_int = switch (vsync) {
        .disabled => sdl.SDL_RENDERER_VSYNC_DISABLED,
        .adaptive => sdl.SDL_RENDERER_VSYNC_ADAPTIVE,
        .interval => |v| v,
    };
    if (!sdl.SDL_SetRenderVSync(renderer.internal, value)) return error.SdlFailed;
}

pub fn clearScreen(r: *SdlRenderer) error{SdlFailed}!void {
    const renderer = r.internal;
    if (!sdl.SDL_SetRenderDrawColor(renderer, 20, 20, 20, 0)) return error.SdlFailed;
    if (!sdl.SDL_RenderClear(renderer)) return error.SdlFailed;
}

pub fn render(r: *SdlRenderer) error{SdlFailed}!void {
    const renderer = r.internal;

    const zone = de.Profiler.Zone.start(.{ .name = "SDL_RenderPresent", .src = @src() });
    defer zone.end();
    if (!sdl.SDL_RenderPresent(renderer)) return error.SdlFailed;
}

const SdlRenderer = @This();
