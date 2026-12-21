const std = @import("std");
const t = std.testing;
const dot = @import("dot_parser");
const gv = dot.ir.graphviz;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true, .cancellation = true } } });
const Runtime = dot.ir.Lowering(.{ .runtime_policy = true });

test "catalog diagnostics and Graphviz reads leave application values independent" {
    const Dot = dot.Profile(.{ .policy = .{ .validation = .{
        .graphviz = .{ .unknown_attribute = .warning },
    } } });
    const Direction = enum { auto, LR };
    const source = "digraph { rankdir=auto; node [width=0]; a [job_priority=7] }";
    inline for (.{ IR.From(Dot), IR.FromEvents(Dot) }) |Source| {
        var bag: dot.FixedDiagnosticBag(4) = .{};
        var result = try Source.parse(t.allocator, source, .{ .diagnostics = bag.sink() });
        defer result.deinit();
        const graph = result.ir().?;
        const root = try graph.scopeView(.root);
        var nodes = graph.nodeIterator();
        const node = nodes.next().?;

        try t.expectEqual(1, bag.items().len);
        try t.expectEqualStrings("job_priority", bag.items()[0].span.slice(source));
        try t.expectError(error.InvalidValue, gv.read(root, .rankdir));
        try t.expectError(error.BelowMinimum, gv.read(node, .width));

        try t.expectEqual(.auto, try root.attribute("rankdir").?.value().read(Direction));
        try t.expectEqual(0, try node.attribute("width").?.value().read(f64));
        try t.expectEqual(7, try node.attribute("job_priority").?.value().read(u8));
        try t.expect(result.checking.validation.?.documentValid());
        try t.expectEqual(1, bag.items().len);
    }
}

test "Graphviz targets and numeric rules agree with the catalog and generic reads" {
    const source =
        \\digraph {
        \\    graph[fontsize=1]
        \\    node["wi" + "dth"="1" + "e-2", height=0.02, fontsize=1, penwidth="-0"]
        \\    a -> b [arrowsize=0, fontsize=1, penwidth=0]
        \\    subgraph cluster_x { graph[fontsize=2] }
        \\}
    ;
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    const g = result.ir().?;
    const root = try g.scopeView(.root);
    try t.expectEqual(1, (try gv.read(root, .fontsize)).?);
    const child = try g.scopeView(@fromBackingInt(1));
    try t.expectError(error.UnsupportedScope, gv.read(child, .fontsize));
    try t.expectError(error.UnsupportedScope, IR.graphvizReadSession(child, .fontsize, .{}));
    var it = g.nodeIterator();
    const node = it.next().?;
    var edges = try g.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    inline for (comptime std.meta.tags(gv.Attribute)) |key| {
        if (gv.Value(key) != f64) continue;
        const entry = comptime dot.attribute_catalog.lookup(@tagName(key)).?;
        try t.expectEqualStrings("double", entry.type_name);
        const min = try std.fmt.parseFloat(f64, entry.minimum);
        try t.expectEqual(key == .fontsize, entry.targets.graph);
        try t.expectEqual(key != .arrowsize, entry.targets.node);
        try t.expectEqual(key != .width and key != .height, entry.targets.edge);
        try t.expectEqual(key == .fontsize or key == .penwidth, entry.targets.cluster);
        try t.expect(!entry.targets.subgraph);
        if (comptime entry.targets.node) {
            try t.expectEqual(min, (try gv.read(node, key)).?);
            try t.expectEqual(min, try node.attribute(@tagName(key)).?.value().read(f64));
        }
        if (comptime entry.targets.edge) try t.expectEqual(min, (try gv.readWith(edge, key, .{})).?);
    }
    try t.expect(std.math.signbit((try gv.read(node, .penwidth)).?));
}

test "complete and partial reads qualify retained values" {
    var partial = try IR.parsePartial(t.allocator, "digraph { a [width=0]; broken -> ; b [width=2]; c }", .{});
    defer partial.deinit();
    var it = partial.ir().?.nodeIterator();
    const a = it.next().?;
    const b = it.next().?;
    const c = it.next().?;
    const bad = (try gv.read(a, .width)).unknown;
    try t.expectEqualDeep(a.attribute("width").unknown.uncertainty, bad.uncertainty);
    try t.expectEqual(error.BelowMinimum, bad.retained.?.problem.reason);
    try t.expectEqual(2, (try gv.read(b, .width)).known.?.value);
    var op: IR.PartialGraphvizReadSession(.width) = try IR.graphvizReadSession(c, .width, .{});
    defer op.deinit();
    const empty = op.run().outcome.?.success.unknown.retained.?.problem;
    try t.expectEqual(error.ImplicitEmpty, empty.reason);
    try t.expect(empty.location == null);
}

test "numeric checks use the rounded f64, preserve spelling and never change generic results" {
    const source =
        \\digraph {
        \\ a[width="0.0099999999999999999" height=0.01 fontsize=0.9999999999999999 penwidth=-1]
        \\ b[width=0.009999999999999998 height=.021 fontsize=1.1 penwidth=.01]
        \\ c[width=0 width=2 Width=-1]
        \\ d[width="1.00000000000000011102230246251565404236316680908203125"]
        \\ e[width="3px"] f[width=" 1"] g[width="1 "] h[width="+1"]
        \\ i[width="NaN"] j[width="Inf"] k[width="1e999"] l[width="1e-999"]
        \\ m[width=<3>] n[width="x" + <3>] o[width=""] p[width="" + ""]
        \\ q[width=".5e+2"] r[width="3" + "." + "1"]
        \\ a->b[arrowsize=-1] b->c[arrowsize=1]
        \\}
    ;
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    const graph = result.ir().?;
    var nodes = graph.nodeIterator();
    const a = nodes.next().?;
    try t.expectEqual(0.01, (try gv.read(a, .width)).?);
    try t.expectError(error.BelowMinimum, gv.read(a, .height));
    try t.expectError(error.BelowMinimum, gv.read(a, .fontsize));
    try t.expectError(error.BelowMinimum, gv.read(a, .penwidth));
    const b = nodes.next().?;
    try t.expectError(error.BelowMinimum, gv.read(b, .width));
    try t.expectEqual(0.021, (try gv.read(b, .height)).?);
    try t.expectEqual(1.1, (try gv.read(b, .fontsize)).?);
    try t.expectEqual(0.01, (try gv.read(b, .penwidth)).?);
    try t.expectEqual(2, (try gv.read(nodes.next().?, .width)).?);
    try t.expectEqual(1, (try gv.read(nodes.next().?, .width)).?);
    for ([_]dot.ir.ReadError{
        error.InvalidValue,         error.InvalidValue,         error.InvalidValue,  error.InvalidValue,
        error.InvalidValue,         error.InvalidValue,         error.ValueOverflow, error.ValueUnderflow,
        error.UnsupportedValueForm, error.UnsupportedValueForm, error.EmptyValue,    error.EmptyValue,
    }) |err| {
        const node = nodes.next().?;
        const value = node.attribute("width").?.value();
        try t.expectError(err, gv.read(node, .width));
        try t.expectError(err, gv.readWith(node, .width, .{}));
        var generic = try IR.readSession(value, f64, .{});
        defer generic.deinit();
        var op = try IR.graphvizReadSession(node, .width, .{});
        defer op.deinit();
        try t.expectEqual(err, generic.run().outcome.?.failure);
        try t.expectEqual(err, op.run().outcome.?.failure);
        try t.expectEqualDeep(generic.problem().?.location, op.problem().?.location);
        try t.expectEqualStrings(value.span().?.slice(source), value.raw().?);
    }
    try t.expectEqual(50, (try gv.read(nodes.next().?, .width)).?);
    try t.expectEqual(3.1, (try gv.read(nodes.next().?, .width)).?);
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    try t.expectError(error.BelowMinimum, gv.read((try edges.next()).?, .arrowsize));
    try t.expectEqual(1, (try gv.read((try edges.next()).?, .arrowsize)).?);
}

test "effective scope, strict reversal, compact, folded and adjacency views agree" {
    const source =
        \\strict graph {
        \\ fontsize=11
        \\ node [width=2]
        \\ edge [arrowsize=1 dir=forward]
        \\ a -- { b c } [fontsize=10]
        \\ edge [arrowsize=5 dir=none]
        \\ b -- a [fontsize=21 dir=both]
        \\}
    ;
    inline for (.{ IR, IR.FromEvents(dot.Profile(.{})) }) |Source| {
        inline for (.{ false, true }) |partial| {
            var result = if (partial) try Source.parsePartial(t.allocator, source, .{}) else try Source.parse(t.allocator, source, .{});
            defer result.deinit();
            const graph = result.ir().?;
            const size = try gv.read(try graph.scopeView(.root), .fontsize);
            try t.expectEqual(11, if (partial) size.known.?.value else size.?);
            var stream = try graph.edgeIterator(.{});
            defer stream.deinit();
            try checkEdge((try stream.next()).?, partial);
            var folded = try graph.materialize(.{});
            defer folded.deinit();
            var stored = folded.edgeIterator();
            try checkEdge(stored.next().?, partial);
            inline for (.{ false, true }) |attributes| {
                var adj = try graph.materialize(.{ .attributes = attributes, .adjacency = .all });
                defer adj.deinit();
                var it = adj.edgeIterator();
                try checkEdge(it.next().?, partial);
            }
        }
    }
}

fn checkEdge(edge: anytype, comptime partial: bool) !void {
    const arrows = try gv.read(edge, .dir);
    try t.expectEqual(.both, if (partial) arrows.known.?.value else arrows.?);
    var dir = try IR.graphvizReadSession(edge, .dir, .{});
    defer dir.deinit();
    try t.expectEqualDeep(arrows, dir.run().outcome.?.success);
    const size = try gv.read(edge, .fontsize);
    try t.expectEqual(21, if (partial) size.known.?.value else size.?);
    const width = try gv.read(edge.from(), .width);
    try t.expectEqual(2, if (partial) width.known.?.value else width.?);
    var op = try IR.graphvizReadSession(edge, .arrowsize, .{ .limits = .{ .max_bytes = 0 } });
    defer op.deinit();
    const answer = op.run().outcome.?.success;
    try t.expectEqual(1, if (partial) answer.known.?.value else answer.?);
    try t.expectEqualDeep(answer, try gv.readWith(edge, .arrowsize, .{}));
}

test "known and provisional absence, value and problem preserve original qualification" {
    inline for (.{ IR, IR.FromEvents(dot.Profile(.{})) }) |Source| {
        for ([_]bool{ false, true }) |gap| {
            const prefix = "digraph { a[width=2] b[width=\"3px\"] ";
            var result = try Source.parsePartial(t.allocator, if (gap) prefix ++ "broken -> ; }" else prefix ++ "}", .{});
            defer result.deinit();
            var nodes = result.ir().?.nodeIterator();
            while (nodes.next()) |node| {
                const attribute = node.attribute("width");
                const good = try gv.readWith(node, .width, .{});
                const absent = try gv.read(node, .height);
                if (gap) {
                    try t.expect(absent.unknown.retained == null);
                    try t.expectEqualDeep(attribute.unknown.uncertainty, good.unknown.uncertainty);
                } else try t.expect(absent.known == null);
                const expected = if (gap) attribute.unknown.retained.? else attribute.known.?;
                const reading = if (gap) good.unknown.retained.? else good.known.?;
                if (expected.value().read(f64)) |n| {
                    try t.expectEqual(n, reading.value);
                } else |err| try t.expectEqual(err, reading.problem.reason);
                var lookup = try IR.attributeSession(node, "width", .{});
                defer lookup.deinit();
                const cost = lookup.run().total_work;
                try t.expectError(error.WorkLimit, gv.readWith(node, .width, .{ .limits = .{ .max_work = cost } }));
                var op = try IR.graphvizReadSession(node, .width, .{});
                defer op.deinit();
                try t.expect(op.advance(@intCast(cost)).outcome == null);
                try t.expectEqualDeep(good, op.run().outcome.?.success);
            }
        }
    }
}

test "native and byte sources locate minima at the whole expression and enum errors at the offending unit" {
    const Native = dot.ir.Lowering(.{ .source_encodings = &.{ .ascii, .utf8, .utf16, .utf32 }, .policy = .{ .execution = .{ .metering = true } } });
    const input = "graph {rankdir=\"R\"+\"L\" outputorder=edgesfirsX node[width=\"0\" /* gap */ + \".001\"] a b[width=0] c[width=\"1\" + \"x\"]}";
    inline for (.{ .ascii, .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const E = dot.encoding.Reader(actual);
        var bytes: [input.len * E.width]u8 = @splat(0);
        const index = if (actual == .utf16be or actual == .utf32be) E.width - 1 else 0;
        for (input, 0..) |byte, i| bytes[i * E.width + index] = byte;
        const saved = bytes;
        var result = try Native.parse(t.allocator, &bytes, .{ .dot = .{ .encoding = actual } });
        defer result.deinit();
        const root = try result.ir().?.scopeView(.root);
        try t.expectEqual(.RL, (try gv.read(root, .rankdir)).?);
        try checkCredits(Native, root, .rankdir);
        var order = try Native.graphvizReadSession(root, .outputorder, .{});
        defer order.deinit();
        try t.expectEqual(error.InvalidValue, order.run().outcome.?.failure);
        const bad_unit = order.problem().?.location.?.span;
        try t.expectEqual(std.mem.indexOfScalar(u8, input, 'X').? * E.width, bad_unit.start);
        try t.expectEqual(E.width, bad_unit.len);
        var nodes = result.ir().?.nodeIterator();
        for ([_][]const u8{ "\"0\" /* gap */ + \".001\"", "0]" }) |raw| {
            const node = nodes.next().?;
            try checkCredits(Native, node, .width);
            const v = node.attribute("width").?.value();
            try t.expect((try v.read(f64)) < 0.01);
            var op = try Native.graphvizReadSession(node, .width, .{});
            defer op.deinit();
            try t.expectEqual(error.BelowMinimum, op.run().outcome.?.failure);
            const loc = op.problem().?.location.?;
            try t.expectEqual(.enclosing, loc.mapping);
            try t.expectEqual(std.mem.indexOf(u8, input, raw).? * E.width, loc.span.start);
            try t.expectEqual(loc.span.start, loc.segment_start);
            try t.expectEqualDeep(v.span().?, loc.span);
        }
        var malformed = try Native.graphvizReadSession(nodes.next().?, .width, .{});
        defer malformed.deinit();
        try t.expectEqual(error.InvalidValue, malformed.run().outcome.?.failure);
        const loc = malformed.problem().?.location.?;
        try t.expectEqual(std.mem.indexOfScalar(u8, input, 'x').? * E.width, loc.span.start);
        try t.expectEqual(E.width, loc.span.len);
        try t.expectEqualSlices(u8, &saved, &bytes);
    }
}

test "absence finishes at lookup, implicit empty is present and handles are checked before work" {
    var result = try IR.parse(t.allocator, "graph { a b[width=2] }", .{});
    defer result.deinit();
    const g = result.ir().?;
    var it = g.nodeIterator();
    var node = it.next().?;
    var absent = try IR.attributeSession(node, "height", .{});
    defer absent.deinit();
    const cost = absent.run().total_work;
    try t.expectEqual(null, try gv.readWith(node, .height, .{ .limits = .{ .max_work = cost } }));
    try t.expectError(error.WorkLimit, gv.readWith(node, .height, .{ .limits = .{ .max_work = cost - 1 } }));
    try t.expectError(error.ImplicitEmpty, gv.read(node, .width));
    var op = try IR.graphvizReadSession(node, .width, .{});
    defer op.deinit();
    try t.expectEqual(error.ImplicitEmpty, op.run().outcome.?.failure);
    try t.expect(op.problem().?.location == null);
    node.id = @fromBackingInt(100);
    try t.expectError(error.InvalidHandle, gv.read(node, .width));
    var root = try g.scopeView(.root);
    root.id = @fromBackingInt(100);
    try t.expectError(error.InvalidHandle, gv.read(root, .fontsize));
}

test "limits and grants span lookup, glue, pending failures, and exact rounding" {
    const glue: [4096]u8 = @splat(' ');
    const source = "graph { a[width=1.5] b[width=\"1\" /*" ++ glue ++ "*/ + \"2\"] " ++
        "c[width=\"1.00000000000000011102230246251565404236316680908203125\"] " ++
        "d[width=\"x\" + <3>] e[width=0] f[width=\"1e-999\"] g[width=\"2.2250738585072012e-308\"] }";
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    var random: std.Random.DefaultPrng = .init(9137);
    while (nodes.next()) |node| {
        var lookup = try IR.attributeSession(node, "width", .{});
        defer lookup.deinit();
        const winner = lookup.run().outcome.?.success.?;
        var generic = try IR.readSession(winner.value(), f64, .{});
        defer generic.deinit();
        const total = lookup.total_work + generic.run().total_work;
        const expected = gv.read(node, .width);
        const limits: dot.ir.Limits = .{ .max_bytes = 0, .max_work = total };
        try t.expectEqualDeep(expected, gv.readWith(node, .width, .{ .limits = limits }));
        try t.expectError(error.WorkLimit, gv.readWith(node, .width, .{ .limits = .{ .max_work = total - 1 } }));
        for ([_]u32{ 1, 0, 4096 }) |chunk| {
            var op: IR.GraphvizReadSession(.width) = try IR.graphvizReadSession(node, .width, .{ .limits = limits });
            defer op.deinit();
            var used: u64 = 0;
            while (true) {
                try t.expectEqual(0, op.advance(0).work_used);
                try t.expect(op.problem() == null);
                const grant = if (chunk == 0) random.random().intRangeAtMost(u32, 1, 129) else chunk;
                const p = op.advance(grant);
                try t.expect(p.work_used > 0 and p.work_used <= grant);
                used += p.work_used;
                try t.expectEqual(used, p.total_work);
                const outcome = p.outcome orelse continue;
                try t.expectEqual(total, p.total_work);
                if (expected) |n| try t.expectEqual(n, outcome.success) else |err| {
                    try t.expectEqual(err, outcome.failure);
                    try t.expectEqual(err, op.problem().?.reason);
                }
                op.cancel();
                try t.expectEqualDeep(p.outcome, op.run().outcome);
                try t.expectEqual(0, op.advance(1).work_used);
                try t.expectEqual(0, op.peakBytes());
                break;
            }
        }
        var short = try IR.graphvizReadSession(node, .width, .{ .limits = .{ .max_work = total - 1 } });
        defer short.deinit();
        try t.expect(short.advance(@intCast(total - 1)).outcome == null);
        try t.expectEqual(error.WorkLimit, short.advance(1).outcome.?.failure);
        try t.expect(short.problem() == null);
    }
}

const Hook = struct {
    polls: u32 = 0,
    stop: u32 = 0,
    op: ?*Runtime.GraphvizReadSession(.width) = null,

    fn poll(ctx: ?*anyopaque) bool {
        const self: *@This() = @ptrCast(@alignCast(ctx.?));
        self.polls += 1;
        if (self.polls != self.stop) return false;
        if (self.op) |op| {
            op.cancel();
            return false;
        }
        return true;
    }
    fn token(self: *@This()) dot.ir.Cancellation {
        return .{ .context = self, .is_requested = poll };
    }
};

test "cancellation countdown crosses phase boundaries and can stop pending problems" {
    var result = try IR.parse(t.allocator, "graph { a[width=\"1\" + \"23456789\"] b[width=\"x\" + <3>] c[width=\"1.00000000000000011102230246251565404236316680908203125\"] }", .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    while (nodes.next()) |node| {
        var hook = Hook{ .stop = 1 };
        try t.expectError(error.Cancelled, IR.graphvizReadSession(node, .width, .{ .cancellation = hook.token() }));
        try t.expectError(error.InvalidCancellationInterval, Runtime.graphvizReadSession(node, .width, .{ .policy = .{ .execution = .{ .cancellation_interval = 0 } } }));
        hook = .{ .stop = 1 };
        var disabled = try Runtime.graphvizReadSession(node, .width, .{ .cancellation = hook.token() });
        defer disabled.deinit();
        try t.expectError(error.MeteringDisabled, disabled.advance(1));
        const total: u32 = @intCast(disabled.run().total_work);
        try t.expectEqual(0, hook.polls);
        hook = .{ .stop = 2 };
        var zero = try IR.graphvizReadSession(node, .width, .{ .cancellation = hook.token() });
        defer zero.deinit();
        try t.expectEqual(error.Cancelled, zero.advance(0).outcome.?.failure);
        try t.expectEqual(0, zero.total_work);
        // A bare width key takes ten credits through the end of its name.
        for ([_]u32{ 1, 3, 5, 9, 10, 11, 64 }) |interval| {
            const policy: dot.ir.Policy = .{ .execution = .{ .metering = true, .cancellation = true, .cancellation_interval = interval } };
            var start: u32 = 0;
            while (start < total) : (start += interval) {
                const stop = 2 + start / interval; // init, then poll before credit 1
                if (interval == 1) {
                    hook = .{ .stop = stop };
                    try t.expectError(error.Cancelled, gv.readWith(node, .width, .{ .cancellation = hook.token() }));
                    try t.expectEqual(stop, hook.polls);
                }
                hook = .{ .stop = stop };
                var op = try Runtime.graphvizReadSession(node, .width, .{ .policy = policy, .cancellation = hook.token() });
                defer op.deinit();
                hook.op = &op;
                const p = try op.advance(total);
                try t.expectEqual(start, p.work_used);
                try t.expectEqual(error.Cancelled, p.outcome.?.failure);
                try t.expect(op.problem() == null);
                try t.expectEqual(0, op.run().work_used);
                try t.expectEqual(stop, hook.polls);
            }
        }
    }
}

test "fixed graph needs no scratch, inherits limits and accepts explicit replacement" {
    const Dot = dot.Profile(.{});
    const G = IR.FixedGraphStorage(.{ .nodes = 1, .scopes = 1, .occurrences = 1, .mentions = 1, .declarations = 2, .attributes = 2, .attribute_keys = 2, .attribute_states = 4 });
    const S = IR.FixedLoweringScratch(G, .{ .nesting = 2, .edge_nesting = 1, .pending_endpoints = 1 });
    var retained: G = .{};
    var scratch: S = .{};
    var parsed = Dot.parseAndValidate(t.allocator, "graph { rankdir=LR a[width=\"2\" + \".5\"] }", dot.diagnostic.discard, .{});
    defer parsed.deinit(t.allocator);
    const doc = &parsed.document.?;
    var lowered = IR.lowerCompleteIn(doc, .{ .graph = retained.storage(), .scratch = scratch.storage() }, .{ .interpretation = Dot.interpretation(doc, .{}) });
    try t.expectEqual(.success, lowered.outcome);
    defer lowered.graph.?.deinit();
    @memset(&scratch.bytes, 0xcd);
    lowered.graph.?.limits.max_work = 0;
    const root = try lowered.graph.?.scopeView(.root);
    try t.expectError(error.WorkLimit, gv.read(root, .rankdir));
    try t.expectEqual(.LR, (try gv.readWith(root, .rankdir, .{ .limits = .{ .max_bytes = 0 } })).?);
    var it = lowered.graph.?.nodeIterator();
    const node = it.next().?;
    try t.expectError(error.WorkLimit, gv.read(node, .width));
    var op = try IR.graphvizReadSession(node, .width, .{ .limits = .{ .max_bytes = 0 } });
    defer op.deinit();
    try t.expectEqual(2.5, op.run().outcome.?.success.?);
    try t.expectEqual(0, op.peakBytes());
}

test "indexed strict edge uses the same lookup credits, with no materialization or second budget" {
    const Indexed = dot.ir.Lowering(.{ .indexes = .{ .connections = true, .scope_memberships = true }, .policy = .{ .execution = .{ .metering = true } } });
    const source = "strict digraph { a -> b[penwidth=1] x -> y -> z -> u -> v -> w -> x {a c} -> {b d}[penwidth=\"0\" + \".25\"] }";
    var result = try Indexed.parse(t.allocator, source, .{});
    defer result.deinit();
    var it = try result.ir().?.edgeIterator(.{});
    defer it.deinit();
    const edge = (try it.next()).?;
    try checkCredits(Indexed, edge, .penwidth);
    var lookup = try Indexed.attributeSession(edge, "penwidth", .{});
    defer lookup.deinit();
    const v = lookup.run().outcome.?.success.?.value();
    var read = try Indexed.readSession(v, f64, .{});
    defer read.deinit();
    const cost = lookup.total_work + read.run().total_work;
    var op = try Indexed.graphvizReadSession(edge, .penwidth, .{ .limits = .{ .max_bytes = 0, .max_work = cost } });
    defer op.deinit();
    try t.expect(op.advance(@intCast(lookup.total_work)).outcome == null);
    try t.expectEqual(0.25, op.run().outcome.?.success.?);
    try t.expectEqual(cost, op.total_work);
    try t.expectError(error.WorkLimit, gv.readWith(edge, .penwidth, .{ .limits = .{ .max_work = cost - 1 } }));
}

test "a bad encoded operand is a located conversion problem even after a syntax gap" {
    const source = "graph { a[width=\"x\xff\"] b[width=\"1\\\n.5\"] broken -- ; }";
    var result = try IR.parsePartial(t.allocator, source, .{});
    defer result.deinit();
    var it = result.ir().?.nodeIterator();
    const node = it.next().?;
    const problem = (try gv.read(node, .width)).unknown.retained.?.problem;
    try t.expectEqual(error.InvalidIdentifier, problem.reason);
    try t.expectEqualStrings("\xff", problem.location.?.span.slice(source));
    try t.expectEqual(1.5, (try gv.read(it.next().?, .width)).unknown.retained.?.value);
    var lookup = try IR.attributeSession(node, "width", .{});
    defer lookup.deinit();
    var op = try IR.graphvizReadSession(node, .width, .{});
    defer op.deinit();
    try t.expect(op.advance(@intCast(lookup.run().total_work + 2)).outcome == null);
    op.cancel();
    try t.expectEqual(error.Cancelled, op.run().outcome.?.failure);
}

test "comment batches stop on delimiters, grant ends and the first due poll" {
    const source =
        "graph { a[\"wi\" /* key */ + \"dth\"=\"1\" /* abc*\xff***xyz */ + // more\r\n\"2\"] " ++
        "b[width=\"x\" /* ** \xff * abc */ + \"3\"] }";
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    while (nodes.next()) |node| {
        var query = try IR.attributeSession(node, "width", .{});
        defer query.deinit();
        var number = try IR.readSession(query.run().outcome.?.success.?.value(), f64, .{});
        defer number.deinit();
        const expected = number.run();
        const total: u32 = @intCast(query.total_work + expected.total_work);
        for (1..total) |at| {
            var op = try IR.graphvizReadSession(node, .width, .{});
            defer op.deinit();
            const paused = op.advance(@intCast(at));
            try t.expectEqual(at, paused.work_used);
            try t.expect(paused.outcome == null and op.problem() == null);
            const p = op.run();
            try t.expectEqual(total, p.total_work);
            switch (expected.outcome.?) {
                .success => |v| try t.expectEqual(v, p.outcome.?.success.?),
                .failure => |err| {
                    try t.expectEqual(err, p.outcome.?.failure);
                    try t.expectEqualDeep(number.problem().?.location, op.problem().?.location);
                },
            }
            var hook = Hook{ .stop = 3 };
            var limited = try Runtime.graphvizReadSession(node, .width, .{
                .policy = .{ .execution = .{ .cancellation = true, .cancellation_interval = @intCast(at) } },
                .cancellation = hook.token(),
            });
            defer limited.deinit();
            const cancelled = limited.run();
            try t.expectEqual(at, cancelled.total_work);
            try t.expectEqual(error.Cancelled, cancelled.outcome.?.failure);
            try t.expect(limited.problem() == null);
        }
    }
}

/// Compare the fused lookup with an independent, single-step lookup and
/// conversion. A limit at any earlier boundary must hide even a pending error.
fn checkCredits(comptime Profile: type, view: anytype, comptime key: gv.Attribute) !void {
    var query = try Profile.attributeSession(view, @tagName(key), .{});
    defer query.deinit();
    while (query.advance(1).outcome == null) {}
    var cost = query.total_work;
    if (query.outcome.?.success) |attr| {
        var conversion = try Profile.readSession(attr.value(), gv.Value(key), .{});
        defer conversion.deinit();
        while (conversion.advance(1).outcome == null) {}
        cost += conversion.total_work;
    }
    var reference = try Profile.graphvizReadSession(view, key, .{});
    defer reference.deinit();
    while (reference.advance(1).outcome == null) {}
    try t.expectEqual(cost, reference.total_work);
    const expected: gv.Error!?gv.Value(key) = switch (reference.outcome.?) {
        .success => |n| n,
        .failure => |err| err,
    };
    try t.expectEqualDeep(expected, gv.read(view, key));
    for (0..@as(usize, @intCast(cost + 1))) |grant| {
        const limits: dot.ir.Limits = .{ .max_work = grant, .max_bytes = 0 };
        const got = gv.readWith(view, key, .{ .limits = limits });
        if (grant < cost) try t.expectError(error.WorkLimit, got) else try t.expectEqualDeep(expected, got);

        var job = try Profile.graphvizReadSession(view, key, .{});
        defer job.deinit();
        const p = job.advance(@intCast(grant));
        try t.expectEqual(grant, p.work_used);
        try t.expectEqual(grant == cost, p.outcome != null);
        const final = job.run();
        try t.expectEqual(cost, final.total_work);
        try t.expectEqualDeep(reference.outcome, final.outcome);
        try t.expectEqualDeep(reference.problem(), job.problem());
    }
}

test "schema key shortcuts preserve every credit across map hits, misses and collisions" {
    // v41 and width share their initial Wyhash bucket for these table sizes.
    for ([_][]const u8{
        "graph { a -- b }",
        "graph { a:p -- b:q }",
        "graph { fontsize=11 a[width=1.5] a -- b [arrowsize=0] }",
        "graph { a[v41=8 width=0] b[width=\"3\"+\"px\"] a -- b [color=red] }",
        "graph { a[\"wi\" /* key */ + \"dth\"=5] a -- b [\"arrowsize\"=1] }",
        "strict graph { a -- b [arrowsize=1] x -- y b -- a [arrowsize=2] }",
        "strict graph { node[<width>=2] edge[arrowsize=3] a -- {b c} b -- a [penwidth=1] }",
    }) |source| {
        var result = try IR.parse(t.allocator, source, .{});
        defer result.deinit();
        const g = result.ir().?;
        try checkCredits(IR, try g.scopeView(.root), .fontsize);
        var nodes = g.nodeIterator();
        while (nodes.next()) |node| try checkCredits(IR, node, .width);
        var stream = try g.edgeIterator(.{});
        defer stream.deinit();
        var folded = try g.materialize(.{});
        defer folded.deinit();
        var stored = folded.edgeIterator();
        while (try stream.next()) |edge| {
            try checkCredits(IR, edge, .arrowsize);
            try checkCredits(IR, stored.next().?, .arrowsize);
        }
    }
}

test "missing schema keys still validate strict edge identity" {
    var result = try IR.parse(t.allocator, "strict graph { a -- b b -- a }", .{});
    defer result.deinit();
    var stream = try result.ir().?.edgeIterator(.{});
    defer stream.deinit();
    var edge = (try stream.next()).?;
    edge.edge.first_connection = @fromBackingInt(1);
    try t.expectError(error.InvalidHandle, gv.read(edge, .arrowsize));
    var job = try IR.graphvizReadSession(edge, .arrowsize, .{});
    defer job.deinit();
    const p = job.run();
    try t.expectEqual(error.InvalidHandle, p.outcome.?.failure);
    try t.expectError(error.WorkLimit, gv.readWith(edge, .arrowsize, .{ .limits = .{ .max_work = p.total_work - 1 } }));
}

test "closed Graphviz enums use the original spellings and only the requested key" {
    inline for (.{
        .{ .TB, .forward, .breadthfirst, .local },
        .{ .BT, .back, .nodesfirst, .global },
        .{ .LR, .both, .edgesfirst, .none },
        .{ .RL, .none, .breadthfirst, .local },
    }) |row| {
        const source = "digraph { rankdir=" ++ @tagName(row[0]) ++ " outputorder=" ++ @tagName(row[2]) ++
            " clusterrank=" ++ @tagName(row[3]) ++ " edge[dir=" ++ @tagName(row[1]) ++ "] a -> b }";
        var result = try IR.parse(t.allocator, source, .{});
        defer result.deinit();
        const graph = result.ir().?;
        const root = try graph.scopeView(.root);
        var it = try graph.edgeIterator(.{});
        defer it.deinit();
        const edge = (try it.next()).?;
        const rank: ?gv.RankDirection = try gv.read(root, .rankdir);
        const arrows: ?gv.ArrowDirection = try gv.read(edge, .dir);
        const order: ?gv.OutputOrder = try gv.read(root, .outputorder);
        const mode: ?gv.ClusterMode = try gv.read(root, .clusterrank);
        try t.expectEqual(row[0], rank.?);
        try t.expectEqual(row[1], arrows.?);
        try t.expectEqual(row[2], order.?);
        try t.expectEqual(row[3], mode.?);
    }
}

test "Graphviz enum absence, scope, explicit none, implicit empty and invalid spelling stay distinct" {
    var result = try IR.parse(t.allocator,
        \\digraph {
        \\    Rankdir=LR
        \\    subgraph s { }
        \\    a -> b
        \\    b -> c [dir=none]
        \\    c -> d [dir=BOTH]
        \\    d -> e [dir="ba" + "ck"]
        \\}
    , .{});
    defer result.deinit();
    const g = result.ir().?;
    const root = try g.scopeView(.root);
    try t.expectEqual(null, try gv.read(root, .rankdir));
    try t.expectEqual(null, try gv.read(root, .outputorder));
    try t.expectEqual(null, try gv.read(root, .clusterrank));
    const child = try g.scopeView(@fromBackingInt(1));
    try t.expectError(error.UnsupportedScope, gv.read(child, .rankdir));
    try t.expectError(error.UnsupportedScope, IR.graphvizReadSession(child, .outputorder, .{}));
    var edges = try g.edgeIterator(.{});
    defer edges.deinit();
    try t.expectError(error.ImplicitEmpty, gv.read((try edges.next()).?, .dir));
    try t.expectEqual(.none, (try gv.read((try edges.next()).?, .dir)).?);
    try t.expectError(error.InvalidValue, gv.read((try edges.next()).?, .dir));
    const split = (try edges.next()).?;
    try t.expectEqual(.back, (try gv.read(split, .dir)).?);
    try checkCredits(IR, split, .dir);
}

test "Graphviz enum conversion shares generic error precedence, source locations and credits" {
    const Case = struct { spelling: []const u8, failure: dot.ir.ReadError };
    for ([_]Case{
        .{ .spelling = "lr", .failure = error.InvalidValue },
        .{ .spelling = "L", .failure = error.InvalidValue },
        .{ .spelling = "LRx", .failure = error.InvalidValue },
        .{ .spelling = "\" LR\"", .failure = error.InvalidValue },
        .{ .spelling = "\"LR \"", .failure = error.InvalidValue },
        .{ .spelling = "\"\"", .failure = error.EmptyValue },
        .{ .spelling = "<LR>", .failure = error.UnsupportedValueForm },
        .{ .spelling = "\"bad\" + <LR>", .failure = error.UnsupportedValueForm },
        .{ .spelling = "\"bad\xff\"", .failure = error.InvalidIdentifier },
    }) |case| {
        var buf: [128]u8 = undefined;
        const source = try std.fmt.bufPrint(&buf, "graph {{ rankdir={s} }}", .{case.spelling});
        var result = try IR.parse(t.allocator, source, .{});
        defer result.deinit();
        const root = try result.ir().?.scopeView(.root);
        try t.expectError(case.failure, gv.read(root, .rankdir));
        const value = root.attribute("rankdir").?.value();
        try t.expectEqualStrings(case.spelling, value.raw().?);
        var generic = try IR.readSession(value, gv.RankDirection, .{});
        defer generic.deinit();
        var op = try IR.graphvizReadSession(root, .rankdir, .{});
        defer op.deinit();
        try t.expectEqual(case.failure, generic.run().outcome.?.failure);
        try t.expectEqual(case.failure, op.run().outcome.?.failure);
        try t.expectEqualDeep(generic.problem().?.location, op.problem().?.location);
        try checkCredits(IR, root, .rankdir);
    }
}

test "partial Graphviz enum reads retain uncertainty and locate malformed values across both routes" {
    const source = "digraph { rankdir=lr clusterrank=local broken -> ; }";
    inline for (.{ IR, IR.FromEvents(dot.Profile(.{})) }) |Source| {
        var result = try Source.parsePartial(t.allocator, source, .{});
        defer result.deinit();
        const root = try result.ir().?.scopeView(.root);
        const bad = (try gv.read(root, .rankdir)).unknown;
        try t.expectEqualDeep(root.attribute("rankdir").unknown.uncertainty, bad.uncertainty);
        const problem = bad.retained.?.problem;
        try t.expectEqual(error.InvalidValue, problem.reason);
        try t.expectEqualStrings("l", problem.location.?.span.slice(source));
        try t.expect((try gv.read(root, .outputorder)).unknown.retained == null);
        const mode = try gv.readWith(root, .clusterrank, .{});
        try t.expectEqual(.local, mode.unknown.retained.?.value);
        var job: IR.PartialGraphvizReadSession(.clusterrank) = try IR.graphvizReadSession(root, .clusterrank, .{});
        defer job.deinit();
        while (job.advance(1).outcome == null) {}
        try t.expectEqualDeep(mode, job.run().outcome.?.success);
    }
}

test "enum cancellation and work limits cover key lookup, comments and pending batch errors" {
    const source =
        \\digraph {
        \\    "rank" + "dir"="L" /* a longer comment between operands */ + "R"
        \\    outputorder="nodesfirst012345678901234567890123456789"
        \\    clusterrank=GLOBAL
        \\}
    ;
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    const root = try result.ir().?.scopeView(.root);
    try t.expectEqual(.LR, (try gv.read(root, .rankdir)).?);
    try t.expectError(error.InvalidValue, gv.read(root, .outputorder));
    try t.expectError(error.InvalidValue, gv.read(root, .clusterrank));
    inline for (.{ .rankdir, .outputorder }) |key| {
        try checkCredits(IR, root, key);
        var job = try IR.graphvizReadSession(root, key, .{});
        defer job.deinit();
        const total: usize = @intCast(job.run().total_work);
        for (1..total) |at| {
            var hook = Hook{ .stop = 3 };
            var limited = try Runtime.graphvizReadSession(root, key, .{
                .policy = .{ .execution = .{ .cancellation = true, .cancellation_interval = @intCast(at) } },
                .cancellation = hook.token(),
            });
            defer limited.deinit();
            const cancelled = limited.run();
            try t.expectEqual(at, cancelled.total_work);
            try t.expectEqual(error.Cancelled, cancelled.outcome.?.failure);
            try t.expect(limited.problem() == null);
            hook = .{ .stop = @intCast(at + 2) };
            try t.expectError(error.Cancelled, gv.readWith(root, key, .{ .cancellation = hook.token() }));
        }
    }
}
