//! One state machine with scalar and vector run scanning. Bounded scalar steps
//! examine one byte; bounded block steps use <=64-byte windows. Plain runs have no cap.
const runs = @import("lexer_runs.zig");
const policy = @import("policy.zig");
const support = @import("parser_support");
const encoding = support.encoding;
const Span = support.location.Span;
const diagnostic = @import("diagnostic.zig");
const result = @import("result.zig");
pub const Token = struct {
    /// Attribute-free tags remain whole tokens. A tag with attributes yields
    /// open_head, attribute*, then head_end/empty_end. No header buffering.
    kind: enum { text, comment, cdata, open, close, empty, open_head, attribute, head_end, empty_end, eof },
    /// Whole token except attribute: there it is the quoted value span.
    span: Span,
    name: Span = .{ .start = 0, .len = 0 },
};
pub const Result = union(enum) { token: Token, problem: result.Problem };
/// Unsupported boundary classification, without a user-facing diagnostic.
const Unsupported = struct {
    feature: diagnostic.Feature,
    span: Span,
    pub fn finding(self: @This()) diagnostic.Diagnostic {
        return .{ .code = .unsupported_feature, .span = self.span, .details = .{ .feature = self.feature } };
    }
};
/// Internal scanner findings; recoverable references are policy-interpreted.
const ScanResult = union(enum) { token: Token, problem: result.Problem, unsupported: Unsupported, malformed_reference: diagnostic.Diagnostic };

/// Error-path cursor only; the strict scanner and public lexer never enter it.
pub const HeaderRecovery = enum(u32) { unquoted, single_quote, double_quote, slash };
pub const HeaderBoundary = enum { pending, open, empty, blocked };
/// Trustworthy subregions available before a terminal lexical error. Prefix
/// content is not a claim that a quote/tag was closed. No additional scan/state.
pub const PendingScopes = struct {
    name: ?Span = null,
    name_kind: enum { opening, closing, attribute } = .opening,
    content: ?Span = null,
    content_kind: enum { text, attribute_value } = .text,
};

pub fn isNameStart(byte: u8) bool {
    return switch (byte) {
        'A'...'Z', 'a'...'z', '_', ':', 0x80...0xff => true,
        else => false,
    };
}
pub fn isNameContinue(byte: u8) bool {
    return isNameStart(byte) or switch (byte) {
        '0'...'9', '-', '.' => true,
        else => false,
    };
}
fn whitespace(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\r' or byte == '\n';
}
pub fn digit(byte: u8, radix: u8) ?u32 {
    const value: u32 = switch (byte) {
        '0'...'9' => byte - '0',
        'a'...'f' => byte - 'a' + 10,
        'A'...'F' => byte - 'A' + 10,
        else => return null,
    };
    return if (value < radix) value else null;
}
pub fn referenceCharacter(value: u32) bool {
    // XML 1.0 Char range, without decoding or emitting replacement bytes.
    return value == 9 or value == 10 or value == 13 or
        (value >= 0x20 and value <= 0xd7ff) or
        (value >= 0xe000 and value <= 0xfffd) or
        (value >= 0x10000 and value <= 0x10ffff);
}

pub fn Scanner(comptime backend: policy.ScannerBackend, comptime metered: bool, comptime bounded: bool) type {
    return ScannerWithEncoding(.utf8, backend, metered, bounded);
}

pub fn ScannerWithEncoding(comptime actual: encoding.Actual, comptime backend: policy.ScannerBackend, comptime metered: bool, comptime bounded: bool) type {
    return ScannerWithFraming(actual, backend, metered, bounded, .detect);
}

pub const Framing = enum { detect, selected, content };
pub fn ScannerWithFraming(comptime actual: encoding.Actual, comptime backend: policy.ScannerBackend, comptime metered: bool, comptime bounded: bool, comptime framing: Framing) type {
    const enc = encoding.Reader(actual);
    return struct {
        const Self = @This();
        pub const source_encoding = actual;
        source: []const u8,
        offset: u32 = 0,
        frontier: if (metered) u32 else void = if (metered) 0 else {},
        state: enum { prefix, prefix_done, content, text, after_lt, end_start, name, after_name, slash, bang, attribute_name, before_equal, before_value, value, after_value, attributes, attribute_slash, comment_start, comment, comment_dash, comment_end, cdata_start, cdata, cdata_bracket, cdata_end, reference_start, reference_name, reference_number_start, reference_hex_start, reference_decimal, reference_hex } = .prefix,
        prefix: [4]u8 = @splat(0),
        /// Shared progress for mutually exclusive markers: initial BOM probe
        /// (0..4), then "CDATA[" (0..6), reset when entering .cdata_start.
        /// Neither value is retained encoding metadata; both fit u3.
        marker_index: u3 = 0,
        start: u32 = 0,
        name_start: u32 = 0,
        name_end: u32 = 0,
        closing: bool = false,
        quote: u8 = 0,
        reference_start: u32 = 0,
        reference_value: u32 = 0,
        reference_context: enum { text, value } = .text,
        ready: ScanResult = undefined,
        done: bool = false,

        pub fn init(source: []const u8) Self {
            var scanner: Self = .{ .source = source };
            // Source is immutable. Guard the descriptor once, before any byte
            // examination, including when the standalone lexer is used.
            if (source.len > support.location.max_source_len) {
                scanner.done = true;
                scanner.ready = .{ .problem = .{
                    .outcome = .{ .resource_limit = .{ .resource = .source_bytes, .limit = @intCast(support.location.max_source_len) } },
                    .diagnostic = .{ .code = .capacity_exhausted, .span = .{ .start = 0, .len = 0 }, .details = .{ .capacity = .{ .resource = .source_bytes, .limit = @intCast(support.location.max_source_len) } } },
                } };
            }
            return scanner;
        }
        /// Bound child bytes are content in their parent's selected encoding,
        /// not a new file whose leading U+FEFF should be discarded as framing.
        pub fn initContent(source: []const u8) Self {
            var scanner = init(source);
            if (!scanner.done) scanner.state = .content;
            return scanner;
        }
        fn problem(self: *Self, code: diagnostic.Code, at: u32, details: diagnostic.Details) bool {
            const r: ScanResult = .{ .problem = .{
                .outcome = .invalid_syntax,
                .diagnostic = .{ .code = code, .span = .{ .start = at, .len = if (at < enc.units(self.source)) 1 else 0 }, .details = details },
            } };
            self.done = true;
            self.ready = r;
            return true;
        }
        fn unsupported(self: *Self, feature: diagnostic.Feature, at: u32) bool {
            // Only lexical classification here. Policy-bound parsing decides
            // whether a user-facing diagnostic should be constructed at all.
            self.ready = .{ .unsupported = .{ .feature = feature, .span = .{ .start = at, .len = if (at < enc.units(self.source)) 1 else 0 } } };
            self.done = true;
            return true;
        }

        /// These states are reachable only after an open_head was delivered.
        /// Its exact element name is held by the parser, not these reused lexical
        /// name spans. Other header errors and failures inside values stay terminal.
        pub fn canRecoverHeader(self: *const Self) bool {
            if (self.ready != .problem or self.ready.problem.diagnostic.code != .unexpected_byte) return false;
            return switch (self.state) {
                .attribute_name, .before_equal, .before_value, .after_value, .attributes => true,
                else => false,
            };
        }

        pub fn pendingScopes(self: *const Self) PendingScopes {
            var pending: PendingScopes = .{};
            const in_reference = switch (self.state) {
                .reference_start, .reference_name, .reference_number_start, .reference_hex_start, .reference_decimal, .reference_hex => true,
                else => false,
            };
            const in_value = self.state == .value or (in_reference and self.reference_context == .value);
            switch (self.state) {
                .name, .after_name, .slash => {
                    const end = if (self.state == .name) self.offset else self.name_end;
                    pending.name = .{ .start = self.name_start, .len = end - self.name_start };
                    pending.name_kind = if (self.closing) .closing else .opening;
                },
                .attribute_name, .before_equal, .before_value => {
                    const end = if (self.state == .attribute_name) self.offset else self.name_end;
                    pending.name = .{ .start = self.name_start, .len = end - self.name_start };
                    pending.name_kind = .attribute;
                },
                else => {},
            }
            if (in_value) {
                pending.name = .{ .start = self.name_start, .len = self.name_end - self.name_start };
                pending.name_kind = .attribute;
                pending.content = .{ .start = self.start + 1, .len = self.offset - self.start - 1 };
                pending.content_kind = .attribute_value;
            } else if (self.state == .text or (in_reference and self.reference_context == .text)) {
                pending.content = .{ .start = self.start, .len = self.offset - self.start };
            }
            return enc.scaled(PendingScopes, pending);
        }

        /// One byte per recovery step, no rescanning, tokens, values or fixes.
        /// Quotes shelter '>' and '/', but never '<' or forbidden controls.
        /// An unquoted slash must form an adjacent '/>'; otherwise stop rather
        /// than guess whether it belongs to a malformed terminator or value.
        pub fn recoverHeaderStep(self: *Self, cursor: *HeaderRecovery) HeaderBoundary {
            const at = self.offset;
            if (at == enc.units(self.source)) return .blocked;
            const byte = enc.scanByte(self.source, at);
            if (metered) self.frontier = @max(self.frontier, at + 1);
            if (byte == '<' or (byte < 0x20 and !whitespace(byte))) return .blocked;
            switch (cursor.*) {
                .single_quote, .double_quote => {
                    if (byte == @as(u8, if (cursor.* == .single_quote) '\'' else '"')) cursor.* = .unquoted;
                },
                .unquoted => switch (byte) {
                    '\'' => cursor.* = .single_quote,
                    '"' => cursor.* = .double_quote,
                    '/' => cursor.* = .slash,
                    '>' => {
                        self.offset += 1;
                        self.state = .content;
                        self.done = false;
                        return .open;
                    },
                    else => {},
                },
                .slash => {
                    if (byte != '>') return .blocked;
                    self.offset += 1;
                    self.state = .content;
                    self.done = false;
                    return .empty;
                },
            }
            self.offset += 1;
            return .pending;
        }
        fn token(self: *Self, kind: @FieldType(Token, "kind")) bool {
            const t: Token = .{ .kind = kind, .span = .{ .start = self.start, .len = self.offset - self.start }, .name = if (kind == .text or kind == .comment or kind == .cdata or kind == .head_end or kind == .empty_end) .{ .start = 0, .len = 0 } else .{ .start = self.name_start, .len = self.name_end - self.name_start } };
            self.state = .content;
            self.ready = .{ .token = t };
            return true;
        }

        fn beginReference(self: *Self, context: @FieldType(Self, "reference_context")) void {
            self.reference_start = self.offset;
            self.reference_context = context;
            self.offset += 1; // '&'
            self.state = .reference_start;
        }
        fn endReference(self: *Self) void {
            self.state = switch (self.reference_context) {
                .text => .text,
                .value => .value,
            };
        }
        fn malformedReference(self: *Self, reason: diagnostic.ReferenceProblem) bool {
            // Adding ';' must actually complete a valid reference. Inspect the
            // state before endReference restores text/value; a named candidate
            // must not inherit the numeric accumulator from an earlier reference.
            const terminable = reason == .missing_semicolon and switch (self.state) {
                .reference_name => true,
                .reference_decimal, .reference_hex => referenceCharacter(self.reference_value),
                else => false,
            };
            self.endReference();
            // Consumed candidate bytes are already literal-safe in this context.
            // Do not rewind/rescan them or consume the byte that stopped recognition.
            self.ready = .{ .malformed_reference = .{
                .code = .malformed_reference,
                .span = .{ .start = self.reference_start, .len = self.offset - self.reference_start },
                .details = .{ .reference = reason },
                .fix = if (terminable) .terminate_reference else null,
            } };
            return true;
        }

        // Compact result; the token/finding stays in scanner-owned storage.
        const Advance = packed struct(u64) { work_used: u32, ready: bool, padding: u31 = 0 };
        pub fn advance(self: *Self, allowance: u32) Advance {
            if (!metered) @compileError("bounded scanning requires metering");
            var remaining = allowance;
            while (remaining != 0) {
                remaining -= 1;
                const ready = if (backend == .scalar and !self.done) blk: {
                    const complete = @call(.always_inline, Self.stepByte, .{ self, true, &remaining });
                    if (complete) self.ready = enc.scaled(ScanResult, self.ready);
                    break :blk complete;
                } else self.stepReady();
                if (ready) return .{ .ready = true, .work_used = allowance - remaining };
            }
            return .{ .ready = false, .work_used = allowance };
        }

        // No speculative lookahead: the first boundary is examined and charged,
        // exactly as stepReady would do. Keep the run out of dense-token loops.
        noinline fn textRun(self: *Self, allowance: u32) Advance {
            const start = self.offset;
            const end = start + @min(allowance, @as(u32, @intCast(self.source.len)) - start);
            for (self.source[start..end], start..) |byte, at| {
                if (byte == '<' or byte == '&' or (byte < 0x20 and !whitespace(byte))) {
                    self.offset = @intCast(at);
                    if (metered) self.frontier = @max(self.frontier, self.offset + 1);
                    const used = @as(u32, @intCast(at)) - start + 1;
                    if (byte == '<') return .{ .ready = self.token(.text), .work_used = used };
                    if (byte != '&') return .{ .ready = self.problem(.invalid_byte, self.offset, .{ .byte = byte }), .work_used = used };
                    self.beginReference(.text);
                    return .{ .ready = false, .work_used = used };
                }
            }
            self.offset = end;
            if (metered) self.frontier = @max(self.frontier, end);
            const used = end - start;
            if (used == allowance) return .{ .ready = false, .work_used = used };
            return .{ .ready = self.stepReady(), .work_used = used + 1 };
        }

        /// Readiness only: the token/finding stays in scanner-owned storage.
        pub fn stepReady(self: *Self) bool {
            if (self.done) {
                // Favor active scanning as the fall-through path in per-byte loops.
                @branchHint(.unlikely);
                return true;
            }
            if (bounded) {
                if (backend == .block and self.skipRun()) return false;
                // Keep the readiness check small enough to inline into Safe's
                // per-byte cancellation loop. Each call still takes one step.
                const step_call: @import("std").lang.CallModifier = if (backend == .scalar and !metered and @import("builtin").mode == .safe) .never_inline else .auto;
                return @call(step_call, Self.stepNative, .{self});
            }
            while (true) {
                _ = self.skipRun();
                if (self.stepNative()) return true;
            }
        }

        fn skipRun(self: *Self) bool {
            const run = switch (self.state) {
                .text => runs.prefixEncoded(actual, backend, bounded, .text, self.source, self.offset),
                .name, .attribute_name, .reference_name => runs.prefixEncoded(actual, backend, bounded, .name, self.source, self.offset),
                .value => if (self.quote == '"') runs.prefixEncoded(actual, backend, bounded, .double_value, self.source, self.offset) else runs.prefixEncoded(actual, backend, bounded, .single_value, self.source, self.offset),
                .after_name, .before_equal, .before_value, .attributes => runs.prefixEncoded(actual, backend, bounded, .space, self.source, self.offset),
                .comment => runs.prefixEncoded(actual, backend, bounded, .comment, self.source, self.offset),
                .cdata => runs.prefixEncoded(actual, backend, bounded, .cdata, self.source, self.offset),
                else => return false,
            };
            if (metered) self.frontier = @max(self.frontier, self.offset + run.examined);
            self.offset += run.consumed;
            return run.consumed != 0;
        }

        fn stepNative(self: *Self) bool {
            const ready = self.stepByte(false, {});
            if (ready) self.ready = enc.scaled(ScanResult, self.ready);
            return ready;
        }
        fn stepByte(self: *Self, comptime batch: bool, remaining: if (batch) *u32 else void) bool {
            if (actual == .utf8) {
                if (self.state == .prefix) {
                    if (self.marker_index < 4 and self.marker_index < self.source.len) {
                        self.prefix[self.marker_index] = self.source[self.marker_index];
                        self.marker_index += 1;
                        if (metered) self.frontier = self.marker_index;
                    } else self.state = .prefix_done;
                    return false;
                }
                if (self.state == .prefix_done) {
                    const p = self.prefix;
                    if (framing == .detect and ((self.marker_index >= 2 and ((p[0] == 0xff and p[1] == 0xfe) or (p[0] == 0xfe and p[1] == 0xff))) or
                        (self.marker_index == 4 and p[0] == 0 and p[1] == 0 and p[2] == 0xfe and p[3] == 0xff)))
                        return self.unsupported(.encoding, 0);
                    // A leading UTF-8 signature is not fragment text. Other occurrences
                    // are ordinary bytes. Borrowed source and physical offsets stay intact.
                    if (self.marker_index >= 3 and p[0] == 0xef and p[1] == 0xbb and p[2] == 0xbf) self.offset = 3;
                    self.state = .content;
                    return false;
                }
            } else if (self.state == .prefix) {
                self.offset = enc.bomLength(self.source) / enc.width;
                self.state = .content;
                return false;
            }
            const at = self.offset;
            if (at >= enc.units(self.source)) {
                switch (self.state) {
                    .reference_start => return self.malformedReference(.missing_name),
                    .reference_number_start, .reference_hex_start => return self.malformedReference(.missing_digits),
                    .reference_name, .reference_decimal, .reference_hex => return self.malformedReference(.missing_semicolon),
                    .text => return self.token(.text),
                    .content => {
                        const r: ScanResult = .{ .token = .{ .kind = .eof, .span = .{ .start = at, .len = 0 } } };
                        self.done = true;
                        self.ready = r;
                        return true;
                    },
                    else => return self.problem(.unexpected_end, at, .{ .expected = switch (self.state) {
                        .after_lt, .end_start => .name,
                        .slash => .closing_angle,
                        .attribute_slash => .closing_angle,
                        .attribute_name, .before_equal => .equal_sign,
                        .before_value => .opening_quote,
                        .value => .closing_quote,
                        .after_value => .attribute_separator,
                        .bang => .declaration_start,
                        .comment_start => .comment_start,
                        .comment, .comment_dash, .comment_end => .comment_end,
                        .cdata_start => .cdata_start,
                        .cdata, .cdata_bracket, .cdata_end => .cdata_end,
                        else => .tag_end,
                    } }),
                }
            }
            const byte = enc.scanByte(self.source, at);
            if (metered) self.frontier = @max(self.frontier, at + 1);
            if (byte < 0x20 and !whitespace(byte)) return self.problem(.invalid_byte, at, .{ .byte = byte });
            // Text runs need no dispatch through tag/reference continuation
            // states. Keep one-byte stepping, including boundary lookahead.
            if (self.state == .text) {
                if (byte == '<') return self.token(.text);
                if (byte == '&') self.beginReference(.text) else {
                    self.offset += 1;
                    if (comptime batch and enc.width == 1) {
                        if (remaining.* >= 16) {
                            const run = self.textRun(remaining.*);
                            remaining.* -= run.work_used;
                            return run.ready;
                        }
                    }
                }
                return false;
            }
            switch (self.state) {
                .content => {
                    self.start = at;
                    if (byte == '<') {
                        self.offset += 1;
                        self.state = .after_lt;
                        self.closing = false;
                    } else if (byte == '&') self.beginReference(.text) else {
                        self.offset += 1;
                        self.state = .text;
                    }
                },
                .text => unreachable,
                .after_lt => {
                    switch (byte) {
                        '/' => {
                            self.closing = true;
                            self.offset += 1;
                            self.state = .end_start;
                        },
                        '!' => {
                            self.offset += 1;
                            self.state = .bang;
                        },
                        '?' => return self.unsupported(.processing_instructions, self.start),
                        else => {
                            if (!isNameStart(byte)) return self.problem(.unexpected_byte, at, .{ .expected = .name });
                            self.name_start = at;
                            self.offset += 1;
                            self.state = .name;
                        },
                    }
                },
                .end_start => {
                    if (!isNameStart(byte)) return self.problem(.unexpected_byte, at, .{ .expected = .name });
                    self.name_start = at;
                    self.offset += 1;
                    self.state = .name;
                },
                .name => {
                    if (isNameContinue(byte)) {
                        self.offset += 1;
                        return false;
                    }
                    self.name_end = at;
                    if (byte == '>') {
                        self.offset += 1;
                        return self.token(if (self.closing) .close else .open);
                    }
                    if (whitespace(byte)) {
                        self.offset += 1;
                        self.state = .after_name;
                    } else if (byte == '/' and !self.closing) {
                        self.offset += 1;
                        self.state = .slash;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .tag_end });
                },
                .after_name => {
                    if (whitespace(byte)) {
                        self.offset += 1;
                        return false;
                    }
                    if (byte == '>') {
                        self.offset += 1;
                        return self.token(if (self.closing) .close else .open);
                    }
                    if (byte == '/' and !self.closing) {
                        self.offset += 1;
                        self.state = .slash;
                    } else if (!self.closing and isNameStart(byte)) {
                        const head = self.token(.open_head);
                        // Save the header's original span/name before consuming
                        // the attribute byte already examined by this step.
                        self.name_start = at;
                        self.offset += 1;
                        self.state = .attribute_name;
                        return head;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .tag_end });
                },
                .slash => {
                    if (byte != '>') return self.problem(.unexpected_byte, at, .{ .expected = .closing_angle });
                    self.offset += 1;
                    return self.token(.empty);
                },
                .attribute_name => {
                    if (isNameContinue(byte)) {
                        self.offset += 1;
                        return false;
                    }
                    self.name_end = at;
                    if (byte == '=') {
                        self.offset += 1;
                        self.state = .before_value;
                    } else if (whitespace(byte)) {
                        self.offset += 1;
                        self.state = .before_equal;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .equal_sign });
                },
                .before_equal => {
                    if (whitespace(byte)) {
                        self.offset += 1;
                    } else if (byte == '=') {
                        self.offset += 1;
                        self.state = .before_value;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .equal_sign });
                },
                .before_value => {
                    if (whitespace(byte)) {
                        self.offset += 1;
                    } else if (byte == '\'' or byte == '"') {
                        self.start = at;
                        self.quote = byte;
                        self.offset += 1;
                        self.state = .value;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .opening_quote });
                },
                .value => {
                    if (byte == '&') {
                        self.beginReference(.value);
                        return false;
                    }
                    if (byte == '<') return self.problem(.unexpected_byte, at, .{ .expected = .attribute_value });
                    self.offset += 1;
                    if (byte == self.quote) {
                        const attribute = self.token(.attribute);
                        self.state = .after_value;
                        return attribute;
                    }
                },
                .after_value, .attributes => {
                    if (whitespace(byte)) {
                        self.offset += 1;
                        self.state = .attributes;
                    } else if (byte == '>') {
                        self.start = at;
                        self.offset += 1;
                        return self.token(.head_end);
                    } else if (byte == '/') {
                        self.start = at;
                        self.offset += 1;
                        self.state = .attribute_slash;
                    } else if (self.state == .attributes and isNameStart(byte)) {
                        self.name_start = at;
                        self.offset += 1;
                        self.state = .attribute_name;
                    } else return self.problem(.unexpected_byte, at, .{ .expected = .attribute_separator });
                },
                .attribute_slash => {
                    if (byte != '>') return self.problem(.unexpected_byte, at, .{ .expected = .closing_angle });
                    self.offset += 1;
                    return self.token(.empty_end);
                },
                .bang => switch (byte) {
                    '-' => {
                        self.offset += 1;
                        self.state = .comment_start;
                    },
                    '[' => {
                        self.offset += 1;
                        self.marker_index = 0;
                        self.state = .cdata_start;
                    },
                    else => return self.unsupported(.declarations, self.start),
                },
                .comment_start => {
                    if (byte != '-') return self.problem(.unexpected_byte, at, .{ .expected = .comment_start });
                    self.offset += 1;
                    self.state = .comment;
                },
                .comment => {
                    self.offset += 1;
                    if (byte == '-') self.state = .comment_dash;
                },
                .comment_dash => {
                    self.offset += 1;
                    self.state = if (byte == '-') .comment_end else .comment;
                },
                .comment_end => {
                    if (byte != '>') return self.problem(.unexpected_byte, at, .{ .expected = .comment_end });
                    self.offset += 1;
                    return self.token(.comment);
                },
                .cdata_start => {
                    if (byte != "CDATA["[self.marker_index]) return self.problem(.unexpected_byte, at, .{ .expected = .cdata_start });
                    self.offset += 1;
                    self.marker_index += 1;
                    if (self.marker_index == 6) self.state = .cdata;
                },
                .cdata => {
                    self.offset += 1;
                    if (byte == ']') self.state = .cdata_bracket;
                },
                .cdata_bracket => {
                    self.offset += 1;
                    self.state = if (byte == ']') .cdata_end else .cdata;
                },
                .cdata_end => {
                    self.offset += 1;
                    if (byte == '>') return self.token(.cdata);
                    if (byte != ']') self.state = .cdata;
                },
                .reference_start => {
                    if (byte == '#') {
                        self.reference_value = 0;
                        self.offset += 1;
                        self.state = .reference_number_start;
                    } else if (isNameStart(byte)) {
                        self.offset += 1;
                        self.state = .reference_name;
                    } else return self.malformedReference(.missing_name);
                },
                .reference_name => {
                    if (byte == ';') {
                        self.offset += 1;
                        self.endReference();
                    } else if (isNameContinue(byte)) {
                        self.offset += 1;
                    } else return self.malformedReference(.missing_semicolon);
                },
                .reference_number_start, .reference_hex_start => {
                    if (self.state == .reference_number_start and byte == 'x') {
                        self.offset += 1;
                        self.state = .reference_hex_start;
                    } else if (digit(byte, if (self.state == .reference_hex_start) 16 else 10)) |value| {
                        self.reference_value = value;
                        self.offset += 1;
                        self.state = if (self.state == .reference_hex_start) .reference_hex else .reference_decimal;
                    } else return self.malformedReference(.missing_digits);
                },
                .reference_decimal, .reference_hex => {
                    if (byte == ';') {
                        self.offset += 1;
                        if (!referenceCharacter(self.reference_value)) return self.malformedReference(.invalid_character);
                        self.endReference();
                    } else if (digit(byte, if (self.state == .reference_hex) 16 else 10)) |value| {
                        // Saturation avoids overflow for arbitrarily many digits,
                        // while consuming the full candidate in linear time.
                        const radix: u32 = if (self.state == .reference_hex) 16 else 10;
                        self.reference_value = @min(0x110000, self.reference_value * radix + value);
                        self.offset += 1;
                    } else return self.malformedReference(.missing_semicolon);
                },
                .prefix, .prefix_done => unreachable,
            }
            return false;
        }
    };
}

/// Strict lexical cursor without a tree or allocation.
pub fn For(comptime backend: policy.ScannerBackend) type {
    return struct {
        const Self = @This();
        scanner: Scanner(backend, false, false),
        pub fn init(source: []const u8) Self {
            return .{ .scanner = .init(source) };
        }
        pub fn next(self: *Self) Result {
            _ = self.scanner.stepReady();
            return switch (self.scanner.ready) {
                .token => |t| .{ .token = t },
                .problem => |p| .{ .problem = p },
                // The standalone lexer has no reporting policy: materialize
                // its public problem only at this boundary.
                .unsupported => |u| .{ .problem = .{ .outcome = .{ .unsupported_feature = u.feature }, .diagnostic = u.finding() } },
                .malformed_reference => |d| blk: {
                    const p: result.Problem = .{ .outcome = .invalid_syntax, .diagnostic = d };
                    self.scanner.ready = .{ .problem = p };
                    self.scanner.done = true;
                    break :blk .{ .problem = p };
                },
            };
        }
    };
}
pub const Lexer = For(policy.defaults.scanner);

test "opening header preserves its spans while consuming the first attribute byte once" {
    const std = @import("std");
    const source = "<long-name x='1'/>";
    var scanner = Scanner(.scalar, true, true).init(source);
    var head: ScanResult = undefined;
    while (true) {
        if (scanner.stepReady()) {
            head = scanner.ready;
            break;
        }
    }
    try std.testing.expectEqual(.open_head, head.token.kind);
    try std.testing.expectEqualStrings("<long-name ", head.token.span.slice(source));
    try std.testing.expectEqualStrings("long-name", head.token.name.slice(source));
    const name_start: u32 = @intCast(std.mem.indexOfScalar(u8, source, 'x').?);
    try std.testing.expectEqual(name_start + 1, scanner.offset);
    try std.testing.expectEqual(scanner.offset, scanner.frontier);
    try std.testing.expectEqual(name_start, scanner.name_start);
    try std.testing.expect(!scanner.stepReady()); // reads '=', not 'x' again
    try std.testing.expectEqual(name_start + 2, scanner.offset);
    try std.testing.expectEqual(.before_value, scanner.state);
}

test "block runs add no scanner state or source-sized storage" {
    const std = @import("std");
    inline for (.{ false, true }) |metered| {
        try std.testing.expectEqual(@sizeOf(Scanner(.scalar, metered, true)), @sizeOf(Scanner(.block, metered, true)));
    }
}
