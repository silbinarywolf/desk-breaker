///! My own customized version of Zig std.process.Init
const std = @import("std");
const RootOptions = @import("RootOptions.zig");
const process = std.process;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Platform = @import("de.zig").Platform;
const builtin = @import("builtin");

/// Environment variables.
environ: process.Environ,
/// Command line arguments.
args: process.Args,
/// A default-selected general purpose allocator for temporary heap
/// allocations. Debug mode will set up leak checking if possible.
/// Threadsafe.
gpa: Allocator,
/// An appropriate default Io implementation based on the target
/// configuration. Debug mode will set up leak checking if possible.
io: Io,
/// Direct-access to the platform
platform: *Platform,

const empty_minimal: process.Init.Minimal = .{
    .args = .{ .vector = &[0][*:0]const u8{} },
    .environ = .empty,
};

const is_wasm = builtin.target.cpu.arch.isWasm();
const use_safe_allocator = !is_wasm and switch (builtin.mode) {
    .debug, .safe => true,
    .fast, .small => !builtin.link_libc and builtin.single_threaded, // Also not ideal.
};
var safe_allocator: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});

const use_custom_io = if (builtin.target.abi.isAndroid())
    false
else switch (builtin.target.os.tag) {
    .psp, .freestanding => true,
    .emscripten => false,
    else => false,
};

var threaded: if (use_custom_io) void else Io.Threaded = if (use_custom_io) {} else undefined;

pub inline fn initNoArg(s: *Startup) void {
    return s.init(.{
        .args = .{ .vector = &[0][*:0]const u8{} },
        .environ = .empty,
    });
}

pub fn init(s: *Startup, minimal: process.Init.Minimal) void {
    const gpa = if (use_safe_allocator)
        safe_allocator.allocator()
    else if (builtin.link_libc)
        std.heap.c_allocator
    else if (is_wasm)
        std.heap.wasm_allocator
    else if (!builtin.single_threaded)
        std.heap.smp_allocator
    else
        comptime unreachable;

    errdefer if (use_safe_allocator) {
        _ = safe_allocator.deinit(); // Leaks do not affect return code.
    };

    // NOTE(jae): 2026-06-29
    // Don't bother for this
    //
    // const arena_backing_allocator = if (builtin.cpu.arch.isWasm()) gpa else std.heap.page_allocator;
    // var arena_allocator = std.heap.ArenaAllocator.init(arena_backing_allocator);
    // errdefer arena_allocator.deinit();

    if (!use_custom_io) threaded = .init(gpa, .{
        .argv0 = .init(minimal.args),
        .environ = minimal.environ,
    });
    errdefer if (!use_custom_io) threaded.deinit();

    s.* = .{
        .args = minimal.args,
        .environ = minimal.environ,
        .gpa = gpa,
        .io = if (use_custom_io) Io.failing else threaded.io(),
        // Initialize later in lifecycle
        .platform = undefined,
    };
}

pub fn deinit(_: *Startup) void {
    if (!use_custom_io) threaded.deinit();
    if (use_safe_allocator) {
        switch (builtin.mode) {
            .debug, .safe => {
                const log_memory_leaks = !RootOptions.current.dev_tools.disable_memory_leak_detection;
                const number_of_memory_leaks = safe_allocator.deinitLog(log_memory_leaks);
                if (number_of_memory_leaks > 0) {
                    std.log.debug("total memory leaks: {}", .{number_of_memory_leaks});
                }
            },
            .fast, .small => {},
        }
    }
}

const Startup = @This();
