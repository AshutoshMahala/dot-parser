//! One bounded host transition per credit, using the original physical ranges.
//! No pointer into the value view or the session itself survives construction.
const std = @import("std");
const support = @import("parser_support");
const enc = support.encoding;
const logical = support.logical;
const Span = support.location.Span;
const ports = @import("ports.zig");
const names = @import("names.zig");
const dot = @import("../dot/logical.zig");

fn enclosing(span: Span) logical.SourceLocation {
    return .{ .span = span, .segment_start = span.start, .mapping = .enclosing };
}

// A derived endpoint is one logical string, even when its spelling contains
// angle identifiers. Reuse the same bounded UTF-8 byte traversal as 4b.
fn Port(comptime caps: enc.Capabilities) type {
    return struct {
        const Self = @This();
        scalars: names.Scalars(caps),
        source: []const u8,
        suffix: ?Span,
        stage: enum { first, colon, second } = .first,
        origin: u32,
        segment: u32,
        start: u32 = 0,
        tail: u32 = 0,

        fn step(self: *Self, whole: logical.SourceLocation) logical.Step {
            const name = &self.scalars.name;
            if (self.stage == .colon) {
                const second = self.suffix.?;
                self.scalars = .{ .name = .{ .actual = name.actual, .raw = second.slice(self.source) } };
                self.origin = second.start;
                self.segment = second.start;
                self.stage = .second;
                return .{ .scalar = .{ .codepoint = ':', .location = whole } };
            }
            const before = name.offset;
            const prior = name.state;
            const buffered = name.index < name.length;
            const mid_scalar = self.scalars.buffered != 0;
            const width = enc.unitBytes(name.actual);
            if (!mid_scalar) {
                self.start = if (buffered) self.tail else before;
            }
            const item = self.scalars.step() catch unreachable; // Certified native names.
            // The byte-oriented name cursor skips delimiters. Never assemble
            // one UTF-8 scalar from bytes in two distinct source operands.
            if (mid_scalar and name.actual == .utf8 and prior != name.state) {
                return .{ .failure = .{ .reason = .invalid_encoding, .location = .{
                    .span = .{ .start = self.origin + self.start, .len = before - self.start },
                    .segment_start = self.segment,
                } } };
            }
            if (!buffered and (prior == .initial or prior == .gap) and
                (name.state == .quote or name.state == .html))
                self.segment = self.origin + before;
            if (prior == .escape and !buffered and item == .scalar) {
                // An escaped quote spans both units. For a preserved escape
                // the next step emits the tail already read by the name cursor.
                if (name.index == 0) {
                    self.tail = before;
                    return .{ .scalar = .{ .codepoint = '\\', .location = .{
                        .span = .{ .start = self.origin + before - width, .len = width },
                        .segment_start = self.segment,
                    } } };
                }
                self.start -= width;
            }
            const loc: logical.SourceLocation = .{
                .span = .{ .start = self.origin + self.start, .len = name.offset - self.start },
                .segment_start = self.segment,
            };
            return switch (item) {
                .pending => .pending,
                .invalid => .{ .failure = .{ .reason = .invalid_encoding, .location = loc } },
                .scalar => |cp| .{ .scalar = .{ .codepoint = cp, .location = loc } },
                .end => if (self.stage == .first and self.suffix != null) blk: {
                    self.stage = .colon;
                    break :blk .pending;
                } else .end,
            };
        }
    };
}

pub fn Cursor(comptime graph_caps: enc.Capabilities) type {
    // A UTF-8 graph can also own an ASCII Document. Enforce its actual
    // admission encoding here even when it contains well-formed UTF-8 bytes.
    const caps = graph_caps.merge(.{ .ascii = graph_caps.utf8 });
    return struct {
        const Self = @This();
        whole: ?logical.SourceLocation,
        input: union(enum) {
            empty,
            port: Port(caps),
            ascii: if (caps.ascii) dot.Reader(.ascii) else void,
            utf8: if (caps.utf8) dot.Reader(.utf8) else void,
            utf16le: if (caps.utf16) dot.Reader(.utf16le) else void,
            utf16be: if (caps.utf16) dot.Reader(.utf16be) else void,
            utf32le: if (caps.utf32) dot.Reader(.utf32le) else void,
            utf32be: if (caps.utf32) dot.Reader(.utf32be) else void,
        },

        pub fn init(value: anytype) Self {
            const actual = value.encoding();
            const source = value.graph.source;
            switch (value.selected) {
                .empty => return .{ .input = .empty, .whole = null },
                .written => |span| {
                    const fragment = support.processor.Fragment.fromSource(source, span) catch unreachable;
                    switch (actual) {
                        inline else => |a| if (comptime caps.allows(a)) {
                            return .{
                                .whole = enclosing(span),
                                .input = @unionInit(@FieldType(Self, "input"), @tagName(a), dot.Reader(a).init(fragment) catch unreachable),
                            };
                        } else unreachable,
                    }
                },
                .port => |ref| {
                    const syntax = ports.syntax(value.graph, ref);
                    const first = syntax.first;
                    return .{
                        .whole = enclosing(ports.span(syntax)),
                        .input = .{ .port = .{
                            .source = source,
                            .suffix = syntax.second,
                            .scalars = .{ .name = .{ .actual = actual, .raw = first.slice(source) } },
                            .origin = first.start,
                            .segment = first.start,
                        } },
                    };
                },
            }
        }

        pub fn step(self: *Self) logical.Step {
            return switch (self.input) {
                .empty => .end,
                .port => |*port| port.step(self.whole.?),
                inline else => |*reader| if (@TypeOf(reader.*) == void) unreachable else reader.step(),
            };
        }

        /// At the start of a direct read the host can already identify a
        /// contiguous bare spelling. Check only a short, fully funded value.
        pub fn shortAscii(self: *const Self, available: u64) ?[]const u8 {
            switch (self.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) return null;
                    const len = reader.fragment().bytes.len;
                    if (len >= logical.ascii_width or len >= available) return null;
                    const contents = reader.contiguous() orelse return null;
                    for (contents.bytes) |b| if (b >= 128) return null;
                    return contents.bytes;
                },
                else => return null,
            }
        }

        /// Resume a direct read after a numeric ASCII prefix of a written value.
        pub inline fn afterPrefix(value: anytype, offset: u32, quoted: bool, closed: bool) Self {
            var cursor = init(value);
            if (offset != 0) switch (cursor.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) unreachable;
                    reader.state = if (closed) .gap else if (quoted) .quoted else .unquoted;
                    reader.contents.offset = offset;
                },
                else => unreachable,
            };
            return cursor;
        }

        /// With one credit, handle one decimal byte or quote transition.
        /// Escaped quotes and comments stay with the located host reader.
        pub inline fn decimalByte(self: *Self, converter: anytype) bool {
            if (converter.failure != null) return false;
            switch (self.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) return false;
                    if (reader.contents.buffered != 0) return false;
                    const raw = reader.fragment().bytes;
                    const at = reader.position();
                    if (at >= raw.len) return false;
                    if (raw[at] == '"') {
                        switch (reader.state) {
                            .initial, .gap => {
                                if (reader.state == .gap and !reader.needs_operand) return false;
                                reader.contents.segment_start = reader.fragment().origin + at;
                                reader.state = .quoted;
                            },
                            .quoted => {
                                reader.state = .gap;
                                reader.needs_operand = false;
                            },
                            else => return false,
                        }
                        reader.contents.offset += 1;
                        return true;
                    }
                    if (reader.state != .quoted and reader.state != .unquoted) return false;
                    converter.parser.feed(raw[at]) catch return false;
                    converter.seen = true;
                    reader.contents.offset += 1;
                    return true;
                },
                else => return false,
            }
        }

        /// A grant may end in comment text between operands. Within a byte
        /// comment each ordinary byte is one pending host step, including
        /// non-ASCII bytes. Leave the delimiter and all state changes to step().
        pub fn commentRun(self: *Self, available: u32) u32 {
            switch (self.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) return 0;
                    const rest = reader.fragment().bytes[reader.position()..];
                    const bytes = rest[0..@min(available, rest.len)];
                    const count: u32 = @intCast(switch (reader.state) {
                        .block_comment => std.mem.findScalar(u8, bytes, '*') orelse bytes.len,
                        .line_comment => std.mem.findAny(u8, bytes, "\r\n") orelse bytes.len,
                        else => return 0,
                    });
                    reader.contents.offset += count;
                    return count;
                },
                else => return 0,
            }
        }

        /// A successful decimal feed consumes exactly one ASCII host unit.
        /// Leave escapes, markup, non-ASCII scalars and errors at the cursor
        /// for the located step. Only use skipGlue for a fully funded suffix
        /// of a certified expression, never a truncated slice.
        pub fn decimalRun(self: *Self, converter: anytype, available: u32) u32 {
            if (converter.failure != null) return 0;
            switch (self.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) return 0;
                    if (reader.contents.buffered != 0) return 0;
                    const raw = reader.fragment().bytes;
                    const begin = reader.position();
                    const end: u32 = begin + @as(u32, @intCast(@min(raw.len - begin, available)));
                    var at = begin;
                    while (at < end) {
                        switch (reader.state) {
                            .initial => {
                                if (raw[at] == '<') break;
                                if (raw[at] == '"') {
                                    reader.contents.segment_start = reader.fragment().origin + at;
                                    reader.state = .quoted;
                                    at += 1;
                                } else reader.state = .unquoted;
                            },
                            .quoted, .unquoted => {
                                const n = converter.parser.span(raw[at..end]);
                                if (n != 0) converter.seen = true;
                                at += @intCast(n);
                                if (at == end or raw[at] != '"' or reader.state != .quoted) break;
                                at += 1;
                                reader.state = .gap;
                                reader.needs_operand = false;
                            },
                            .gap => {
                                if (end != raw.len or reader.needs_operand) break;
                                var next = at;
                                @import("../dot/identifier_cursor.zig").skipGlue(raw, &next);
                                // The grammar certified the '+' and following
                                // operand. Charge the gap once even if the
                                // operand is markup and must fail at its '<'.
                                if (next == end or raw[next] != '"') {
                                    reader.needs_operand = next != end;
                                    at = next;
                                    break;
                                }
                                reader.contents.segment_start = reader.fragment().origin + next;
                                reader.state = .quoted;
                                at = next + 1;
                            },
                            else => break,
                        }
                    }
                    reader.contents.offset = at;
                    return at - begin;
                },
                else => return 0,
            }
        }

        /// Commit exactly one block of one-byte scalars, never framing,
        /// escapes, a pending code point or the terminal step.
        pub fn batch(self: *Self, converter: anytype) bool {
            switch (self.input) {
                inline .ascii, .utf8 => |*reader| {
                    if (@TypeOf(reader.*) == void) return false;
                    const bytes = reader.asciiRun();
                    if (bytes.len == 0) return false;
                    const at = reader.contents.input.origin + reader.position();
                    if (!reader.skipAscii(logical.ascii_width)) return false;
                    converter.ascii(bytes[0..logical.ascii_width], at, reader.contents.segment_start);
                    return true;
                },
                else => return false,
            }
        }
    };
}
