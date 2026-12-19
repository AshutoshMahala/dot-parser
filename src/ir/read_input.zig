//! One bounded host transition per credit, using the original physical ranges.
//! No pointer into the value view or the session itself survives construction.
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
