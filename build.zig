//! Example build.zig file for interacting with cbindgen.zig, using SDL 3.4.0.

const std = @import("std");
// This is the intended way of including cbindgen, since it is a single file.
const gen = @import("cbindgen.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const C_INCLUDE_PATH = b.path("include/");
    const C = b.addTranslateC(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("include/SDL3.h")
    });
    C.addIncludePath(C_INCLUDE_PATH);

    const generated = gen.generateBindings(b, C, .{
        .known_prefixes = &.{"SDL"}, // case-sensitive, required for namespaces not separated by .namespace_separator
        .namespace_case = "lower",
        .ignore_unknown_prefixes = true, // not the default, but helps reduce noise in the generated bindings
    });

    // gen step simply outputs the generated files for inspection
    const gen_bindings_file = b.addInstallFile(generated.bindings_file, "generated_bindings.zig");
    const gen_translate_file = b.addInstallFile(generated.translated_c_file, "raw_translated_c.zig");
    const gen_step = b.step("gen", "Output generated bindings");
    gen_step.dependOn(&gen_bindings_file.step);
    gen_step.dependOn(&gen_translate_file.step);

    // Build and link EXE to SDL3
    const exe = b.addExecutable(.{
        .name = "sdl_test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/sdl_test.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.step.dependOn(generated.step);
    exe.root_module.addImport("sdl", generated.bindings_module);
    exe.root_module.addLibraryPath(b.path("lib"));
    exe.root_module.linkSystemLibrary("sdl3", .{
        .needed = true,
        .preferred_link_mode = if (target.result.os.tag == .windows) .dynamic else .static,
    });
    b.installArtifact(exe);
    
    if (target.result.os.tag == .windows) b.installBinFile("lib/SDL3.dll", "SDL3.dll");
}