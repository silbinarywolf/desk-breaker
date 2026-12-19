const Options = @import("RootOptions.zig").current;
const App = Options.application_type;
const CLibraryAllocator = @import("CLibraryAllocator.zig");
const Platform = @import("de.zig").Platform;
const Startup = @import("Startup.zig");

/// The user-code application struct, can be anything
app: App,
/// Initial main() startup information
startup: Startup,
/// Change the default C allocator for C-libraries
global_c_allocator: CLibraryAllocator,
/// Platform-specific storage
platform: Platform,

/// Store backing memory in globals/stack by default
/// We may need/want to change this for embedded devices like the Playdate.
var global_instance_data: AppMemory = .{
    .app = undefined,
    .startup = undefined,
    .global_c_allocator = undefined,
    .platform = .uninitialized,
};

pub const global_instance: *AppMemory = &global_instance_data;

const AppMemory = @This();
