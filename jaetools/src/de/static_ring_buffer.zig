pub fn StaticRingBuffer(comptime T: type, comptime Capacity: u32) type {
    return struct {
        buffer: [Capacity]T,
        head: u32,
        tail: u32,
        len: u32,

        pub const empty: Self = .{
            .buffer = undefined,
            .head = 0,
            .tail = 0,
            .len = 0,
        };

        /// Adds item to the ring buffer or overrides if we wrapped around
        ///
        /// Never invalidates element pointers.
        /// `appendWrapped` name chosen to align with Zig naming like `appendBounded`
        pub fn appendWrapped(self: *Self, item: T) void {
            self.buffer[self.head] = item;
            self.head = (self.head + 1) % Capacity;
            if (self.len < Capacity) {
                self.len += 1;
            } else {
                // Overwrite oldest entry
                self.tail = (self.tail + 1) % Capacity;
            }
        }

        pub inline fn pop(self: *Self) ?T {
            const ptr = self.lastPtr();
            self.tail = (self.tail + 1) % Capacity;
            self.len -= 1;
            const value = ptr.*;
            ptr.* = undefined;
            return value;
        }

        /// Returns the last element from the list, or `null` if the list is
        /// empty.
        /// Never invalidates element pointers.
        pub inline fn last(self: *const Self) ?T {
            if (self.len == 0) return null;
            if (self.len < Capacity) {
                return self.buffer[self.len - 1];
            }
            return self.buffer[self.tail];
        }

        /// Returns a pointer to the last element from the list, or `null` if
        /// the list is empty.
        /// The returned pointer may be invalidated by further operations to this list.
        pub fn lastPtr(self: *Self) ?*T {
            if (self.len == 0) return null;
            if (self.len < Capacity) {
                return &self.buffer[self.len - 1];
            }
            return &self.buffer[self.tail];
        }

        pub inline fn iterator(self: *Self) Iterator {
            return .{
                .data = self,
                .index = 0,
            };
        }

        pub const Iterator = struct {
            data: *Self,
            index: u32,

            pub inline fn next(it: *Iterator) ?T {
                const entry = it.nextPtr() orelse return null;
                return entry.*;
            }

            pub inline fn nextPtr(it: *Iterator) ?*T {
                const self = it.data;
                if (it.index >= self.len) return null;
                const v = &self.buffer[(self.tail + it.index) % Capacity];
                it.index += 1;
                return v;
            }
        };

        const Self = @This();
    };
}
