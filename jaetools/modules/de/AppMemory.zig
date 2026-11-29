const Options = @import("RootOptions.zig").current;
const App = Options.application_type;
const CLibraryAllocator = @import("CLibraryAllocator.zig");
const Platform = @import("de.zig").Platform;

/// The user-code application struct, can be anything
app: App,
/// Change the default C allocator for C-libraries
global_c_allocator: CLibraryAllocator,
/// Platform-specific storage
platform: Platform,

pub var global_instance: AppMemory = undefined;

const AppMemory = @This();
