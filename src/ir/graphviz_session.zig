//! One budget covers lookup and conversion. Resumable, partial and polled
//! reads reuse the embedded lookup's storage for the selected scalar reader.
const std = @import("std");
const support = @import("parser_support");
const catalog = @import("../dot/attribute_catalog.zig");
const attrs = @import("attribute_session.zig");
const gv = @import("graphviz.zig");
const coverage = @import("coverage.zig");
const execution = @import("execution_policy.zig");
const r = @import("resources.zig");
const Cursor = @import("read_input.zig").Cursor;
const scalar = @import("read_scalar.zig");

const invalid_view = "Graphviz reads require an IR node, scope or edge view with attributes";

fn baseView(comptime V: type) type {
    if (@typeInfo(V) != .@"struct") @compileError(invalid_view);
    if (@hasDecl(V, "attributeSessionView"))
        return @typeInfo(@TypeOf(V.attributeSessionView)).@"fn".return_type.?;
    return V;
}

/// Adjacency views expose their ordinary lookup target. A folded complete
/// edge borrows its graph via the materialized owner.
pub fn GraphOf(comptime View: type) type {
    const V = baseView(View);
    const Owner = if (@hasField(V, "graph")) V else if (@hasField(V, "owner"))
        @typeInfo(@FieldType(V, "owner")).pointer.child
    else
        @compileError(invalid_view);
    if (!@hasField(Owner, "graph")) @compileError(invalid_view);
    const Graph = @typeInfo(@FieldType(Owner, "graph")).pointer.child;
    if (!@hasDecl(Graph, "capabilities")) @compileError(invalid_view);
    @import("representation.zig").requireAttributes(Graph.capabilities.attributes);
    if (V != Graph.NodeView and V != Graph.ScopeView and V != Graph.EdgeView and V != Graph.Materialized.EdgeView)
        @compileError(invalid_view);
    return Graph;
}

fn checkTarget(comptime Graph: type, comptime View: type, comptime key: gv.Attribute) void {
    if (GraphOf(View) != Graph) @compileError("graphvizReadSession requires a compatible IR component view");
    const V = baseView(View);
    const targets = catalog.lookup(@tagName(key)).?.targets;
    const accepted = if (V == Graph.NodeView) targets.node else if (V == Graph.ScopeView) targets.graph else targets.edge;
    if (!accepted) @compileError("Graphviz attribute '" ++ @tagName(key) ++ "' is unsupported on this IR target");
}

inline fn belowMinimum(comptime key: gv.Attribute, value: gv.Value(key)) bool {
    return switch (key) {
        .width => value < 0.01,
        .height => value < 0.02,
        .fontsize => value < 1.0,
        .penwidth, .arrowsize => value < 0.0,
        .rankdir, .dir, .outputorder, .clusterrank => false,
    };
}

/// No pause, poll or location to retain. Use the same checked target and
/// pass only the lookup's remaining credits to the bounded value reader.
pub fn readComplete(view: anytype, comptime key: gv.Attribute, limits: ?r.Limits) gv.Error!?gv.Value(key) {
    const Graph = GraphOf(@TypeOf(view));
    comptime checkTarget(Graph, @TypeOf(view), key);
    const base = if (@hasDecl(@TypeOf(view), "attributeSessionView")) view.attributeSessionView() else view;
    const Lookup = attrs.Bound(Graph, Graph.source_capabilities, false, .{ .runtime_policy = false, .policy = execution.Policy{} });
    var query = try @call(.always_inline, Lookup.init, .{ base, @tagName(key), .{ .limits = limits } });
    if (@TypeOf(base) == Graph.ScopeView and base.id != .root) return error.UnsupportedScope;
    var work = attrs.StaticWork{ .remaining = query.max_work };
    const value = try attrs.lookupStatic(Graph, base, &query, @tagName(key), &work) orelse return null;
    const result = try value.readWith(gv.Value(key), .{ .limits = .{ .max_work = work.remaining } });
    if (belowMinimum(key, result)) return error.BelowMinimum;
    return result;
}

pub fn Bound(comptime Graph: type, comptime key: gv.Attribute, comptime config: anytype, comptime resumable: bool) type {
    const partial = @hasField(Graph, "_data");
    const Data = if (partial) @FieldType(Graph, "_data") else Graph;
    const caps = Data.source_capabilities;
    const located = partial or resumable;
    const Lookup = attrs.Bound(Graph, caps, false, .{ .runtime_policy = false, .policy = execution.Policy{} });
    const baseline = comptime execution.resolve(.{}, config.policy);
    const has_hook = config.runtime_policy or baseline.cancellation;
    const Polling = support.execution.CancellationPolling(has_hook, if (config.runtime_policy) null else baseline.cancellation_interval);
    const Conversion = struct {
        cursor: Cursor(caps),
        converter: scalar.Converter(gv.Value(key), located),
    };
    return struct {
        const Self = @This();
        pub const Options = execution.OptionsFor(config);
        pub const Answer = if (partial) coverage.Knowledge(?gv.Reading(key)) else ?gv.Value(key);
        pub const Outcome = union(enum) { success: Answer, failure: if (partial) gv.QueryError else gv.Error };
        pub const Progress = struct { work_used: u32, total_work: u64, outcome: ?Outcome };

        phase: union(enum) { lookup: Lookup, conversion: Conversion },
        max_work: u64,
        total_work: u64 = 0,
        cancellation: if (has_hook) ?r.Cancellation else void,
        effective: if (config.runtime_policy) execution.Effective else void,
        uncertainty: if (partial) ?coverage.Uncertainty else void = if (partial) null else {},
        detail: if (resumable and !partial) ?gv.Problem else void = if (resumable and !partial) null else {},
        outcome: ?Outcome = null,

        pub fn init(view: anytype, options: Options) !Self {
            comptime checkTarget(Graph, @TypeOf(view), key);
            const effective = if (config.runtime_policy) try execution.effectiveFor(config, options) else baseline;
            const lookup = try Lookup.init(view, @tagName(key), .{ .limits = options.limits });
            if (@TypeOf(view) == Graph.ScopeView and view.id != .root) return error.UnsupportedScope;
            const hook = if (has_hook and effective.cancellation) options.cancellation else null;
            if (hook) |c| if (c.requested()) return error.Cancelled;
            return .{
                .max_work = lookup.max_work,
                .phase = .{ .lookup = lookup },
                .cancellation = if (has_hook) hook else {},
                .effective = if (config.runtime_policy) effective else {},
            };
        }

        pub fn problem(self: *const Self) ?gv.Problem {
            if (partial) @compileError("partial Graphviz reads carry problems in the reading");
            return self.detail;
        }

        fn publish(self: *Self, reading: ?gv.Reading(key)) void {
            if (partial) {
                self.outcome = .{ .success = if (self.uncertainty) |gap|
                    .{ .unknown = .{ .uncertainty = gap, .retained = reading } }
                else
                    .{ .known = reading } };
            } else if (reading) |result| {
                switch (result) {
                    .value => |value| self.outcome = .{ .success = value },
                    .problem => |p| {
                        if (resumable) self.detail = p;
                        self.outcome = .{ .failure = p.reason };
                    },
                }
            } else self.outcome = .{ .success = null };
        }

        inline fn lookupStep(self: *Self, available: u32) u32 {
            const query = &self.phase.lookup;
            const used = attrs.consumeEmbedded(query, @tagName(key), available);
            const answer = switch (query.outcome orelse return used) {
                .failure => |err| {
                    self.outcome = .{ .failure = err };
                    return used;
                },
                .success => |result| result,
            };
            const attribute = if (partial) switch (answer) {
                .known => |value| value,
                .unknown => |gap| blk: {
                    self.uncertainty = gap.uncertainty;
                    break :blk gap.retained;
                },
            } else answer;
            if (attribute) |winner| {
                self.phase = .{ .conversion = .{ .cursor = .init(winner.value()), .converter = .init() } };
            } else self.publish(null);
            return used;
        }

        fn conversionStep(self: *Self, available: u32) u32 {
            const cursor = &self.phase.conversion.cursor;
            const converter = &self.phase.conversion.converter;
            if (!converter.finishing()) {
                if (gv.Value(key) == f64) {
                    const n = if (available == 1) @intFromBool(cursor.decimalByte(converter)) else cursor.decimalRun(converter, available);
                    if (n != 0) return n;
                } else if (available >= support.logical.ascii_width and cursor.batch(converter)) {
                    return support.logical.ascii_width;
                }
                if (available > 1) {
                    const skipped = cursor.commentRun(available);
                    if (skipped != 0) return skipped;
                }
            }
            const value = converter.step(cursor) catch |err| {
                self.publish(.{ .problem = .{ .reason = err, .location = if (located) converter.location else null } });
                return 1;
            };
            if (value) |result| {
                if (belowMinimum(key, result)) {
                    self.publish(.{ .problem = .{ .reason = error.BelowMinimum, .location = if (located) cursor.whole else null } });
                } else self.publish(.{ .value = result });
            }
            return 1;
        }

        pub fn advance(self: *Self, budget: u32) (if (config.runtime_policy) execution.Error!Progress else Progress) {
            if (config.runtime_policy) {
                if (!self.effective.metering) return error.MeteringDisabled;
            } else if (!baseline.metering) @compileError("metering is disabled; use run()");
            // A single credit cannot reach a second step or a batched read.
            if (budget == 1) return @call(.always_inline, drive, .{ self, 1 });
            return self.drive(budget);
        }

        fn progress(self: *const Self, used: u32) Progress {
            return .{ .work_used = used, .total_work = self.total_work, .outcome = self.outcome };
        }

        fn drive(self: *Self, budget: u32) Progress {
            if (self.outcome != null or !execution.pollSession(self, has_hook)) return self.progress(0);
            const interval = if (config.runtime_policy) self.effective.cancellation_interval else baseline.cancellation_interval;
            const grant: u32 = @intCast(@min(budget, self.max_work - self.total_work));
            // With no live hook the grant is the only boundary.
            const polling_enabled = has_hook and self.cancellation != null;
            var polling: Polling = .{};
            var used: u32 = 0;
            while (used < grant) {
                if (polling_enabled and polling.due(interval) and used != 0 and !execution.pollSession(self, true)) break;
                const available = if (polling_enabled) @min(grant - used, polling.allowance()) else grant - used;
                const n = switch (self.phase) {
                    .lookup => self.lookupStep(available),
                    .conversion => self.conversionStep(available),
                };
                if (polling_enabled) polling.spend(n);
                used += n;
                self.total_work += n;
                if (self.outcome != null) break;
            }
            if (self.outcome == null and used < budget and (used == 0 or execution.pollSession(self, has_hook)))
                self.outcome = .{ .failure = error.WorkLimit };
            return self.progress(used);
        }

        pub fn run(self: *Self) Progress {
            while (true) {
                const p = self.drive(std.math.maxInt(u32));
                if (p.outcome != null) return p;
            }
        }
        pub fn cancel(self: *Self) void {
            if (self.outcome == null) self.outcome = .{ .failure = error.Cancelled };
        }
        pub fn peakBytes(_: *const Self) usize {
            return 0;
        }
        pub fn deinit(self: *Self) void {
            self.* = undefined;
        }
    };
}
