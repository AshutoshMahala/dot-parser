//! Incremental matching of exact UTF-8 tag names. Only enum reads instantiate
//! the tag table. No caller storage or per-input tag list.
const std = @import("std");

pub const Strategy = enum { direct, sorted };

pub fn Matcher(comptime T: type, comptime strategy: Strategy) type {
    const fields = @typeInfo(T).@"enum";
    const count = fields.field_names.len;
    comptime {
        @setEvalBranchQuota(50_000 + 4096 * count);
        if (count == 0 or fields.mode != .exhaustive)
            @compileError("typed IR reads require a nonempty exhaustive enum");
        for (fields.field_names) |name| {
            if (name.len == 0 or !std.unicode.utf8ValidateSlice(name))
                @compileError("typed IR reads require nonempty UTF-8 enum names");
        }
    }
    return if (strategy == .direct) Direct(T) else Sorted(T);
}

fn Direct(comptime T: type) type {
    const names = @typeInfo(T).@"enum".field_names;
    const Mask = @Int(.unsigned, names.len);
    return struct {
        candidates: Mask = std.math.maxInt(Mask),
        depth: u32 = 0,

        pub fn feed(self: *@This(), byte: u8) bool {
            var next: Mask = 0;
            inline for (names, 0..) |name, i| {
                if (self.depth < name.len and name[self.depth] == byte)
                    next |= @as(Mask, 1) << i;
            }
            self.candidates &= next;
            self.depth += 1;
            return self.candidates != 0;
        }
        pub fn finish(self: @This()) ?T {
            inline for (names, 0..) |name, i| {
                if (self.depth == name.len and self.candidates & (@as(Mask, 1) << i) != 0)
                    return @field(T, name);
            }
            return null;
        }
    };
}

fn Sorted(comptime T: type) type {
    const names = @typeInfo(T).@"enum".field_names;
    const Entry = struct {
        name: []const u8,
        tag: T,

        fn less(_: void, a: @This(), b: @This()) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    };
    const table = comptime blk: {
        @setEvalBranchQuota(50_000 + 4096 * names.len);
        var entries: [names.len]Entry = undefined;
        for (names, 0..) |name, i| entries[i] = .{ .name = name, .tag = @field(T, name) };
        std.sort.heap(Entry, &entries, {}, Entry.less);
        break :blk entries;
    };
    return struct {
        lo: u32 = 0,
        hi: u32 = names.len,
        depth: u32 = 0,

        // All entries in [lo, hi) match the previous prefix. An exact
        // prefix ends before every longer spelling, even at byte zero.
        fn bound(self: @This(), byte: u8, comptime upper: bool) u32 {
            var lo = self.lo;
            var hi = self.hi;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                const name = table[mid].name;
                if (name.len <= self.depth or (if (upper) name[self.depth] <= byte else name[self.depth] < byte))
                    lo = mid + 1
                else
                    hi = mid;
            }
            return lo;
        }
        pub fn feed(self: *@This(), byte: u8) bool {
            if (self.hi - self.lo == 1) {
                const name = table[self.lo].name;
                if (self.depth >= name.len or name[self.depth] != byte) return false;
            } else {
                self.lo = self.bound(byte, false);
                if (self.lo == self.hi) return false;
                self.hi = self.bound(byte, true);
                if (self.lo == self.hi) return false;
            }
            self.depth += 1;
            return true;
        }
        pub fn finish(self: @This()) ?T {
            const first = table[self.lo];
            return if (first.name.len == self.depth) first.tag else null;
        }
    };
}
