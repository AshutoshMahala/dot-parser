//! Optional Graphviz declaration provider. Validation collects only facts
//! which cannot be recovered from check coverage or the retained attributes.
const support = @import("parser_support");
const processor = support.processor;
const syntax = @import("syntax.zig");
const logical = @import("logical.zig");
const policy = @import("policy.zig");
const Availability = processor.PortAvailability;

pub const Facts = struct {
    rejected: bool = false,
    gap: bool = false,

    pub fn availability(self: Facts, parsed: anytype, validation: ?@import("validate.zig").Result, mode: policy.Mode) Availability {
        if (mode != .graphviz) return .unsupported;
        if (self.rejected) return .rejected;
        if (self.gap or parsed.outcome != .success or parsed.completion != .complete or parsed.document == null or !parsed.document.?.scopeComplete()) return .incomplete;
        const checked = validation orelse return .incomplete;
        const c = checked.checks;
        // An unrelated attribute-value gap (e.g. an ignored BOGUS key)
        // may mark the aggregate incomplete even when every prerequisite ran.
        if ((checked.completion != .complete and checked.completion != .incomplete) or c.graphviz_elements != .complete or c.graphviz_content != .complete or
            c.duplicate_attribute != .complete or c.references != .complete) return .incomplete;
        return .available;
    }
};

fn spelling(actual: support.encoding.Actual, raw: []const u8, comptime expected: []const u8) bool {
    switch (actual) {
        inline else => |a| return support.encoding.Reader(a).asciiEqual(raw, expected, true),
    }
}

pub fn Provider(comptime Result: type, comptime Policies: type, comptime wrapped: bool) type {
    return struct {
        pub const comparison: processor.PortComparison = .ascii_case_insensitive;
        pub const accepts_concatenation = false;
        pub const Context = if (Policies.runtime_policy) logical.Options else void;

        pub fn capture(prepared: anytype) Context {
            if (Context == void) return {};
            return logical.attributeOptions(if (wrapped) prepared.host.policies else prepared.policies);
        }
        pub fn Reader(comptime actual: support.encoding.Actual) type {
            return logical.Reader(actual);
        }
        pub fn reader(comptime actual: support.encoding.Actual, name: processor.Fragment, context: Context) processor.Fragment.Error!Reader(actual) {
            return Reader(actual).init(name, if (Context == void) comptime logical.attributeOptions(Policies.baseline) else context);
        }

        pub const Declaration = struct {
            document: *const syntax.Document,
            index: u32,
            pub fn element(self: Declaration) syntax.NodeView {
                return self.document.node(self.document.attributes[self.index].owner).?;
            }
            pub fn attribute(self: Declaration) syntax.AttributeView {
                return .{ .document = self.document.*, .index = self.index };
            }
        };
        fn document(result: *const Result) ?*const syntax.Document {
            const base = if (wrapped) &result.host else result;
            return if (base.parse.document) |*doc| doc else null;
        }
        pub fn declaration(result: *const Result, id: u32) ?Declaration {
            const doc = document(result) orelse return null;
            if (id >= doc.attributes.len) return null;
            return .{ .document = doc, .index = id };
        }

        pub fn init(result: *const Result, _: processor.Fragment, _: Context) Cursor {
            const base = if (wrapped) &result.host else result;
            return .{ .doc = document(result), .status = base.port_availability };
        }
        pub const Cursor = struct {
            doc: ?*const syntax.Document,
            status: Availability,
            index: u32 = 0,
            last: ?u32 = null,

            pub fn step(self: *Cursor) processor.PortStep {
                const doc = self.doc orelse return .{ .end = self.status };
                if (self.status == .unsupported or self.index == doc.attributes.len) return .{ .end = self.status };
                const id = self.index;
                self.index += 1;
                const attr = doc.attributes[id];
                const actual = doc.source_info.encoding;
                const key = attr.name.slice(doc.source);
                if (!spelling(actual, key, "PORT")) return .pending;
                const owner = doc.node(attr.owner).?;
                const tag = owner.name().?;
                if ((!spelling(actual, tag, "TD") and !spelling(actual, tag, "TABLE")) or !owner.headerComplete().?) return .pending;
                if (self.last) |previous| {
                    const other = doc.attributes[previous];
                    if (other.owner == attr.owner and self.status != .rejected) {
                        self.status = if (@import("std").mem.eql(u8, key, other.name.slice(doc.source))) .rejected else .incomplete;
                    }
                }
                self.last = id;
                const width: u32 = doc.source_info.unitBytes();
                return .{ .declaration = .{ .id = id, .name = .{ .start = attr.value.start + width, .len = attr.value.len - 2 * width } } };
            }
        };
    };
}
