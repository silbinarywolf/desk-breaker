const std = @import("std");
const ArrayList = std.ArrayList;
const Translator = @import("translate_c").Translator;

const Dependency = std.Build.Dependency;
const LazyPath = std.Build.LazyPath;

const Backend = enum {
    none,
    sdl3,
};

const FontBackend = enum {
    /// Default will use the stb_freetype font renderer
    default,
    /// Freetype requires you link a "freetype" library to the "imgui" artifact or else you will
    /// get the following error: 'ft2build.h' file not found
    ///     const imgui_lib = imgui_dep.artifact("imgui");
    ///     imgui_lib.root_module.linkLibrary(freetype_lib);
    freetype,
};

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const root_optimize = b.standardOptimizeOption(.{});
    const optimize: std.lang.Optimize = switch (target.result.os.tag) {
        // ImGui::FixupKeyChord has miscompilation error with psp-gcc
        // when building under .safe
        // ie. 'In function 'ImGuiKeyChord ImGui::FixupKeyChord(ImGuiKeyChord)'
        //     internal compiler error: in mips_load_store_insns, at config/mips/mips.cc:3149
        .psp => switch (root_optimize) {
            .safe => .fast,
            else => root_optimize,
        },
        else => root_optimize,
    };
    const backend_renderer: Backend = b.option(
        Backend,
        "backend",
        "The backend to compile ImGui with. ie. sdl3",
    ) orelse .none;
    const font_backend: FontBackend = b.option(
        FontBackend,
        "font_backend",
        "The font backend to use, either default or FreeType",
    ) orelse .default;
    const disable_default_font: bool = b.option(
        bool,
        "disable_default_font",
        "IMGUI_DISABLE_DEFAULT_FONT: Disable default embedded fonts (ProggyClean/ProggyForever), remove ~9 KB + ~14 KB from output binary. AddFontDefaultXXX() functions will assert.",
    ) orelse false;
    const system_framework_path = b.option(
        std.Build.LazyPath,
        "system_framework_path",
        "System framework search path for cross-compiling",
    );
    const enable_imgui_node_editor = b.option(
        bool,
        "enable_imgui_node_editor",
        "Use the package: github.com/sonoro1234/imgui-node-editor",
    ) orelse false;
    const enable_imgui_color_text_edit = b.option(
        bool,
        "enable_imgui_color_text_edit",
        "Use the package: github.com/goossens/ImGuiColorTextEdit",
    ) orelse false;

    // NOTE(jae): 2026-05-21
    // Do a unity build (one c++ file to rebuild all of imgui) as it can lead to more effecient code generation.
    // This doesn't impact stack traces so I see no reason not to do it by default.
    const is_unity_build = true;

    const imgui: LazyPath = b.dependency("imgui", .{}).path("");
    const imgui_include_path = imgui;
    const zig_imgui_backend_include_path = b.path("imgui_backend_headers");

    const cimgui: LazyPath = b.dependency("cimgui", .{}).path("");
    const cimgui_include_path = cimgui;

    // cimgui expects imgui to exist in this specific structure
    // - ./imgui/imgui.h
    // - ./imgui/imgui_internal.h
    //
    // So we can just pull down cimgui as an external dependency, fake that structure here
    const zig_cimgui_headers_path = b.path("imgui_redirect_headers/cimgui_headers");

    const imgui_define_macros: []const []const u8 = blk: {
        const gpa = b.allocator;
        var list: ArrayList([]const u8) = .empty;
        try list.appendSlice(gpa, &[_][]const u8{
            // Add config options as listed here:
            // https://github.com/ocornut/imgui/blob/master/imconfig.h

            // Don't define obsolete functions/enums/behaviors. Consider enabling from time to time after updating to clean your code of obsolete function/names.
            // "IMGUI_DISABLE_OBSOLETE_FUNCTIONS", // Must be commented out if 'IMGUI_DEBUG_HIGHLIGHT_ALL_ID_CONFLICTS' is enabled, errors with ImGui 1.92.8-docking
            "IMGUI_DISABLE_DEFAULT_SHELL_FUNCTIONS",
            "IMGUI_DISABLE_FILE_FUNCTIONS",
            // "IMGUI_DISABLE_STB_SPRINTF_IMPLEMENTATION", // only disabled if IMGUI_USE_STB_SPRINTF is defined.
        });
        if (disable_default_font) {
            try list.append(gpa, "IMGUI_DISABLE_DEFAULT_FONT");
        }
        // TODO: Make this toggleable
        // if (optimize == .Debug or optimize == .ReleaseSafe) {
        //     try list.append(gpa, "IMGUI_DEBUG_HIGHLIGHT_ALL_ID_CONFLICTS");
        // }
        switch (optimize) {
            .Debug => {},
            else => {
                try list.appendSlice(gpa, &[_][]const u8{
                    "IMGUI_DISABLE_DEMO_WINDOWS",
                    // "IMGUI_DISABLE_DEBUG_TOOLS", // NOTE(jae): Disabling this breaks cimgui in ReleaseSafe/Fast builds
                });
            },
        }
        if (font_backend == .freetype) {
            try list.appendSlice(gpa, &.{
                "IMGUI_ENABLE_FREETYPE",
                "IMGUI_DISABLE_STB_TRUETYPE_IMPLEMENTATION",
            });
        }
        const zig_backend_include_macro = switch (backend_renderer) {
            .none => "",
            .sdl3 => "ZIG_IMGUI_BACKEND_SDL3",
        };
        if (zig_backend_include_macro.len > 0) {
            try list.append(gpa, zig_backend_include_macro);
        }
        if (enable_imgui_node_editor) {
            // NOTE(jae): 2026-08-02
            // Unity build not possible due to clashing function names in cimgui.cpp and cimnodes_editor.cpp
            try list.append(gpa, "ZIG_HAS_IMGUI_NODE_EDITOR");
        }
        break :blk try list.toOwnedSlice(gpa);
    };

    const default_cpp_flags = [_][]const u8{ "-std=c++11", "-nostdinc++" };
    const psp_cpp_flags = default_cpp_flags ++ [_][]const u8{
        // Workaround: undefined reference to `__gxx_personality_v0'
        // "-fno-exceptions",
        // Workaround: undefined reference to __cxa_guard_acquire'
        // "-fno-threadsafe-statics",
    };

    const cpp_flags: []const []const u8 = switch (target.result.os.tag) {
        .psp => &psp_cpp_flags,
        else => &default_cpp_flags,
    };

    // ImGui files
    const mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libcpp = true,
    });
    switch (target.result.os.tag) {
        .windows => mod.linkSystemLibrary("imm32", .{}),
        else => {},
    }
    // NOTE(jae): 2026-06-14
    // Needed when including support for Mac cross-compile + SDL3
    if (system_framework_path) |path| {
        mod.addSystemFrameworkPath(path);
    }

    if (is_unity_build) {
        mod.addCSourceFile(.{
            .file = b.path("src/zig_imgui_unity.cpp"),
            .flags = cpp_flags,
        });
        mod.addIncludePath(imgui);
        mod.addIncludePath(cimgui);
    } else {
        mod.addCSourceFiles(.{
            .root = imgui,
            .files = &.{
                "imgui.cpp",
                "imgui_demo.cpp",
                "imgui_draw.cpp",
                "imgui_tables.cpp",
                "imgui_widgets.cpp",
            },
            .flags = cpp_flags,
        });
    }
    for (imgui_define_macros) |imgui_define_macro| {
        mod.addCMacro(imgui_define_macro, "1");
    }
    mod.addCMacro("IMGUI_IMPL_API", "extern \"C\""); // export "{imgui-folder}/backends/*.cpp"
    mod.addIncludePath(imgui_include_path);
    switch (font_backend) {
        .default => {},
        .freetype => {
            if (!is_unity_build) {
                mod.addCSourceFiles(.{
                    .root = imgui,
                    .files = &.{
                        "misc/freetype/imgui_freetype.cpp",
                    },
                    .flags = cpp_flags,
                });
            }
            mod.addIncludePath(imgui.path(b, "misc/freetype"));
        },
    }
    // NOTE(jae): 2026-05-21
    // Keeping "cimgui" files distinct in this block, may want to switch to the official C-bindings later: github.com/dearimgui/dear_bindings/
    {
        if (is_unity_build) {
            mod.addIncludePath(cimgui);
        } else {
            mod.addCSourceFiles(.{
                .root = cimgui,
                .files = &.{
                    "cimgui.cpp",
                },
                .flags = cpp_flags,
            });
        }
        switch (font_backend) {
            .default => {},
            .freetype => {
                mod.addCMacro("CIMGUI_FREETYPE", "1");

                // NOTE(jae): 2026-05-08
                // Force disable StbTruetype font loader otherwise Zig can get "use of undeclared identifier 'ImFontAtlasGetFontLoaderForStbTruetype'"
                mod.addCMacro("ImFontAtlasGetFontLoaderForStbTruetype()", "NULL");
            },
        }
        mod.addIncludePath(cimgui_include_path);
        mod.addIncludePath(zig_cimgui_headers_path);
    }

    switch (backend_renderer) {
        .none => {},
        .sdl3 => {
            if (!is_unity_build) {
                // ImGui SDL3 backend files
                //
                // NOTE(jae): 2026-05-18
                // For this to work it expects the downstream SDL3 library to add the headers to the main linked module
                // via `sdl_lib.installHeadersDirectory(sdl3_dep.path("include/SDL3"), "SDL3")`
                mod.addCSourceFiles(.{
                    .root = imgui,
                    .files = &.{
                        "backends/imgui_impl_sdl3.cpp",
                        "backends/imgui_impl_sdlrenderer3.cpp",
                    },
                    .flags = cpp_flags,
                });

                // NOTE(jae): 2026-05-18
                // Just using b.installHeadersDirectory
                // mod.addIncludePath(sdl_include_path);
            }
        },
    }

    // Create lib
    const lib = b.addLibrary(.{
        .name = "imgui",
        .linkage = .static,
        .root_module = mod,
    });
    lib.installHeadersDirectory(imgui_include_path, "", .{
        .exclude_extensions = &.{
            ".cpp",
        },
    });
    if (target.result.abi.isAndroid()) {
        mod.pic = true;
    }
    b.installArtifact(lib);

    // Imgui Translate C-code
    var c_translate: Translator = .init(b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/zig_translate_c_imgui.h"),
        .target = target,
        .optimize = optimize,
        .default_init = true,
    });
    for (imgui_define_macros) |define_macro| {
        c_translate.defineCMacro(define_macro, "1");
    }
    // NOTE(jae): 2026-06-14
    // Not needed for C-API
    // if (system_framework_path) |path| {
    //     c_translate.addSystemFrameworkPath(path);
    // }
    c_translate.addIncludePath(cimgui_include_path);
    c_translate.addIncludePath(zig_cimgui_headers_path);
    c_translate.addIncludePath(zig_imgui_backend_include_path);

    // Add additional dependencies
    if (enable_imgui_node_editor) {
        const zig_cimnodes_editor_headers_path = b.path("imgui_redirect_headers/cimnodes_editor_headers");
        const cimnodes_editor_path = if (b.lazyDependency("cimnodes_editor", .{})) |dep| dep.path("") else b.path("");
        const imgui_node_editor_path = if (b.lazyDependency("imgui_node_editor", .{})) |dep| dep.path("") else b.path("");
        const imgui_node_editor_blueprint_utilities = imgui_node_editor_path.path(b, "examples/blueprints-example/utilities");

        // Add imgui_node_editor
        mod.addCSourceFiles(.{
            .root = imgui_node_editor_path,
            .files = &.{
                "crude_json.cpp",
                "imgui_canvas.cpp",
                "imgui_node_editor.cpp",
                "imgui_node_editor_api.cpp",
            },
            .flags = &.{"-std=c++14"},
        });

        // Add cimnodes_editor
        mod.addCSourceFiles(.{
            .root = cimnodes_editor_path,
            .files = &.{
                "cimnodes_editor.cpp",
            },
            .flags = cpp_flags,
        });
        mod.addIncludePath(cimnodes_editor_path);

        // Optional Blueprint widgets (icon drawing)
        {
            mod.addCSourceFiles(.{
                .root = imgui_node_editor_blueprint_utilities,
                .files = &.{
                    "widgets.cpp",
                    "drawing.cpp",
                },
                .flags = &.{"-std=c++14"},
            });
            mod.addIncludePath(imgui_node_editor_blueprint_utilities);

            const node_editor_extension_path = b.path("src/imgui_node_editor_extension");
            mod.addCSourceFiles(.{
                .root = node_editor_extension_path,
                .files = &.{"cimnodes_editor_extension.cpp"},
                .flags = cpp_flags,
            });
            c_translate.addIncludePath(node_editor_extension_path);
        }

        mod.addIncludePath(imgui_node_editor_path);
        mod.addIncludePath(zig_cimnodes_editor_headers_path);

        // Add to c-translate
        c_translate.defineCMacro("ZIG_HAS_IMGUI_NODE_EDITOR", "1");
        c_translate.addIncludePath(cimnodes_editor_path);
    }
    if (enable_imgui_color_text_edit) {
        const imgui_color_text_edit_path = if (b.lazyDependency("imgui_color_text_edit", .{})) |dep| dep.path("") else b.path("");
        const cimgui_color_text_edit_path = if (b.lazyDependency("cimgui_color_text_edit", .{})) |dep| dep.path("") else b.path("");
        // const zig_cimgui_color_text_edit_path = b.path("imgui_redirect_headers/cimgui_color_text_edit_headers");

        mod.addCSourceFiles(.{
            .root = imgui_color_text_edit_path,
            .files = &.{
                "TextDiff.cpp",
                "TextEditor.cpp",
                "extras/TrieAutoComplete.cpp",
                "example/dejavu.cpp",
                "example/notosans.cpp",
                // Requires dependency:
                // - https://github.com/goossens/ImGuiColorTextEdit/blob/b01fe08a5ae08c104d31421e201b83d801157d98/example/deps/lsp/CMakeLists.txt
                // - "https://github.com/leon-bckl/lsp-framework" GIT_TAG "f2c374d"
                // "extras/LspBridge.cpp",
            },
            .flags = &.{
                "-std=c++17",
                // NOTE(jae): 2026-10-08
                // Casting of float fails at runtime with santization on
                //    size_t colNo = static_cast<size_t>(screenPos.x);
                "-fno-sanitize=float-cast-overflow",
            },
        });

        // Add cimCTE
        {
            mod.addCSourceFiles(.{
                .root = cimgui_color_text_edit_path,
                .files = &.{
                    "cimCTE.cpp",
                },
                .flags = &.{"-std=c++17"},
            });
            mod.addIncludePath(cimgui_color_text_edit_path);
            const cimgui_color_text_edit_code_and_headers = b.addWriteFiles();

            // Copy headers to expected 'ImGuiColorTextEdit' folder so the include files for cimCTE can find it
            _ = cimgui_color_text_edit_code_and_headers.addCopyDirectory(imgui_color_text_edit_path, "ImGuiColorTextEdit", .{});
            mod.addIncludePath(cimgui_color_text_edit_code_and_headers.getDirectory());
        }

        // Add to c-translate
        c_translate.defineCMacro("ZIG_HAS_IMGUI_COLOR_TEXT_EDIT", "1");
        c_translate.addIncludePath(cimgui_color_text_edit_path);
    }

    {
        const moduleName = "imgui";
        // const module = c_translate.mod;
        const module = b.createModule(.{
            .root_source_file = b.path("src/imgui-gen-all.zig"),
            .target = target,
            .optimize = optimize,
        });
        const gop = b.modules.getOrPutValue(
            b.graph.arena,
            b.graph.dupeString(moduleName),
            module,
        ) catch @panic("OOM");
        if (gop.found_existing) {
            std.debug.panic("A module with the name {q} has already been added to the package. Consider creating a private module with std.Build.createModule", .{moduleName});
        }
    }

    // Export paths
    b.addNamedLazyPath("imgui_include_path", imgui_include_path);
}
