const builtin = @import("builtin");
const sdl = @import("sdl");
const mem = @import("std").mem;
const Allocator = @import("std").mem.Allocator;
const Io = @import("std").Io;
const CLibraryAllocator = @import("../CLibraryAllocator.zig");
const ArrayList = @import("std").ArrayList;
const dumpErrorReturnTrace = @import("std").debug.dumpErrorReturnTrace;
const assert = @import("std").debug.assert;
const de_options = @import("../RootOptions.zig").current;

const log = @import("std").log.scoped(.sdl);

is_initialized: bool,

/// Set how long to wait for events until timing out in milliseconds.
///
/// If set to zero (default), call SDL_PollEvent,        then we don't block waiting for keyboard, mouse, etc events
/// If set to non-zero,       call SDL_WaitEventTimeout, then we block waiting for input until N milliseconds passes
wait_timeout: u16,
/// Computed from app or SDL3 configuration on start-up, used by Window logic to decide
/// on window behaviour
video_driver: VideoDriver,

pub const Options = struct {};

pub const Error = error{SdlFailed};

pub const uninitialized: Platform = .{
    .is_initialized = false,
    .wait_timeout = undefined,
    .video_driver = undefined,
};

pub fn init(platform: *Platform, _: Allocator, _: Io, _: Options) !void {
    if (platform.is_initialized) @panic("cannot call init more than once");

    // NOTE(jae): 2026-06-30
    // If we're on Linux and have X11 or XWayland, prefer it over Wayland to have
    // more control of creation of multiple windows.
    set_preferred_video_driver: switch (builtin.target.os.tag) {
        .linux => {
            if (builtin.target.abi.isAndroid()) {
                break :set_preferred_video_driver;
            }
            switch (de_options.window_constraint) {
                .sdl3_default => {},
                .prefer_x11 => {
                    // NOTE(jae): 2026-07-01
                    // Only force fallback to X11/Xwayland if there is no existing hint
                    const video_driver_hint = sdl.SDL_GetHint(sdl.SDL_HINT_VIDEO_DRIVER);
                    if (video_driver_hint != null) {
                        // If user set a hint explicitly, ignore
                        break :set_preferred_video_driver;
                    }
                    const video_driver_count: u32 = @intCast(sdl.SDL_GetNumVideoDrivers());
                    var video_driver_index: c_int = 0;
                    while (video_driver_index < video_driver_count) : (video_driver_index += 1) {
                        const video_driver_name_cstr = sdl.SDL_GetVideoDriver(video_driver_index);
                        const video_driver = try VideoDriver.fromSdl(video_driver_name_cstr);
                        switch (video_driver) {
                            .x11 => {
                                if (!sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "x11")) return error.SdlFailed;
                                break;
                            },
                            .other, .wayland => {},
                        }
                    }
                },
            }
        },
        else => {},
    }

    switch (de_options.renderer_type) {
        .default => {},
        .prefer_software => render_driver: {
            const render_driver_hint_ptr = sdl.SDL_GetHint(sdl.SDL_HINT_RENDER_DRIVER);
            if (render_driver_hint_ptr != null) {
                // Fallback to letting SDL3 use the hint
                break :render_driver;
            }
            const framebuffer_accel_hint_ptr = sdl.SDL_GetHint(sdl.SDL_HINT_FRAMEBUFFER_ACCELERATION);
            if (framebuffer_accel_hint_ptr != null) {
                // Fallback to letting SDL3 use the hint
                break :render_driver;
            }
            switch (builtin.target.os.tag) {
                // NOTE(jae): 2026-11-28
                // Tested this for Windows / Linux-X11.
                .windows, .linux => {
                    if (!sdl.SDL_SetHint(sdl.SDL_HINT_RENDER_DRIVER, sdl.SDL_SOFTWARE_RENDERER)) return error.SdlFailed;
                    // NOTE(jae): 2026-11-30 - SDL 3.4.20
                    // Force software rendering for frame buffer as well so applications doesn't show up taking *any* GPU.
                    // This resolved an issue where I saw my application taking ~30mb of GPU memory, even though 'SDL_HINT_RENDER_DRIVER' is set.
                    if (!sdl.SDL_SetHint(sdl.SDL_HINT_FRAMEBUFFER_ACCELERATION, sdl.SDL_SOFTWARE_RENDERER)) return error.SdlFailed;
                },
                // NOTE(Jae): 2025-01-23
                // SDL 3.2.0: Force hardware rendering. MacOs software rendering has an issue where
                // it seems to just... not clear the window. Cannot repro on Windows or Linux.
                .macos => {},
                // NOTE(jae): 2026-17-01
                // On other OSes, just use default (likely hardware) rendering
                else => {},
            }
        },
    }

    if (!sdl.SDL_SetAppMetadata(de_options.application_name, de_options.application_version, de_options.application_identifier)) {
        return error.SdlFailed;
    }
    sdl_init: {
        const sdl_init_flags = sdl.SDL_INIT_VIDEO | sdl.SDL_INIT_GAMEPAD;
        if (!sdl.SDL_Init(sdl.SDL_INIT_VIDEO | sdl.SDL_INIT_GAMEPAD)) {
            // If no driver hint was set, then return init error as-is
            if (sdl.SDL_GetHint(sdl.SDL_HINT_VIDEO_DRIVER) == null) {
                return error.SdlFailed;
            }
            // NOTE(jae): 2026-12-19: SDL_GetError() = "x11 not available"
            log.err("failed to init SDL with custom SDL_HINT_VIDEO_DRIVER: '{s}', retrying...", .{sdl.SDL_GetError()});
            if (!sdl.SDL_ResetHint(sdl.SDL_HINT_VIDEO_DRIVER)) {
                return error.SdlFailed;
            }
            // NOTE(jae): 2026-12-19: Retry after resetting hint above, for example if x11 fails, fallback to Wayland
            if (!sdl.SDL_Init(sdl_init_flags)) {
                return error.SdlFailed;
            }
        }
        break :sdl_init;
    }
    errdefer sdl.SDL_Quit();

    const video_driver = try VideoDriver.fromSdl(sdl.SDL_GetCurrentVideoDriver());
    switch (video_driver) {
        .other, .x11 => {},
        .wayland => {
            // NOTE(jae): 2026-11-15
            // If using Wayland, use scaling workaround by default for now for better ImGui support
            const wayland_scale_hint = sdl.SDL_GetHint(sdl.SDL_HINT_VIDEO_WAYLAND_SCALE_TO_DISPLAY);
            if (wayland_scale_hint == null) {
                if (!sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_SCALE_TO_DISPLAY, "1")) return error.SdlFailed;
            }
        },
    }

    platform.* = .{
        .is_initialized = false,
        .wait_timeout = 0,
        .video_driver = video_driver,
    };
}

pub fn deinitOnError(platform: *Platform) void {
    if (!platform.is_initialized) return;
    // sdl.SDL_Quit() <- Do not call if errored, we need to return SDL_GetError() message without freeing that memory
    platform.deinit();
}

pub fn deinitOnSuccess(platform: *Platform) void {
    if (!platform.is_initialized) return;
    // NOTE(jae): 2026-06-29
    // Do not call SDL_Quit() for error handling path because when this is called as part of 'errdefer', we will lose
    // SDL_GetError() info when "SdlFailed" is called.
    sdl.SDL_Quit();
    platform.deinit();
}

/// Callees clear memory depending on the situation
///
/// - deinitOnError
/// - deinitOnSuccess
fn deinit(platform: *Platform) void {
    platform.* = undefined;
    platform.is_initialized = false;
}

pub const EventIterator = struct {
    platform: *Platform,
    sdl_event: sdl.SDL_Event,
    is_polling_events: bool,

    /// Used internally.
    pub fn init(platform: *Platform) EventIterator {
        return .{
            .platform = platform,
            .is_polling_events = platform.wait_timeout == 0,
            .sdl_event = undefined,
        };
    }

    pub fn next(it: *EventIterator) ?*sdl.SDL_Event {
        const event = &it.sdl_event;
        const res = if (it.is_polling_events)
            sdl.SDL_PollEvent(event)
        else
            // To conserve CPU, this either blocks until {N}ms passed or until we get an event
            sdl.SDL_WaitEventTimeout(event, it.platform.wait_timeout);
        if (!res) return null;
        // If we received one event, start polling the rest of the events until queue is empty
        it.is_polling_events = true;
        return event;
    }
};

pub inline fn logUnhandledError(err: anyerror) void {
    switch (err) {
        error.SdlFailed => |sdl_failed_err| {
            if (sdlGetError()) |sdl_error_message| {
                log.err("{t} error: {s}", .{ sdl_failed_err, sdl_error_message });
            } else {
                log.err("{t} error", .{sdl_failed_err});
            }
        },
        else => {
            log.err("{t}", .{err});
        },
    }
}

/// Helper function for SDL_GetError(), returns null if the length of the error message is 0
pub fn sdlGetError() [*c]const u8 {
    const sdl_error = @as(?[*:0]const u8, sdl.SDL_GetError()) orelse return null;
    const error_message: [:0]const u8 = @import("std").mem.span(sdl_error);
    // NOTE(jae): This can return a C-string with length 0, so if thats the case, make it null
    if (error_message.len == 0) return null;
    return error_message;
}

const VideoDriver = enum {
    /// Not explicitly handling behaviour for that driver,
    /// ie. "windows", "cocoa", "DIVE", "VMAN"
    other,
    x11,
    wayland,

    /// Uses result of functions like SDL_GetCurrentVideoDriver
    pub fn fromSdl(video_driver_cstr: [*c]const u8) error{SdlFailed}!VideoDriver {
        if (video_driver_cstr == null) return error.SdlFailed;
        const video_driver_name = mem.span(video_driver_cstr);
        if (mem.eql(u8, video_driver_name, "x11")) {
            return .x11;
        }
        if (mem.eql(u8, video_driver_name, "wayland")) {
            return .wayland;
        }
        return .other;
    }
};

const Platform = @This();
