//! Opt-in reads of a single effective Graphviz attribute. No renderer
//! defaults, coercion, mutation, or implicit validation of other attributes.
const r = @import("resources.zig");
const session = @import("graphviz_session.zig");
const execution = @import("execution_policy.zig");

pub const Attribute = enum {
    width,
    height,
    fontsize,
    penwidth,
    arrowsize,
    rankdir,
    dir,
    outputorder,
    clusterrank,
};

/// Enum tags are the exact, case-sensitive Graphviz spellings.
pub const RankDirection = enum { TB, BT, LR, RL };
/// Arrowheads at the edge ends. This never changes the edge operator.
pub const ArrowDirection = enum { forward, back, both, none };
pub const OutputOrder = enum { breadthfirst, nodesfirst, edgesfirst };
pub const ClusterMode = enum { local, global, none };

pub fn Value(comptime key: Attribute) type {
    return switch (key) {
        .width, .height, .fontsize, .penwidth, .arrowsize => f64,
        .rankdir => RankDirection,
        .dir => ArrowDirection,
        .outputorder => OutputOrder,
        .clusterrank => ClusterMode,
    };
}

pub const Reason = @import("read_scalar.zig").ReadError || error{BelowMinimum};
pub const QueryError = r.Error || error{UnsupportedScope};
pub const Error = QueryError || Reason;
pub const Problem = struct {
    reason: Reason,
    location: ?@import("parser_support").logical.SourceLocation,
};

/// A partial graph can retain a bad spelling on either side of a gap.
pub fn Reading(comptime key: Attribute) type {
    return union(enum) {
        value: Value(key),
        problem: Problem,
    };
}

fn Result(comptime View: type, comptime key: Attribute) type {
    return if (@hasField(session.GraphOf(View), "_data"))
        QueryError!@import("coverage.zig").Knowledge(?Reading(key))
    else
        Error!?Value(key);
}

/// Use the graph's limits across lookup and conversion. Only absence is null.
pub fn read(view: anytype, comptime key: Attribute) Result(@TypeOf(view), key) {
    return direct(view, key, false, .{});
}

/// A supplied cancellation hook is polled before each unit of work.
pub fn readWith(view: anytype, comptime key: Attribute, options: r.Options) Result(@TypeOf(view), key) {
    return direct(view, key, true, options);
}

fn direct(view: anytype, comptime key: Attribute, comptime cancellable: bool, options: r.Options) Result(@TypeOf(view), key) {
    const Graph = session.GraphOf(@TypeOf(view));
    if (comptime !@hasField(Graph, "_data")) {
        if (!cancellable or options.cancellation == null) {
            // Keep folded map reads near the caller. In Small builds, inlining enum
            // reads also prevents outlining shared parts of numeric edge lookups.
            const local = @TypeOf(view) == Graph.Materialized.EdgeView or
                (@import("builtin").mode == .small and Value(key) != f64);
            return @call(if (local) .always_inline else .auto, session.readComplete, .{ view, key, options.limits });
        }
    }
    const config = .{
        .runtime_policy = false,
        .policy = execution.Policy{ .execution = .{ .cancellation = cancellable } },
    };
    const Op = session.Bound(Graph, key, config, false);
    var op = try Op.init(view, .{
        .limits = options.limits,
        .cancellation = if (cancellable) options.cancellation else {},
    });
    defer op.deinit();
    switch (op.run().outcome.?) {
        .success => |answer| return answer,
        .failure => |err| return err,
    }
}
