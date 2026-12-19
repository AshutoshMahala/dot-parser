//! Bind effective edge ports to declarations in retained label operands.
//! One budget covers attribute probes, DOT framing, association and decoding.
//! A match is provisional until every participating provider has finished.
const std = @import("std");
const support = @import("parser_support");
const encoding = support.encoding;
const Span = support.location.Span;
const association = @import("markup.zig");
const attr = @import("attribute_session.zig");
const execution = @import("execution_policy.zig");
const coverage = @import("coverage.zig");
const ports = @import("port_views.zig");
const r = @import("resources.zig");
const Error = r.Error || association.BindError || association.AssociationError || error{InvalidPortProvider};
const Side = enum { tail, head };
const BindingReason = enum {
    orientation,
    port,
    shape,
    label,
    not_requested,
    pending,
    unavailable,
    unsupported_label,
    unsupported_form,
    rejected_label,
    incomplete_label,
    unreadable_name,
};
const direct = .{ .runtime_policy = false, .policy = execution.Policy{ .execution = .{ .cancellation = true } } };
const embedded = .{ .runtime_policy = false, .policy = execution.Policy{} };

const Fingerprint = struct {
    hash: u64 = 0xcbf29ce484222325,
    count: u32 = 0,
    fn add(self: *@This(), cp: u21) void {
        self.hash = (self.hash ^ cp) *% 0x100000001b3;
        self.count += 1;
    }
    fn eql(self: @This(), other: @This()) bool {
        return self.count == other.count and self.hash == other.hash;
    }
};

/// Name emits UTF-8 bytes, one bounded transition at a time. Reassemble
/// scalars so that comparison never depends on the physical source encoding.
fn Scalars(comptime caps: encoding.Capabilities) type {
    return struct {
        name: @import("lowering_primitives.zig").Name(caps),
        bytes: [4]u8 = undefined,
        buffered: u3 = 0,
        needed: u3 = 0,
        const Next = union(enum) { pending, end, invalid, scalar: u21 };
        fn step(self: *@This()) Error!Next {
            const value = self.name.step() catch |err| switch (err) {
                error.InvalidIdentifier => return .invalid,
                else => return err,
            };
            switch (value) {
                .pending => return .pending,
                .end => return if (self.buffered == 0) .end else .invalid,
                .byte => |b| {
                    if (self.buffered == 0) {
                        if (b < 128) return .{ .scalar = b };
                        if (self.name.actual == .ascii) return .invalid;
                        self.needed = std.unicode.utf8ByteSequenceLength(b) catch return .invalid;
                    }
                    self.bytes[self.buffered] = b;
                    self.buffered += 1;
                    if (self.buffered < self.needed) return .pending;
                    self.buffered = 0;
                    return .{ .scalar = std.unicode.utf8Decode(self.bytes[0..self.needed]) catch return .invalid };
                },
            }
        }
    };
}

fn BaseEdge(comptime Edge: type) type {
    if (@hasDecl(Edge, "attributeSessionView")) {
        if (!@typeInfo(@FieldType(Edge, "owner")).pointer.child.selection.attributes)
            @compileError("label port lookup requires materialization with attributes");
        return @typeInfo(@TypeOf(Edge.attributeSessionView)).@"fn".return_type.?;
    }
    if (!@hasDecl(Edge, "tailPort")) @compileError("label port lookup requires an edge view with attributes");
    return Edge;
}

pub fn For(comptime Host: type) type {
    const Entry = Host.MarkupResult;
    const P = Host.PortProvider;
    const Checked = Host.CheckResult;
    const can_delay = @FieldType(Checked, "_delayed") != void;
    return struct {
        pub const Target = struct {
            entry: *const Entry,
            id: u32,
            span: Span,

            pub fn declaration(self: Target) P.Declaration {
                return P.declaration(&self.entry.result, self.id).?;
            }
            pub fn nameSpan(self: Target) Span {
                return self.span;
            }
            pub fn envelope(self: Target) Span {
                return self.entry.envelope;
            }
        };
        pub const Binding = union(enum) {
            absent,
            missing,
            compass: ports.Compass,
            resolved: Target,
            ambiguous: struct { first: Target, second: Target },
            unknown: Unknown,

            /// Why lookup could not settle a binding. Shared across providers.
            pub const Reason = BindingReason;

            /// A provisional match borrows the same label as a resolved target.
            pub const Unknown = struct {
                reason: Reason,
                span: ?Span,
                uncertainty: ?coverage.Uncertainty = null,
                retained: ?Target = null,
            };
        };

        pub fn Methods(comptime Receiver: type) type {
            return struct {
                pub fn resolveTailPort(self: *const Receiver, edge: anytype, options: r.Options) Error!Binding {
                    return resolve(self, edge, .tail, options);
                }
                pub fn resolveHeadPort(self: *const Receiver, edge: anytype, options: r.Options) Error!Binding {
                    return resolve(self, edge, .head, options);
                }
                fn resolve(self: *const Receiver, edge: anytype, side: Side, options: r.Options) Error!Binding {
                    var op = try Operation(@TypeOf(edge), false, direct).init(self, edge, side, options);
                    defer op.deinit();
                    return switch (op.run().outcome.?) {
                        .success => |value| value,
                        .failure => |err| err,
                    };
                }
                pub fn portMatches(self: *const Receiver, edge: anytype, side: Side, options: r.Options) Error!Operation(@TypeOf(edge), true, direct) {
                    return Operation(@TypeOf(edge), true, direct).init(self, edge, side, options);
                }
            };
        }

        pub fn Sessions(comptime config: anytype) type {
            return struct {
                const Options = execution.OptionsFor(config);
                pub fn resolvePortSession(owner: anytype, edge: anytype, side: Side, options: Options) !Operation(@TypeOf(edge), false, config) {
                    return Operation(@TypeOf(edge), false, config).init(owner, edge, side, options);
                }
                pub fn portMatchesSession(owner: anytype, edge: anytype, side: Side, options: Options) !Operation(@TypeOf(edge), true, config) {
                    return Operation(@TypeOf(edge), true, config).init(owner, edge, side, options);
                }
            };
        }

        fn fold(cp: u21) u21 {
            const comparison: support.processor.PortComparison = P.comparison;
            return if (comparison == .ascii_case_insensitive and cp >= 'A' and cp <= 'Z') cp + 32 else cp;
        }

        fn Operation(comptime View: type, comptime stream: bool, comptime config: anytype) type {
            if (Entry == void) @compileError("label port lookup requires .retention.markup");
            if (P == void) @compileError("label port lookup requires a PortProvider (set .ports = true on the markup profile)");
            const Edge = BaseEdge(View);
            const Graph = @typeInfo(@TypeOf(@as(Edge, undefined).from().graph)).pointer.child;
            const partial = @hasField(Graph, "_data");
            const Data = if (partial) @FieldType(Graph, "_data") else Graph;
            const graph_caps = Data.source_capabilities;
            const Attribute = attr.Bound(Graph, graph_caps, false, embedded);
            // A UTF-8 graph can lower an ASCII document. A provider still
            // needs the original admission kind for logical decoding.
            const caps = graph_caps.merge(.{ .ascii = Host.source_capabilities.ascii });
            const baseline = comptime execution.resolve(.{}, config.policy);
            const has_hook = config.runtime_policy or baseline.cancellation;
            const Polling = support.execution.CancellationPolling(has_hook, if (config.runtime_policy) null else baseline.cancellation_interval);
            const Reader = union {
                ascii: if (caps.ascii) P.Reader(.ascii) else void,
                utf8: if (caps.utf8) P.Reader(.utf8) else void,
                utf16le: if (caps.utf16) P.Reader(.utf16le) else void,
                utf16be: if (caps.utf16) P.Reader(.utf16be) else void,
                utf32le: if (caps.utf32) P.Reader(.utf32le) else void,
                utf32be: if (caps.utf32) P.Reader(.utf32be) else void,
            };
            return struct {
                const Self = @This();
                pub const Outcome = union(enum) { success: Binding, failure: Error };
                pub const Progress = if (stream) struct {
                    work_used: u32,
                    total_work: u64,
                    target: ?Target,
                    matches_emitted: u32,
                    outcome: ?Outcome,
                } else struct { work_used: u32, total_work: u64, outcome: ?Outcome };
                const Stage = enum { attribute, endpoint, shape, operand, entries, pending, provider, declaration, open, read, compare, emit, finish };
                const Key = enum { port, shape, label };

                data: *const Data,
                node: Graph.NodeView,
                entries: []const Entry,
                pending: []const Span = &.{},
                fallback: Binding.Reason,
                closed: bool = false,
                context: P.Context,
                cancellation: if (has_hook) ?r.Cancellation else void,
                effective: if (config.runtime_policy) execution.Effective else void,
                max_work: u64,
                total_work: u64 = 0,
                outcome: ?Outcome = null,
                stage: Stage = .attribute,
                key: Key = .port,
                // Only one of these scans can be live. Reuse the storage
                // once the three single-key lookups have finished.
                work: union {
                    query: Attribute,
                    scan: struct {
                        entry: *const Entry = undefined,
                        cursor: P.Cursor = undefined,
                        previous_end: u32 = 0,
                        unreadable: ?Span = null,
                        item: @FieldType(support.processor.PortStep, "declaration") = undefined,
                        name: support.processor.Fragment = undefined,
                        reader: Reader = undefined,
                        equal: bool = false,
                        compared: u32 = 0,
                        scalar: u21 = undefined,
                        candidate_hash: Fingerprint = .{},
                        filtering: bool = false,
                    },
                },
                request_hash: Fingerprint = .{},
                unknown: ?Binding.Unknown = null,
                actual: encoding.Actual,
                value_span: Span = undefined,
                endpoint: Scalars(caps) = undefined,
                logical: Scalars(caps) = undefined,
                length: u32 = 0,
                colon: bool = false,
                compass: ports.Candidate = .{},
                shape: [7]u8 = undefined,
                shape_len: u4 = 0,
                operand: Span = undefined,
                lo: usize = 0,
                hi: usize = 0,
                first: ?Target = null,
                second: ?Target = null,
                target: ?Target = null,
                emitted: u32 = 0,

                fn init(owner: anytype, view: View, side: Side, options: anytype) (Error || if (config.runtime_policy) execution.ValidationError else error{})!Self {
                    const edge = if (View == Edge) view else view.attributeSessionView();
                    const node = if (side == .tail) edge.from() else edge.to();
                    const data = association.core(node.graph);
                    const effective = if (config.runtime_policy) try execution.effectiveFor(config, options) else baseline;
                    const hook = if (has_hook and effective.cancellation) options.cancellation else null;
                    if (hook) |h| if (h.requested()) return error.Cancelled;
                    var op: Self = .{
                        .data = data,
                        .node = node,
                        .entries = undefined,
                        .context = undefined,
                        .fallback = .not_requested,
                        .effective = if (config.runtime_policy) effective else {},
                        .cancellation = if (has_hook) hook else {},
                        .max_work = (options.limits orelse data.limits).max_work,
                        .actual = if (caps.ascii) data.source_info.encoding else @import("names.zig").reader(caps, data.source_info.encoding),
                        .work = .{ .query = try Attribute.init(edge, if (side == .tail) "tailport" else "headport", .{}) },
                    };
                    if (@hasField(@TypeOf(owner.*), "_children")) {
                        if (!owner._children.enabled) return error.MarkupRetentionDisabled;
                        const graph = owner.ir() orelse return error.DocumentUnavailable;
                        try association.checkSource(association.core(graph), data);
                        if (@intFromPtr(graph) != @intFromPtr(node.graph) or @TypeOf(graph) != @TypeOf(node.graph)) return error.InvalidHandle;
                        op.entries = owner._children.entries.items;
                        if (op.entries.len != 0) op.context = owner._children._port_context;
                        if (owner._children.retained) op.fallback = .unavailable;
                    } else {
                        const checked: *const Checked = owner.owner;
                        const doc = if (checked.dot.document) |*doc| doc else return error.DocumentUnavailable;
                        try association.checkSource(doc, data);
                        op.entries = checked.markupResults() orelse &.{};
                        if (op.entries.len != 0) op.context = checked._port_context;
                        if (can_delay and checked._delayed.mode == .passthrough) {
                            op.pending = checked.pendingMarkup();
                            op.closed = checked._delayed.closed;
                        } else if (checked.markup.requested) op.fallback = .unavailable;
                    }
                    if (partial) switch (edge.orientation()) {
                        .unknown => |gap| op.block(.orientation, gap.uncertainty.span, gap.uncertainty),
                        .known => {},
                    };
                    return op;
                }
                fn block(self: *Self, reason: Binding.Reason, span: ?Span, uncertainty: ?coverage.Uncertainty) void {
                    if (self.unknown == null) self.unknown = .{ .reason = reason, .span = span, .uncertainty = uncertainty };
                }
                fn beginKey(self: *Self, key: Key) Error!void {
                    self.key = key;
                    self.stage = .attribute;
                    self.work.query = try Attribute.init(self.node, @tagName(key), .{});
                }
                fn attribute(self: *Self) Error!void {
                    try attr.stepEmbedded(&self.work.query);
                    const done = self.work.query.outcome orelse return;
                    const answer = switch (done) {
                        .failure => |err| return err,
                        .success => |found| found,
                    };
                    const found = if (partial) switch (answer) {
                        .known => |value| value,
                        .unknown => |gap| blk: {
                            self.block(switch (self.key) {
                                .port => .port,
                                .shape => .shape,
                                .label => .label,
                            }, gap.uncertainty.span, gap.uncertainty);
                            break :blk gap.retained;
                        },
                    } else answer;
                    var span: ?Span = null;
                    if (found) |value| switch (value.resolved.value) {
                        .empty => {},
                        .written => |raw| span = raw,
                        .port => |ref| {
                            const syntax = @import("ports.zig").syntax(self.data, ref);
                            span = syntax.first;
                            self.colon = syntax.second != null;
                        },
                    };
                    self.value_span = span orelse {
                        if (self.key == .shape) return self.beginKey(.label);
                        self.stage = .finish;
                        return;
                    };
                    self.logical = .{ .name = .{ .actual = self.actual, .raw = self.value_span.slice(self.data.source) } };
                    switch (self.key) {
                        .port => {
                            self.endpoint = self.logical;
                            self.stage = .endpoint;
                        },
                        .shape => self.stage = .shape,
                        .label => {
                            if (!P.accepts_concatenation) {
                                const first = switch (self.actual) {
                                    inline else => |a| if (comptime caps.allows(a)) encoding.Reader(a).unit(self.logical.name.raw, 0) else unreachable,
                                };
                                if (first != '<') {
                                    self.stage = .finish;
                                    return;
                                }
                            }
                            self.stage = .operand;
                        },
                    }
                }

                fn endRequest(self: *Self) Error!void {
                    if (self.length == 0) {
                        if (self.colon) self.block(.unsupported_form, self.value_span, null);
                        self.stage = .finish;
                    } else try self.beginKey(.shape);
                }
                fn readRequest(self: *Self) Error!void {
                    switch (try self.logical.step()) {
                        .pending => {},
                        .end => try self.endRequest(),
                        .invalid => {
                            self.block(.unreadable_name, self.value_span, null);
                            self.stage = .finish;
                        },
                        .scalar => |cp| {
                            if (cp == ':') {
                                self.colon = true;
                                return self.endRequest();
                            }
                            self.length += 1;
                            self.compass.writeAll(&.{@intCast(@min(cp, 255))}) catch unreachable;
                            self.request_hash.add(fold(cp));
                        },
                    }
                }
                fn readShape(self: *Self) Error!void {
                    switch (try self.logical.step()) {
                        .pending => {},
                        .scalar => |cp| {
                            if (cp > 127 or self.shape_len == self.shape.len) return self.beginKey(.label);
                            self.shape[self.shape_len] = @intCast(cp);
                            self.shape_len += 1;
                        },
                        .invalid => {
                            self.block(.unreadable_name, self.value_span, null);
                            try self.beginKey(.label);
                        },
                        .end => {
                            const shape = self.shape[0..self.shape_len];
                            if (std.mem.eql(u8, shape, "record") or std.mem.eql(u8, shape, "Mrecord")) {
                                self.block(.unsupported_label, self.value_span, null);
                                self.stage = .finish;
                            } else try self.beginKey(.label);
                        },
                    }
                }
                fn nextOperand(self: *Self) void {
                    self.stage = if (P.accepts_concatenation) .operand else .finish;
                }
                fn operandStep(self: *Self) Error!void {
                    const name = &self.logical.name;
                    const before = name.state;
                    const start = name.offset;
                    const item = name.step() catch |err| switch (err) {
                        error.InvalidIdentifier => {
                            self.block(.unreadable_name, self.value_span, null);
                            self.stage = .finish;
                            return;
                        },
                        else => return err,
                    };
                    if (item == .end) {
                        self.stage = .finish;
                    } else if (before != .html and name.state == .html) {
                        self.operand.start = self.value_span.start + start;
                    } else if (before == .html and name.state == .gap) {
                        if (!P.accepts_concatenation and name.offset != name.raw.len) {
                            self.stage = .finish;
                            return;
                        }
                        self.operand.len = self.value_span.start + name.offset - self.operand.start;
                        self.lo = 0;
                        self.hi = self.entries.len;
                        self.stage = .entries;
                    }
                }
                fn probe(self: *Self, comptime pending: bool) void {
                    if (self.lo == self.hi) {
                        if (!pending and self.pending.len != 0) {
                            self.lo = 0;
                            self.hi = self.pending.len;
                            self.stage = .pending;
                            return;
                        }
                        self.block(self.fallback, self.operand, null);
                        return self.nextOperand();
                    }
                    const mid = self.lo + (self.hi - self.lo) / 2;
                    const span = if (pending) self.pending[mid] else self.entries[mid].envelope;
                    if (span.start == self.operand.start and span.len == self.operand.len) {
                        if (pending) {
                            self.block(if (self.closed) .unavailable else .pending, span, null);
                            return self.nextOperand();
                        }
                        const entry = &self.entries[mid];
                        self.work = .{ .scan = .{
                            .entry = entry,
                            .cursor = P.init(&entry.result, entry.input, self.context),
                        } };
                        self.stage = .provider;
                    } else if (span.start < self.operand.start) self.lo = mid + 1 else self.hi = mid;
                }
                fn providerStep(self: *Self) void {
                    const scan = &self.work.scan;
                    switch (scan.cursor.step()) {
                        .pending => {},
                        .end => |status| {
                            switch (status) {
                                .available => if (scan.unreadable) |span| self.block(.unreadable_name, span, null),
                                .rejected => self.block(.rejected_label, self.operand, null),
                                .incomplete => self.block(.incomplete_label, self.operand, null),
                                .unsupported => self.block(.unsupported_label, self.operand, null),
                            }
                            self.nextOperand();
                        },
                        .declaration => |item| {
                            scan.item = item;
                            self.stage = .declaration;
                        },
                    }
                }
                fn checkDeclaration(self: *Self) Error!void {
                    const scan = &self.work.scan;
                    const span = scan.item.name;
                    const width = self.data.source_info.unitBytes();
                    if (span.start < scan.previous_end or span.start % width != 0 or span.len % width != 0 or
                        P.declaration(&scan.entry.result, scan.item.id) == null) return error.InvalidPortProvider;
                    scan.name = scan.entry.input.child(span) catch return error.InvalidPortProvider;
                    scan.previous_end = @intCast(span.endOffset());
                    // Cheap to replay short requests. Long spellings can
                    // include many more glue bytes than logical scalars.
                    scan.filtering = self.endpoint.name.raw.len > 8 * @as(u32, width);
                    scan.candidate_hash = .{};
                    self.stage = .open;
                }
                fn open(self: *Self) Error!void {
                    const scan = &self.work.scan;
                    switch (self.actual) {
                        inline else => |a| if (comptime caps.allows(a)) {
                            scan.reader = @unionInit(Reader, @tagName(a), P.reader(a, scan.name, self.context) catch return error.InvalidPortProvider);
                        } else unreachable,
                    }
                    scan.equal = true;
                    scan.compared = 0;
                    self.endpoint = .{ .name = .{ .raw = self.endpoint.name.raw, .actual = self.actual } };
                    self.stage = .read;
                }
                fn read(self: *Self) void {
                    const scan = &self.work.scan;
                    const item = switch (self.actual) {
                        inline else => |a| if (comptime caps.allows(a)) @field(scan.reader, @tagName(a)).step() else unreachable,
                    };
                    switch (item) {
                        .pending => {},
                        .failure => |failure| {
                            if (scan.unreadable == null) scan.unreadable = failure.location.span;
                            self.stage = .provider;
                        },
                        .scalar => |value| {
                            if (scan.filtering) {
                                scan.candidate_hash.add(fold(value.codepoint));
                            } else if (scan.equal) {
                                scan.scalar = fold(value.codepoint);
                                self.stage = .compare;
                            }
                        },
                        .end => {
                            if (scan.filtering) {
                                scan.filtering = false;
                                self.stage = if (self.request_hash.eql(scan.candidate_hash)) .open else .provider;
                            } else self.stage = if (scan.equal and scan.compared == self.length) .emit else .provider;
                        },
                    }
                }
                fn compare(self: *Self) Error!void {
                    const scan = &self.work.scan;
                    switch (try self.endpoint.step()) {
                        .pending => return,
                        .end, .invalid => scan.equal = false,
                        .scalar => |cp| {
                            scan.equal = scan.compared < self.length and scan.scalar == fold(cp);
                            scan.compared += 1;
                        },
                    }
                    self.stage = .read;
                }
                fn emit(self: *Self) Error!void {
                    const scan = &self.work.scan;
                    const target: Target = .{ .entry = scan.entry, .id = scan.item.id, .span = .{ .start = scan.name.origin, .len = @intCast(scan.name.bytes.len) } };
                    if (self.first == null) self.first = target else if (self.second == null) {
                        self.second = target;
                    }
                    if (stream) {
                        if (self.emitted == std.math.maxInt(u32)) return error.IndexLimit;
                        self.emitted += 1;
                        self.target = target;
                    }
                    self.stage = .provider;
                }
                fn finish(self: *Self) Binding {
                    if (self.unknown) |why| {
                        var result = why;
                        result.retained = self.first;
                        return .{ .unknown = result };
                    }
                    if (self.length == 0) return .absent;
                    if (self.second) |second| return .{ .ambiguous = .{ .first = self.first.?, .second = second } };
                    if (self.first) |first| return .{ .resolved = first };
                    if (!self.colon) if (self.compass.get()) |value| return .{ .compass = value };
                    return .missing;
                }
                fn step(self: *Self) Error!void {
                    switch (self.stage) {
                        .attribute => try self.attribute(),
                        .endpoint => try self.readRequest(),
                        .shape => try self.readShape(),
                        .operand => try self.operandStep(),
                        .entries => self.probe(false),
                        .pending => self.probe(true),
                        .provider => self.providerStep(),
                        .declaration => try self.checkDeclaration(),
                        .open => try self.open(),
                        .read => self.read(),
                        .compare => try self.compare(),
                        .emit => try self.emit(),
                        .finish => self.outcome = .{ .success = self.finish() },
                    }
                }
                fn progress(self: *const Self, used: u32) Progress {
                    return if (stream) .{ .work_used = used, .total_work = self.total_work, .target = self.target, .matches_emitted = self.emitted, .outcome = self.outcome } else .{ .work_used = used, .total_work = self.total_work, .outcome = self.outcome };
                }
                fn drive(self: *Self, budget: u32) Progress {
                    self.target = null;
                    if (self.outcome != null or !execution.pollSession(self, has_hook)) return self.progress(0);
                    const interval = if (config.runtime_policy) self.effective.cancellation_interval else baseline.cancellation_interval;
                    var polling: Polling = .{};
                    _ = polling.due(interval);
                    var used: u32 = 0;
                    while (used < budget and self.outcome == null and self.target == null) {
                        if (self.total_work == self.max_work) {
                            if (used == 0 or execution.pollSession(self, has_hook)) self.outcome = .{ .failure = error.WorkLimit };
                            break;
                        }
                        if (used != 0 and polling.due(interval) and !execution.pollSession(self, has_hook)) break;
                        self.total_work += 1;
                        used += 1;
                        polling.spend(1);
                        self.step() catch |err| {
                            self.outcome = .{ .failure = err };
                        };
                    }
                    return self.progress(used);
                }
                pub fn advance(self: *Self, budget: u32) (if (config.runtime_policy) execution.Error!Progress else Progress) {
                    if (config.runtime_policy) {
                        if (!self.effective.metering) return error.MeteringDisabled;
                    } else if (!baseline.metering) @compileError("metering is disabled; use run()");
                    return self.drive(budget);
                }
                pub fn run(self: *Self) Progress {
                    while (true) {
                        const batch = self.drive(std.math.maxInt(u32));
                        if (batch.outcome != null or self.target != null) return batch;
                    }
                }
                pub fn next(self: *Self) Error!?Target {
                    if (!stream) @compileError("next requires a port match stream");
                    const batch = self.run();
                    if (batch.outcome) |o| if (o == .failure) return o.failure;
                    return batch.target;
                }
                pub fn binding(self: *const Self) ?Binding {
                    const outcome = self.outcome orelse return null;
                    return if (outcome == .success) outcome.success else null;
                }
                pub fn cancel(self: *Self) void {
                    if (self.outcome == null) self.outcome = .{ .failure = error.Cancelled };
                }
                pub fn deinit(self: *Self) void {
                    self.* = undefined;
                }
            };
        }
    };
}
