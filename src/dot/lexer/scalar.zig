//! The byte-at-a-time scanner: one resumable state machine over the source,
//! charging one credit per byte examined. It is the reference implementation
//! and the one every target can run; `lexer.zig` selects it or the block
//! scanner (`block.zig`) per target, and root.zig exposes only Token,
//! Result and the selected Lexer.
//!
//! Recognizes the current subset: every DOT keyword (`graph` maps to the
//! `undigraph` kind at reading time, `digraph`, `strict`, `node`, `edge`, and
//! `subgraph`); bare byte-oriented, numeral, and quoted identifiers;
//! `{`, `}`, `;`, `:`, `[`, `]`, `=`, `,`; the
//! edge operators `--` and `->`; whitespace (space, tab, LF, CRLF, CR);
//! and comments (`//`, `/* ... */`, and `#` through the physical line end).
//! Comments are skipped by default; ScannerWithComments exposes them.
//! See docs/SUPPORTED_SYNTAX.md for the comment and physical-location policy.
//!
//! Guarantees:
//! - Spans borrow from the caller's source; no allocation ever (R-MEM-001).
//! - State is instance-owned (R-ROB-003); no OS or filesystem access.
//! - Every `next` call either consumes input or returns a terminal result
//!   (`eof` or a failure); the lexer cannot loop forever.
//! - Every keyword tokenizes:
//!   whether `subgraph` legally introduces a subgraph or sits in an illegal
//!   grammar position is the parser's decision, which the lexer cannot
//!   make. HTML-like envelopes tokenize by angle depth; the parser owns the
//!   none/passthrough policy. Passthrough makes no inner-markup validity claim.

const std = @import("std");
const encoding = @import("parser_support").encoding;
const location = @import("parser_support").location;
const diagnostic = @import("../diagnostic.zig");

const types = @import("token.zig");
pub const Token = types.Token;
pub const Result = types.Result;
const Advance = types.Advance;
const isIdentifierByte = types.isIdentifierByte;
const keywordTag = types.keywordTag;

/// Ordinary lexing and internal parsing share one scanner implementation.
/// Metering and audit counters are compile-time choices, not per-byte flags.
pub const Lexer = StandaloneWithEncoding(.utf8, false);

/// Keep standalone lexical/name checks from adding callers to the parser's
/// hot scanner functions. Same states and layout, separate code generation;
/// no extra runtime flags. LLVM otherwise outlines parser work in mixed users.
pub fn StandaloneWithEncoding(comptime actual: encoding.Actual, comptime comments: bool) type {
    return ScannerConfigured(actual, false, false, true, comments, false, .standalone);
}

pub fn Scanner(comptime metered: bool, comptime audited: bool, comptime numeral_check: ?bool) type {
    return ScannerWithComments(metered, audited, numeral_check, false);
}

pub fn ScannerWithComments(comptime metered: bool, comptime audited: bool, comptime numeral_check: ?bool, comptime comments: ?bool) type {
    return ScannerWithEncoding(.utf8, metered, audited, numeral_check, comments);
}

pub fn ScannerWithEncoding(comptime actual: encoding.Actual, comptime metered: bool, comptime audited: bool, comptime numeral_check: ?bool, comptime comments: ?bool) type {
    return ScannerConfigured(actual, metered, audited, numeral_check, comments, false, .document);
}

/// Event consumers share states and accounting with Document parsing, while
/// keeping a separate code-generation identity. No extra fields or flags.
pub fn EventScannerWithEncoding(comptime actual: encoding.Actual, comptime metered: bool, comptime audited: bool, comptime numeral_check: ?bool, comptime comments: ?bool) type {
    return ScannerConfigured(actual, metered, audited, numeral_check, comments, false, .events);
}

const Consumer = enum { document, standalone, events };
fn ScannerConfigured(comptime actual: encoding.Actual, comptime metered: bool, comptime audited: bool, comptime numeral_check: ?bool, comptime comments: ?bool, comptime preview_boundaries: bool, comptime consumer: Consumer) type {
    const enc = encoding.Reader(actual);
    return struct {
        const Self = @This();
        pub const source_encoding = actual;

        /// Internal parser specialization; ordinary lexical callers pay nothing
        /// for the extra boundary retained while a concatenation is unfinished.
        pub fn WithPreviews() type {
            return ScannerConfigured(actual, metered, audited, numeral_check, comments, true, consumer);
        }
        const State = enum {
            trivia,
            slash,
            line_comment,
            block_comment,
            block_star,
            bare,
            dash,
            /// After `--`: distinguish a long operator from a negative numeral.
            double_dash,
            /// After `- `: whitespace inside an operator (`- >`, `- -`) is
            /// one diagnostic covering the whole thing, with a fix.
            dash_gap,
            leading_dot,
            integral,
            fraction,
            quoted,
            html,
            escape,
            // Transient microstep result, never persisted in self.state.
            ready,
        };
        const Trivia = enum { ordinary, after_part, after_plus };
        const Terminal = types.Terminal;

        source: []const u8,
        cursor: u32 = 0,
        anchor: u32 = 0,
        opener: u32 = 0,
        part_end: u32 = 0,
        // Mutually exclusive lexical states share one word.
        content: union { keyword: u64, html_depth: u32 } = .{ .keyword = 0 },
        flags: Token.Flags = .{},
        terminal_len: u32 = 0,
        state: State = .trivia,
        trivia: Trivia = .ordinary,
        terminal: Terminal = .none,
        found: ?u8 = null,
        initial: u8 = 0,
        ready_tag: Token.Tag = .eof,
        comment_state: if (comments == false) void else struct {
            span: location.Span = .{ .start = 0, .len = 0 },
            frontier: u32 = 0,
        } = if (comments == false) {} else .{},
        retain_comments: if (comments == null) bool else void = if (comments == null) false else {},
        /// Set when the token just produced is a numeral that runs directly
        /// into a letter or dot (`1e3`, `1.2.3`): the byte it runs into.
        /// The token stream is unchanged (Graphviz splits identically);
        /// `takeWarning` turns it into a `syntax_ambiguous_numeral`.
        ambiguous_numeral: if (numeral_check == false) void else ?u8 = if (numeral_check == false) {} else null,
        check_numerals: if (numeral_check == null) bool else void = if (numeral_check == null) true else {},

        source_frontier: if (metered) usize else void = if (metered) 0 else {},
        examinations: if (audited) usize else void = if (audited) 0 else {},

        pub fn init(source: []const u8) Self {
            var self = initRaw(source);
            if (self.terminal != .none) return self;
            // Only a leading byte order mark is source framing. Preserve its
            // bytes and count them in every later source offset.
            self.cursor = enc.bomLength(source) / enc.width;
            return self;
        }

        pub fn setNumeralCheck(self: *Self, enabled: bool) void {
            if (numeral_check == null) self.check_numerals = enabled;
        }

        pub fn setRetainComments(self: *Self, enabled: bool) void {
            if (comments == null) self.retain_comments = enabled;
        }

        fn keepsComments(self: *const Self) bool {
            return comments orelse self.retain_comments;
        }

        fn finishComment(self: *Self, end: u32) bool {
            if (comptime comments == false) return false;
            if (!self.keepsComments() or end <= self.comment_state.frontier) return false;
            // Quoted concatenation lookahead can revisit trailing trivia.
            // Publish each completed comment only once, without a queue.
            self.comment_state = .{ .span = .{ .start = self.opener, .len = end - self.opener }, .frontier = end };
            self.ready_tag = if (enc.scanByte(self.source, self.opener) == '#') .comment_hash_line else if (enc.scanByte(self.source, self.opener + 1) == '/') .comment_slash_line else .comment_block;
            self.state = .trivia;
            return true;
        }

        fn checksNumerals(self: *const Self) bool {
            return numeral_check orelse self.check_numerals;
        }

        /// Scan raw token bytes without document-level BOM handling. An
        /// identifier extracted from inside a document may start with BOM
        /// bytes; decoding must preserve them as ordinary identifier content.
        pub fn initRaw(source: []const u8) Self {
            var self: Self = .{ .source = source };
            // Refuse an oversized source before reading any of its bytes.
            if (source.len > location.max_source_len) self.terminal = .oversize;
            return self;
        }

        /// Error-recovery support: clear a latched failure and continue
        /// scanning past it, so the parser can resynchronize at the next
        /// statement boundary. The parser owns the policy; this only makes
        /// resumption sound:
        /// - a malformed operator, numeral, or stray byte is skipped whole;
        /// - a bad `+` concatenation resumes at the byte that followed it,
        ///   which starts a valid token;
        /// - an unterminated quote or comment, or a failure inside a quoted
        ///   identifier, jumps to end of input — the rest of the source is
        ///   the construct's body, and re-scanning it would only cascade.
        /// Never valid for source-range exhaustion.
        pub fn resumeAfterFailure(self: *Self) void {
            const anchor = self.anchor;
            const start = self.opener;
            const target: u32 = switch (self.terminal) {
                .block, .quote, .html_unterminated => @intCast(enc.units(self.source)),
                .concat => start,
                .invalid, .operator, .operator_long, .operator_spaced, .numeral => if (start == anchor) start + self.terminal_len else @intCast(enc.units(self.source)),
                .none, .eof, .oversize => unreachable,
            };
            // `fail` left the cursor at the token anchor.
            std.debug.assert(self.cursor == anchor and target >= anchor);
            self.cursor = target;
            self.terminal = .none;
            self.terminal_len = 0;
            self.found = null;
            self.state = .trivia;
            self.trivia = .ordinary;
        }

        /// The warning attached to the most recently produced token, if any,
        /// clearing it. Warnings never change the token stream or the
        /// outcome; the parser forwards them to the diagnostic sink.
        pub fn takeWarning(self: *Self) ?diagnostic.Diagnostic {
            if (comptime numeral_check == false) return null;
            const byte = self.ambiguous_numeral orelse return null;
            self.ambiguous_numeral = null;
            // No fix: the repair would quote the whole run (`"1e3"`), and
            // the scanner has not seen where the following token ends.
            return enc.scaled(diagnostic.Diagnostic, .{
                .code = .syntax_ambiguous_numeral,
                .span = .{ .start = self.anchor, .len = self.cursor - self.anchor },
                .details = .{ .ambiguous_numeral = byte },
            });
        }

        pub fn next(self: *Self) Result {
            return self.drive(false, 0).result.?;
        }

        /// The diagnostic for the latched failure. Valid only after `next`
        /// (or a bounded call) returned `.failure`; built from the saved
        /// terminal state, so calling it repeatedly costs nothing else.
        pub fn failureDiagnostic(self: *const Self) diagnostic.Diagnostic {
            std.debug.assert(self.terminal != .none and self.terminal != .eof);
            if (self.terminal == .oversize) return .{
                .code = .resource_capacity_exhausted,
                .span = .{ .start = 0, .len = 0 },
                .details = .{ .capacity = .{ .resource = .source_range, .limit = location.max_source_len } },
            };
            const span: location.Span = .{ .start = self.opener, .len = self.terminal_len };
            return enc.scaled(diagnostic.Diagnostic, .{
                .code = switch (self.terminal) {
                    .invalid => .syntax_invalid_byte,
                    .operator, .operator_long, .operator_spaced => .syntax_invalid_operator,
                    .numeral => .syntax_incomplete_numeral,
                    .block, .quote, .html_unterminated => .syntax_unterminated_construct,
                    .concat => .syntax_invalid_concatenation,
                    .none, .eof, .oversize => unreachable,
                },
                .span = span,
                .details = switch (self.terminal) {
                    .invalid => .{ .invalid_byte = self.found.? },
                    .operator => .{ .invalid_operator = .{ .found = self.found, .shape = .lone } },
                    .operator_long => .{ .invalid_operator = .{ .found = self.found, .shape = .long } },
                    .operator_spaced => .{ .invalid_operator = .{ .found = self.found, .shape = .spaced } },
                    .numeral => .{ .incomplete_numeral = self.found },
                    .block => .{ .unterminated = .block_comment },
                    .quote => .{ .unterminated = .quoted_identifier },
                    .concat => .{ .expected_string_part = self.found },
                    .html_unterminated => .{ .unterminated = .html_identifier },
                    .none, .eof, .oversize => unreachable,
                },
                // An over-long or spaced operator has exactly one repair:
                // the operator its last byte names. A lone '-' needs the
                // document kind, which the parser supplies.
                .fix = switch (self.terminal) {
                    .html_unterminated => if (self.content.html_depth == 1) .{
                        .span = .{ .start = @intCast(enc.units(self.source)), .len = 0 },
                        .edit = .{ .insert_before = .html_close },
                        .applicability = .maybe,
                    } else null,
                    .operator_long, .operator_spaced => .{
                        .span = span,
                        .edit = .{ .replace = if (self.found == '>') .directed_operator else .undirected_operator },
                        .applicability = .machine_applicable,
                    },
                    else => null,
                },
            });
        }

        // null means yield, never EOF. EOF remains an ordinary terminal token.
        pub inline fn nextBounded(self: *Self, budget: usize) Advance {
            if (!metered) @compileError("bounded calls require the metered scanner");
            return self.drive(true, budget);
        }

        /// Exactly the same examination as drive(true, 1), without the general
        /// budget loop. Cached terminal results still cost zero credits.
        pub inline fn nextStep(self: *Self) Advance {
            if (self.terminal != .none) return .{ .result = self.terminalResult(), .work_used = 0 };
            const ready = switch (self.state) {
                inline else => |state| ready: {
                    const next_state = self.microstep(state);
                    if (next_state == .ready) break :ready true;
                    // Save in the specialized branch; carrying a narrow State
                    // through the join adds masking/spills in optimized builds.
                    self.state = next_state;
                    break :ready false;
                },
            };
            // Materialize at one join, never once per lexical state.
            return .{ .result = if (ready) self.readyResult() else null, .work_used = 1 };
        }

        /// One resumable scan examination per credit; `drive(true, 1)` is the
        /// cancellable parser's safe point and may suspend an unmetered scanner.
        pub fn drive(self: *Self, comptime bounded: bool, budget: usize) Advance {
            if (self.terminal != .none) return .{ .result = self.terminalResult(), .work_used = 0 };
            var remaining = if (bounded) budget else {};
            scan_done: {
                // Ordinary next() never suspends: every nonterminal result
                // resets to trivia. Keep its hot entry statically known;
                // bounded scan calls (including cancellation safe points)
                // must resume the saved lexical state.
                scan: switch (if (bounded or metered) self.state else State.trivia) {
                    inline else => |state| {
                        while (true) {
                            if (bounded) {
                                if (remaining == 0) {
                                    self.state = state;
                                    return .{ .result = null, .work_used = budget };
                                }
                                remaining -= 1;
                            }
                            // Size optimization otherwise dispatches the state machine
                            // for every comment byte. Leave delimiters and EOF to
                            // microstep, and keep all counted scans byte-at-a-time.
                            if (comptime @import("builtin").mode == .small and enc.width == 1 and
                                !bounded and !metered and !audited and
                                (state == .line_comment or state == .block_comment))
                            {
                                var i: usize = self.cursor;
                                while (i < self.source.len) : (i += 1) {
                                    const b = self.source[i];
                                    if (if (state == .line_comment) b == '\r' or b == '\n' else b == '*') break;
                                }
                                self.cursor = @intCast(i);
                            }
                            const next_state = self.microstep(state);
                            if (next_state == .ready) break :scan_done;
                            if (next_state == state) continue;
                            if (bounded) continue :scan next_state;
                            // Keep transitions to known states direct instead
                            // of routing them through a computed jump table.
                            // Bounded calls retain the compact resume dispatch.
                            switch (next_state) {
                                inline else => |target| continue :scan target,
                            }
                        }
                    },
                }
            }
            // Materialize once, outside the comptime-expanded state branches.
            // Per-branch Result temporaries inflated the generated stack frame.
            return .{ .result = self.readyResult(), .work_used = if (bounded) budget - remaining else 0 };
        }

        /// The byte offset the scanner is at.
        pub fn here(self: *const Self) u32 {
            return self.cursor * enc.width;
        }

        // Single-step fetch; quotedRun accounts identically for bounded runs.
        // Keyword classification uses cached bytes.
        fn examine(self: *Self) ?u8 {
            if (audited) self.examinations += 1;
            const offset = self.cursor;
            if (offset >= enc.units(self.source)) return null;
            if (metered) self.source_frontier = @max(self.source_frontier, (@as(usize, offset) + 1) * enc.width);
            return enc.scanByte(self.source, offset);
        }

        fn consume(self: *Self) void {
            // Every caller consumes an existing byte (including the cached
            // slash after rewind). initRaw checks source.len <= maxInt(u32),
            // so cursor < source.len proves this increment cannot wrap.
            self.cursor +%= 1;
        }

        inline fn microstep(self: *Self, comptime state: State) State {
            // Return state constants directly. A mutable narrow-enum temporary
            // introduces per-byte spills/masking with Zig 0.16/LLVM on aarch64.
            const byte = self.examine();
            return self.microstepByte(state, byte);
        }

        const QuoteRun = struct { work: u32, next: State };
        // A run still charges each examined byte, including its first boundary.
        // Stop there: probing a vector past it would change pause frontiers.
        fn quotedRun(self: *Self, allowance: usize) QuoteRun {
            const start = self.cursor;
            if (start >= self.source.len) return .{ .next = self.microstep(.quoted), .work = 1 };
            const end: u32 = @intCast(start + @min(allowance, self.source.len - start));
            for (self.source[start..end], start..) |byte, at| {
                if (byte == 0 or byte == '"' or byte == '\\') {
                    const work = at - start + 1;
                    self.cursor = @intCast(at);
                    if (metered) self.source_frontier = @max(self.source_frontier, at + 1);
                    if (audited) self.examinations += work;
                    return .{ .next = self.microstepByte(.quoted, byte), .work = @intCast(work) };
                }
            }
            self.cursor = end;
            if (metered) self.source_frontier = @max(self.source_frontier, end);
            if (audited) self.examinations += end - start;
            return .{ .next = .quoted, .work = end - start };
        }

        pub fn advanceQuoted(self: *Self, budget: usize) struct { work: u32, failed: bool } {
            if (!metered) @compileError("quoted runs require the metered scanner");
            std.debug.assert(budget > 0);
            if (enc.width != 1 or self.state != .quoted or self.terminal != .none) return .{ .work = 0, .failed = false };
            const run = self.quotedRun(budget);
            if (run.next != .ready) self.state = run.next;
            // A quote moves to concatenation trivia; only a failure is ready.
            return .{ .work = run.work, .failed = run.next == .ready };
        }

        inline fn microstepByte(self: *Self, comptime state: State, byte: ?u8) State {
            switch (state) {
                .ready => unreachable,
                .trivia => {
                    if (byte) |b| switch (b) {
                        ' ', '\t', '\r', '\n' => self.consume(),
                        '#' => {
                            if (comptime comments != false) self.opener = self.cursor;
                            self.consume();
                            return .line_comment;
                        },
                        '/' => {
                            self.opener = self.cursor;
                            if (self.trivia == .ordinary) self.anchor = self.cursor;
                            self.consume();
                            return .slash;
                        },
                        else => return self.afterTrivia(byte),
                    } else return self.afterTrivia(null);
                },
                .slash => {
                    if (byte == '/' or byte == '*') {
                        self.consume();
                        return if (byte == '/') .line_comment else .block_comment;
                    } else {
                        // The slash was lookahead, not trivia. Restore its
                        // position and classify the cached introducer.
                        self.cursor = self.opener;
                        return self.afterTrivia('/');
                    }
                },
                .line_comment => {
                    if (byte) |b| {
                        self.consume();
                        if (b == '\r' or b == '\n') {
                            if (self.finishComment(self.cursor - 1)) return .ready;
                            return .trivia;
                        }
                    } else {
                        if (self.finishComment(self.cursor)) return .ready;
                        return self.afterTrivia(null);
                    }
                },
                .block_comment, .block_star => {
                    const b = byte orelse {
                        // Malformed trailing trivia belongs to the next token
                        // unless '+' has committed us to another quoted part.
                        if (self.trivia == .after_part) return self.finishString();
                        return self.fail(.block, self.opener, 2, null);
                    };
                    const closed = state == .block_star and b == '/';
                    self.consume();
                    if (closed and self.finishComment(self.cursor)) return .ready;
                    return if (closed) .trivia else if (b == '*') .block_star else .block_comment;
                },
                .bare => {
                    if (byte) |b| {
                        if (isIdentifierByte(b)) {
                            self.cacheKeyword(b);
                            self.consume();
                            return state;
                        }
                    }
                    // Other consumers must not outline the Document parser's
                    // keyword classifier in size-optimized builds.
                    return self.finish(@call(if (consumer != .document) .always_inline else .auto, keywordTag, .{ self.content.keyword, self.cursor - self.anchor }));
                },
                .dash => {
                    if (byte) |b| switch (b) {
                        '>' => {
                            self.consume();
                            return self.finish(.edge_directed);
                        },
                        '-' => {
                            self.consume();
                            return .double_dash;
                        },
                        '0'...'9' => {
                            self.consume();
                            return .integral;
                        },
                        '.' => {
                            self.consume();
                            return .leading_dot;
                        },
                        ' ', '\t' => {
                            // Look past the gap: `- >` is a spaced operator.
                            self.found = b;
                            self.consume();
                            return .dash_gap;
                        },
                        else => {},
                    };
                    // `a -b`, `-` at EOF: the operator is incomplete. Legal
                    // DOT bytes, wrong shape.
                    return self.fail(.operator, self.anchor, 1, byte);
                },
                .dash_gap => {
                    if (byte) |b| switch (b) {
                        ' ', '\t' => {
                            self.consume();
                            return state;
                        },
                        '>', '-' => {
                            // `- >` / `- -`: one diagnostic over the whole
                            // run, so the fix can replace it outright.
                            self.consume();
                            const len = self.cursor - self.anchor;
                            return self.fail(.operator_spaced, self.anchor, len, b);
                        },
                        else => {},
                    };
                    // `a - b`: a lone dash; `found` is the byte after it.
                    return self.fail(.operator, self.anchor, 1, self.found);
                },
                .double_dash => {
                    if (self.cursor - self.anchor > 2) {
                        // Position distinguishes `---` from `---.`. Reusing
                        // this cold state keeps the ordinary dispatch unchanged;
                        // every lookahead still consumes one charged step.
                        if (byte) |b| {
                            if (std.ascii.isDigit(b)) {
                                self.cursor = self.anchor + 2;
                                return self.finish(.edge_undirected);
                            }
                            if (self.cursor - self.anchor == 3 and b == '.') {
                                self.consume();
                                return state;
                            }
                        }
                        return self.fail(.operator_long, self.anchor, 3, '-');
                    }
                    if (byte == '-') {
                        self.consume();
                        return state;
                    }
                    if (byte == '>') {
                        // `-->`: one over-long operator and one repair.
                        self.consume();
                        return self.fail(.operator_long, self.anchor, 3, byte);
                    }
                    return self.finish(.edge_undirected);
                },
                .leading_dot => {
                    if (byte) |b| {
                        if (std.ascii.isDigit(b)) {
                            self.consume();
                            return .fraction;
                        }
                    }
                    // `.` or `-.` without a digit: the numeral is incomplete.
                    const len = self.cursor - self.anchor;
                    return self.fail(.numeral, self.anchor, len, byte);
                },
                .integral, .fraction => {
                    if (byte) |b| {
                        if (std.ascii.isDigit(b)) {
                            self.consume();
                            return state;
                        }
                        if (state == .integral and b == '.') {
                            self.consume();
                            return .fraction;
                        }
                        // Maximal munch ends the numeral here, exactly as
                        // Graphviz does — and Graphviz warns when the next
                        // byte could have been meant as part of it.
                        if (comptime numeral_check != false) {
                            if (self.checksNumerals() and (isIdentifierByte(b) or b == '.')) self.ambiguous_numeral = b;
                        }
                    }
                    return self.finish(.identifier);
                },
                .html => {
                    const b = byte orelse return self.fail(.html_unterminated, self.opener, 1, null);
                    self.consume();
                    switch (b) {
                        '<' => self.content.html_depth += 1,
                        '>' => {
                            self.content.html_depth -= 1;
                            if (self.content.html_depth == 0) {
                                self.part_end = self.cursor;
                                self.trivia = .after_part;
                                return .trivia;
                            }
                        },
                        else => {},
                    }
                },
                .quoted, .escape => {
                    const b = byte orelse return self.fail(.quote, self.opener, 1, null);
                    if (b == 0) return self.fail(.invalid, self.cursor, 1, b);
                    self.consume();
                    if (state == .escape) {
                        return .quoted;
                    } else switch (b) {
                        '\\' => return .escape,
                        '"' => {
                            self.part_end = self.cursor;
                            self.trivia = .after_part;
                            return .trivia;
                        },
                        else => {},
                    }
                },
            }
            return state;
        }

        inline fn afterTrivia(self: *Self, byte: ?u8) State {
            switch (self.trivia) {
                .after_part => {
                    if (byte != '+') return self.finishString();
                    self.consume();
                    // While awaiting the next operand, retain the consumed '+'
                    // boundary independently of subsequent whitespace/comments.
                    if (preview_boundaries) self.part_end = self.cursor;
                    self.trivia = .after_plus;
                    self.flags.concatenated = true;
                    return .trivia;
                },
                .after_plus => {
                    if (byte != '"' and byte != '<') return self.fail(.concat, self.cursor, if (byte == null) 0 else 1, byte);
                    self.opener = self.cursor;
                    self.consume();
                    if (byte == '<') {
                        self.flags.has_html = true;
                        self.content = .{ .html_depth = 1 };
                        return .html;
                    }
                    return .quoted;
                },
                .ordinary => {},
            }
            self.anchor = self.cursor;
            self.flags = .{};
            const b = byte orelse {
                self.terminal = .eof;
                return .ready;
            };
            self.initial = b;
            switch (b) {
                '{', '}', ';', ':', '[', ']', '=', ',' => {
                    self.consume();
                    return self.finish(switch (b) {
                        '{' => .left_brace,
                        '}' => .right_brace,
                        ';' => .semicolon,
                        ':' => .colon,
                        '[' => .left_bracket,
                        ']' => .right_bracket,
                        '=' => .equals,
                        ',' => .comma,
                        else => unreachable,
                    });
                },
                'A'...'Z', 'a'...'z', '_', 0x80...0xff => {
                    self.content = .{ .keyword = 0 };
                    self.cacheKeyword(b);
                    self.consume();
                    return .bare;
                },
                '-' => {
                    self.consume();
                    return .dash;
                },
                '.' => {
                    self.consume();
                    return .leading_dot;
                },
                '0'...'9' => {
                    self.consume();
                    return .integral;
                },
                '"' => {
                    self.opener = self.cursor;
                    self.consume();
                    return .quoted;
                },
                '<' => {
                    self.opener = self.cursor;
                    self.flags.has_html = true;
                    self.content = .{ .html_depth = 1 };
                    self.consume();
                    return .html;
                },
                else => return self.fail(.invalid, self.cursor, 1, b),
            }
        }

        fn cacheKeyword(self: *Self, byte: u8) void {
            // Keywords contain only ASCII letters. Folding bit 5 also changes
            // '_', but it cannot turn a non-letter into a keyword letter.
            // Keep the last eight bytes; length independently rejects long IDs.
            self.content.keyword = types.foldKeywordByte(self.content.keyword, byte);
        }

        fn finishString(self: *Self) State {
            // Trivia is examined speculatively but excluded from the raw span.
            // Revisit it once on the next token, never once per resumed call.
            self.cursor = self.part_end;
            return self.finish(.identifier);
        }

        fn finish(self: *Self, tag: Token.Tag) State {
            self.state = .trivia;
            self.trivia = .ordinary;
            self.ready_tag = tag;
            return .ready;
        }

        fn readyResult(self: *const Self) Result {
            if (self.terminal != .none) return self.terminalResult();
            if (comptime comments != false) switch (self.ready_tag) {
                .comment_slash_line, .comment_block, .comment_hash_line => return .{ .token = .{ .tag = self.ready_tag, .span = enc.scaled(location.Span, self.comment_state.span) } },
                else => {},
            };
            return .{ .token = .{
                .tag = self.ready_tag,
                .span = .{ .start = self.anchor * enc.width, .len = (self.cursor - self.anchor) * enc.width },
                .flags = self.flags,
            } };
        }

        fn fail(self: *Self, kind: Terminal, start: u32, len: u32, found: ?u8) State {
            self.terminal = kind;
            self.opener = start;
            self.terminal_len = len;
            self.found = found;
            self.cursor = self.anchor;
            return .ready;
        }

        fn terminalResult(self: *const Self) Result {
            if (self.terminal == .eof) return .{ .token = .{
                .tag = .eof,
                .span = .{ .start = self.cursor * enc.width, .len = 0 },
            } };
            return .failure;
        }
    };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

fn lineOf(source: []const u8, span: location.Span) u32 {
    return span.locate(source).line;
}
fn columnOf(source: []const u8, span: location.Span) u32 {
    return span.locate(source).byte_column;
}

test "ordinary token completion restores the known entry state" {
    var scanner = Lexer.init("graph {a[x=1] b--c; \"q\" + \"r\" /*tail*/}");
    while (true) {
        const result = scanner.next();
        try expect(result == .token);
        if (result.token.tag == .eof) break;
        try expectEqual(Lexer.State.trivia, scanner.state);
        try expectEqual(Lexer.Trivia.ordinary, scanner.trivia);
    }
}

test "unbounded next on a metered scanner resumes saved continuation" {
    const sources = [_][]const u8{
        "/*pre*/ graph {a--b[x=-.5]}",
        "\"a\" /*join*/ + \"b\" tail",
        "\"a\\\"b\" //tail\r\n z",
        "/*unterminated",
        "\"a\" + x",
        "a\xff",
    };
    for (sources) |source| for (0..source.len + 3) |budget| {
        var reference = Lexer.init(source);
        var scanner = AuditedLexer.init(source);
        const first = scanner.nextBounded(budget);
        var result = first.result orelse scanner.next();
        while (true) {
            try std.testing.expectEqualDeep(reference.next(), result);
            if (result == .failure or result.token.tag == .eof) break;
            result = scanner.next();
        }
        try std.testing.expectEqualDeep(result, scanner.next());
    };
}

test "one-credit calls expose every lexical continuation and trivia mode" {
    var states = std.EnumSet(AuditedLexer.State).empty;
    var trivia_modes = std.EnumSet(AuditedLexer.Trivia).empty;
    for ([_][]const u8{
        "<x>+<<y>>;",
        " \r\n#x\r//y\n/*z**/a;",
        "a\xff;",
        "-1.2 -.5 .1 1->2 3--4 5-->6",
        "7 - > 8",
        "a---1 a---.5 a---b",
        "\"a\\\"b\" /*glue*/ + \"c\" x",
    }) |source| {
        var lexer = AuditedLexer.init(source);
        while (true) {
            states.insert(lexer.state);
            trivia_modes.insert(lexer.trivia);
            const report = lexer.nextBounded(1);
            if (report.result) |result| {
                if (result == .failure or result.token.tag == .eof) break;
            }
        }
    }
    var persistent_states = std.EnumSet(AuditedLexer.State).full;
    persistent_states.remove(.ready);
    try expectEqual(persistent_states, states);
    try expectEqual(std.EnumSet(AuditedLexer.Trivia).full, trivia_modes);
}

test "random byte streams preserve bounded partition equivalence" {
    const alphabet = "agN1.-/>\"*+#\\\r\n\t\x00\xff";
    var data: [96]u8 = undefined;
    var random = std.Random.DefaultPrng.init(0x626f756e646564);
    for (0..2000) |_| {
        const len = random.random().uintLessThan(usize, data.len + 1);
        for (data[0..len]) |*byte| byte.* = alphabet[random.random().uintLessThan(usize, alphabet.len)];
        const whole = try checkPartition(data[0..len], &.{std.math.maxInt(usize)});
        try expectEqual(whole, try checkPartition(data[0..len], &.{ 0, 1, 2, 0, 11 }));
    }
}

const AuditedLexer = Scanner(true, true, true);

fn checkPartition(source: []const u8, budgets: []const usize) !usize {
    var reference = Lexer.init(source);
    var bounded = AuditedLexer.init(source);
    var calls: usize = 0;
    var total: usize = 0;
    var frontier: usize = 0;
    while (true) {
        const budget = budgets[calls % budgets.len];
        calls += 1;
        const before = bounded.examinations;
        const report = bounded.nextBounded(budget);
        try expect(bounded.state != .ready);
        try expect(report.work_used <= budget);
        try expectEqual(report.work_used, bounded.examinations - before);
        try expect(bounded.source_frontier >= frontier);
        try expect(bounded.source_frontier <= source.len);
        frontier = bounded.source_frontier;
        total += report.work_used;
        // A conservative linear bound catches token-prefix restarts on yield.
        try expect(total <= 4 * source.len + 16);
        if (report.result) |result| {
            try expectEqual(reference.next(), result);
            try expectEqual(reference.cursor, bounded.cursor);
            if (result == .failure) try std.testing.expectEqualDeep(reference.failureDiagnostic(), bounded.failureDiagnostic());
            if (result == .failure or result.token.tag == .eof) {
                const terminal_reads = bounded.examinations;
                inline for (.{ 0, 1, std.math.maxInt(usize) }) |after| {
                    const again = bounded.nextBounded(after);
                    try expectEqual(result, again.result.?);
                    try expectEqual(@as(usize, 0), again.work_used);
                    try expectEqual(terminal_reads, bounded.examinations);
                }
                return total;
            }
        } else {
            try expectEqual(budget, report.work_used);
        }
    }
}

test "metered scanner partitions preserve tokens diagnostics positions and total work" {
    const cases = [_][]const u8{
        "<x>+\"y\" <> <<a>text</a>> <\x00\xff> <unterminated",
        "",
        " \t\r\n\r\n",
        "graph { a -- b; x [label=\"hi\"]; }",
        "DiGraph STRICT SubGraph Node EDGE Graphical",
        "0 -0 123 -12 .5 -.5 12. -12.30 000.00 1->-2 3--4 1e3 1.2.3",
        "-",
        "-->",
        "---",
        "\xEF\xBB\xBFgraph {",
        "- >",
        "-  -",
        "- x",
        "-\t",
        "a - b; c - > d",
        "-",
        "-.",
        "-.x",
        ".",
        ".x",
        "+1",
        "/x",
        "/",
        "// comment\r\n# inline\ra /* ** / * */ -- b",
        "/* unterminated **",
        "a\xff_more",
        "\xff\x80tail",
        "<",
        ":",
        "\"a\\\"b\\\\c\\\r\nz\" /*glue*/ + // line\r\n\"d\" /*end*/ x",
        "\"a\"\"b\"",
        "\"a\"+}",
        "\"a\"+",
        "\"a\"+/*",
        "\"a\" /*",
        "\"a\"+ /",
        "\"a\" /x",
        "\"a\"+\"b\\",
        "\"a\x00b\"",
        "\"a\\\x00b\"",
    };
    for (cases) |source| {
        // Truncate at every byte, including delimiters and CR/LF pairs.
        for (0..source.len + 1) |end| {
            const input = source[0..end];
            const all = try checkPartition(input, &.{std.math.maxInt(usize)});
            try expectEqual(all, try checkPartition(input, &.{1}));
            try expectEqual(all, try checkPartition(input, &.{2}));
            try expectEqual(all, try checkPartition(input, &.{ 0, 1, 0, 7, 2, 0, 3 }));
        }
    }
}

test "zero credits leave every nonterminal continuation unchanged" {
    for ([_][]const u8{
        "\"a\\\r\nb\" /*glue*/ + \"c\"; /*tail*/",
        "<x>+<<y>>",
        "graph <x> /*glue*/ + \"y\" + <<z>> bare",
        "\"x\" + <<unfinished>",
    }) |source| {
        var lexer = AuditedLexer.init(source);
        while (true) {
            const before = lexer;
            const zero = lexer.nextBounded(0);
            try expectEqual(@as(?Result, null), zero.result);
            try expectEqual(@as(usize, 0), zero.work_used);
            inline for (comptime @typeInfo(@TypeOf(lexer)).@"struct".field_names) |field| {
                if (comptime std.mem.eql(u8, field, "content")) {
                    // Only these states resume using the union's saved value.
                    // Other states leave it dormant until a new part overwrites it.
                    switch (before.state) {
                        .bare => try expectEqual(before.content.keyword, lexer.content.keyword),
                        .html => try expectEqual(before.content.html_depth, lexer.content.html_depth),
                        else => {},
                    }
                } else try expectEqual(@field(before, field), @field(lexer, field));
            }
            const one = lexer.nextBounded(1);
            try expectEqual(@as(usize, 1), one.work_used);
            if (one.result) |result| {
                if (result == .failure or result.token.tag == .eof) break;
            }
        }
    }
}

test "frontier includes speculative trivia without claiming it in the token" {
    var lexer = AuditedLexer.init("\"a\" /* trailing */ x");
    var result: ?Result = null;
    while (result == null) result = lexer.nextBounded(1).result;
    try expectEqualStrings("\"a\"", result.?.token.span.slice(lexer.source));
    try expectEqual(@as(usize, 3), lexer.here());
    try expectEqual(lexer.source.len, lexer.source_frontier);
    const frontier = lexer.source_frontier;
    while (true) {
        const next = lexer.nextBounded(1);
        try expectEqual(frontier, lexer.source_frontier);
        if (next.result) |ready| {
            if (ready.token.tag == .eof) break;
        }
    }
}

test "megabyte lexical runs resume in linear work with constant state" {
    const size = 1024 * 1024;
    const buffer = try std.testing.allocator.alloc(u8, size + 32);
    defer std.testing.allocator.free(buffer);
    const cases = .{
        .{ "", ' ', "x" },
        .{ "", 'a', ";" },
        .{ "", '9', ";" },
        .{ "\xff", 'a', ";" },
        .{ "//", 'x', "\r\nx" },
        .{ "#", 'x', "\rx" },
        .{ "/*", '*', "/x" },
        .{ "/*", 'x', "" },
        .{ "<", 'x', ">;" },
        .{ "<", 'x', "" },
        .{ "\"", 'x', "\";" },
        .{ "\"", '\\', "\";" },
        .{ "\"", 'x', "" },
        .{ "\"a\" /*", 'x', "*/ + \"b\";" },
        .{ "\"a\" /*", 'x', "*/ x" },
        .{ "\"a\" /*", 'x', "" },
    };
    inline for (cases) |case| {
        @memcpy(buffer[0..case[0].len], case[0]);
        @memset(buffer[case[0].len..][0..size], case[1]);
        @memcpy(buffer[case[0].len + size ..][0..case[2].len], case[2]);
        const source = buffer[0 .. case[0].len + size + case[2].len];
        const one = try checkPartition(source, &.{1});
        try expectEqual(one, try checkPartition(source, &.{ 0, 17, 4096, 1 }));
    }
}

test "quoted runs charge every examination and stop at the first boundary" {
    for ([_][]const u8{
        "\"",
        "\"plain",
        "\"" ++ &@as([64]u8, @splat('a')) ++ "\" + \"tail\";",
        "\"" ++ &@as([17]u8, @splat('a')) ++ "\\\"tail\";",
        "\"" ++ &@as([16]u8, @splat('a')) ++ "\x00tail",
        "\"Straße 中文 😀\";",
    }) |source| for ([_]usize{ 1, 2, 15, 16, 17, 64, std.math.maxInt(usize) }) |budget| {
        var reference = AuditedLexer.init(source);
        _ = reference.nextBounded(1); // Opening quote.
        var run = reference;
        const batch = run.advanceQuoted(budget);
        try expect(batch.work > 0 and batch.work <= budget);
        for (0..batch.work) |_| _ = reference.nextBounded(1);
        try expectEqual(reference.examinations, run.examinations);
        try expectEqual(reference.source_frontier, run.source_frontier);
        try expectEqual(reference.cursor, run.cursor);
        try expectEqual(reference.state, run.state);
        try expectEqual(reference.terminal, run.terminal);
        try expectEqual(reference.trivia, run.trivia);
        try std.testing.expectEqualDeep(reference.next(), run.next());
    };
}

test "metering storage and source-examination instrumentation compile out" {
    try expectEqual(void, @FieldType(Lexer, "source_frontier"));
    try expectEqual(void, @FieldType(Lexer, "examinations"));
    try expectEqual(void, @FieldType(Scanner(true, false, true), "examinations"));
    try expectEqual(usize, @FieldType(Scanner(true, false, true), "source_frontier"));
    // One usize more, up to alignment padding (32-bit targets pad it to 8).
    const growth = @sizeOf(Scanner(true, false, true)) - @sizeOf(Lexer);
    try expect(growth >= @sizeOf(usize) and growth < @sizeOf(usize) + @alignOf(Lexer));
    // Fixed native-state guard, independent of source size; no allocation in
    // either scanner. Test buffers above are caller-owned fixture storage.
    // Exact documented native layouts are guarded in tests/layouts.zig;
    // this portable ceiling leaves headroom for target-dependent alignment.
    try expect(@sizeOf(Lexer) <= 96);
}

fn expectToken(lexer: *Lexer, tag: Token.Tag, text: []const u8) !void {
    const result = lexer.next();
    try expect(result == .token);
    try expectEqual(tag, result.token.tag);
    try expectEqualStrings(text, result.token.span.slice(lexer.source));
}

/// The next result must be a failure; returns its diagnostic.
fn expectFailure(lexer: anytype) !diagnostic.Diagnostic {
    try expect(lexer.next() == .failure);
    return lexer.failureDiagnostic();
}

fn expectInvalidByte(lexer: *Lexer, byte: u8) !void {
    const failure = try expectFailure(lexer);
    try expectEqual(diagnostic.Code.syntax_invalid_byte, failure.code);
    try expectEqual(byte, failure.details.invalid_byte);
}

fn expectInvalidOperator(lexer: *Lexer, text: []const u8, found: ?u8, shape: diagnostic.InvalidOperator.Shape) !void {
    const failure = try expectFailure(lexer);
    try expectEqual(diagnostic.Code.syntax_invalid_operator, failure.code);
    try expectEqual(found, failure.details.invalid_operator.found);
    try expectEqual(shape, failure.details.invalid_operator.shape);
    try expectEqualStrings(text, failure.span.slice(lexer.source));
    // Shape alone decides the repair of long and spaced operators.
    if (shape == .lone) {
        try expect(failure.fix == null);
    } else {
        const fix = failure.fix.?;
        try expectEqual(diagnostic.Applicability.machine_applicable, fix.applicability);
        try expectEqualStrings(text, fix.span.slice(lexer.source));
        try expectEqual(if (found == '>') diagnostic.Replacement.directed_operator else diagnostic.Replacement.undirected_operator, fix.edit.replace);
    }
}

fn expectIncompleteNumeral(lexer: *Lexer, text: []const u8, found: ?u8) !void {
    const failure = try expectFailure(lexer);
    try expectEqual(diagnostic.Code.syntax_incomplete_numeral, failure.code);
    try expectEqual(found, failure.details.incomplete_numeral);
    try expectEqualStrings(text, failure.span.slice(lexer.source));
}

test "empty input yields eof forever" {
    var lexer = Lexer.init("");
    try expectToken(&lexer, .eof, "");
    try expectToken(&lexer, .eof, "");
    try expectEqual(@as(u32, 0), lexer.here());
}

test "comments separate tokens without joining identifiers or operators" {
    var lexer = Lexer.init("/* header */graph// line\n{a/**/b/* /* not nested */--c;}// eof");
    try expectToken(&lexer, .keyword_graph, "graph");
    try expectToken(&lexer, .left_brace, "{");
    try expectToken(&lexer, .identifier, "a");
    try expectToken(&lexer, .identifier, "b");
    try expectToken(&lexer, .edge_undirected, "--");
    try expectToken(&lexer, .identifier, "c");
    try expectToken(&lexer, .semicolon, ";");
    try expectToken(&lexer, .right_brace, "}");
    try expectToken(&lexer, .eof, "");
    try expectToken(&lexer, .eof, "");

    var split_operator = Lexer.init("-/**/-");
    try expectInvalidOperator(&split_operator, "-", '/', .lone);
    var split_keyword = Lexer.init("gr/**/aph");
    try expectToken(&split_keyword, .identifier, "gr");
    try expectToken(&split_keyword, .identifier, "aph");
}

test "line comments accept EOF and all physical line endings" {
    inline for (.{ "//", "#" }) |prefix| {
        var eof = Lexer.init(prefix ++ " opaque /* \" @ \x00\xff");
        try expectToken(&eof, .eof, "");
        inline for (.{ "\n", "\r\n", "\r" }) |newline| {
            const source = prefix ++ " ignored" ++ newline ++ "x";
            var lexer = Lexer.init(source);
            const token = lexer.next().token;
            try expectEqual(Token.Tag.identifier, token.tag);
            try expectEqual(location.Location{
                .byte_offset = source.len - 1,
                .line = 2,
                .byte_column = 1,
            }, token.span.locate(source));
        }
    }
}

test "hash comments match Graphviz token-boundary behavior without remapping lines" {
    var lexer = Lexer.init("  # 42 \"elsewhere.dot\"\na# inline\nb");
    const a = lexer.next().token;
    try expectEqualStrings("a", a.span.slice(lexer.source));
    try expectEqual(@as(usize, 2), lineOf(lexer.source, a.span));
    const b = lexer.next().token;
    try expectEqualStrings("b", b.span.slice(lexer.source));
    try expectEqual(@as(usize, 3), lineOf(lexer.source, b.span));
}

test "block comments preserve mixed physical positions and opaque contents" {
    const source = "/*\r\n\r\n\n# // \" \x00\xff*/x";
    var lexer = Lexer.init(source);
    const token = lexer.next().token;
    try expectEqualStrings("x", token.span.slice(source));
    try expectEqual(location.locate(source, source.len - 1), token.span.locate(source));
    try expectEqual(@as(usize, 4), lineOf(lexer.source, token.span));
}

test "block comment truncation reports the opener on repeated calls" {
    const body = "/* body **/";
    for (2..body.len) |end| {
        var lexer = Lexer.init(body[0..end]);
        const first = try expectFailure(&lexer);
        try expectEqual(diagnostic.Code.syntax_unterminated_construct, first.code);
        try expectEqual(@as(u32, 0), first.span.start);
        try expectEqual(@as(usize, 2), first.span.len);
        try expectEqual(diagnostic.UnterminatedConstruct.block_comment, first.details.unterminated);
        try expectEqual(first, try expectFailure(&lexer));
        try expectEqual(first, try expectFailure(&lexer));
    }
    var complete = Lexer.init(body);
    try expectToken(&complete, .eof, "");
    var slash = Lexer.init("/");
    try expectInvalidByte(&slash, '/');
    var ordinary_slash = Lexer.init("/x");
    try expectInvalidByte(&ordinary_slash, '/');
}

test "unterminated comments preserve nonzero physical locations on repeated calls" {
    inline for (.{ "\n", "\r\n", "\r" }) |newline| {
        const source = "// ignored" ++ newline ++ "  /* x";
        var lexer = Lexer.init(source);
        const expected = location.locate(source, source.len - 4);
        const first = try expectFailure(&lexer);
        try expectEqual(expected, first.span.locate(source));
        try expectEqual(@as(usize, 2), lineOf(lexer.source, first.span));
        try expectEqual(@as(usize, 3), columnOf(lexer.source, first.span));
        try expectEqual(first, try expectFailure(&lexer));
        try expectEqual(expected.byte_offset, lexer.here());
    }
}

test "each milestone token lexes on its own" {
    inline for (.{
        .{ "graph", Token.Tag.keyword_graph },
        .{ "digraph", Token.Tag.keyword_digraph },
        .{ "strict", Token.Tag.keyword_strict },
        .{ "abc", Token.Tag.identifier },
        .{ "--", Token.Tag.edge_undirected },
        .{ "->", Token.Tag.edge_directed },
        .{ "{", Token.Tag.left_brace },
        .{ "}", Token.Tag.right_brace },
        .{ ";", Token.Tag.semicolon },
    }) |case| {
        var lexer = Lexer.init(case[0]);
        try expectToken(&lexer, case[1], case[0]);
        try expectToken(&lexer, .eof, "");
    }
}

test "keyword boundary: graphical is one identifier, not graph + ical" {
    var lexer = Lexer.init("graphical");
    try expectToken(&lexer, .identifier, "graphical");
    try expectToken(&lexer, .eof, "");

    var digraphs = Lexer.init("digraphs stricter");
    try expectToken(&digraphs, .identifier, "digraphs");
    try expectToken(&digraphs, .identifier, "stricter");
}

test "DOT keywords are case-independent" {
    var upper = Lexer.init("GRAPH");
    try expectToken(&upper, .keyword_graph, "GRAPH");

    var mixed = Lexer.init("Graph");
    try expectToken(&mixed, .keyword_graph, "Graph");

    var directed = Lexer.init("DiGraph STRICT");
    try expectToken(&directed, .keyword_digraph, "DiGraph");
    try expectToken(&directed, .keyword_strict, "STRICT");

    var deferred = Lexer.init("SubGraph Node EDGE");
    try expectToken(&deferred, .keyword_subgraph, "SubGraph");
    try expectToken(&deferred, .keyword_node, "Node");
    try expectToken(&deferred, .keyword_edge, "EDGE");
}

test "identifiers may contain underscores and digits after the first byte" {
    var lexer = Lexer.init("_a1B x9_");
    try expectToken(&lexer, .identifier, "_a1B");
    try expectToken(&lexer, .identifier, "x9_");
    try expectToken(&lexer, .eof, "");
}

test "every whitespace and newline combination separates tokens" {
    var lexer = Lexer.init("graph\t{\r\na ;\rb\n}  ");
    try expectToken(&lexer, .keyword_graph, "graph");
    try expectToken(&lexer, .left_brace, "{");

    const a = lexer.next();
    try expectEqual(Token.Tag.identifier, a.token.tag);
    try expectEqual(@as(usize, 2), lineOf(lexer.source, a.token.span));
    try expectEqual(@as(usize, 1), columnOf(lexer.source, a.token.span));

    try expectToken(&lexer, .semicolon, ";");

    const b = lexer.next();
    try expectEqual(Token.Tag.identifier, b.token.tag);
    try expectEqual(@as(usize, 3), lineOf(lexer.source, b.token.span));
    try expectEqual(@as(usize, 1), columnOf(lexer.source, b.token.span));

    const brace = lexer.next();
    try expectEqual(Token.Tag.right_brace, brace.token.tag);
    try expectEqual(@as(usize, 4), lineOf(lexer.source, brace.token.span));

    try expectToken(&lexer, .eof, "");
}

test "truncated operators fail; keyword prefixes are identifiers" {
    // '-' alone, or followed by anything but '-', '>', digit, '.', is a
    // malformed operator: legal DOT bytes in the wrong shape, reported as
    // such (never as an invalid byte) with the byte that broke it.
    var lone = Lexer.init("-");
    try expectInvalidOperator(&lone, "-", null, .lone);

    var stray = Lexer.init("-x");
    try expectInvalidOperator(&stray, "-", 'x', .lone);

    // A dash followed by whitespace and then nothing operator-like is a
    // lone dash; `found` is the byte after it.
    var dash = Lexer.init("a - b");
    try expectToken(&dash, .identifier, "a");
    try expectInvalidOperator(&dash, "-", ' ', .lone);
    var dash_end = Lexer.init("- ");
    try expectInvalidOperator(&dash_end, "-", ' ', .lone);

    // Whitespace inside the operator is one diagnostic over the whole run.
    var spaced = Lexer.init("a - > b");
    try expectToken(&spaced, .identifier, "a");
    try expectInvalidOperator(&spaced, "- >", '>', .spaced);
    var spaced_undirected = Lexer.init("a -\t\t- b");
    try expectToken(&spaced_undirected, .identifier, "a");
    try expectInvalidOperator(&spaced_undirected, "-\t\t-", '-', .spaced);

    // Over-long operators are one diagnostic covering the whole run.
    var long = Lexer.init("a --> b");
    try expectToken(&long, .identifier, "a");
    try expectInvalidOperator(&long, "-->", '>', .long);
    var triple = Lexer.init("---");
    try expectInvalidOperator(&triple, "---", '-', .long);
    // `--` directly followed by an identifier stays a valid operator.
    var tight = Lexer.init("a--b");
    try expectToken(&tight, .identifier, "a");
    try expectToken(&tight, .edge_undirected, "--");
    try expectToken(&tight, .identifier, "b");

    // Every proper prefix of "graph" is just a shorter identifier.
    inline for (.{ "g", "gr", "gra", "grap" }) |prefix| {
        var lexer = Lexer.init(prefix);
        try expectToken(&lexer, .identifier, prefix);
        try expectToken(&lexer, .eof, "");
    }
}

test "invalid leading bytes are reported with the byte itself" {
    inline for (.{ "@", "\x01", "\\", ")", "/x", "/" }) |source| {
        var lexer = Lexer.init(source);
        try expectInvalidByte(&lexer, source[0]);
    }
}

test "a dot without a following digit is an incomplete numeral" {
    // DOT numerals require a digit after a leading '.'. The span covers the
    // numeral prefix and the payload names the byte found instead.
    inline for (.{ .{ ".", null }, .{ ".x", 'x' }, .{ ". ", ' ' } }) |case| {
        var lexer = Lexer.init(case[0]);
        try expectIncompleteNumeral(&lexer, ".", case[1]);
    }
    // Same lookahead through a leading '-': `-.` needs a digit after '.'.
    inline for (.{ .{ "-.", null }, .{ "-.x", 'x' } }) |case| {
        var lexer = Lexer.init(case[0]);
        try expectIncompleteNumeral(&lexer, "-.", case[1]);
    }
}

test "numerals running into letters or dots warn without changing tokens" {
    // Graphviz: "syntax ambiguity - badly delimited number ... splits into
    // two tokens". Same split here, same warning, parse continues.
    var lexer = Lexer.init("1e3 1.2.3 12.x 7 8_ .5e 9 ");
    try expectToken(&lexer, .identifier, "1");
    const first = lexer.takeWarning().?;
    try expectEqual(diagnostic.Code.syntax_ambiguous_numeral, first.code);
    try expectEqual(@as(u8, 'e'), first.details.ambiguous_numeral);
    try expectEqualStrings("1", first.span.slice(lexer.source));
    try expectEqual(@as(?diagnostic.Diagnostic, null), lexer.takeWarning());
    try expectToken(&lexer, .identifier, "e3");
    try expectEqual(@as(?diagnostic.Diagnostic, null), lexer.takeWarning());
    try expectToken(&lexer, .identifier, "1.2");
    try expectEqual(@as(u8, '.'), lexer.takeWarning().?.details.ambiguous_numeral);
    try expectToken(&lexer, .identifier, ".3");
    try expectEqual(@as(?diagnostic.Diagnostic, null), lexer.takeWarning());
    try expectToken(&lexer, .identifier, "12.");
    try expectEqual(@as(u8, 'x'), lexer.takeWarning().?.details.ambiguous_numeral);
    try expectToken(&lexer, .identifier, "x");
    try expectToken(&lexer, .identifier, "7");
    try expectEqual(@as(?diagnostic.Diagnostic, null), lexer.takeWarning());
    try expectToken(&lexer, .identifier, "8");
    try expectEqual(@as(u8, '_'), lexer.takeWarning().?.details.ambiguous_numeral);
    try expectToken(&lexer, .identifier, "_");
    try expectToken(&lexer, .identifier, ".5");
    try expectEqual(@as(u8, 'e'), lexer.takeWarning().?.details.ambiguous_numeral);
    try expectToken(&lexer, .identifier, "e");
    try expectToken(&lexer, .identifier, "9");
    try expectEqual(@as(?diagnostic.Diagnostic, null), lexer.takeWarning());
    try expectToken(&lexer, .eof, "");
}

test "a source longer than the 32-bit position domain is refused unread" {
    if (@sizeOf(usize) <= @sizeOf(u32)) return error.SkipZigTest;
    // A slice whose length exceeds the domain; its bytes are never read,
    // so the address only has to be non-null.
    const base: [*]const u8 = @ptrFromInt(4096);
    const huge: []const u8 = base[0 .. @as(usize, std.math.maxInt(u32)) + 1];
    var lexer = Lexer.init(huge);
    const failure = try expectFailure(&lexer);
    try expectEqual(diagnostic.Code.resource_capacity_exhausted, failure.code);
    try expectEqual(diagnostic.Capacity.Resource.source_range, failure.details.capacity.resource);
    try expectEqual(location.max_source_len, failure.details.capacity.limit);
    try expectEqual(failure, try expectFailure(&lexer));
}

test "a leading UTF-8 byte order mark is skipped, keeping byte columns honest" {
    var lexer = Lexer.init("\xEF\xBB\xBFgraph {");
    const result = lexer.next();
    try expect(result == .token);
    try expectEqual(Token.Tag.keyword_graph, result.token.tag);
    try expectEqual(@as(usize, 3), result.token.span.start);
    try expectEqual(@as(usize, 1), lineOf(lexer.source, result.token.span));
    try expectEqual(@as(usize, 4), columnOf(lexer.source, result.token.span));
    try expectToken(&lexer, .left_brace, "{");
    // Only at the very start: elsewhere the bytes are a non-ASCII run.
    var inner = Lexer.init("a \xEF\xBB\xBFb");
    try expectToken(&inner, .identifier, "a");
    try expectToken(&inner, .identifier, "\xEF\xBB\xBFb");
    // A BOM alone is an empty document.
    var alone = Lexer.init("\xEF\xBB\xBF");
    try expectToken(&alone, .eof, "");
}

test "bare identifiers preserve UTF-8 Latin-1 and arbitrary high bytes" {
    inline for (.{ "é", "東京", "caf\xe9", "\x80\xff", "\xc0\xaf", "e\xcc\x81" }) |raw| {
        var lexer = Lexer.init(raw);
        try expectToken(&lexer, .identifier, raw);
        try expectToken(&lexer, .eof, "");
    }

    // One source range covers the complete mixed identifier, in bytes.
    var mixed = Lexer.init("caf\xC3\xA9 x");
    const token = mixed.next().token;
    try expectEqual(Token.Tag.identifier, token.tag);
    try expectEqual(@as(u32, 0), token.span.start);
    try expectEqual(@as(u32, 5), token.span.len);
    try expectToken(&mixed, .identifier, "x");
    try expectToken(&mixed, .eof, "");

    var leading_run = Lexer.init("\xC3\xA9tat;");
    try expectToken(&leading_run, .identifier, "état");
    try expectToken(&leading_run, .semicolon, ";");

    // Controls do not become identifier bytes or get silently swallowed.
    inline for (.{ "\x00", "\x01", "\x1b", "\x7f" }) |control| {
        var lexer = Lexer.init("café" ++ control);
        try expectToken(&lexer, .identifier, "café");
        try expectInvalidByte(&lexer, control[0]);
    }
}

test "HTML-like identifiers are ordinary identifiers" {
    var lexer = Lexer.init("<html>");
    try expectToken(&lexer, .identifier, "<html>");
    try expectToken(&lexer, .eof, "");
}

test "numerals are maximal textual IDs and preserve adjacent operators" {
    inline for (.{ "0", "-0", "123", "-12", ".5", "-.5", "12.", "-12.30", "000.00" }) |raw| {
        var lexer = Lexer.init(raw);
        try expectToken(&lexer, .identifier, raw);
        try expectToken(&lexer, .eof, "");
    }
    var lexer = Lexer.init("1->-2 3--4 1e3 1.2.3");
    try expectToken(&lexer, .identifier, "1");
    try expectToken(&lexer, .edge_directed, "->");
    try expectToken(&lexer, .identifier, "-2");
    try expectToken(&lexer, .identifier, "3");
    try expectToken(&lexer, .edge_undirected, "--");
    try expectToken(&lexer, .identifier, "4");
    try expectToken(&lexer, .identifier, "1");
    try expectToken(&lexer, .identifier, "e3");
    try expectToken(&lexer, .identifier, "1.2");
    try expectToken(&lexer, .identifier, ".3");
    try expectToken(&lexer, .eof, "");
    var positive = Lexer.init("+1");
    try expectInvalidByte(&positive, '+');
}

test "quoted identifiers include concatenations but exclude trailing trivia" {
    const raw = "\"gr\" /* \" */ + // \"\r\n \"aph\"";
    var lexer = Lexer.init(raw ++ " /* trailing */ -> \"b\"");
    try expectToken(&lexer, .identifier, raw);
    try expectEqual(@as(usize, raw.len), lexer.here());
    try expectToken(&lexer, .edge_directed, "->");
    try expectToken(&lexer, .identifier, "\"b\"");
    try expectToken(&lexer, .eof, "");
    var adjacent = Lexer.init("\"a\"\"b\"");
    try expectToken(&adjacent, .identifier, "\"a\"");
    try expectToken(&adjacent, .identifier, "\"b\"");
}

test "quoted content preserves physical positions and accepts opaque non-NUL bytes" {
    inline for (.{ "\n", "\r\n", "\r" }) |newline| {
        const raw = "\"a\\" ++ newline ++ "b" ++ newline ++ "// /* # \x01\x7f\xff\"";
        var lexer = Lexer.init(raw ++ " x");
        try expectToken(&lexer, .identifier, raw);
        const next = lexer.next().token;
        try expectEqual(location.locate(lexer.source, raw.len + 1), next.span.locate(lexer.source));
        try expectEqual(@as(usize, 3), lineOf(lexer.source, next.span));
    }
    inline for (.{ "\"a\x00b\"", "\"a\\\x00b\"" }) |raw| {
        var lexer = Lexer.init(raw);
        const failure = try expectFailure(&lexer);
        try expectEqual(diagnostic.Code.syntax_invalid_byte, failure.code);
        try expectEqual(@as(u8, 0), failure.details.invalid_byte);
        try expectEqualStrings("\x00", failure.span.slice(raw));
        try expectEqual(failure, try expectFailure(&lexer));
    }
}

test "unterminated strings report their own opener including later concatenated parts" {
    const raw = "\"a\\\"b\\\\c\"";
    for (1..raw.len) |end| {
        var lexer = Lexer.init(raw[0..end]);
        const failure = try expectFailure(&lexer);
        try expectEqual(diagnostic.UnterminatedConstruct.quoted_identifier, failure.details.unterminated);
        try expectEqual(@as(usize, 0), failure.span.start);
        try expectEqual(@as(usize, 1), failure.span.len);
        try expectEqual(failure, try expectFailure(&lexer));
    }
    var lexer = Lexer.init("\"a\" +\r\n \"bc");
    const first = try expectFailure(&lexer);
    try expectEqual(@as(usize, 8), first.span.start);
    try expectEqual(@as(usize, 2), lineOf(lexer.source, first.span));
    try expectEqual(@as(usize, 2), columnOf(lexer.source, first.span));
    try expectEqual(first, try expectFailure(&lexer));
}

test "malformed concatenation distinguishes expected quote from unclosed comment" {
    inline for (.{ "\"a\"+", "\"a\"+b", "\"a\"+1", "\"a\"+}", "\"a\"++\"b\"" }) |raw| {
        var lexer = Lexer.init(raw);
        const first = try expectFailure(&lexer);
        try expectEqual(diagnostic.Code.syntax_invalid_concatenation, first.code);
        try expectEqual(@as(usize, 4), first.span.start);
        try expectEqual(if (raw.len == 4) @as(?u8, null) else raw[4], first.details.expected_string_part);
        try expectEqual(first, try expectFailure(&lexer));
    }
    var after_plus = Lexer.init("\"a\"+/*");
    const failure = try expectFailure(&after_plus);
    try expectEqual(diagnostic.UnterminatedConstruct.block_comment, failure.details.unterminated);
    try expectEqual(@as(usize, 4), failure.span.start);
    var trailing = Lexer.init("\"a\" /*");
    try expectToken(&trailing, .identifier, "\"a\"");
    try expectEqual(diagnostic.UnterminatedConstruct.block_comment, (try expectFailure(&trailing)).details.unterminated);
}

test "failures are terminal and idempotent" {
    var lexer = Lexer.init("graph @ x");
    try expectToken(&lexer, .keyword_graph, "graph");

    const first = try expectFailure(&lexer);
    const second = try expectFailure(&lexer);
    try expectEqual(first.code, second.code);
    try expectEqual(first.span.start, second.span.start);
    try expectEqual(first.details.invalid_byte, second.details.invalid_byte);
}

test "full milestone document produces the expected token stream" {
    const source = "graph {\n    a;\n    b;\n    a -- b;\n}\n";
    var lexer = Lexer.init(source);

    try expectToken(&lexer, .keyword_graph, "graph");
    try expectToken(&lexer, .left_brace, "{");
    try expectToken(&lexer, .identifier, "a");
    try expectToken(&lexer, .semicolon, ";");
    try expectToken(&lexer, .identifier, "b");
    try expectToken(&lexer, .semicolon, ";");
    try expectToken(&lexer, .identifier, "a");

    const op = lexer.next();
    try expectEqual(Token.Tag.edge_undirected, op.token.tag);
    try expectEqual(@as(usize, 4), lineOf(lexer.source, op.token.span));
    try expectEqual(@as(usize, 7), columnOf(lexer.source, op.token.span));

    try expectToken(&lexer, .identifier, "b");
    try expectToken(&lexer, .semicolon, ";");
    try expectToken(&lexer, .right_brace, "}");
    try expectToken(&lexer, .eof, "");
}

test "colon punctuation stays separate from quoted content and trivia" {
    var lexer = Lexer.init("\"a:b\" :/**/p:n");
    try expectToken(&lexer, .identifier, "\"a:b\"");
    try expectToken(&lexer, .colon, ":");
    try expectToken(&lexer, .identifier, "p");
    try expectToken(&lexer, .colon, ":");
    try expectToken(&lexer, .identifier, "n");
    try expectToken(&lexer, .eof, "");
}
