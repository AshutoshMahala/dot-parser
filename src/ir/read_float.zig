//! Decimal to binary32 or binary64 with fixed storage and integer rounding.
//! Inputs are logical DOT values bounded by the u32 source size. Only an
//! uncertain rounding interval needs the resumable exact midpoint comparison.
const std = @import("std");

pub const Failure = error{ InvalidValue, ValueOverflow, ValueUnderflow, EmptyValue };

// An entry is floor(10^q / 2^(floor(log2(10^q))-63)). Generate with exact
// integers and check the fixed point log approximation at compile time.
fn exponent(q: i32) i32 {
    return ((q * 217706) >> 16) - 63;
}
fn powers(comptime first: i32, comptime last: i32) [last - first + 1]u64 {
    @setEvalBranchQuota(500000);
    var result: [last - first + 1]u64 = undefined;
    var pow: comptime_int = 1;
    for (0..@abs(first) + 1) |mag| {
        for (.{ -1, 1 }) |sign| {
            const q = @as(i32, @intCast(mag)) * sign;
            if (q < first or q > last) continue;
            const e = exponent(q);
            const top: comptime_int = (if (q < 0) 1 else pow) << @max(-e, 0);
            const bottom: comptime_int = (if (q < 0) pow else 1) << @max(e, 0);
            const k = @divTrunc(top, bottom);
            if (k < 1 << 63 or k >= 1 << 64) @compileError("bad multiplier");
            result[@intCast(q - first)] = k;
        }
        pow *= 10;
    }
    return result;
}

const billion = 1_000_000_000;
const tens = [_]u32{ 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, billion };
const fives = blk: {
    var a: [14]u32 = undefined;
    a[0] = 1;
    for (1..a.len) |i| a[i] = a[i - 1] * 5;
    break :blk a;
};

fn length(n: u32) u16 {
    var k: u16 = 1;
    while (k < 9 and n >= tens[k]) : (k += 1) {}
    return k;
}

pub fn Decimal(comptime T: type) type {
    if (T != f32 and T != f64) @compileError("typed IR floating-point reads require f32 or f64");
    const Bits = @Int(.unsigned, @bitSizeOf(T));
    const frac = std.math.floatFractionalBits(T);
    const bias = if (T == f32) 127 else 1023;
    const inf: u64 = @as(Bits, @bitCast(std.math.inf(T)));
    const min10 = if (T == f32) -46 else -324;
    const max10 = if (T == f32) 38 else 308;
    const minq = min10 - 18;
    const table = comptime powers(minq, max10);
    // A midpoint is (2m+1)*2^e. Its decimal coefficient is below
    // 2^(frac+2)*5^(bias+frac) when e < 0, and below 2^(bias+1) otherwise.
    // Retain enough digits to compare with any midpoint, plus one flag
    // for a later nonzero digit that would break a tie.
    const cap = if (T == f32) 113 else 768;
    const chunks = (cap - 19 + 8) / 9;
    const Stage = enum { start, minus, int, dot_only, fraction, exp, exp_sign, power };
    return struct {
        const Self = @This();
        stage: Stage = .start,
        negative: bool = false,
        exp_negative: bool = false,
        exp: i64 = 0,
        point: i64 = 0,
        prefix: u64 = 0,
        n: u16 = 0,
        tail: [chunks]u32 = undefined, // most significant block first
        beyond: bool = false,
        extra: bool = false, // nonzero digit after the 19-digit prefix
        phase: enum { reading, multiply, normalize, compare } = .reading,
        lower: u64 = undefined,
        mid: [chunks + 3]u32 = undefined, // little-endian, base 10^9
        used: u16 = undefined,
        pos: u16 = undefined,
        factor: u32 = undefined,
        carry: u32 = undefined,
        remaining: i32 = undefined,
        order: i32 = undefined,

        // Initialize only the live fields. The first write to a limb
        // initializes it, including after the transition to exact rounding.
        pub inline fn init() Self {
            var d: Self = undefined;
            d.stage = .start;
            d.phase = .reading;
            d.negative = false;
            d.exp_negative = false;
            d.exp = 0;
            d.point = 0;
            d.prefix = 0;
            d.n = 0;
            d.beyond = false;
            d.extra = false;
            return d;
        }

        inline fn digit(self: *Self, d: u8, fraction: bool) void {
            if (self.n == 0 and d == 0) {
                if (fraction) self.point -= 1;
                return;
            }
            if (!fraction) self.point += 1;
            if (self.n < 19) {
                self.prefix = self.prefix * 10 + d;
            } else {
                if (d != 0) self.extra = true;
                if (self.n == cap) {
                    if (d != 0) self.beyond = true;
                    return;
                }
                const i = self.n - 19;
                const slot = &self.tail[i / 9];
                if (i % 9 == 0) slot.* = 0;
                slot.* = slot.* * 10 + d;
            }
            self.n += 1;
        }

        pub inline fn feed(self: *Self, c: u21) error{InvalidValue}!void {
            if (c >= '0' and c <= '9') {
                const d: u8 = @intCast(c - '0');
                switch (self.stage) {
                    .start, .minus, .int => {
                        self.stage = .int;
                        self.digit(d, false);
                    },
                    .dot_only, .fraction => {
                        self.stage = .fraction;
                        self.digit(d, true);
                    },
                    .exp, .exp_sign, .power => {
                        self.stage = .power;
                        // Larger than the largest possible shift from a u32 source.
                        if (self.exp < 1 << 34) self.exp = self.exp * 10 + d;
                    },
                }
                return;
            }
            switch (c) {
                '-' => switch (self.stage) {
                    .start => {
                        self.negative = true;
                        self.stage = .minus;
                    },
                    .exp => {
                        self.exp_negative = true;
                        self.stage = .exp_sign;
                    },
                    else => return error.InvalidValue,
                },
                '+' => if (self.stage == .exp) {
                    self.stage = .exp_sign;
                } else return error.InvalidValue,
                '.' => self.stage = switch (self.stage) {
                    .start, .minus => .dot_only,
                    .int => .fraction,
                    else => return error.InvalidValue,
                },
                'e', 'E' => self.stage = switch (self.stage) {
                    .int, .fraction => .exp,
                    else => return error.InvalidValue,
                },
                else => return error.InvalidValue,
            }
        }

        // Eight validated ASCII digits into a single integer. Merge adjacent
        // pairs in independent lanes, then combine their hundreds.
        inline fn eight(raw: *const [8]u8) u32 {
            const d = std.mem.readInt(u64, raw, .little) - 0x3030303030303030;
            const pairs = (d * 10 + (d >> 8)) & 0x00ff00ff00ff00ff;
            const groups = (pairs * 100 + (pairs >> 16)) & 0x0000ffff0000ffff;
            return @as(u32, @truncate(groups)) * 10000 + @as(u32, @intCast(groups >> 32));
        }

        // Each 9-digit run fits exactly in one base-10^9 limb. Partial
        // groups and the final digits are handled by the scalar reader.
        inline fn limbs(self: *Self, bytes: []const u8) usize {
            const n = @min(bytes.len, cap - self.n) / 9;
            const slot = (self.n - 19) / 9;
            var j: usize = 0;
            var any: u32 = 0;
            while (j < n) : (j += 1) {
                const raw = bytes[j * 9 ..][0..9];
                const V = @Vector(8, u8);
                const first = @as(V, raw[0..8].*) -% @as(V, @splat('0'));
                const last = raw[8] -% '0';
                if (@reduce(.Max, first) > 9 or last > 9) break;
                const value = eight(raw[0..8]) * 10 + last;
                self.tail[slot + j] = value;
                any |= value;
            }
            const consumed: u16 = @intCast(j * 9);
            self.extra = self.extra or any != 0;
            self.n += consumed;
            if (self.stage == .int) self.point += consumed;
            return consumed;
        }

        // Validate and combine the sticky bit in the same pass. A block
        // containing a delimiter is left for scalar processing.
        inline fn tailRun(self: *Self, bytes: []const u8) usize {
            const V = @Vector(16, u8);
            var any: u8 = 0;
            var i: usize = 0;
            while (bytes.len - i >= 32) : (i += 32) {
                const a = @as(V, bytes[i..][0..16].*) -% @as(V, @splat('0'));
                const b = @as(V, bytes[i + 16 ..][0..16].*) -% @as(V, @splat('0'));
                const largest = @reduce(.Max, @max(a, b));
                if (largest > 9) break;
                any |= largest;
            }
            if (any != 0) {
                self.extra = true;
                self.beyond = true;
            }
            if (self.stage == .int) self.point += @intCast(i);
            return i;
        }

        inline fn signed(self: *const Self, magnitude: u64) T {
            return withSign(self.negative, magnitude);
        }
        inline fn withSign(negative: bool, magnitude: u64) T {
            const abs: Bits = @intCast(magnitude);
            const sign: Bits = if (negative) @as(Bits, 1) << (@bitSizeOf(T) - 1) else 0;
            return @bitCast(abs | sign);
        }
        inline fn answer(self: *const Self, bits: u64) Failure!T {
            if (bits == 0) return error.ValueUnderflow;
            if (bits >= inf) return error.ValueOverflow;
            return self.signed(bits);
        }

        // The top half of a normalized product contains at least 62 useful
        // bits. For <=19 digits there is no input tail. Truncating both the
        // table entry and low product loses <2 high-word units, or <4 after
        // the final left shift. Leave uncertain midpoints to exact rounding.
        inline fn simple(prefix: u64, negative: bool, q: i32) ?T {
            if (q < minq or q > max10) return null;
            const shift = @clz(prefix);
            const f = prefix << @as(u6, @intCast(shift));
            const k = table[@intCast(q - minq)];
            const high: u64 = @intCast((@as(u128, f) * k) >> 64);
            const adjust: u1 = @intCast((high >> 63) ^ 1);
            const biased = exponent(q) + 127 + bias - @as(i32, shift) - adjust;
            if (biased < 1 or biased > 2 * bias - 1) return null;
            const normalized = high << adjust;
            const half = @as(u64, 1) << (62 - frac);
            // Distance *to* the next rounding midpoint, modulo one ULP.
            // Also reject a distance of zero so ties use the original rule.
            if (((half -% normalized) & (2 * half - 1)) < 4) return null;
            return withSign(negative, (@as(u64, @intCast(biased - 1)) << frac) + (((normalized >> (62 - frac)) + 1) >> 1));
        }

        // Deal with short contiguous decimals before entering the streaming
        // machine. Any ambiguity falls back to that same machine.
        pub inline fn short(text: []const u8) ?T {
            if (text.len == 0 or text.len > 24) return null;
            const neg = text[0] == '-';
            const first: usize = @intFromBool(neg);
            var i = first;
            // Speculatively accumulate. More than 19 digits discard the
            // entire attempt before any possibly wrapped value is used.
            var n: u64 = 0;
            while (i < text.len) : (i += 1) {
                const d = text[i] -% '0';
                if (d > 9) break;
                n = n *% 10 +% d;
            }
            var count = i - first;
            var q: i32 = 0;
            if (i < text.len and text[i] == '.') {
                i += 1;
                const begin = i;
                while (i < text.len) : (i += 1) {
                    const d = text[i] -% '0';
                    if (d > 9) break;
                    n = n *% 10 +% d;
                }
                count += i - begin;
                q = -@as(i32, @intCast(i - begin));
            }
            if (count == 0 or count > 19) return null;
            if (i < text.len) {
                if ((text[i] | 0x20) != 'e') return null;
                i += 1;
                const minus = i < text.len and text[i] == '-';
                if (minus or (i < text.len and text[i] == '+')) i += 1;
                if (i == text.len or text.len - i > 3) return null;
                var p: i32 = 0;
                for (text[i..]) |b| {
                    const d = b -% '0';
                    if (d > 9) return null;
                    p = p * 10 + d;
                }
                q += if (minus) -p else p;
            }
            if (n == 0) return withSign(neg, 0);
            return simple(n, neg, q);
        }

        // Round a nonzero exact integer times a power of two. Pack using
        // addition so rounding a carry also advances the biased exponent.
        inline fn round(product: u128, e: i32) u64 {
            const top: i32 = 127 - @as(i32, @intCast(@clz(product)));
            const normal = top + e;
            if (normal > bias) return inf;
            if (normal < -bias - frac) return 0;
            const bin = @max(1 - bias, normal);
            if (bin - frac - e == 128) return @intFromBool(product > (@as(u128, 1) << 127));
            const shift: u7 = @intCast(bin - frac - e); // top >= 63, hence shift >= 11
            const m: u64 = @intCast(product >> shift);
            const half = @as(u128, 1) << (shift - 1);
            const rest = product & ((half - 1) | half);
            const up = @as(u64, @intFromBool(rest > half or (rest == half and m & 1 != 0)));
            return (@as(u64, @intCast(bin + bias - 1)) << frac) + m + up;
        }

        /// Spend the end-of-value step. A null result means that the
        /// interval straddles a midpoint and resumeStep must finish the read.
        pub fn start(self: *Self) Failure!?T {
            switch (self.stage) {
                .int, .fraction, .power => {},
                .start => return error.EmptyValue,
                else => return error.InvalidValue,
            }
            if (self.n == 0) return self.signed(0);
            const sci = self.point - 1 + (if (self.exp_negative) -self.exp else self.exp);
            if (sci < min10) return error.ValueUnderflow;
            if (sci > max10) return error.ValueOverflow;
            const q: i32 = @intCast(sci + 1 - @min(self.n, 19));
            const k = table[@intCast(q - minq)];
            const e = exponent(q);
            const lo = round(@as(u128, self.prefix) * k, e);
            if (q >= 0 and q <= 27 and !self.extra) return try self.answer(lo);
            // A truncated prefix has 19 digits. Its relative uncertainty
            // is at most 1e-18, plus <2^-63 from the power table. The
            // interval can cross at most one binary32 or binary64 midpoint.
            const hi = round((@as(u128, self.prefix) + @intFromBool(self.extra)) * (@as(u128, k) + 1), e);
            if (lo == hi) return try self.answer(lo);
            std.debug.assert(hi == lo + 1);
            self.lower = lo;
            const field: i32 = @intCast(lo >> frac);
            const hidden = @as(u64, 1) << frac;
            const m = (lo & (hidden - 1)) | if (field != 0) hidden else 0;
            const midpoint = 2 * m + 1;
            self.mid[0] = @intCast(midpoint % billion);
            self.mid[1] = @intCast(midpoint / billion);
            self.used = if (self.mid[1] != 0) 2 else 1;
            self.remaining = @as(i32, @max(1, field)) - bias - frac - 1;
            self.order = @as(i32, @intCast(sci)) - @min(self.remaining, 0);
            self.phase = .multiply;
            self.pos = 0;
            return null;
        }

        fn decide(self: *const Self, above: bool) Failure!?T {
            return try self.answer(self.lower + @as(u64, @intFromBool(above)));
        }

        // Max four 32-bit decimal limbs or four comparison chunks per credit.
        pub fn resumeStep(self: *Self) Failure!?T {
            if (self.phase == .multiply or self.phase == .normalize) {
                if (self.pos == 0) {
                    if (self.remaining == 0) {
                        const leading = length(self.mid[self.used - 1]);
                        const order: i32 = 9 * @as(i32, self.used - 1) + leading - 1;
                        if (order != self.order) return self.decide(self.order > order);
                        self.phase = .normalize;
                        self.factor = tens[(10 - leading) % 9];
                    } else if (self.remaining > 0) {
                        const count: u5 = @intCast(@min(31, self.remaining));
                        self.remaining -= count;
                        self.factor = @as(u32, 1) << count;
                    } else {
                        const count: u8 = @intCast(@min(13, -self.remaining));
                        self.remaining += count;
                        self.factor = fives[count];
                    }
                    self.carry = 0;
                }
                const stop = @min(self.pos + 4, self.used);
                while (self.pos < stop) : (self.pos += 1) {
                    const t = @as(u64, self.mid[self.pos]) * self.factor + self.carry;
                    self.mid[self.pos] = @intCast(t % billion);
                    self.carry = @intCast(t / billion);
                }
                if (self.pos != self.used) return null;
                if (self.carry != 0) {
                    self.mid[self.used] = self.carry % billion;
                    self.used += 1;
                    if (self.carry >= billion) {
                        self.mid[self.used] = self.carry / billion;
                        self.used += 1;
                    }
                }
                self.pos = 0;
                if (self.phase == .normalize) {
                    self.phase = .compare;
                    var mid_prefix = @as(u64, self.mid[self.used - 1]) * billion;
                    if (self.used >= 2) mid_prefix += self.mid[self.used - 2];
                    mid_prefix *= billion;
                    if (self.used >= 3) mid_prefix += self.mid[self.used - 3];
                    var prefix = self.prefix;
                    if (self.n < 19) {
                        const padding = 19 - self.n;
                        prefix *= tens[@min(9, padding)];
                        if (padding > 9) prefix *= tens[padding - 9];
                    }
                    if (prefix != mid_prefix) return self.decide(prefix > mid_prefix);
                    if (self.n > 19 and (self.n - 19) % 9 != 0)
                        self.tail[(self.n - 19) / 9] *= tens[9 - (self.n - 19) % 9];
                }
                return null;
            }
            std.debug.assert(self.phase == .compare);
            const left: u16 = (@max(self.n, 19) - 19 + 8) / 9;
            const right = self.used -| 3;
            const count = @max(left, right);
            const stop = @min(self.pos + 4, count);
            while (self.pos < stop) : (self.pos += 1) {
                const a = if (self.pos < left) self.tail[self.pos] else 0;
                const b = if (self.pos < right) self.mid[right - 1 - self.pos] else 0;
                if (a != b) return self.decide(a > b);
            }
            if (self.pos < count) return null;
            return self.decide(self.beyond or self.lower & 1 != 0);
        }
        // Stop at a host delimiter or a non-decimal byte. Never skip the
        // first such byte. The caller owns any framing and charging.
        pub fn span(self: *Self, text: []const u8) usize {
            var i: usize = 0;
            while (i < text.len) {
                if (text.len - i >= 8 and (self.stage == .fraction or self.stage == .int)) {
                    if (self.n == cap) {
                        i += self.tailRun(text[i..]);
                        if (i == text.len) break;
                    } else if (self.n == 0 and text.len - i >= 16 and std.mem.readInt(u128, text[i..][0..16], .little) == 0x30303030303030303030303030303030) {
                        if (self.stage == .fraction) self.point -= 16;
                        i += 16;
                        continue;
                    } else if (self.n != 0 and self.n <= 11) {
                        const V = @Vector(8, u8);
                        const digits = text[i..][0..8];
                        if (@reduce(.Max, @as(V, digits.*) -% @as(V, @splat('0'))) <= 9) {
                            self.prefix = self.prefix * 100_000_000 + eight(digits);
                            self.n += 8;
                            if (self.stage == .int) self.point += 8;
                            i += 8;
                            continue;
                        }
                    } else if (self.n >= 19 and (self.n - 19) % 9 == 0) {
                        i += self.limbs(text[i..]);
                        if (i == text.len) break;
                    }
                }
                self.feed(text[i]) catch return i;
                i += 1;
            }
            return i;
        }

        pub fn finish(self: *Self) Failure!T {
            if (try self.start()) |res| return res;
            while (true) if (try self.resumeStep()) |res| return res;
        }
    };
}
