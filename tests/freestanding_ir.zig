//! Consumed lowering/query/materialization with an explicit fixed-buffer
//! allocator: no libc, OS, global allocator, recursion, or renderer required.
const std = @import("std");
const dot = @import("dot_parser");

export fn indexed_fixed_ir(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32, stepped: bool) u32 {
    const Dot = dot.Profile(.{});
    const IR = dot.ir.Lowering(.{ .indexes = .{ .connections = true, .scope_memberships = true }, .policy = .{ .execution = .{ .metering = true } } });
    var buffer = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    const allocator = buffer.allocator();
    var parsed = Dot.parseAndValidate(allocator, source[0..length], dot.diagnostic.discard, .{});
    defer parsed.deinit(allocator);
    if (!parsed.documentValid()) return 0;
    const doc = &parsed.document.?;
    const options = .{ .interpretation = Dot.interpretation(doc, .{}) };
    const bounds = IR.loweringBounds(doc.capacities(), options) catch return 0;
    const layout = IR.loweringLayout(bounds.graph, bounds.scratch) catch return 0;
    const retained = allocator.alignedAlloc(u8, .@"16", layout.graph_bytes) catch return 0;
    const temporary = allocator.alignedAlloc(u8, .@"16", layout.scratch_bytes) catch return 0;
    const pools = layout.bind(retained, temporary) catch return 0;
    var graph = if (stepped) blk: {
        var session = IR.loweringSessionIn(doc, pools, options) catch return 0;
        defer session.deinit();
        while (session.advance(1).outcome == null) {}
        break :blk session.takeResult() catch return 0;
    } else (IR.lowerCompleteIn(doc, pools, options).graph orelse return 0);
    defer graph.deinit();
    if (graph.nodes.len == 0) return 0;
    var query = IR.hasEdgeSession(&graph, @fromBackingInt(0), @fromBackingInt(@as(u32, @intCast(graph.nodes.len - 1))), .{}) catch return 0;
    defer query.deinit();
    while (query.advance(1).outcome == null) {}
    if (query.outcome.? == .failure) return 0;
    return @backingInt(graph.scopeMembership(.root) catch return 0) +% @as(u32, @intFromBool(query.outcome.?.success));
}
// Capability omission also applies to query/expansion drivers. Caller scratch
// can serve an allocator-built topology IR without any attribute reservation.
export fn topology_operations(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32, stepped: bool) u32 {
    const IR = dot.ir.Lowering(.{ .capabilities = .{ .attributes = false }, .policy = .{ .execution = .{ .metering = true } } });
    var storage = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    const allocator = storage.allocator();
    var result = IR.parsePartial(allocator, source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    const layout = IR.edgeScratchLayout(graph, .{ .members = 64, .strict_pairs = 128 }) catch return 0;
    const bytes = allocator.alignedAlloc(u8, .@"16", layout.byte_size) catch return 0;
    defer allocator.free(bytes);
    const scratch = layout.bind(bytes) catch return 0;
    var count: u32 = 0;
    if (stepped) {
        var edges = IR.edgeSessionIn(graph, scratch, .{}) catch return 0;
        defer edges.deinit();
        while (true) {
            const p = edges.advance(7);
            if (p.edge != null) count +%= 1;
            if (p.outcome) |outcome| {
                if (outcome == .failure) return 0;
                break;
            }
        }
    } else {
        var edges = graph.edgeIteratorIn(scratch, .{}) catch return 0;
        defer edges.deinit();
        while (edges.next() catch return 0) |_| count +%= 1;
    }
    var expanded = graph.materialize(.{}) catch return 0;
    defer expanded.deinit();
    return if (expanded.edges.len == count) count else 0;
}

// Caller scratch works independently of the graph's storage backend. Consuming
// both direct and stepped routes here checks that neither introduces OS calls.
export fn fixed_queries(source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, stepped: bool) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var parser_memory = std.heap.FixedBufferAllocator.init(parse_memory[0..parse_capacity]);
    var result = dot.ir.parsePartial(parser_memory.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    const Retained = IR.FixedGraphStorage(.{ .nodes = 32 });
    var edge_memory: IR.FixedEdgeScratch(Retained, .{ .members = 64, .strict_pairs = 128 }) = .{};
    var attribute_memory: IR.FixedAttributeScratch(.{ .winners = 16 }) = .{};
    var count: u32 = 0;
    if (stepped) {
        var edges = IR.edgeSessionIn(graph, edge_memory.storage(), .{}) catch return 0;
        defer edges.deinit();
        while (true) {
            const p = edges.advance(7);
            if (p.edge) |edge| {
                count +%= 1;
                var values = IR.attributesSessionIn(edge, attribute_memory.storage(), .{}) catch return 0;
                defer values.deinit();
                while (true) {
                    const v = values.advance(7);
                    if (v.attribute != null) count +%= 1;
                    if (v.outcome) |o| {
                        if (o == .failure) return 0;
                        break;
                    }
                }
            }
            if (p.outcome) |o| return if (o == .success) count else 0;
        }
    }
    var edges = graph.edgeIteratorIn(edge_memory.storage(), .{}) catch return 0;
    defer edges.deinit();
    while (edges.next() catch return 0) |edge| {
        count +%= 1;
        var values = edge.attributesIn(attribute_memory.storage(), .{}) catch return 0;
        defer values.deinit();
        while (values.next() catch return 0) |_| count +%= 1;
    }
    return count;
}
// Parse storage remains independently supplied. Neither fixed IR route below
// calls an allocator or expands edges during construction.
export fn fixed_ir(source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, resumable: bool) u32 {
    return fixedLowering(true, source, length, parse_memory, parse_capacity, resumable);
}
export fn fixed_topology_ir(source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, resumable: bool) u32 {
    return fixedLowering(false, source, length, parse_memory, parse_capacity, resumable);
}
fn fixedLowering(comptime with_attributes: bool, source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, resumable: bool) u32 {
    const P = dot.Profile(.{ .policy = .{ .retention = .{ .partial = true } } });
    const IR = dot.ir.Lowering(.{ .capabilities = .{ .attributes = with_attributes }, .policy = .{ .execution = .{ .metering = true } } });
    var parse_storage = std.heap.FixedBufferAllocator.init(parse_memory[0..parse_capacity]);
    var parsed = P.parseAndValidate(parse_storage.allocator(), source[0..length], dot.diagnostic.discard, .{});
    defer parsed.deinit(parse_storage.allocator());
    const doc = if (parsed.document) |*value| value else return 0;
    const Retained = IR.FixedGraphStorage(.{
        .nodes = 32,
        .scopes = 8,
        .occurrences = 16,
        .mentions = 128,
        .connections = 64,
        .declarations = if (with_attributes) 64 else 0,
        .attributes = if (with_attributes) 128 else 0,
        .attribute_keys = if (with_attributes) 32 else 0,
        .attribute_states = if (with_attributes) 1024 else 0,
        .coverage_gaps = 16,
    });
    const Scratch = IR.FixedLoweringScratch(Retained, .{ .nesting = 32, .edge_nesting = 8, .pending_endpoints = 64 });
    var retained: Retained = .{};
    var scratch: Scratch = .{};
    const memory: IR.LoweringMemory = .{ .graph = retained.storage(), .scratch = scratch.storage() };
    const options = .{ .interpretation = P.interpretation(doc, .{}) };
    if (resumable) {
        var operation = IR.partialLoweringSessionIn(doc, memory, options) catch return 0;
        defer operation.deinit();
        while (operation.advance(7).outcome == null) {}
        const graph = operation.takeResult() catch return 0;
        return graph.nodeCount();
    }
    const lowered = IR.lowerPartialIn(doc, memory, options);
    return if (lowered.graph) |graph| graph.nodeCount() else 0;
}
export fn typed_reads(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = IR.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    var nodes = graph.nodeIterator();
    const node = nodes.next() orelse return 0;
    const job = node.attribute("job") orelse return 0;
    const status = job.value().read(enum { pending, active, paused, cancelled, stopped, skipped, failed, done }) catch return 0;
    if (status != .active) return 0;
    const priority = node.attribute("priority") orelse return 0;
    var op = IR.readSession(priority.value(), u32, .{}) catch return 0;
    defer op.deinit();
    while (op.advance(32).outcome == null) {}
    return switch (op.outcome.?) {
        .success => |value| value,
        .failure => 0,
    };
}
export fn custom_reads(v: *const dot.ir.Lowering(.{}).Graph.ValueView) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const Length = struct {
        n: u32,
        pub const Reader = struct {
            pub const Value = LengthValue;
            pub const Error = error{};
            n: u32 = 0,
            pub fn feed(self: *@This(), _: dot.logical.Scalar) Error!void {
                self.n += 1;
            }
            pub fn finish(self: *@This()) Error!?Value {
                return .{ .n = self.n };
            }
        };
        const LengthValue = @This();
    };
    const direct = v.read(Length) catch return 0;
    const bounded = v.readAsWith(Length.Reader, .{}) catch return 0;
    var op = IR.readAsSession(v.*, Length.Reader, .{}) catch return 0;
    defer op.deinit();
    while (op.advance(7).outcome == null) {}
    return switch (op.outcome.?) {
        .success => |result| if (result.n == direct.n and result.n == bounded.n) result.n else 0,
        .failure => 0,
    };
}
export fn float_reads(v: *const dot.ir.Lowering(.{}).Graph.ValueView) u64 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const narrow = v.read(f32) catch return 0;
    const wide = v.readWith(f64, .{}) catch return 0;
    var op = IR.readSession(v.*, f64, .{}) catch return 0;
    defer op.deinit();
    while (op.advance(7).outcome == null) {}
    return switch (op.outcome.?) {
        .success => |result| if (@as(u64, @bitCast(result)) == @as(u64, @bitCast(wide))) @as(u64, @bitCast(result)) ^ @as(u32, @bitCast(narrow)) else 0,
        .failure => 0,
    };
}
export fn resumable_attributes(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    var edges = graph.edgeIterator(.{}) catch return 0;
    defer edges.deinit();
    const edge = (edges.next() catch return 0) orelse return 0;
    var stream = IR.attributesSession(edge, .{}) catch return 0;
    defer stream.deinit();
    var query = IR.attributeSession(edge, "color", .{}) catch return 0;
    defer query.deinit();
    while (query.advance(7).outcome == null) {}
    if (query.outcome.? == .failure) return 0;
    var count: u32 = 0;
    while (true) {
        const progress = stream.advance(7);
        if (progress.attribute) |entry| {
            const value = switch (entry) {
                .known => |v| v,
                .unknown => |u| u.retained.?,
            };
            count +%= value.resolved.attribute orelse 1;
        }
        if (progress.outcome) |outcome| return switch (outcome) {
            .success => count,
            .failure => 0,
        };
    }
}
export fn resumable_query(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    var nodes = graph.nodeIterator();
    const from = nodes.next() orelse return 0;
    const to = nodes.next() orelse return 0;
    var query = IR.hasEdgeSession(graph, from.id, to.id, .{}) catch return 0;
    defer query.deinit();
    while (true) {
        const p = query.advance(7);
        if (p.outcome) |outcome| return switch (outcome) {
            .success => |answer| switch (answer) {
                .known => |found| if (found) 1 else 2,
                .unknown => 3,
            },
            .failure => 0,
        };
    }
}
export fn resumable_edge_stream(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    var stream = IR.edgeSession(graph, .{}) catch return 0;
    defer stream.deinit();
    var count: u32 = 0;
    while (true) {
        const p = stream.advance(7);
        if (p.edge != null) count += 1;
        if (p.outcome) |outcome| return switch (outcome) {
            .success => count,
            .failure => 0,
        };
    }
}
export fn resumable_lowering(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const P = dot.Profile(.{ .policy = .{ .retention = .{ .partial = true } } });
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var parsed = P.parseAndValidate(fixed.allocator(), source[0..length], dot.diagnostic.discard, .{});
    defer parsed.deinit(fixed.allocator());
    const doc = if (parsed.document) |*doc| doc else return 0;
    var session = IR.partialLoweringSession(fixed.allocator(), doc, .{ .interpretation = P.interpretation(doc, .{}) }) catch return 0;
    defer session.deinit();
    while (session.advance(7).outcome == null) {}
    var ir = session.takeResult() catch return 0;
    defer ir.deinit();
    return @intCast(ir._data.nodes.len);
}
export fn resumable_edges(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var session = ir.materializationSession(.{}) catch return 0;
    defer session.deinit();
    while (session.advance(7).outcome == null) {}
    var graph = session.takeResult() catch return 0;
    defer graph.deinit();
    var iterator = graph.edgeIterator();
    var count: u32 = 0;
    while (iterator.next()) |edge| {
        var values = edge.attributes();
        while (values.next()) |_| count +%= 1;
        count +%= 1;
    }
    return count;
}
export fn retained_snapshot(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var nodes = ir.nodeIterator();
    var count: u32 = 0;
    while (nodes.next()) |node| {
        var mentions = node.mentions();
        while (mentions.next()) |_| count +%= 1;
        const value = switch (node.attribute("color")) {
            .known => |v| v,
            .unknown => |u| u.retained,
        };
        if (value != null) count +%= 1;
        var values = node.attributes(.{}) catch return 0;
        defer values.deinit();
        while (values.next() catch return 0) |answer| {
            const retained = switch (answer) {
                .known => |v| v,
                .unknown => |u| u.retained.?,
            };
            count +%= retained.resolved.attribute orelse 1;
        }
    }
    var scopes = ir.scopeIterator();
    while (scopes.next()) |scope| {
        var values = scope.attributes(.{}) catch return 0;
        defer values.deinit();
        while (values.next() catch return 0) |_| count +%= 1;
    }
    return count;
}
export fn retained_edges(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = dot.ir.parsePartial(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var graph = ir.materialize(.{}) catch return 0;
    defer graph.deinit();
    var edges = graph.edgeIterator();
    var count: u32 = 0;
    while (edges.next()) |edge| {
        var values = edge.attributes();
        while (values.next()) |answer| {
            const value = switch (answer) {
                .known => |v| v,
                .unknown => |u| u.retained.?,
            };
            count +%= value.resolved.attribute orelse 1;
        }
        count +%= 1;
    }
    return count;
}
export fn topology(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    const a = fixed.allocator();
    var parsed = dot.parseAndValidate(a, source[0..length], dot.diagnostic.discard, .{});
    defer parsed.deinit(a);
    if (!parsed.documentValid()) return 0;
    const doc = &parsed.document.?;
    var ir = dot.ir.Lowering(.{}).lowerComplete(a, doc, .{ .interpretation = dot.Profile(.{}).interpretation(doc, .{}) }) catch return 0;
    defer ir.deinit();
    if ((ir.findNode("a") catch return 0)) |from| {
        var name: [16]u8 = undefined;
        var writer = std.Io.Writer.fixed(&name);
        ir.writeNodeName(from, &writer) catch return 0;
        if (!std.mem.eql(u8, writer.buffered(), "a")) return 0;
        if ((ir.findNode("b") catch return 0)) |to| {
            if (!(ir.hasEdge(from, to) catch return 0)) return 0;
        }
    }
    var graph = ir.materialize(.{ .attributes = false }) catch return 0;
    defer graph.deinit();
    return @intCast(graph.edges.len);
}

export fn convenient(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var nodes = ir.nodeIterator();
    var count: u32 = 0;
    while (nodes.next()) |node| {
        var name: [64]u8 = undefined;
        var writer = std.Io.Writer.fixed(&name);
        writer.print("{f}", .{node.name()}) catch return 0;
        count += 1;
    }
    return count;
}

export fn materialized_attributes(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var graph = ir.materialize(.{}) catch return 0;
    defer graph.deinit();
    var edges = graph.edgeIterator();
    var count: u32 = 0;
    while (edges.next()) |edge| {
        if (edge.attribute("color") != null) count +%= 1;
        var values = edge.attributes();
        while (values.next()) |attribute| count +%= attribute.resolved.attribute orelse 0;
    }
    return count;
}

export fn streaming(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var edges = ir.edgeIterator(.{}) catch return 0;
    defer edges.deinit();
    var count: u32 = 0;
    while (edges.next() catch return 0) |_| count += 1;
    return count;
}

export fn port_views(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var edges = ir.edgeIterator(.{}) catch return 0;
    defer edges.deinit();
    var buffer: [64]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    if ((edges.next() catch return 0)) |edge| {
        if ((edge.tailPort() catch return 0)) |port| {
            if (port.syntax()) |syntax| {
                syntax.first().writeLogicalWith(&writer, .{}) catch return 0;
                _ = syntax.compassWith(.{}) catch return 0;
            }
            const parts = port.graphvizPartsWith(.{}) catch return 0;
            parts.name().writeLogicalWith(&writer, .{}) catch return 0;
            _ = parts.compassWith(.{}) catch return 0;
            _ = parts.asCompassWith(.{}) catch return 0;
        }
    }
    return @intCast(writer.buffered().len);
}

export fn attributes(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var buffer: [64]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    if ((ir.findNode("a") catch return 0)) |id| {
        const node = ir.nodeView(id) catch return 0;
        if (node.attribute("color")) |value|
            writer.print("{f}", .{value.value()}) catch return 0;
        var values = node.attributes(.{}) catch return 0;
        defer values.deinit();
        while (values.next() catch return 0) |entry|
            writer.print("{f}={f}", .{ entry.key(), entry.value() }) catch return 0;
    }
    const root = ir.scopeView(.root) catch return 0;
    var graph_values = root.attributes(.{}) catch return 0;
    defer graph_values.deinit();
    while (graph_values.next() catch return 0) |entry|
        writer.print("{f}={f}", .{ entry.key(), entry.value() }) catch return 0;
    var edges = ir.edgeIterator(.{}) catch return 0;
    defer edges.deinit();
    if ((edges.next() catch return 0)) |edge| {
        const view = edge;
        if ((view.attribute("weight") catch return 0)) |value|
            writer.print("{f}", .{value.value()}) catch return 0;
        var values = view.attributes(.{}) catch return 0;
        defer values.deinit();
        while (values.next() catch return 0) |entry|
            writer.print("{f}={f}", .{ entry.key(), entry.value() }) catch return 0;
    }
    return @intCast(writer.buffered().len);
}

export fn value_parts(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    var fixed: std.heap.FixedBufferAllocator = .init(memory[0..capacity]);
    var result = dot.ir.parse(fixed.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const ir = result.ir() orelse return 0;
    var nodes = ir.nodeIterator();
    var count: u32 = 0;
    var buffer: [128]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    while (nodes.next()) |node| {
        const label = node.attribute("label") orelse continue;
        const value = label.value();
        var parts = value.partsWith(.{}) catch return 0;
        while (parts.next() catch return 0) |part| {
            if (part.fragment()) |fragment| count += @intCast(fragment.input.bytes.len);
            count += @intFromBool(part.kind() == .string);
        }
        value.writeLogicalWith(&writer, .{}) catch return 0;
        const copy = value.toString(fixed.allocator()) catch return 0;
        defer fixed.allocator().free(copy);
        count += @intCast(copy.len);
    }
    return count;
}

export fn fixed_materialization(source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, with_attributes: bool, stepped: bool) u32 {
    return if (with_attributes) fixedMaterialization(true, .none, source, length, parse_memory, parse_capacity, stepped) else fixedMaterialization(false, .none, source, length, parse_memory, parse_capacity, stepped);
}
export fn fixed_adjacency(source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, with_attributes: bool, stepped: bool) u32 {
    return if (with_attributes) fixedMaterialization(true, .all, source, length, parse_memory, parse_capacity, stepped) else fixedMaterialization(false, .all, source, length, parse_memory, parse_capacity, stepped);
}
fn fixedMaterialization(comptime with_attributes: bool, comptime adjacency: dot.ir.Adjacency, source: [*]const u8, length: u32, parse_memory: [*]u8, parse_capacity: u32, stepped: bool) u32 {
    const IR = dot.ir.Lowering(.{ .capabilities = .{ .attributes = with_attributes } });
    var arena: std.heap.FixedBufferAllocator = .init(parse_memory[0..parse_capacity]);
    var parsed = IR.parsePartial(arena.allocator(), source[0..length], .{}) catch return 0;
    defer parsed.deinit();
    const graph = parsed.ir() orelse return 0;
    const selection = .{ .attributes = with_attributes, .adjacency = adjacency };
    const Output = IR.FixedMaterializedStorage(.{ .edges = 128, .attribute_states = if (with_attributes) 256 else 0, .attribute_keys = if (with_attributes) 32 else 0, .adjacency_offsets = if (adjacency == .none) 0 else 260, .adjacency_entries = if (adjacency == .none) 0 else 256 }, selection);
    var output: Output = .{};
    var scratch: IR.FixedMaterializationScratch(IR.FixedGraphStorage(.{ .nodes = 64 }), Output, .{ .members = 128 }, .{}) = .{};
    const memory: IR.MaterializationMemory(selection) = .{ .output = output.storage(), .scratch = scratch.storage() };
    if (stepped) {
        var operation = graph.materializationSessionIn(memory, .{}) catch return 0;
        defer operation.deinit();
        while (operation.advance(7).outcome == null) {}
        var result = operation.takeResult() catch return 0;
        defer result.deinit();
        if (adjacency == .none) return @intCast(result.edges.len);
        return adjacencyCount(&result);
    }
    var result = graph.materializeIn(memory, .{});
    const materialized = if (result.materialized) |*value| value else return 0;
    defer materialized.deinit();
    if (adjacency == .none) return materialized.capacities().edges;
    return adjacencyCount(materialized);
}
fn adjacencyCount(graph: anytype) u32 {
    var total: u32 = 0;
    var nodes = graph.nodeIterator();
    while (nodes.next()) |node| {
        var edges = node.edges(.{});
        while (edges.next()) |entry| total +%= @as(u32, @backingInt(entry.neighbor().id)) + @intFromBool(entry.directions().undirected);
    }
    return total;
}

// Event construction also works with a caller's allocator on freestanding
// targets; this is not the future per-pool fixed event API.
export fn event_ir(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const Dot = dot.Profile(.{});
    const IR = dot.ir.Lowering(.{ .indexes = .{ .connections = true, .scope_memberships = true } });
    var buffer = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var result = IR.FromEvents(Dot).parse(buffer.allocator(), source[0..length], .{}) catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    return @intCast(graph.nodes.len);
}

export fn resumable_event_ir(source: [*]const u8, length: u32, memory: [*]u8, capacity: u32) u32 {
    const E = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } }).FromEvents(dot.Profile(.{ .policy = .{ .execution = .{ .metering = true } } }));
    var buffer = std.heap.FixedBufferAllocator.init(memory[0..capacity]);
    var session = E.PartialSession.init(buffer.allocator(), source[0..length], .{}) catch return 0;
    defer session.deinit();
    while (session.advance(7).outcome == null) {}
    var result = session.takeResult() catch return 0;
    defer result.deinit();
    const graph = result.ir() orelse return 0;
    return @intCast(graph._data.nodes.len);
}

// Event construction borrows explicit pools and does not need even a buffer
// allocator. Source measurement below is an optional explicit sizing exercise.
export fn fixed_event_ir(source: [*]const u8, length: u32, stepped: bool, partial: bool) u32 {
    const D = dot.Profile(.{ .policy = .{ .execution = .{ .metering = true } } });
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const E = IR.FromEvents(D);
    const Retained = IR.FixedGraphStorage(.{ .nodes = 32, .scopes = 8, .occurrences = 16, .mentions = 128, .connections = 64, .endpoint_ports = 32, .attributes = 128, .attribute_keys = 32, .attribute_states = 1024, .declarations = 64, .coverage_gaps = 32 });
    const Scratch = E.FixedParseScratch(Retained, .{ .nesting = 8, .stage_statements = 64, .stage_scopes = 16, .stage_attributes = 128, .stage_links = 64, .stage_ports = 32, .replay_frames = 64, .pending_endpoints = 64, .validation_keys = 128, .partial_bookkeeping = true });
    var retained: Retained = .{};
    var scratch: Scratch = .{};
    const memory: E.ParseMemory = .{ .graph = retained.storage(), .scratch = scratch.storage() };
    if (partial) {
        if (stepped) {
            var session = E.FixedPartialSession.init(source[0..length], memory, .{}) catch return 0;
            defer session.deinit();
            while (session.advance(7).outcome == null) {}
            const result = session.takeResult() catch return 0;
            return if (result.graph) |graph| graph.nodeCount() else 0;
        }
        const result = E.parsePartialIn(source[0..length], memory, .{});
        return if (result.graph) |graph| graph.nodeCount() else 0;
    }
    var parser: dot.FixedParseScratch(.{ .nesting = 8 }) = .{};
    const counted = D.measureIn(source[0..length], parser.storage(), dot.diagnostic.discard, .{});
    const bounds = E.parseBounds(counted.capacities orelse return 0, .{}) catch return 0;
    if (bounds.graph.nodes > 32) return 0;
    if (stepped) {
        var session = E.FixedSession.init(source[0..length], memory, .{}) catch return 0;
        defer session.deinit();
        while (session.advance(7).outcome == null) {}
        const result = session.takeResult() catch return 0;
        return if (result.graph) |graph| @intCast(graph.nodes.len) else 0;
    }
    const result = E.parseIn(source[0..length], memory, .{});
    return if (result.graph) |graph| @intCast(graph.nodes.len) else 0;
}

export fn graphviz_width(node: *const dot.ir.Lowering(.{}).Graph.NodeView, stepped: bool) f64 {
    if (!stepped) return (dot.ir.graphviz.readWith(node.*, .width, .{}) catch return -1) orelse 0;
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var op = IR.graphvizReadSession(node.*, .width, .{}) catch return -1;
    defer op.deinit();
    while (true) switch (op.advance(7).outcome orelse continue) {
        .success => |width| return width orelse 0,
        .failure => return -1,
    };
}

export fn graphviz_left_to_right(root: *const dot.ir.Lowering(.{}).Graph.ScopeView, stepped: bool) bool {
    if (!stepped) return (dot.ir.graphviz.read(root.*, .rankdir) catch return false) == .LR;
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    var op = IR.graphvizReadSession(root.*, .rankdir, .{}) catch return false;
    defer op.deinit();
    while (true) switch (op.advance(7).outcome orelse continue) {
        .success => |dir| return dir == .LR,
        .failure => return false,
    };
}
