const std = @import("std");
const builtin = @import("builtin");
const RootOptions = @import("RootOptions.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const ArrayList = std.ArrayList;
const StaticRingBuffer = @import("static_ring_buffer.zig").StaticRingBuffer;
const assert = std.debug.assert;
const imgui = @import("imgui");

var default_profiler: if (enabled) ?*Profiler else void = if (enabled) null else void;

/// Internal use.
const enabled: bool = RootOptions.current.dev_tools.enable_profiling == true;

has_init: bool,
gpa: Allocator,
io: Io,
zones: ArrayList(Zone),
function_stack: ArrayList(FunctionStack),

/// Initialize the profiler if 'enable_profiling = true' is set in main.zig
pub fn initIfComptimeEnabled(gpa: Allocator, io: Io) Allocator.Error!void {
    if (comptime !enabled) return;
    if (default_profiler != null) @panic("Profiler already initialized");

    const p = try gpa.create(Profiler);
    p.* = try .initInner(gpa, io);
    default_profiler = p;
}

fn initInner(gpa: Allocator, io: Io) Allocator.Error!Profiler {
    return .{
        .has_init = true,
        .gpa = gpa,
        .io = io,
        .zones = try .initCapacity(gpa, 2),
        .function_stack = try .initCapacity(gpa, 2),
    };
}

pub fn deinit() void {
    if (comptime !enabled) return;
    if (default_profiler == null) @panic("Profiler not initialized");

    var p = default_profiler orelse @panic("Profiler not initialized");
    const gpa = p.gpa;
    p.zones.deinit(gpa);
    p.function_stack.deinit(gpa);
    p.* = undefined;
    gpa.destroy(p);
}

pub inline fn startZone(comptime options: Zone.Options) ZoneIndex {
    if (!enabled) return .invalid;
    const p = default_profiler orelse @panic("Profiler not initialized");
    return startInner(p, options) catch |err| switch (err) {
        error.OutOfMemory => @panic("Profiler OOM"),
    };
}

pub fn startInner(p: *Profiler, options: Zone.Options) Allocator.Error!ZoneIndex {
    const io = p.io;
    const gpa = p.gpa;
    const zone_id: ZoneId = .{
        .file_id = @intFromPtr(options.src.file.ptr),
        .line = options.src.line,
        .column = options.src.column,
    };
    const zone_index: ZoneIndex = zone: {
        // Find existing zone
        for (p.zones.items, 0..) |*zone, i| {
            if (std.meta.eql(zone.id, zone_id)) {
                break :zone @fromBackingInt(@intCast(i));
            }
        }
        // Add new zone
        try p.zones.append(gpa, .{
            // Updated below
            .start_time = undefined,
            // Initial setup
            .sample = @splat(.zero),
            .prev_sample_index = 0,
            .sample_index = 0,
            // Setup once and not touched
            .name = options.name,
            .func_name = options.src.fn_name,
            .id = .{
                .file_id = @intFromPtr(options.src.file.ptr),
                .line = options.src.line,
                .column = options.src.column,
            },
        });
        break :zone @fromBackingInt(@intCast(p.zones.items.len - 1));
    };

    // Get current function stack / context and bump ref counter
    {
        const stack: *FunctionStack = stack: {
            // If we have a function stack and it matches this function
            if (p.function_stack.lastPtr()) |last_stack| {
                if (last_stack.func_name.ptr == options.src.fn_name.ptr) {
                    // If within same function context, get it
                    break :stack last_stack;
                }
            }
            try p.function_stack.append(gpa, .{ .func_name = options.src.fn_name, .ref_counter = 0 });
            break :stack &p.function_stack.items[p.function_stack.items.len - 1];
        };
        stack.ref_counter += 1;
    }

    const zone = &p.zones.items[@backingInt(zone_index)];
    zone.start_time = .now(io, .awake);
    return zone_index;
}

inline fn endZone(zone_index: ZoneIndex) void {
    if (!enabled) return;
    const p = default_profiler orelse @panic("Profiler not initialized. Possible memory corruption?");
    return p.endZoneInner(zone_index);
}

fn endZoneInner(p: *Profiler, zone_index: ZoneIndex) void {
    const io = p.io;
    const zone = &p.zones.items[@backingInt(zone_index)];

    if (p.function_stack.lastPtr()) |stack| {
        stack.ref_counter -= 1;
        if (stack.ref_counter == 0) {
            _ = p.function_stack.pop();
        }
    }

    // Change sample slot and reset
    {
        const sample = zone.currentSample();
        if (sample.number_of_duration_averages >= 30) {
            zone.prev_sample_index = zone.sample_index;
            zone.sample_index = (zone.sample_index + 1) % 2;
            const next_sample = zone.currentSamplePtr();
            next_sample.* = .zero;
        }
    }

    // https://stackoverflow.com/a/22999488
    // double addToAverage(double average, int size, double value)
    // return (size * average + value) / (size + 1);
    const sample = zone.currentSamplePtr();
    const current_average = sample.average_duration.nanoseconds;
    const new_value = zone.start_time.untilNow(io, .awake).nanoseconds;
    const average_duration_ns = current_average + @divCeil(new_value - current_average, sample.number_of_duration_averages + 1);
    sample.number_of_duration_averages += 1;
    sample.average_duration.nanoseconds = average_duration_ns;
}

/// Compile-time application options
pub const ProfilerOptions = struct {
    enable_profiling: bool,

    pub const enabled: ProfilerOptions = .{
        .enable_profiling = true,
    };

    pub const disabled: ProfilerOptions = .{
        .enable_profiling = false,
    };
};

const Sample = struct {
    /// updated on Zone.end()
    number_of_duration_averages: u64,
    /// updated on Zone.end()
    average_duration: Io.Duration,

    pub const zero: Sample = .{
        .number_of_duration_averages = 0,
        .average_duration = .zero,
    };
};

const ZoneId = struct {
    file_id: u64,
    line: u32,
    column: u32,

    pub inline fn eql(zone_id: ZoneId, other_zone_id: ZoneId) bool {
        return std.meta.eql(zone_id, other_zone_id);
    }
};

/// ZoneIndex is a temporary handle to a Zone so that growing the backing array
/// doesn't invalidate our pointer to it.
const ZoneIndex = enum(u32) {
    invalid = std.math.maxInt(u32),
    _,

    pub const end = endZone;
};

pub const FunctionStack = struct {
    func_name: [:0]const u8,
    /// current references to this function
    ref_counter: u32,
};

pub const Zone = struct {
    start_time: Io.Timestamp,

    // samples
    sample: [2]Sample,
    sample_index: u8,
    prev_sample_index: u8,

    /// name is setup once
    name: [:0]const u8,
    func_name: [:0]const u8,
    id: ZoneId,

    pub const Options = struct {
        name: [:0]const u8,
        /// Use @src
        src: std.builtin.SourceLocation,
    };

    fn timeSortCompare(context: void, left_zone: Zone, right_zone: Zone) bool {
        _ = context;
        const left = left_zone.currentSample();
        const right = right_zone.currentSample();
        return left.average_duration < right.average_duration.nanoseconds;
    }

    pub const start = startZone;

    inline fn currentSample(zone: Zone) Sample {
        return zone.sample[zone.sample_index];
    }

    inline fn currentSamplePtr(zone: *Zone) *Sample {
        return &zone.sample[zone.sample_index];
    }
};

/// Draw profiling information with ImGui
pub fn draw() !void {
    if (comptime !enabled) return;
    const p: *Profiler = default_profiler orelse return;
    assert(imgui.igGetCurrentContext() != null);

    imgui.igPushFont(null, 24);
    defer imgui.igPopFont();

    imgui.igSetNextWindowSize(.{ .x = 0, .y = 300 }, imgui.ImGuiCond_FirstUseEver);
    if (!imgui.igBegin("Profiler", null, imgui.ImGuiWindowFlags_None | imgui.ImGuiWindowFlags_AlwaysAutoResize)) {
        // If window is not maximized, exit early
        return imgui.igEnd();
    }
    defer imgui.igEnd();

    if (imgui.igBeginTable("Profiler", 3, imgui.ImGuiTableFlags_Sortable, .{}, 480)) {
        defer imgui.igEndTable();

        imgui.igTableSetupColumn("Name", imgui.ImGuiTableColumnFlags_WidthFixed, 300, 0);
        imgui.igTableSetupColumn("Function", imgui.ImGuiTableColumnFlags_WidthStretch, 0.0, 0);
        imgui.igTableSetupColumn("Timing", imgui.ImGuiTableColumnFlags_WidthStretch | imgui.ImGuiTableColumnFlags_PreferSortDescending, 0.0, @backingInt(ImguiTableSort.ColumnId.timing));
        imgui.igTableHeadersRow();
        if (imgui.igTableGetSortSpecs()) |sort_specs_data| {
            const sort_specs = sort_specs_data.*.Specs[0..@intCast(sort_specs_data.*.SpecsCount)];
            const table_sort: ImguiTableSort = .{
                .sort_specs = sort_specs,
            };
            std.mem.sort(Zone, p.zones.items, table_sort, ImguiTableSort.lessThan);
        }

        var buf: [1024]u8 = undefined;
        for (p.zones.items) |zone| {
            imgui.igTableNextRow(imgui.ImGuiTableRowFlags_None, 0);
            if (imgui.igTableSetColumnIndex(0)) {
                imgui.igText(zone.name);
            }
            if (imgui.igTableSetColumnIndex(1)) {
                imgui.igText(zone.func_name);
            }
            if (imgui.igTableSetColumnIndex(2)) {
                var w = Io.Writer.fixed(&buf);
                try w.print("{f}", .{zone.currentSample().average_duration});
                imgui.igText(try toCString(w));
                // var w = Io.Writer.fixed(&buf);
                // try w.print("{f}", .{zone.sample[zone.prev_sample_index].average_duration});
                // imgui.igText(try toCString(w));
            }
        }
    }
}

pub const ImguiTableSort = struct {
    sort_specs: []const imgui.ImGuiTableColumnSortSpecs,

    pub const ColumnId = enum(imgui.ImGuiID) {
        unknown = 0,
        timing = 1,
    };

    fn lessThan(context: ImguiTableSort, left_zone: Zone, right_zone: Zone) bool {
        const left = left_zone.currentSample();
        const right = right_zone.currentSample();
        for (context.sort_specs) |sort_spec| {
            const delta: i96 = blk: {
                const column_id: ColumnId = @fromBackingInt(sort_spec.ColumnUserID);
                break :blk switch (column_id) {
                    // skip unhandled
                    .unknown => continue,
                    .timing => break :blk left.average_duration.nanoseconds - right.average_duration.nanoseconds,
                };
            };
            if (delta > 0)
                return if (sort_spec.SortDirection == imgui.ImGuiSortDirection_Ascending) false else true;
            if (delta < 0)
                return if (sort_spec.SortDirection == imgui.ImGuiSortDirection_Ascending) true else false;
        }

        // Default to largest / smallest
        return left.average_duration.nanoseconds > right.average_duration.nanoseconds;
    }
};

fn toCString(writer: Io.Writer) Io.Writer.Error![*:0]u8 {
    var w = writer;
    try w.writeByte(0);
    const b = w.buffered();
    return std.mem.span(@as([*:0]u8, @ptrCast(b)));
}

const Profiler = @This();
