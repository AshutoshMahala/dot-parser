//! Parse/check/lower once, releasing the temporary syntax document. Module and
//! profile-bound conveniences share admission, acceptance and ownership rules.
const std = @import("std");
const dot = @import("../root.zig");
const ir_api = @import("../ir.zig");
const execution = @import("execution_policy.zig");
const association = @import("markup.zig");
const IR = ir_api.Lowering(.{});
const Default = Bound(IR, .{}, true);
pub const Options = Default.Options;
pub const Result = Default.Result;
pub const PartialResult = Default.PartialResult;
pub const parse = Default.parse;
pub const parsePartial = Default.parsePartial;

pub const CheckSummary = struct {
    outcome: dot.ParseOutcome,
    completion: dot.Completion,
    syntax_errors: u32,
    validation: ?dot.ValidationResult,
    diagnostic_delivery: dot.diagnostic.Delivery,
    diagnostic_stop: ?dot.diagnostic.StopReason,
    accepted_deviations: u32,
    warnings: u64,

    fn from(result: *const dot.CheckResult) CheckSummary {
        return .{
            .outcome = result.outcome,
            .completion = result.completion,
            .syntax_errors = result.syntax_errors,
            .validation = result.validation,
            .diagnostic_delivery = result.diagnostic_delivery,
            .diagnostic_stop = result.diagnostic_stop,
            .accepted_deviations = result.accepted_deviations,
            .warnings = result.warnings,
        };
    }
};

fn ResultFor(comptime Graph: type) type {
    return struct {
        checking: CheckSummary,
        _graph: ?Graph = null,
        /// Borrows this result; keep it alive and unmoved. Checking distinguishes
        /// rejected input from unfinished work when no graph is available.
        pub fn ir(self: *const @This()) ?*const Graph {
            return if (self._graph) |*graph| graph else null;
        }
        pub fn deinit(self: *@This()) void {
            if (self._graph) |*graph| graph.deinit();
            self.* = undefined;
        }
    };
}

pub fn Bound(comptime Profile: type, comptime config: ir_api.Config, comptime module_convenience: bool) type {
    const Dot = dot.Profile(.{ .source_encodings = config.source_encodings });
    const PartialDot = dot.Profile(.{ .source_encodings = config.source_encodings, .policy = .{ .retention = .{ .partial = true } } });
    return Source(Profile, config, Dot, PartialDot, module_convenience);
}

pub fn From(comptime Profile: type, comptime config: ir_api.Config, comptime Dot: type) type {
    const Calls = Source(Profile, config, Dot, Dot, false);
    const Host = if (@hasDecl(Dot, "Outer")) Dot.Outer else Dot;
    if (!@hasDecl(Host, "MarkupReport")) return Calls;

    const Bridge = association.For(Host);
    return struct {
        pub const Options = Calls.Options;
        pub const Result = Calls.Result;
        pub const PartialResult = Calls.PartialResult;
        pub const parse = Calls.parse;
        pub const parsePartial = Calls.parsePartial;
        pub const MarkupLookup = Bridge.Lookup;
        pub const AssociationError = association.AssociationError;
        pub const MarkupBinding = Bridge.Borrowed;
        pub const PortTarget = Bridge.Ports.Target;
        pub const PortBinding = Bridge.Ports.Binding;
        const Sessions = Bridge.Ports.Sessions(config);
        pub const resolvePortSession = Sessions.resolvePortSession;
        pub const portMatchesSession = Sessions.portMatchesSession;

        /// Borrows a checked owner, including its live delayed selection.
        pub fn bindMarkup(graph: anytype, checked: *const Dot.CheckResult) association.BindError!MarkupBinding {
            if (@TypeOf(graph.*) != Profile.Graph and @TypeOf(graph.*) != Profile.PartialGraph)
                @compileError("bindMarkup requires a graph from the bound IR family");
            return Bridge.bind(graph, if (Host == Dot) checked else &checked.host);
        }
    };
}

fn Source(comptime Profile: type, comptime config: ir_api.Config, comptime Dot: type, comptime PartialDot: type, comptime module_convenience: bool) type {
    const strings = @hasDecl(Dot, "Outer");
    const Host = if (strings) Dot.Outer else Dot;
    const composed = @hasDecl(Host, "MarkupReport");
    const Bridge = if (composed) association.For(Host) else void;
    const can_retain = composed and Host.MarkupResult != void;
    const Sink = if (composed or strings) Dot.DiagnosticSink else dot.DiagnosticSink;
    const Checked = @typeInfo(@typeInfo(@TypeOf(Dot.parseAndValidate)).@"fn".return_type.?);
    const ParseErrors = if (Checked == .error_union) Checked.error_union.error_set else error{};
    const Errors = ir_api.Error || ParseErrors || if (config.runtime_policy) execution.ValidationError else error{};
    const PartialErrors = Errors || if (Host.runtime_policy) error{PartialRetentionDisabled} else error{};
    return struct {
        const Self = @This();
        pub const Options = struct {
            diagnostics: Sink = Sink.discard,
            dot: Dot.CheckOptions = .{},
            /// Independent lowering policy/resources, never a shared DOT budget.
            lowering: if (module_convenience) ir_api.Options else execution.OptionsFor(config) = .{},
        };
        pub const Result = Output(Profile.Graph);
        pub const PartialResult = Output(Profile.PartialGraph);

        fn Output(comptime Graph: type) type {
            if (!composed and !strings) return ResultFor(Graph);
            if (!composed) return struct {
                checking: CheckSummary,
                string: @FieldType(Dot.CheckResult, "string"),
                _graph: ?Graph = null,

                pub fn ir(self: *const @This()) ?*const Graph {
                    return if (self._graph) |*graph| graph else null;
                }
                pub fn deinit(self: *@This()) void {
                    if (self._graph) |*graph| graph.deinit();
                    self.* = undefined;
                }
            };
            return struct {
                checking: CheckSummary,
                markup: Host.MarkupReport,
                string: if (strings) @FieldType(Dot.CheckResult, "string") else void,
                _graph: ?Graph = null,
                _children: if (can_retain) Bridge.Owned else void,

                pub fn ir(self: *const @This()) ?*const Graph {
                    return if (self._graph) |*graph| graph else null;
                }
                pub fn markupResults(self: *const @This()) ?[]const Host.MarkupResult {
                    if (!can_retain) return null;
                    return if (self._children.retained) self._children.entries.items else null;
                }
                const Direct = Bridge.Ports.Methods(@This());
                pub const resolveTailPort = Direct.resolveTailPort;
                pub const resolveHeadPort = Direct.resolveHeadPort;
                pub const portMatches = Direct.portMatches;

                /// Borrows a retained result. Never invokes a processor.
                pub fn lookupMarkup(self: *const @This(), part: anytype) (association.BindError || association.AssociationError)!Bridge.Lookup {
                    if (!can_retain) return error.MarkupRetentionDisabled;
                    return self._children.lookup(self.ir(), part);
                }
                pub fn deinit(self: *@This()) void {
                    if (self._graph) |*graph| graph.deinit();
                    if (can_retain) self._children.deinit();
                    self.* = undefined;
                }
            };
        }

        pub fn parse(allocator: std.mem.Allocator, source: []const u8, options: Self.Options) Errors!Self.Result {
            return run(false, allocator, source, options);
        }
        pub fn parsePartial(allocator: std.mem.Allocator, source: []const u8, options: Self.Options) PartialErrors!Self.PartialResult {
            return run(true, allocator, source, options);
        }
        fn run(comptime partial: bool, allocator: std.mem.Allocator, source: []const u8, options: Self.Options) (if (partial) PartialErrors else Errors)!(if (partial) Self.PartialResult else Self.Result) {
            const Parser = if (partial) PartialDot else Dot;
            const host_options = if (strings) options.dot.dot else options.dot;
            const outer_options = if (composed) host_options.dot else host_options;
            if (partial and Dot == PartialDot) {
                // From(Dot) must use the caller's actual retaining profile. Bound()
                // supplies a dedicated partial profile for the existing conveniences.
                if (Host.runtime_policy) {
                    if (!(outer_options.policy.retention.partial orelse Host.baseline.parsing.retention.partial))
                        return error.PartialRetentionDisabled;
                } else if (!Host.baseline.parsing.retention.partial) {
                    @compileError("parsePartial requires DOT .retention.partial = true on the bound profile");
                }
            }
            const parsed = Parser.parseAndValidate(allocator, source, options.diagnostics, options.dot);
            var owner = if (@typeInfo(@TypeOf(parsed)) == .error_union) try parsed else parsed;
            defer owner.deinit(allocator);
            const host = if (strings) &owner.host else &owner;
            const checked = if (composed) &host.dot else host;
            const R = if (partial) Self.PartialResult else Self.Result;
            var result: R = if (composed) .{
                .checking = .from(checked),
                .markup = host.markup,
                .string = if (strings) owner.string else {},
                ._children = if (can_retain) Bridge.Owned.take(allocator, host) else {},
            } else if (strings) .{
                .checking = .from(checked),
                .string = owner.string,
            } else .{ .checking = .from(checked) };
            errdefer if (can_retain) result.deinit();
            if (strings and owner.string.stopped()) return result;
            if (composed and host.markup.stop != null) return result;
            if (checked.document == null or checked.diagnostic_stop != null or checked.diagnostic_delivery != .complete) return result;
            if (!partial) {
                if (!checked.documentValid()) return result;
            } else {
                switch (checked.outcome) {
                    .success, .invalid_syntax, .unsupported_feature => {},
                    else => return result,
                }
                if (checked.validation) |validation| switch (validation.outcome) {
                    .completed => {},
                    else => return result,
                };
                if (checked.document.?.strict) if (checked.validation) |validation| {
                    if (validation.outcome.completed.violations != 0) return result;
                };
            }
            const document = &checked.document.?;
            const interpretation = if (Host.runtime_policy)
                try Parser.interpretation(document, .{ .policy = outer_options.policy })
            else
                Parser.interpretation(document, .{});
            result._graph = lower(partial, allocator, document, interpretation, options.lowering) catch |err| {
                if (partial and err == error.UnsupportedSemantics) return result;
                return err;
            };
            return result;
        }
        fn lower(comptime partial: bool, allocator: std.mem.Allocator, document: *const dot.Document, interpretation: anytype, options: @FieldType(Self.Options, "lowering")) Errors!(if (partial) Profile.PartialGraph else Profile.Graph) {
            if (module_convenience) return lowerChecked(partial, allocator, document, interpretation, options);
            if (config.runtime_policy) {
                const opts = .{ .interpretation = interpretation, .limits = options.limits, .cancellation = options.cancellation, .policy = options.policy };
                return if (partial) Profile.lowerPartial(allocator, document, opts) else Profile.lowerComplete(allocator, document, opts);
            }
            const opts = .{ .interpretation = interpretation, .limits = options.limits, .cancellation = options.cancellation };
            return if (partial) Profile.lowerPartial(allocator, document, opts) else Profile.lowerComplete(allocator, document, opts);
        }
    };
}

fn lowerChecked(comptime partial: bool, allocator: std.mem.Allocator, document: *const dot.Document, interpretation: anytype, options: ir_api.Options) ir_api.Error!(if (partial) IR.PartialGraph else IR.Graph) {
    // This convenience API has no IR profile argument. Its explicit hook opts
    // into a cancellable profile; ordinary calls retain the default fast path.
    if (options.cancellation) |hook| {
        const Cancellable = ir_api.Lowering(.{ .policy = .{ .execution = .{ .cancellation = true } } });
        const opts = .{ .interpretation = interpretation, .limits = options.limits, .cancellation = hook };
        return if (partial) Cancellable.lowerPartial(allocator, document, opts) else Cancellable.lowerComplete(allocator, document, opts);
    }
    const opts = .{ .interpretation = interpretation, .limits = options.limits };
    return if (partial) IR.lowerPartial(allocator, document, opts) else IR.lowerComplete(allocator, document, opts);
}
