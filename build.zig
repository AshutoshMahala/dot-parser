const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const support = b.createModule(.{
        .root_source_file = b.path("src/support.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The public library module. It must stay free of OS, filesystem, thread,
    // and network dependencies (R-PORT-001).
    const mod = b.addModule("dot_parser", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "parser_support", .module = support }},
    });

    // Independently importable: markup depends only on shared primitives, not DOT.
    const markup = b.addModule("markup_parser", .{
        .root_source_file = b.path("src/markup.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "parser_support", .module = support }},
    });

    const strings = b.addModule("string_processor", .{
        .root_source_file = b.path("src/string.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "parser_support", .module = support }},
    });

    // The default step builds (and installs) the portable static library
    // for the selected target — including freestanding targets, which have
    // no entry point for host programs. Examples and benchmarks are host
    // programs behind their own explicit steps.
    const lib = b.addLibrary(.{
        .name = "dot_parser",
        .linkage = .static,
        .root_module = mod,
    });
    b.installArtifact(lib);

    // Unit tests live beside the code they exercise and run via the module.
    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);

    // Public integration tests use the exported modules, like consumers do.
    const integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/integration.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "markup_parser", .module = markup },
            },
        }),
    });
    const run_integration_tests = b.addRunArtifact(integration_tests);
    const ir_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/ir.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup }, .{ .name = "string_processor", .module = strings } },
    }) });
    const test_ir = b.step("test-ir", "Test IR semantics, value views and examples");
    const run_ir_tests = b.addRunArtifact(ir_tests);
    test_ir.dependOn(&run_ir_tests.step);
    const fuzz_ir = b.addExecutable(.{ .name = "fuzz-ir", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/fuzz_ir.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_fuzz_ir = b.addRunArtifact(fuzz_ir);
    run_fuzz_ir.addPassthruArgs();
    run_fuzz_ir.has_side_effects = true;
    b.step("fuzz-ir", "Run deterministic IR/adjacency adversarial differential fuzzing").dependOn(&run_fuzz_ir.step);
    const test_step = b.step("test", "Run unit and public integration tests");
    test_step.dependOn(&run_ir_tests.step);
    for ([_]struct { name: []const u8, message: []const u8 }{
        .{ .name = "ir_port_provider", .message = "label port lookup requires a PortProvider (set .ports = true on the markup profile)" },
        .{ .name = "ir_port_retention", .message = "label port lookup requires .retention.markup" },
        .{ .name = "ir_from_partial_retention", .message = "parsePartial requires DOT .retention.partial = true on the bound profile" },
        .{ .name = "ir_event_observer_required", .message = "missing struct field: observer" },
        .{ .name = "ir_topology_attribute", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_ports", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_attribute_session", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_materialize", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_partial_attributes", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_partial_materialize", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_materialization_session", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_partial_materialization_session", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_materialized_type", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_attribute_bounds", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_topology_fixed", .message = "invalid IR storage capacities" },
        .{ .name = "ir_fixed_capability_identity", .message = "IR scratch and graph storage must use the same representation" },
        .{ .name = "ir_fixed_encoding_identity", .message = "IR scratch and graph storage must use the same representation" },
        .{ .name = "ir_bound_parse_cancellation", .message = "expected type 'void', found 'common.execution.Cancellation'" },
        .{ .name = "ir_materialize_unknown", .message = "unknown IR materialization option: attributtes" },
        .{ .name = "ir_materialize_runtime", .message = "unable to resolve comptime value" },
        .{ .name = "ir_materialize_limit", .message = "unknown IR materialization option field: max_pair" },
        .{ .name = "ir_session_unknown", .message = "unknown IR materialization option: attributtes" },
        .{ .name = "ir_session_runtime", .message = "unable to resolve comptime value" },
        .{ .name = "ir_session_limit", .message = "unknown IR materialization option field: max_pair" },
        .{ .name = "ir_event_metering", .message = "composed advance requires metering in both DOT and IR profiles; use run()" },
        .{ .name = "ir_event_lowering_metering", .message = "composed advance requires metering in both DOT and IR profiles; use run()" },
        .{ .name = "ir_lowering_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_lowering_interval", .message = "IR cancellation_interval must be positive" },
        .{ .name = "ir_lowering_runtime", .message = "runtime policy is disabled; the baseline is verified at compile time" },
        .{ .name = "ir_fixed_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_fixed_runtime", .message = "unknown fixed IR lowering option: policy" },
        .{ .name = "ir_fixed_unknown", .message = "unknown fixed IR lowering option: partial" },
        .{ .name = "ir_fixed_limit", .message = "unknown IR option field: max_byte" },
        .{ .name = "ir_fixed_cancellation", .message = "IR cancellation is disabled by this profile" },
        .{ .name = "ir_fixed_direct_policy", .message = "unknown fixed IR lowering option: policy" },
        .{ .name = "ir_direct_cancellation", .message = "IR cancellation is disabled by this profile" },
        .{ .name = "ir_direct_runtime", .message = "unknown IR lowering option: policy" },
        .{ .name = "ir_edge_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_edge_unknown", .message = "unknown IR edge session option: attributes" },
        .{ .name = "ir_edge_runtime", .message = "unknown IR edge session option: policy" },
        .{ .name = "ir_edge_limit", .message = "unknown IR option field: max_pair" },
        .{ .name = "ir_query_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_query_unknown", .message = "unknown IR query session option: attributes" },
        .{ .name = "ir_query_runtime", .message = "unknown IR query session option: policy" },
        .{ .name = "ir_query_limit", .message = "unknown IR option field: max_wrok" },
        .{ .name = "ir_attribute_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_attribute_unknown", .message = "unknown IR attribute session option: attributes" },
        .{ .name = "ir_attribute_runtime", .message = "unknown IR attribute session option: policy" },
        .{ .name = "ir_attribute_limit", .message = "unknown IR option field: max_wrok" },
        .{ .name = "ir_attribute_view", .message = "attribute sessions require a compatible IR component view" },
        .{ .name = "ir_read_type", .message = "typed IR floating-point reads require f32 or f64" },
        .{ .name = "ir_reader_missing", .message = "typed IR struct reads require pub const Reader = ... or an explicit readAs reader" },
        .{ .name = "ir_graphviz_target", .message = "Graphviz attribute 'arrowsize' is unsupported on this IR target" },
        .{ .name = "ir_graphviz_scope", .message = "Graphviz attribute 'penwidth' is unsupported on this IR target" },
        .{ .name = "ir_graphviz_key", .message = "has no member named 'shape'" },
        .{ .name = "ir_graphviz_enum_target", .message = "Graphviz attribute 'rankdir' is unsupported on this IR target" },
        .{ .name = "ir_graphviz_value", .message = "Graphviz reads require an IR node, scope or edge view with attributes" },
        .{ .name = "ir_graphviz_profile", .message = "graphvizReadSession requires a compatible IR component view" },
        .{ .name = "ir_graphviz_topology", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_reader_mismatch", .message = "typed IR reader Value must match the destination struct" },
        .{ .name = "ir_reader_defaults", .message = "IR reader fields must have defaults" },
        .{ .name = "ir_reader_anyerror", .message = "IR reader Error must be a finite error set" },
        .{ .name = "ir_reader_reserved", .message = "reserved IR reader error: Cancelled" },
        .{ .name = "ir_reader_feed", .message = "IR reader requires pub fn feed(*R, dot.logical.Scalar) Error!void" },
        .{ .name = "ir_reader_finish", .message = "IR reader requires pub fn finish(*R) Error!?Value" },
        .{ .name = "ir_reader_bound", .message = "IR reader max_finish_steps must be a positive u32" },
        .{ .name = "ir_reader_topology", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_read_width", .message = "typed IR integer reads require 1 to 128 bits" },
        .{ .name = "ir_read_enum", .message = "typed IR reads require a nonempty exhaustive enum" },
        .{ .name = "ir_read_view", .message = "readSession requires a compatible IR value view" },
        .{ .name = "ir_read_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_read_topology", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_fixed_edge_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_fixed_attributes_metering", .message = "metering is disabled; use run()" },
        .{ .name = "ir_fixed_edge_runtime", .message = "unknown IR edge session option: policy" },
        .{ .name = "ir_fixed_attributes_unknown", .message = "unknown IR attribute session option: attributes" },
        .{ .name = "ir_materialization_attributes", .message = "materialization attributes must match output storage" },
        .{ .name = "ir_materialization_capability", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_materialization_option", .message = "unknown IR materialization option: policy" },
        .{ .name = "ir_adjacency_direction", .message = "edge direction requires an adjacency selection that supports it" },
        .{ .name = "ir_adjacency_all", .message = "edge direction requires an adjacency selection that supports it" },
        .{ .name = "ir_adjacency_storage", .message = "materialization adjacency must match output storage" },
        .{ .name = "ir_adjacency_topology_attribute", .message = "IR attributes are disabled; enable .capabilities.attributes for attribute access and effective ports" },
        .{ .name = "ir_scratch_bounds_unknown", .message = "unknown IR edge scratch sizing option: max_pair" },
    }) |fixture| {
        const rejected = b.addObject(.{ .name = fixture.name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/compile_fail/{s}.zig", .{fixture.name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "dot_parser", .module = mod }},
        }) });
        if (std.mem.startsWith(u8, fixture.name, "ir_port_")) rejected.root_module.addImport("markup_parser", markup);
        rejected.expect_errors = .{ .contains = fixture.message };
        test_ir.dependOn(&rejected.step);
        test_step.dependOn(&rejected.step);
    }
    const check_tools = b.step("check-tools", "Test and compile the Zig generators and performance reporter");
    check_tools.dependOn(&fuzz_ir.step);
    const perf_tool = b.addExecutable(.{ .name = "perf-string", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/perf_string.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    }) });
    check_tools.dependOn(&perf_tool.step);
    const perf_tests = b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tools/perf_string.zig"),
        .target = b.graph.host,
        .optimize = .safe,
    }) }));
    check_tools.dependOn(&perf_tests.step);
    test_step.dependOn(&perf_tests.step);
    const run_perf = b.addRunArtifact(perf_tool);
    run_perf.addArg("--zig");
    run_perf.addFileArg(.zig_exe);
    run_perf.addArg("--repo");
    run_perf.addDirectoryArg2(b.path("."), .{});
    run_perf.addPassthruArgs();
    run_perf.has_side_effects = true;
    b.step("perf-string", "Build and compare string benchmarks against a Git revision; pass -- --help")
        .dependOn(&run_perf.step);
    const unicode_data = b.option([]const u8, "unicode-data", "Local Unicode 17.0.0 UCD directory for read-only regeneration checks");
    const check_unicode = b.step("check-unicode", "Compare regenerated tables with checked-in files (-Dunicode-data=UCD)");
    for ([_]struct { name: []const u8, source: []const u8, inputs: []const []const u8, output: []const u8 }{
        .{ .name = "generate-console-widths", .source = "tools/generate_console_widths.zig", .inputs = &.{ "EastAsianWidth.txt", "extracted/DerivedGeneralCategory.txt" }, .output = "src/common/console_widths.zig" },
        .{ .name = "generate-string-casefold", .source = "tools/generate_string_casefold.zig", .inputs = &.{"CaseFolding.txt"}, .output = "src/string/casefold.zig" },
    }) |generator| {
        const tool = b.addExecutable(.{ .name = generator.name, .root_module = b.createModule(.{
            .root_source_file = b.path(generator.source),
            .target = b.graph.host,
            .optimize = .safe,
        }) });
        check_tools.dependOn(&tool.step);
        const tests = b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(generator.source),
            .target = b.graph.host,
            .optimize = optimize,
        }) }));
        check_tools.dependOn(&tests.step);
        test_step.dependOn(&tests.step);
        const generate = b.addRunArtifact(tool);
        generate.addPassthruArgs();
        generate.has_side_effects = true; // Explicit stdout operation, never a cached no-op.
        b.step(generator.name, "Generate pinned Unicode Zig source on stdout; pass local input paths after --")
            .dependOn(&generate.step);
        if (unicode_data) |directory| {
            const verify = b.addRunArtifact(tool);
            for (generator.inputs) |input| verify.addFileArg(b.graph.cwdRelativePath(b.pathJoin(&.{ directory, input })));
            if (generator.inputs.len == 2) verify.addFileArg(b.path("src/string/UNICODE_LICENSE.txt"));
            verify.addArg("--check");
            verify.addFileArg(b.path(generator.output));
            check_unicode.dependOn(&verify.step);
        }
    }
    if (unicode_data == null) check_unicode.dependOn(&b.addFail("check-unicode requires -Dunicode-data=/path/to/Unicode-17.0.0/ucd; no data is downloaded by the build").step);
    const string_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/string.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "string_processor", .module = strings }},
    }) });
    const run_string_tests = b.addRunArtifact(string_tests);
    const string_step = b.step("test-string", "Test the standalone string processor");
    const string_unit = b.addRunArtifact(b.addTest(.{ .root_module = strings }));
    string_step.dependOn(&string_unit.step);
    test_step.dependOn(&string_unit.step);
    string_step.dependOn(&run_string_tests.step);
    test_step.dependOn(&run_string_tests.step);
    for ([_]struct { name: []const u8, message: []const u8 }{
        .{ .name = "string_folding_disabled", .message = "invalid policy: unicode_folding_disabled" },
        .{ .name = "string_invalid_pattern", .message = "invalid policy: invalid_pattern_encoding" },
        .{ .name = "string_unknown_setting", .message = "unknown string policy field: typo" },
        .{ .name = "string_comparison_contract", .message = "validator must opt into uses_comparison" },
        .{ .name = "string_unmetered", .message = "advance requires execution.metering" },
        .{ .name = "string_sync_metering", .message = "invalid policy: non_resumable_validator" },
        .{ .name = "string_cancellation_interval", .message = "invalid policy: invalid_cancellation_interval" },
        .{ .name = "string_step_comparison", .message = "resumable validators must use equalsStep" },
        .{ .name = "string_batch_step", .message = "single-step context excludes batch operations" },
        .{ .name = "string_batch_reporting", .message = "batch context excludes diagnostic reporting" },
    }) |fixture| {
        const rejected = b.addObject(.{ .name = fixture.name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/compile_fail/{s}.zig", .{fixture.name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "string_processor", .module = strings }},
        }) });
        rejected.expect_errors = .{ .contains = fixture.message };
        string_step.dependOn(&rejected.step);
        test_step.dependOn(&rejected.step);
    }
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_integration_tests.step);
    const markup_tests = b.addTest(.{ .root_module = markup });
    const run_markup_tests = b.addRunArtifact(markup_tests);
    test_step.dependOn(&run_markup_tests.step);
    const support_tests = b.addTest(.{ .root_module = support });
    test_step.dependOn(&b.addRunArtifact(support_tests).step);
    const markup_integration = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "markup_parser", .module = markup }},
        }),
    });
    const markup_step = b.step("test-markup", "Test standalone markup without building DOT");
    const run_markup_integration = b.addRunArtifact(markup_integration);
    markup_step.dependOn(&run_markup_tests.step);
    markup_step.dependOn(&run_markup_integration.step);
    test_step.dependOn(&run_markup_integration.step);
    // Assertion failures terminate a process, not a normal Zig test. Never run
    // corrupt-representation probes with runtime safety disabled.
    if (optimize == .debug or optimize == .safe) {
        const invariants = b.addExecutable(.{
            .name = "markup-invariants",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/markup_invariants.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "markup_parser", .module = markup }},
            }),
        });
        for (0..8) |case| {
            const probe = b.addRunArtifact(invariants);
            probe.addArg(b.fmt("{d}", .{case}));
            probe.expectExitCode(0);
            test_step.dependOn(&probe.step);
            markup_step.dependOn(&probe.step);
        }
    }
    const both_parsers = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/parser_modules.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(both_parsers).step);
    const logical_tests = b.addRunArtifact(b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/logical_values.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "markup_parser", .module = markup },
                .{ .name = "string_processor", .module = strings },
            },
        }),
    }));
    b.step("test-logical", "Test shared logical-value readers and source mapping").dependOn(&logical_tests.step);
    test_step.dependOn(&logical_tests.step);
    for ([_]struct { name: []const u8, message: []const u8 }{
        .{ .name = "markup_fixed_override", .message = "tests/compile_fail/markup_fixed_override.zig:3:72: error: no field named 'policy' in struct /?/" },
        .{ .name = "markup_unmetered", .message = "error: metering is disabled; use run()" },
        .{ .name = "markup_cancellation_interval", .message = "error: invalid policy: invalid_cancellation_interval" },
        .{ .name = "markup_duplicate_diagnostic", .message = "error: duplicate diagnostic identity" },
        .{ .name = "markup_invalid_diagnostic", .message = "error: invalid diagnostic registry metadata" },
        .{ .name = "markup_extended_mode", .message = "error: no field named 'extended' in enum 'markup.policy.Mode'" },
        .{ .name = "markup_string_processor_required", .message = "error: .process requires .processors.string" },
        .{ .name = "markup_ambiguous_routes", .message = "error: ambiguous ASCII-insensitive attribute routes: TITLE and title" },
    }) |fixture| {
        const rejected = b.addObject(.{
            .name = fixture.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("tests/compile_fail/{s}.zig", .{fixture.name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "markup_parser", .module = markup }},
            }),
        });
        rejected.expect_errors = .{ .contains = fixture.message };
        test_step.dependOn(&rejected.step);
        markup_step.dependOn(&rejected.step);
    }

    // Public policy constraints must fail for actual consumers, not just pass
    // reflection checks in unit tests. Expected-error builds run with test.
    for ([_]struct { name: []const u8, message: []const u8 }{
        .{ .name = "diagnostic_limit", .message = "type 'u16' cannot represent integer value '65536'" },
        .{ .name = "fixed_policy_override", .message = "tests/compile_fail/fixed_policy_override.zig:3:36: error: no field named 'policy' in struct /?/" },
        .{ .name = "runtime_check_on_fixed_profile", .message = "error: unable to evaluate comptime expression" },
        .{ .name = "digraph_treatment", .message = "error: no field named 'treated_as' in struct 'dot.policy.Policy.Operators'" },
        .{ .name = "invalid_policy_mismatch", .message = "error: invalid policy: graph_operator_mismatch_not_applicable" },
        .{ .name = "invalid_policy_reading", .message = "error: invalid policy: graph_operator_reading_not_applicable" },
        .{ .name = "cancellation_interval", .message = "error: invalid policy: invalid_cancellation_interval" },
        .{ .name = "markup_processor_required", .message = "error: invalid policy: markup_processor_required" },
        .{ .name = "fixed_parse_override", .message = "tests/compile_fail/fixed_parse_override.zig:3:41: error: no field named 'policy' in struct /?/" },
        .{ .name = "unmetered_advance", .message = "error: metering is disabled; use run()" },
        .{ .name = "events_extent_type", .message = "error: statement_extents must be a comptime bool" },
        .{ .name = "events_coverage_type", .message = "error: coverage must be a comptime bool" },
        .{ .name = "events_observations_type", .message = "error: observations must be dot.events.Observations" },
        .{ .name = "events_legacy_early", .message = "wants_early_events was removed; use pub const observations: dot.events.Observations" },
        .{ .name = "events_legacy_preview", .message = "wants_token_previews was removed; use pub const observations: dot.events.Observations" },
        .{ .name = "identifier_span", .message = "expected type 'dot.name.Name', found 'common.location.Span'" },
        .{ .name = "processor_fixed_override", .message = "tests/compile_fail/processor_fixed_override.zig:4:35: error: no field named 'policy' in struct /?/" },
        .{ .name = "processor_invalid_binding", .message = "error: configured processor profile must expose Policies" },
        .{ .name = "processor_invalid_set", .message = "error: processor policy set must be a struct of named profiles" },
        .{ .name = "string_invalid_routes", .message = "error: attribute routing must be a struct of named routes" },
        .{ .name = "string_invalid_route", .message = "error: attribute route must be a struct" },
        .{ .name = "processor_invalid_infallible_schema", .message = "error: infallible policy schema must declare a valid-only Check" },
        .{ .name = "processor_infallible_union_schema", .message = "error: infallible policy schema must declare a valid-only Check" },
    }) |fixture| {
        const rejected = b.addObject(.{
            .name = fixture.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("tests/compile_fail/{s}.zig", .{fixture.name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "dot_parser", .module = mod }},
            }),
        });
        rejected.expect_errors = .{ .contains = fixture.message };
        test_step.dependOn(&rejected.step);
    }

    // Example targets. `zig build examples` builds and runs them.
    const examples_step = b.step("examples", "Build and run the examples");
    const markup_example = b.addExecutable(.{
        .name = "markup",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "markup_parser", .module = markup }},
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(markup_example).step);
    examples_step.dependOn(&b.addInstallArtifact(markup_example, .{}).step);
    const partial_example = b.addExecutable(.{
        .name = "markup_partial",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/markup_partial.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "markup_parser", .module = markup }},
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(partial_example).step);
    examples_step.dependOn(&b.addInstallArtifact(partial_example, .{}).step);
    const graphviz_example = b.addExecutable(.{
        .name = "graphviz_vocabulary",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/graphviz_vocabulary.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "markup_parser", .module = markup }},
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(graphviz_example).step);
    examples_step.dependOn(&b.addInstallArtifact(graphviz_example, .{}).step);
    const delayed_example = b.addExecutable(.{
        .name = "delayed_markup",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/delayed_markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(delayed_example).step);
    examples_step.dependOn(&b.addInstallArtifact(delayed_example, .{}).step);
    const composed_example = b.addExecutable(.{
        .name = "composed_markup",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/composed_markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(composed_example).step);
    examples_step.dependOn(&b.addInstallArtifact(composed_example, .{}).step);
    const editor_example = b.addExecutable(.{
        .name = "partial_documents",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/partial_documents.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(editor_example).step);
    examples_step.dependOn(&b.addInstallArtifact(editor_example, .{}).step);
    const attached_example = b.addExecutable(.{
        .name = "attached_markup",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/attached_markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(attached_example).step);
    examples_step.dependOn(&b.addInstallArtifact(attached_example, .{}).step);
    const custom_processor_example = b.addExecutable(.{
        .name = "custom_processor",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/custom_processor.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    examples_step.dependOn(&b.addRunArtifact(custom_processor_example).step);
    examples_step.dependOn(&b.addInstallArtifact(custom_processor_example, .{}).step);
    const string_example = b.addExecutable(.{ .name = "string_processor", .root_module = b.createModule(.{
        .root_source_file = b.path("examples/string_processor.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "string_processor", .module = strings }, .{ .name = "markup_parser", .module = markup }, .{ .name = "dot_parser", .module = mod } },
    }) });
    examples_step.dependOn(&b.addRunArtifact(string_example).step);
    examples_step.dependOn(&b.addInstallArtifact(string_example, .{}).step);
    const example_names = [_][]const u8{
        "quick_start",
        "parse_undigraph",
        "fixed_buffer",
        "diagnostics_demo",
        "identifiers",
        "comments",
        "attributes",
        "bounded",
        "edge_chains",
        "ports",
        "subgraphs",
        "subgraph_endpoints",
        "check_file",
        "policies",
        "build_graph",
        "graph_attributes",
        "graph_values",
        "custom_reader",
        "graphviz_numeric",
        "graphviz_enums",
        "graph_markup",
        "graph_label_ports",
        "materialized_attributes",
        "graph_adjacency",
        "partial_graph",
        "resumable_edges",
        "resumable_graph",
        "resumable_edge_stream",
        "resumable_query",
        "resumable_attributes",
        "fixed_graph",
        "fixed_edge_stream",
    };
    const ir_examples = [_]struct { name: []const u8, stderr: []const u8 }{
        .{ .name = "build_graph", .stderr = @embedFile("tests/fixtures/build_graph.txt") },
        .{ .name = "graph_attributes", .stderr = @embedFile("tests/fixtures/graph_attributes.txt") },
        .{ .name = "graph_values", .stderr = @embedFile("tests/fixtures/graph_values.txt") },
        .{ .name = "custom_reader", .stderr = "a: 75%\nb: 50%\n" },
        .{ .name = "graphviz_numeric", .stderr = "a 1.5\nb 0.5\nc BelowMinimum\nd InvalidValue\n" },
        .{ .name = "graphviz_enums", .stderr = "rankdir=LR\na -> b dir=both\nb -> c dir=none\n" },
        .{ .name = "graph_label_ports", .stderr = "<TD PORT=\"Output\">Send</TD>\n" },
        .{ .name = "graph_markup", .stderr = "a: <i>shared</i>\nb: <i>shared</i>\n" },
        .{ .name = "materialized_attributes", .stderr = @embedFile("tests/fixtures/materialized_attributes.txt") },
        .{ .name = "graph_adjacency", .stderr = @embedFile("tests/fixtures/graph_adjacency.txt") },
        .{ .name = "partial_graph", .stderr = @embedFile("tests/fixtures/partial_graph.txt") },
        .{ .name = "resumable_edges", .stderr = "a -> b: color=red, label=updated\na -> c: color=red, label=\n" },
        .{ .name = "resumable_graph", .stderr = "a: color=blue\nb: color=red\nc: color=red\n" },
        .{ .name = "resumable_edge_stream", .stderr = "a -> b\na -> c\n" },
        .{ .name = "resumable_query", .stderr = "a -> c: true\n" },
        .{ .name = "resumable_attributes", .stderr = "color=red\nlabel=updated\n" },
        .{ .name = "fixed_graph", .stderr = "node a\nnode b\nnode c\n" },
        .{ .name = "fixed_edge_stream", .stderr = "a -> b\n  color=blue\na -> c\n  color=red\n" },
    };
    for (example_names) |name| {
        const example = b.addExecutable(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "dot_parser", .module = mod },
                },
            }),
        });
        if (std.mem.eql(u8, name, "graph_markup") or std.mem.eql(u8, name, "graph_label_ports"))
            example.root_module.addImport("markup_parser", markup);
        // Installed under the examples step only, so a freestanding
        // `zig build` never tries to link host executables.
        examples_step.dependOn(&b.addInstallArtifact(example, .{}).step);
        const run_example = b.addRunArtifact(example);
        // IR examples are tests: exact stderr, empty stdout, in test and test-ir.
        for (ir_examples) |checked| if (std.mem.eql(u8, name, checked.name)) {
            run_example.expectStdErrEqual(checked.stderr);
            run_example.expectStdOutEqual("");
            test_ir.dependOn(&run_example.step);
            test_step.dependOn(&run_example.step);
        };
        examples_step.dependOn(&run_example.step);
    }

    // Benches pin Policy.scanner (`auto` uses the scalar default). The library
    // module itself carries no build option or root-file configuration hook.
    const lexer_choice = b.option([]const u8, "lexer", "Scanner backend for the benches: auto (default), scalar, or block") orelse "auto";
    const bench_options = b.addOptions();
    bench_options.addOption([]const u8, "lexer", lexer_choice);
    const bench_options_module = bench_options.createModule();

    // Throughput baseline (R-PERF-004). `zig build bench -Doptimize=fast`.
    const bench_exe = b.addExecutable(.{
        .name = "throughput",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/throughput.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "build_options", .module = bench_options_module },
            },
        }),
    });
    const bench_step = b.step("bench", "Run the throughput baseline");
    bench_step.dependOn(&b.addRunArtifact(bench_exe).step);

    const lexer_bench = b.addExecutable(.{
        .name = "lexer_throughput",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/lexer.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "build_options", .module = bench_options_module },
            },
        }),
    });
    b.step("bench-lexer", "Run lexical throughput fixtures")
        .dependOn(&b.addRunArtifact(lexer_bench).step);

    const session_bench = b.addExecutable(.{
        .name = "session_throughput",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/session.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "build_options", .module = bench_options_module },
            },
        }),
    });
    b.step("bench-session", "Compare fixed-session execution policies")
        .dependOn(&b.addRunArtifact(session_bench).step);

    const cancellation_bench = b.addExecutable(.{
        .name = "cancellation_intervals",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/cancellation.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    b.step("bench-cancellation", "Compare cancellation intervals for both parsers")
        .dependOn(&b.addRunArtifact(cancellation_bench).step);

    const subgraph_bench = b.addExecutable(.{
        .name = "subgraph_throughput",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/subgraphs.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "dot_parser", .module = mod },
                .{ .name = "build_options", .module = bench_options_module },
            },
        }),
    });
    b.step("bench-subgraphs", "Measure sibling and nested scope parsing")
        .dependOn(&b.addRunArtifact(subgraph_bench).step);

    const policy_bench = b.addExecutable(.{
        .name = "policy_throughput",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/policies.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "dot_parser", .module = mod }},
        }),
    });
    b.step("bench-policy", "Compare fixed/runtime policy costs on the standard benchmark machine")
        .dependOn(&b.addRunArtifact(policy_bench).step);
    const check_benches = b.step("check-benches", "Compile benchmarks without updating or running baselines");
    const linking_step = b.step("bench-linking", "Compare default parsing with different lexical/name helpers linked (CSV)");
    const boundary_bench = b.addExecutable(.{ .name = "event_boundaries", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/event_boundaries.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    check_benches.dependOn(&boundary_bench.step);
    b.step("bench-event-boundaries", "Compare opt-in DOT delimiters, extents and coverage (CSV)").dependOn(&b.addRunArtifact(boundary_bench).step);
    const LinkConsumer = enum { parser_only, scalar_lexer, block_lexer, checked_identifier, checked_document, trusted_name };
    var link_compiles: [std.enums.values(LinkConsumer).len]*std.Build.Step = undefined;
    var previous_link_run: ?*std.Build.Step = null;
    for (std.enums.values(LinkConsumer), 0..) |consumer, i| {
        const link_options = b.addOptions();
        link_options.addOption(LinkConsumer, "consumer", consumer);
        const linked = b.addExecutable(.{ .name = b.fmt("linked_{t}", .{consumer}), .root_module = b.createModule(.{
            .root_source_file = b.path("bench/linking.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "link_options", .module = link_options.createModule() } },
        }) });
        link_compiles[i] = &linked.step;
        check_benches.dependOn(&linked.step);
        // Compile everything first, then run without competing benchmark/build jobs.
        const run = b.addRunArtifact(linked);
        run.has_side_effects = true;
        if (previous_link_run) |previous| run.step.dependOn(previous);
        previous_link_run = &run.step;
        linking_step.dependOn(&run.step);
    }
    // All compilation must finish before the first timed run starts.
    for (linking_step.dependencies.items) |run| for (link_compiles) |compiled| run.dependOn(compiled);
    const ir_fixed_bench = b.addExecutable(.{ .name = "ir_fixed_storage_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_fixed_storage.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-fixed", "Compare explicit fixed IR sizing, allocation, memory and lowering throughput")
        .dependOn(&b.addRunArtifact(ir_fixed_bench).step);
    check_benches.dependOn(&ir_fixed_bench.step);
    const ir_fixed_queries = b.addExecutable(.{ .name = "ir_fixed_queries_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_fixed_queries.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-fixed-queries", "Compare fixed/growable query scratch, explicit bounds and session budgets")
        .dependOn(&b.addRunArtifact(ir_fixed_queries).step);
    check_benches.dependOn(&ir_fixed_queries.step);
    const ir_adjacency = b.addExecutable(.{ .name = "ir_adjacency_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_adjacency.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-adjacency", "Measure opt-in adjacency construction, traversal and memory")
        .dependOn(&b.addRunArtifact(ir_adjacency).step);
    check_benches.dependOn(&ir_adjacency.step);
    const ir_fixed_materialization = b.addExecutable(.{ .name = "ir_fixed_materialization_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_fixed_materialization.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-fixed-materialization", "Compare growable and fixed materialization with explicit sizing")
        .dependOn(&b.addRunArtifact(ir_fixed_materialization).step);
    check_benches.dependOn(&ir_fixed_materialization.step);
    const ir_bench = b.addExecutable(.{ .name = "ir_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_bench = b.addRunArtifact(ir_bench);
    const ir_pipeline = b.addExecutable(.{ .name = "ir_pipeline", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_pipeline.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_pipeline = b.addRunArtifact(ir_pipeline);
    run_ir_pipeline.addPassthruArgs();
    run_ir_pipeline.has_side_effects = true;
    b.step("bench-ir-pipeline", "Measure parse/check/lower time and whole-route peak memory by phase (CSV)").dependOn(&run_ir_pipeline.step);
    check_benches.dependOn(&ir_pipeline.step);
    const ir_events = b.addExecutable(.{ .name = "ir_event_comparison", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_event_comparison.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_events = b.addRunArtifact(ir_events);
    run_ir_events.addPassthruArgs();
    run_ir_events.has_side_effects = true;
    b.step("bench-ir-events", "Compare Document and event IR time, live peaks and Arena capacity (CSV)").dependOn(&run_ir_events.step);
    check_benches.dependOn(&ir_events.step);
    const ir_fixed_events = b.addExecutable(.{ .name = "ir_fixed_events", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_fixed_events.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_fixed_events = b.addRunArtifact(ir_fixed_events);
    run_ir_fixed_events.addPassthruArgs();
    run_ir_fixed_events.has_side_effects = true;
    b.step("bench-ir-fixed-events", "Compare fixed Document and event IR routes with explicit sizing (CSV)").dependOn(&run_ir_fixed_events.step);
    check_benches.dependOn(&ir_fixed_events.step);
    const ir_event_sessions = b.addExecutable(.{ .name = "ir_event_sessions", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_event_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_event_sessions = b.addRunArtifact(ir_event_sessions);
    run_ir_event_sessions.has_side_effects = true;
    b.step("bench-ir-event-sessions", "Compare event one-shot and shared-budget sessions (CSV)").dependOn(&run_ir_event_sessions.step);
    check_benches.dependOn(&ir_event_sessions.step);
    const phase_memory_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("bench/phase_memory.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const test_phase_memory = b.addRunArtifact(phase_memory_tests);
    b.step("test-phase-memory", "Check benchmark phase accounting and Arena ownership").dependOn(&test_phase_memory.step);
    test_step.dependOn(&test_phase_memory.step);
    const ir_attributes_bench = b.addExecutable(.{ .name = "ir_attributes_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_attributes.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_attributes_bench = b.addRunArtifact(ir_attributes_bench);
    // Do not run timed workloads concurrently, even with `-j`.
    run_ir_attributes_bench.step.dependOn(&run_ir_bench.step);
    const label_ports = b.addExecutable(.{ .name = "ir_label_ports", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_label_ports.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
    }) });
    b.step("bench-ir-label-ports", "Measure retained label costs and bounded port resolution").dependOn(&b.addRunArtifact(label_ports).step);
    check_benches.dependOn(&label_ports.step);
    const enum_matcher = b.createModule(.{ .root_source_file = b.path("src/ir/read_enum.zig"), .target = target, .optimize = optimize });
    const ir_enum = b.addExecutable(.{ .name = "ir_enum", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_enum.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "ir_enum", .module = enum_matcher }},
    }) });
    b.step("bench-ir-enum", "Compare direct and sorted incremental enum matching (CSV)").dependOn(&b.addRunArtifact(ir_enum).step);
    check_benches.dependOn(&ir_enum.step);
    const ir_reads = b.addExecutable(.{ .name = "ir_reads", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_reads.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-reads", "Compare typed value reads, sessions and owned conversion (CSV)").dependOn(&b.addRunArtifact(ir_reads).step);
    check_benches.dependOn(&ir_reads.step);
    const ir_custom_reads = b.addExecutable(.{ .name = "ir_custom_reads", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_custom_reads.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-custom-reads", "Compare custom value reads, sessions and a logical scalar loop (CSV)").dependOn(&b.addRunArtifact(ir_custom_reads).step);
    check_benches.dependOn(&ir_custom_reads.step);
    const ir_graphviz = b.addExecutable(.{ .name = "ir_graphviz", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_graphviz.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-graphviz", "Compare numeric and enum Graphviz reads with manual resolution and conversion (CSV)").dependOn(&b.addRunArtifact(ir_graphviz).step);
    check_benches.dependOn(&ir_graphviz.step);
    const ir_values_bench = b.addExecutable(.{ .name = "ir_values_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_values.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_values_bench = b.addRunArtifact(ir_values_bench);
    run_ir_values_bench.step.dependOn(&run_ir_attributes_bench.step);
    const ir_materialized_attributes_bench = b.addExecutable(.{ .name = "ir_materialized_attributes_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_materialized_attributes.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_materialized_attributes_bench = b.addRunArtifact(ir_materialized_attributes_bench);
    run_ir_materialized_attributes_bench.step.dependOn(&run_ir_values_bench.step);
    b.step("bench-ir", "Measure IR lowering, edges, attributes and value views").dependOn(&run_ir_materialized_attributes_bench.step);
    b.step("bench-ir-materialized", "Compare bulk attribute folding with compact edge queries")
        .dependOn(&b.addRunArtifact(ir_materialized_attributes_bench).step);
    check_benches.dependOn(&ir_bench.step);
    check_benches.dependOn(&ir_attributes_bench.step);
    check_benches.dependOn(&ir_values_bench.step);
    check_benches.dependOn(&ir_materialized_attributes_bench.step);
    const ir_sessions_bench = b.addExecutable(.{ .name = "ir_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-sessions", "Compare direct and resumable materialization, budgets and memory")
        .dependOn(&b.addRunArtifact(ir_sessions_bench).step);
    check_benches.dependOn(&ir_sessions_bench.step);
    const ir_lowering_sessions_bench = b.addExecutable(.{ .name = "ir_lowering_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_lowering_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-lowering-sessions", "Compare direct and policy-bound resumable lowering, budgets and memory")
        .dependOn(&b.addRunArtifact(ir_lowering_sessions_bench).step);
    check_benches.dependOn(&ir_lowering_sessions_bench.step);
    const ir_edge_sessions_bench = b.addExecutable(.{ .name = "ir_edge_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_edge_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-edge-sessions", "Compare direct and resumable edge streaming, budgets and memory")
        .dependOn(&b.addRunArtifact(ir_edge_sessions_bench).step);
    check_benches.dependOn(&ir_edge_sessions_bench.step);
    const ir_query_sessions_bench = b.addExecutable(.{ .name = "ir_query_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_query_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-query-sessions", "Compare direct and resumable symbolic queries, budgets and memory")
        .dependOn(&b.addRunArtifact(ir_query_sessions_bench).step);
    check_benches.dependOn(&ir_query_sessions_bench.step);
    const ir_query_indexes_bench = b.addExecutable(.{ .name = "ir_query_indexes_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_query_indexes.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-query-indexes", "Measure optional symbolic query indexes: construction, memory and repeated queries")
        .dependOn(&b.addRunArtifact(ir_query_indexes_bench).step);
    check_benches.dependOn(&ir_query_indexes_bench.step);
    const ir_attribute_sessions_bench = b.addExecutable(.{ .name = "ir_attribute_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_attribute_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-attribute-sessions", "Compare direct and resumable attribute access, budgets and scratch")
        .dependOn(&b.addRunArtifact(ir_attribute_sessions_bench).step);
    check_benches.dependOn(&ir_attribute_sessions_bench.step);
    const ir_partial_bench = b.addExecutable(.{ .name = "ir_partial_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_partial.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    const run_ir_partial_bench = b.addRunArtifact(ir_partial_bench);
    run_ir_partial_bench.addPassthruArgs();
    b.step("bench-ir-partial", "Measure partial IR coverage, candidates, mentions and symbolic queries")
        .dependOn(&run_ir_partial_bench.step);
    check_benches.dependOn(&ir_partial_bench.step);
    const ir_partial_edges_bench = b.addExecutable(.{ .name = "ir_partial_edges_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/ir_partial_edges.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "dot_parser", .module = mod }},
    }) });
    b.step("bench-ir-partial-edges", "Compare complete and partial edge streaming, folding and memory")
        .dependOn(&b.addRunArtifact(ir_partial_edges_bench).step);
    check_benches.dependOn(&ir_partial_edges_bench.step);
    const identifier_bench = b.addExecutable(.{
        .name = "identifier_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/identifiers.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "dot_parser", .module = mod }},
        }),
    });
    b.step("bench-identifiers", "Compare checked and parser-certified names in an event-only reference index")
        .dependOn(&b.addRunArtifact(identifier_bench).step);
    check_benches.dependOn(&identifier_bench.step);
    const metering_bench = b.addExecutable(.{
        .name = "metering_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/metering.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    b.step("bench-metering", "Compare default, tiny-budget and batched parse execution")
        .dependOn(&b.addRunArtifact(metering_bench).step);
    check_benches.dependOn(&metering_bench.step);
    const preview_bench = b.addExecutable(.{
        .name = "preview_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/previews.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "dot_parser", .module = mod }},
        }),
    });
    b.step("bench-previews", "Compare opt-in EOF/pause previews, callback credits and state size")
        .dependOn(&b.addRunArtifact(preview_bench).step);
    check_benches.dependOn(&preview_bench.step);
    const markup_bench = b.addExecutable(.{
        .name = "markup_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/markup.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "markup_parser", .module = markup }},
        }),
    });
    const run_markup_bench = b.addRunArtifact(markup_bench);
    run_markup_bench.addPassthruArgs();
    b.step("bench-markup", "Benchmark standalone structural markup (decimal MB/s)").dependOn(&run_markup_bench.step);
    check_benches.dependOn(&markup_bench.step);
    const string_bench = b.addExecutable(.{ .name = "string_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/string.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "string_processor", .module = strings }},
    }) });
    const run_string_bench = b.addRunArtifact(string_bench);
    run_string_bench.addPassthruArgs();
    b.step("bench-string", "Measure standalone exact/ASCII/Unicode and custom string checks")
        .dependOn(&run_string_bench.step);
    check_benches.dependOn(&string_bench.step);
    const string_sessions_bench = b.addExecutable(.{ .name = "string_sessions_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/string_sessions.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "string_processor", .module = strings }},
    }) });
    const run_string_sessions_bench = b.addRunArtifact(string_sessions_bench);
    run_string_sessions_bench.addPassthruArgs();
    b.step("bench-string-sessions", "Measure opt-in string metering and cancellation")
        .dependOn(&run_string_sessions_bench.step);
    check_benches.dependOn(&string_sessions_bench.step);
    const logical_bench = b.addExecutable(.{ .name = "logical_strings_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/logical_strings.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "string_processor", .module = strings }, .{ .name = "markup_parser", .module = markup }, .{ .name = "dot_parser", .module = mod } },
    }) });
    const run_logical_bench = b.addRunArtifact(logical_bench);
    run_logical_bench.addPassthruArgs();
    b.step("bench-logical-strings", "Measure reader-bound string checks, credits and session storage")
        .dependOn(&run_logical_bench.step);
    check_benches.dependOn(&logical_bench.step);
    const integration_options = b.addOptions();
    integration_options.addOption(bool, "default_only", b.option(bool, "string-default-only", "Compile only the integration benchmark's default host paths") orelse false);
    const integration_bench = b.addExecutable(.{ .name = "string_integration_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/string_integration.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "string_processor", .module = strings }, .{ .name = "markup_parser", .module = markup }, .{ .name = "dot_parser", .module = mod } },
    }) });
    integration_bench.root_module.addOptions("integration_options", integration_options);
    const run_integration_bench = b.addRunArtifact(integration_bench);
    run_integration_bench.addPassthruArgs();
    b.step("bench-string-integration", "Compare host defaults, passthrough and routed string checks").dependOn(&run_integration_bench.step);
    check_benches.dependOn(&integration_bench.step);
    const string_passthrough_bench = b.addExecutable(.{ .name = "string_passthrough_bench", .root_module = b.createModule(.{
        .root_source_file = b.path("bench/string_passthrough.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "string_processor", .module = strings } },
    }) });
    b.step("bench-string-passthrough", "Compare real DOT quote scanning with simulated string processing")
        .dependOn(&b.addRunArtifact(string_passthrough_bench).step);
    check_benches.dependOn(&string_passthrough_bench.step);
    const string_sizes = b.step("string-size-probes", "Install consumed exact/ASCII/folding/predicate Wasm size probes");
    const wasm_check = b.addSystemCommand(&.{"node"});
    wasm_check.addFileArg(b.path("tools/check_string_sizes.mjs"));
    const check_wasm = b.step("check-wasm", "Execute consumed Wasm exports and check optional Unicode table retention (requires Node)");
    check_wasm.dependOn(&wasm_check.step);
    for ([_][]const u8{ "exact", "ascii", "folding", "predicate" }) |variant| {
        const wasm = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
        const shared = b.createModule(.{ .root_source_file = b.path("src/support.zig"), .target = wasm, .optimize = .small });
        const text = b.createModule(.{ .root_source_file = b.path("src/string.zig"), .target = wasm, .optimize = .small, .imports = &.{.{ .name = "parser_support", .module = shared }} });
        const features = b.addOptions();
        features.addOption(bool, "folding", std.mem.eql(u8, variant, "folding") or std.mem.eql(u8, variant, "predicate"));
        features.addOption(bool, "ascii", std.mem.eql(u8, variant, "ascii"));
        features.addOption(bool, "predicate", std.mem.eql(u8, variant, "predicate"));
        const probe = b.addExecutable(.{ .name = b.fmt("string_{s}", .{variant}), .root_module = b.createModule(.{
            .root_source_file = b.path("tests/freestanding_string.zig"),
            .target = wasm,
            .optimize = .small,
            .strip = true,
            .imports = &.{ .{ .name = "string_processor", .module = text }, .{ .name = "string_features", .module = features.createModule() } },
        }) });
        probe.entry = .disabled;
        probe.rdynamic = true;
        string_sizes.dependOn(&b.addInstallArtifact(probe, .{}).step);
        wasm_check.addArtifactArg(probe);
    }
    const composition_bench = b.addExecutable(.{
        .name = "composition_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/composition.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "dot_parser", .module = mod }, .{ .name = "markup_parser", .module = markup } },
        }),
    });
    b.step("bench-composition", "Measure composed throughput, allocation calls and peak requested bytes")
        .dependOn(&b.addRunArtifact(composition_bench).step);
    check_benches.dependOn(&composition_bench.step);
    for ([_]*std.Build.Step.Compile{ bench_exe, lexer_bench, session_bench, cancellation_bench, subgraph_bench, policy_bench }) |bench| {
        _ = bench.getEmittedBin();
        check_benches.dependOn(&bench.step);
    }

    const freestanding = b.step("check-freestanding", "Compile consumed session and policy profiles for RISC-V32 and Wasm32");
    const check = b.step("check", "Run tests, examples, tool/benchmark/portable checks and Wasm execution (requires Node)");
    for ([_]*std.Build.Step{ test_step, examples_step, check_tools, check_benches, freestanding, check_wasm }) |step| check.dependOn(step);
    if (unicode_data != null) check.dependOn(check_unicode);
    for ([_]std.Target.Cpu.Arch{ .riscv32, .wasm32 }) |arch| {
        const portable_target = b.resolveTargetQuery(.{ .cpu_arch = arch, .os_tag = .freestanding });
        const portable_support = b.createModule(.{
            .root_source_file = b.path("src/support.zig"),
            .target = portable_target,
            .optimize = .small,
        });
        const portable_strings = b.createModule(.{
            .root_source_file = b.path("src/string.zig"),
            .target = portable_target,
            .optimize = .small,
            .imports = &.{.{ .name = "parser_support", .module = portable_support }},
        });
        const string_session_probe = b.addObject(.{ .name = b.fmt("string_session_{s}", .{@tagName(arch)}), .root_module = b.createModule(.{
            .root_source_file = b.path("tests/freestanding_string_session.zig"),
            .target = portable_target,
            .optimize = .small,
            .imports = &.{.{ .name = "string_processor", .module = portable_strings }},
        }) });
        _ = string_session_probe.getEmittedBin();
        freestanding.dependOn(&string_session_probe.step);
        for ([_]bool{ false, true }) |folding| {
            const features = b.addOptions();
            features.addOption(bool, "folding", folding);
            const probe = b.addObject(.{ .name = b.fmt("string_{s}_{s}", .{ @tagName(arch), if (folding) "folding" else "exact" }), .root_module = b.createModule(.{
                .root_source_file = b.path("tests/freestanding_string.zig"),
                .target = portable_target,
                .optimize = .small,
                .imports = &.{ .{ .name = "string_processor", .module = portable_strings }, .{ .name = "string_features", .module = features.createModule() } },
            }) });
            _ = probe.getEmittedBin();
            freestanding.dependOn(&probe.step);
        }
        const reporting_probe = b.addObject(.{
            .name = b.fmt("reporting_{s}", .{@tagName(arch)}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/freestanding_reporting.zig"),
                .target = portable_target,
                .optimize = .small,
                .imports = &.{.{ .name = "parser_support", .module = portable_support }},
            }),
        });
        _ = reporting_probe.getEmittedBin();
        freestanding.dependOn(&reporting_probe.step);
        const portable = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = portable_target,
            .optimize = .small,
            .imports = &.{.{ .name = "parser_support", .module = portable_support }},
        });
        const ir_probe = b.addObject(.{ .name = b.fmt("ir_{s}", .{@tagName(arch)}), .root_module = b.createModule(.{
            .root_source_file = b.path("tests/freestanding_ir.zig"),
            .target = portable_target,
            .optimize = .small,
            .imports = &.{.{ .name = "dot_parser", .module = portable }},
        }) });
        _ = ir_probe.getEmittedBin();
        freestanding.dependOn(&ir_probe.step);
        const portable_markup = b.createModule(.{
            .root_source_file = b.path("src/markup.zig"),
            .target = portable_target,
            .optimize = .small,
            .imports = &.{.{ .name = "parser_support", .module = portable_support }},
        });
        const logical_probe = b.addObject(.{
            .name = b.fmt("logical_{s}", .{@tagName(arch)}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/freestanding_logical.zig"),
                .target = portable_target,
                .optimize = .small,
                .imports = &.{
                    .{ .name = "dot_parser", .module = portable },
                    .{ .name = "markup_parser", .module = portable_markup },
                    .{ .name = "string_processor", .module = portable_strings },
                },
            }),
        });
        _ = logical_probe.getEmittedBin();
        freestanding.dependOn(&logical_probe.step);
        const console_probe = b.addObject(.{
            .name = b.fmt("console_{s}", .{@tagName(arch)}),
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/freestanding_console.zig"),
                .target = portable_target,
                .optimize = .small,
                .imports = &.{.{ .name = "markup_parser", .module = portable_markup }},
            }),
        });
        _ = console_probe.getEmittedBin();
        freestanding.dependOn(&console_probe.step);
        for ([_]bool{ false, true }) |runtime_policy| {
            const options = b.addOptions();
            options.addOption(bool, "runtime_policy", runtime_policy);
            const probe = b.addObject(.{
                .name = b.fmt("policy_{s}_r{d}", .{ @tagName(arch), @intFromBool(runtime_policy) }),
                .root_module = b.createModule(.{
                    .root_source_file = b.path("tests/freestanding_policy.zig"),
                    .target = portable_target,
                    .optimize = .small,
                    .imports = &.{
                        .{ .name = "dot_parser", .module = portable },
                        .{ .name = "policy_features", .module = options.createModule() },
                    },
                }),
            });
            _ = probe.getEmittedBin();
            freestanding.dependOn(&probe.step);
            const markup_probe = b.addObject(.{
                .name = b.fmt("markup_{s}_r{d}", .{ @tagName(arch), @intFromBool(runtime_policy) }),
                .root_module = b.createModule(.{
                    .root_source_file = b.path("tests/freestanding_markup.zig"),
                    .target = portable_target,
                    .optimize = .small,
                    .imports = &.{
                        .{ .name = "markup_parser", .module = portable_markup },
                        .{ .name = "policy_features", .module = options.createModule() },
                    },
                }),
            });
            _ = markup_probe.getEmittedBin();
            freestanding.dependOn(&markup_probe.step);
        }
        for ([_]bool{ false, true }) |metering| {
            for ([_]bool{ false, true }) |cancellation| {
                const options = b.addOptions();
                options.addOption(bool, "metering", metering);
                options.addOption(bool, "cancellation", cancellation);
                const probe = b.addObject(.{
                    .name = b.fmt("session_{s}_m{d}_c{d}", .{ @tagName(arch), @intFromBool(metering), @intFromBool(cancellation) }),
                    .root_module = b.createModule(.{
                        .root_source_file = b.path("tests/freestanding_session.zig"),
                        .target = portable_target,
                        .optimize = .small,
                        .imports = &.{
                            .{ .name = "dot_parser", .module = portable },
                            .{ .name = "execution_features", .module = options.createModule() },
                        },
                    }),
                });
                // Force object emission, not just semantic analysis of exports.
                _ = probe.getEmittedBin();
                freestanding.dependOn(&probe.step);
            }
        }
    }
}
