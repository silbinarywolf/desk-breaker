const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("../build_options.zig");
const Allocator = @import("std").mem.Allocator;
const vector = @import("../vector.zig");
const Vector2i = vector.Vector2i;
const Vector2us = vector.Vector2us;
const AppMemory = @import("../AppMemory.zig");
const de_options = @import("../RootOptions.zig").current;

const sdl = @import("sdl");

const log = std.log.scoped(.Window);
const assert = std.debug.assert;

/// Maps to SDL_DisplayID.
///
/// This is a unique ID for a display for the time it is connected to the system,
/// and is never reused for the lifetime of the application.
pub const DisplayId = enum(u32) {
    _,

    // (SDL3 Documentation) The value 0 is an invalid ID
    // Not using this because we validate before returning a 'DisplayId'
    // none = 0,

    /// Used by Desk Breaker
    pub inline fn fromSdl(display_id: sdl.SDL_DisplayID) error{SdlFailed}!DisplayId {
        if (display_id == 0) return error.SdlFailed;
        return @fromBackingInt(display_id);
    }

    inline fn toSdl(display_id: DisplayId) sdl.SDL_DisplayID {
        return @backingInt(display_id);
    }
};

pub const WindowPosition = union(enum) {
    default: void,
    /// Used by Desk Breaker to spawn a popup in the corner
    bottom_right: void,
};

pub const Options = struct {
    title: [:0]const u8 = &[0:0]u8{},
    pos: WindowPosition = .default,
    size: Size,
    resizeable: bool = false,
    /// SDL3: SDL_PROP_WINDOW_CREATE_FOCUSABLE_BOOLEAN defaults to true
    focusable: ?bool = null,
    borderless: bool = false,
    always_on_top: bool = false,
    /// Starts window with grabbed mouse focus
    mouse_grabbed: bool = false,
    icon: ?*sdl.SDL_Surface = null,
    /// If not set, default to primary monitor
    display: ?DisplayId = null,
    // NOTE(jae): 2025-12-27
    // Attempt to have the *audacity* on my own computer to get a
    // a window to pop up in the right-bottom corner of the screen with Linux/Wayland (and fail)
    // (Tried to use Wayland Popup Windows to do this)
    // parent: ?*Window = null,
};

pub const Size = union(enum) {
    /// For Applications: Take up as much screen as possible while accounting for taskbars (Windows/Linux),
    /// top menu bars / bottom application bar (Mac)
    maximized: void,
    /// For Games: Take up the entire screen (including taskbars, etc)
    windowed_fullscreen: void,
    /// Take up N divided of the screen
    /// ie. screen_width / 4, screen_height / 4
    windowed_divided_by: f32,
    pixels: Vector2us,

    /// For Games or Applications: Take up half of the screen
    pub const windowed_halfscreen: Size = .{ .windowed_divided_by = 2 };
};

internal: *sdl.SDL_Window,
size: Size,
properties: sdl.SDL_PropertiesID,

const InitWindowError = error{SdlFailed};

pub fn init(options: Options) InitWindowError!SdlWindow {
    const props = sdl.SDL_CreateProperties();
    if (props == 0) return error.SdlFailed;
    errdefer sdl.SDL_DestroyProperties(props);

    if (options.title.len > 0) if (!sdl.SDL_SetStringProperty(props, sdl.SDL_PROP_WINDOW_CREATE_TITLE_STRING, options.title)) return error.SdlFailed;
    if (options.resizeable) if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_RESIZABLE_BOOLEAN, true)) return error.SdlFailed;
    if (options.focusable) |f| if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_FOCUSABLE_BOOLEAN, f)) return error.SdlFailed;
    if (options.borderless) if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_BORDERLESS_BOOLEAN, true)) return error.SdlFailed;
    if (options.always_on_top) if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_ALWAYS_ON_TOP_BOOLEAN, true)) return error.SdlFailed;
    if (options.mouse_grabbed) if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_MOUSE_GRABBED_BOOLEAN, true)) return error.SdlFailed;
    if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true)) return error.SdlFailed;

    // NOTE(jae): 2025-12-27
    // Attempted to have the *audacity* on my own computer to get a
    // a window to pop up in the right-bottom corner of the screen with Linux/Wayland (and fail)
    // (Tried to use Wayland Popup Windows to do this)
    // if (options.parent) |parent| {
    //     if (!sdl.SDL_SetPointerProperty(props, sdl.SDL_PROP_WINDOW_CREATE_PARENT_POINTER, parent.window)) return error.SdlFailed;
    //     if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_CONSTRAIN_POPUP_BOOLEAN, false)) return error.SdlFailed;
    //     if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_TOOLTIP_BOOLEAN, true)) return error.SdlFailed;
    // }

    const display_id: DisplayId = if (options.display) |display_id| display_id else try getPrimaryDisplayId();

    // NOTE(jae): 2026-07-08
    // Used to add pixel density to this value as well for MacOS retina support
    // but it makes the window larger than expected/wanted.
    const window_display_scale: f32 = display_scale: {
        if (try isWaylandAndScaleToDisplayIsOff(null)) {
            const display_mode = @as(?*const sdl.SDL_DisplayMode, sdl.SDL_GetDesktopDisplayMode(display_id.toSdl())) orelse return error.SdlFailed;
            if (display_mode.pixel_density == 0.0) return error.SdlFailed;
            break :display_scale display_mode.pixel_density;
        }
        const content_scale = sdl.SDL_GetDisplayContentScale(display_id.toSdl());
        if (content_scale == 0.0) return error.SdlFailed;
        break :display_scale content_scale;
        // NOTE(jae): 2026-11-29
        // Adding pixel_density to part of the computation breaks the logic for MacOS
        // const display_mode = @as(?*const sdl.SDL_DisplayMode, sdl.SDL_GetDesktopDisplayMode(display_id.toSdl())) orelse return error.SdlFailed;
        // if (display_mode.pixel_density == 0.0) return error.SdlFailed;
    };
    const window_size = try computeInitialWindowSizeFromOption(display_id, window_display_scale, options.size);
    if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, window_size.x)) return error.SdlFailed;
    if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, window_size.y)) return error.SdlFailed;

    // Handle window flicker
    //
    // However, SDL might need to recreate your window at that point, which may cause the window to appear briefly, and then
    // flicker as it is recreated. The correct approach to this is to create the window with the
    // SDL_PROP_WINDOW_CREATE_HIDDEN_BOOLEAN property set to true, then create the renderer, then show the window with SDL_ShowWindow().
    //
    // From docs: https://wiki.libsdl.org/SDL3/SDL_CreateWindowWithProperties
    if (!sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_WINDOW_CREATE_HIDDEN_BOOLEAN, true)) return error.SdlFailed;

    switch (AppMemory.global_instance.platform.video_driver) {
        .wayland => {
            // NOTE(jae): 2026-11-15
            // Wayland can't position windows.
            //
            // const window_position = try computeDisplayBoundsFromSize(display_id, options.size);
            // if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_X_NUMBER, window_position.x)) return error.SdlFailed;
            // if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_Y_NUMBER, window_position.y)) return error.SdlFailed;
        },
        .x11, .other => {
            const display_pos_and_size = try computeDisplayBoundsFromSize(display_id, options.size);
            const window_position: Vector2i = posblk: {
                switch (options.pos) {
                    .default => {
                        // NOTE(jae): 2026-11-15
                        // If you leave SDL_PROP_WINDOW_CREATE_X_NUMBER / SDL_PROP_WINDOW_CREATE_Y_NUMBER unset on Linux for X11/XWayland,
                        // it'll spawn the window underneath the mouse cursor, not on the primary monitor.

                        // Set to center of display
                        break :posblk Vector2i{
                            .x = display_pos_and_size.x + (display_pos_and_size.w / 2) - @divFloor(window_size.x, 2),
                            .y = display_pos_and_size.y + (display_pos_and_size.h / 2) - @divFloor(window_size.y, 2),
                        };
                    },
                    .bottom_right => {
                        break :posblk Vector2i{
                            .x = display_pos_and_size.x + display_pos_and_size.w - window_size.x,
                            .y = display_pos_and_size.y + display_pos_and_size.h - window_size.y,
                        };
                    },
                }
            };
            if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_X_NUMBER, window_position.x)) return error.SdlFailed;
            if (!sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_WINDOW_CREATE_Y_NUMBER, window_position.y)) return error.SdlFailed;
        },
    }

    const window = sdl.SDL_CreateWindowWithProperties(props) orelse
        return error.SdlFailed;

    // NOTE(jae): 2026-10-10
    // Was debugging Wayland being terrible. Requested a window with a specific size and got one that doesn't match.
    {
        var got_window_w: c_int = undefined;
        var got_window_h: c_int = undefined;
        if (sdl.SDL_GetWindowSize(window, &got_window_w, &got_window_h)) {
            if (window_size.x != got_window_w and window_size.y != got_window_h) {
                log.warn("requested window: {}x{} but got {}x{}", .{ window_size.x, window_size.y, got_window_w, got_window_h });
            }
        }
    }

    if (!builtin.target.abi.isAndroid()) {
        switch (builtin.target.os.tag) {
            .windows, .linux, .macos => {
                if (options.icon) |icon| {
                    if (!sdl.SDL_SetWindowIcon(window, icon))
                        return error.SdlFailed;
                }
            },
            // Definitely do nothing
            .freestanding, .emscripten, .other => {},
            // Assume other platforms aren't supported by default
            else => {},
        }
    }

    const r: SdlWindow = .{
        .internal = window,
        .size = options.size,
        .properties = props,
    };
    return r;
}

pub fn deinit(window: *SdlWindow) void {
    sdl.SDL_DestroyWindow(window.internal);
    sdl.SDL_DestroyProperties(window.properties);
    window.* = undefined;
}

pub const WindowRect = struct {
    x: i32,
    y: i32,
    w: u31,
    h: u31,

    fn fromSdl(rect: sdl.SDL_Rect) WindowRect {
        return .{
            .x = @intCast(rect.x),
            .y = @intCast(rect.y),
            .w = @intCast(rect.w),
            .h = @intCast(rect.h),
        };
    }
};

fn computeDisplayBoundsFromSize(display_id: DisplayId, window_size_option: Size) error{SdlFailed}!WindowRect {
    return switch (window_size_option) {
        // Measure entire screen if we're fullscreen or scaling down by N
        .windowed_fullscreen,
        .windowed_divided_by,
        .pixels,
        => try getDisplayBounds(display_id),
        // Take into account taskbars, etc
        .maximized => try getDisplayUsableBounds(display_id),
    };
}

fn computeInitialWindowSizeFromOption(display_id: DisplayId, display_scale: f32, window_size_option: Size) error{SdlFailed}!Vector2i {
    switch (window_size_option) {
        .maximized, .windowed_fullscreen => {
            const display_pos_and_size = try computeDisplayBoundsFromSize(display_id, window_size_option);
            return .{
                .x = display_pos_and_size.w,
                .y = display_pos_and_size.h,
            };
        },
        .pixels => |size| {
            return .{
                .x = @intFromFloat(@floor(@as(f32, @floatFromInt(size.x)) * display_scale)),
                .y = @intFromFloat(@floor(@as(f32, @floatFromInt(size.y)) * display_scale)),
            };
        },
        .windowed_divided_by => |divide_by_scale| {
            const display_pos_and_size = try computeDisplayBoundsFromSize(display_id, window_size_option);
            return .{
                .x = @intFromFloat(@floor((@as(f32, @floatFromInt(display_pos_and_size.w)) * display_scale) / divide_by_scale)),
                .y = @intFromFloat(@floor((@as(f32, @floatFromInt(display_pos_and_size.h)) * display_scale) / divide_by_scale)),
            };
        },
        // TODO: Scale a window
        //
        // .windowed_scale => |ws| {
        //     var rect: sdl.SDL_Rect = undefined;
        //     if (!sdl.SDL_GetDisplayBounds(display_id, &rect)) return error.SdlFailed;
        //     if (rect.x != 0 or rect.y != 0) {
        //         window_pos = .{
        //             .x = @intCast(rect.x),
        //             .y = @intCast(rect.y),
        //         };
        //     }
        //     var new_window_size: Vector2us = .{
        //         .x = @intCast(@divFloor(rect.w, ws.reduced_by_multiplier)),
        //         .y = @intCast(@divFloor(rect.h, ws.reduced_by_multiplier)),
        //     };
        //     _ = &new_window_size;
        //     const undo_original_aspect_ratio: f32 = @as(f32, @floatFromInt(rect.h)) / @as(f32, @floatFromInt(rect.w));
        //     const new_aspect_ratio: f32 = (4 / 3);
        //     new_window_size.x = @intCast(new_window_size.x * undo_original_aspect_ratio * new_aspect_ratio);
        //     new_window_size.y = @intCast(new_window_size.y * undo_original_aspect_ratio * new_aspect_ratio);
        //     // new_window_size.x = @intCast(@as(f32, @floatFromInt(new_window_size.y)) * @as(f32, 4 / 3));
        //     // new_window_size.y = @intCast(@as(f32, @floatFromInt(new_window_size.x)) * @as(f32, 4 / 3));
        //     window_size = new_window_size;
        // },
    }
}

/// If the current video driver is:
/// - wayland
/// - SDL_HINT_VIDEO_WAYLAND_SCALE_TO_DISPLAY=1
///     - ...and that initialized as expected
inline fn isWaylandAndScaleToDisplayIsOff(window: ?*const SdlWindow) error{SdlFailed}!bool {
    return switch (builtin.target.os.tag) {
        .linux, .freebsd, .netbsd => {
            if (AppMemory.global_instance.platform.video_driver != .wayland) {
                return false;
            }
            const wayland_scale_to_display = sdl.SDL_GetHintBoolean(sdl.SDL_HINT_VIDEO_WAYLAND_SCALE_TO_DISPLAY, false);
            if (wayland_scale_to_display) {
                const display_id: DisplayId = if (window) |w| try w.getDisplayId() else try getPrimaryDisplayId();
                // NOTE(jae): 2026-10-10
                // SDL_GetDisplayContentScale() != 1 if wayland_scale_to_display is true and didn't fail when initializing.
                // ie. Check if 'video->scale_to_display_enabled' stayed true 'sdl3/src/video/wayland/SDL_waylandvideo.c'
                if (sdl.SDL_GetDisplayContentScale(display_id.toSdl()) != 1) {
                    // If enabled hinting *AND* it worked when initializing
                    return false;
                }
            }
            // Default behaviour of Wayland if 'SDL_HINT_VIDEO_WAYLAND_SCALE_TO_DISPLAY' isn't set.
            return true;
        },
        // These operating systems definitely don't support it, so avoid the logic
        .psp, .windows, .macos, .ios, .tvos, .wasi, .freestanding => return false,
        // For now, only do Wayland check for known supporters of Wayland above
        else => return false,
    };
}

/// This is a combination of the window pixel density and the display content scale, and is the expected scale for displaying content in this window.
/// For example, if a 3840x2160 window had a display scale of 2.0, the user expects the content to take twice as many pixels and be the same physical size as if it
/// were being displayed in a 1920x1080 window with a display scale of 1.0.
///
/// Conceptually this value corresponds to the scale display setting, and is updated when that setting is changed,
/// or the window moves to a display with a different scale setting.
pub fn getDisplayScale(window: *const SdlWindow) error{SdlFailed}!f32 {
    if (try isWaylandAndScaleToDisplayIsOff(window)) {
        // This is default Wayland behaviour
        return 1;
    }
    // NOTE(jae): 2026-11-29
    // SDL_GetWindowDisplayScale = pixel_density (Wayland+Mac) * content_scale (Windows+X11);
    // See: https://wiki.libsdl.org/SDL3/README-highdpi
    const window_display_scale = sdl.SDL_GetWindowDisplayScale(window.internal);
    if (window_display_scale == 0.0) return error.SdlFailed;
    return window_display_scale;
}

/// Call SDL_GetDisplayForWindow
pub inline fn getDisplayId(window: *const SdlWindow) error{SdlFailed}!DisplayId {
    return try DisplayId.fromSdl(sdl.SDL_GetDisplayForWindow(window.internal));
}

/// Call SDL_GetPrimaryDisplay
inline fn getPrimaryDisplayId() error{SdlFailed}!DisplayId {
    return try DisplayId.fromSdl(sdl.SDL_GetPrimaryDisplay());
}

/// Call SDL_GetDisplayBounds
fn getDisplayBounds(display_id: DisplayId) error{SdlFailed}!WindowRect {
    var display_pos_and_size: sdl.SDL_Rect = undefined;
    if (!sdl.SDL_GetDisplayBounds(display_id.toSdl(), &display_pos_and_size)) return error.SdlFailed;
    return WindowRect.fromSdl(display_pos_and_size);
}

/// This is the same area as SDL_GetDisplayBounds() reports, but with portions reserved by the system removed.
/// For example, on Apple's macOS, this subtracts the area occupied by the menu bar and dock.
///
/// Setting a window to be fullscreen generally bypasses these unusable areas, so these are good guidelines for the maximum space
/// available to a non-fullscreen window.
fn getDisplayUsableBounds(display_id: DisplayId) error{SdlFailed}!WindowRect {
    var display_pos_and_size: sdl.SDL_Rect = undefined;
    if (!sdl.SDL_GetDisplayUsableBounds(display_id.toSdl(), &display_pos_and_size)) return error.SdlFailed;
    return WindowRect.fromSdl(display_pos_and_size);
}

const SdlWindow = @This();
