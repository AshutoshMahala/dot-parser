//! Associate an original IR operand with a composed DOT owner's child result.
//! All positions are in the immutable original buffer. No child work or index.
const std = @import("std");
const support = @import("parser_support");
const Span = support.location.Span;
const composition = @import("../dot/composition.zig");

pub const AssociationError = error{ SourceMismatch, EncodingMismatch, InvalidOperand };
pub const BindError = error{ SourceMismatch, EncodingMismatch, DocumentUnavailable, MarkupRetentionDisabled };

pub fn checkSource(owner: anytype, other: anytype) error{ SourceMismatch, EncodingMismatch }!void {
    if (owner.source.ptr != other.source.ptr or owner.source.len != other.source.len) return error.SourceMismatch;
    if (owner.source_info.encoding != other.source_info.encoding) return error.EncodingMismatch;
}

// Partial values refer to a distinct graph type with coverage data.
pub fn core(graph: anytype) if (@hasField(@TypeOf(graph.*), "_data")) *const @FieldType(@TypeOf(graph.*), "_data") else @TypeOf(graph) {
    return if (@hasField(@TypeOf(graph.*), "_data")) &graph._data else graph;
}

fn envelope(owner: anytype, part: anytype) AssociationError!?Span {
    try checkSource(owner, part.graph);
    // Port values are derived strings, even for a written <p> identifier.
    if (part.selected != .written) return null;
    const written = part.selected.written;
    const raw = written.raw;
    const width: u32 = owner.source_info.unitBytes();
    const wrap: u32 = switch (written.form) {
        .html, .quoted => width,
        .bare, .numeral => 0,
    };
    if (raw.endOffset() > owner.source.len or raw.start % width != 0 or raw.len % width != 0 or
        raw.len < 2 * wrap or raw.len == 0 or written.inner.start != raw.start + wrap or
        written.inner.len != raw.len - 2 * wrap) return error.InvalidOperand;
    return if (written.form == .html) raw else null;
}

/// The scanner and the delayed selector both emit strictly ordered, disjoint spans.
fn find(comptime T: type, items: []const T, key: Span) ?*const T {
    var lo: usize = 0;
    var hi = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const span = if (T == Span) items[mid] else items[mid].envelope;
        if (span.start == key.start) return if (span.len == key.len) &items[mid] else null;
        if (span.start < key.start) lo = mid + 1 else hi = mid;
    }
    return null;
}

pub fn For(comptime Host: type) type {
    const Entry = Host.MarkupResult;
    const Checked = Host.CheckResult;
    const can_delay = @FieldType(Checked, "_delayed") != void;
    return struct {
        pub const Ports = @import("label_ports.zig").For(Host);
        pub const Lookup = union(enum) {
            not_markup,
            not_requested,
            pending,
            unavailable,
            retained: *const Entry,
        };

        fn enabled(owner: *const Checked) bool {
            if (Entry == void) return false;
            return if (can_delay) owner._delayed.enabled else Host.baseline.parsing.retention.markup;
        }

        pub const Borrowed = struct {
            owner: *const Checked,
            const Direct = Ports.Methods(@This());
            pub const resolveTailPort = Direct.resolveTailPort;
            pub const resolveHeadPort = Direct.resolveHeadPort;
            pub const portMatches = Direct.portMatches;

            /// Re-read the owner after each selection or processing operation.
            /// An entry pointer is valid only until the next mutation or deinit.
            pub fn lookup(self: @This(), part: anytype) AssociationError!Lookup {
                const owner = self.owner;
                const span = try envelope(&owner.dot.document.?, part) orelse return .not_markup;
                if (Entry != void) if (owner.markupResults()) |entries| {
                    if (find(Entry, entries, span)) |entry| return .{ .retained = entry };
                };
                if (can_delay and owner._delayed.mode == .passthrough) {
                    if (find(Span, owner.pendingMarkup(), span) != null)
                        return if (owner._delayed.closed) .unavailable else .pending;
                    return .not_requested;
                }
                return if (owner.markup.requested) .unavailable else .not_requested;
            }
        };

        pub fn bind(graph: anytype, owner: *const Checked) BindError!Borrowed {
            if (!enabled(owner)) return error.MarkupRetentionDisabled;
            const doc = if (owner.dot.document) |*d| d else return error.DocumentUnavailable;
            try checkSource(doc, core(graph));
            return .{ .owner = owner };
        }

        /// Only a proactive call can return entries from the one-shot route.
        /// No references into the temporary DOT owner or the returned IR.
        pub const Owned = if (Entry == void) void else struct {
            allocator: std.mem.Allocator,
            entries: std.ArrayList(Entry),
            enabled: bool,
            retained: bool,
            _port_context: @FieldType(Checked, "_port_context"),

            pub fn take(allocator: std.mem.Allocator, checked: *Checked) @This() {
                const entries = checked._markup_results;
                checked._markup_results = .empty;
                return .{
                    .allocator = allocator,
                    .entries = entries,
                    .enabled = enabled(checked),
                    .retained = checked._markup_retained,
                    ._port_context = if (entries.items.len != 0) checked._port_context else undefined,
                };
            }
            pub fn deinit(self: *@This()) void {
                composition.releaseChildren(self.allocator, &self.entries);
                self.* = undefined;
            }
            pub fn lookup(self: *const @This(), graph: anytype, part: anytype) (BindError || AssociationError)!Lookup {
                if (!self.enabled) return error.MarkupRetentionDisabled;
                const span = try envelope(core(graph orelse return error.DocumentUnavailable), part) orelse return .not_markup;
                if (find(Entry, self.entries.items, span)) |entry| return .{ .retained = entry };
                return if (self.retained) .unavailable else .not_requested;
            }
        };
    };
}
