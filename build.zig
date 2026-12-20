const std = @import("std");
const builtin = @import("builtin");
const android = if (enable_android_build) @import("android") else void;
const emscripten = @import("emscripten");
const psp = @import("psp");

// NOTE(jae): 2025-04-13
// Can set this to true to make this build pull down Android dependencies and test
// Desk Breaker on Android devices.
const enable_android_build = false;

const app_name = "Desk Breaker";

pub fn build(b: *std.Build) !void {
    const use_llvm_for_debug_symbols = b.option(bool, "use_llvm_for_debug_symbols", "build with LLVM/LLDB to get debugging symbols") orelse null;

    const exe_suffix = if (b.option([]const u8, "binSuffix", "update the binary built suffix, used by CI for '{app}-windows.exe'")) |suffix|
        b.fmt("-{s}", .{suffix})
    else
        &[0]u8{};
    const exe_name: []const u8 = b.fmt("desk-breaker{s}", .{exe_suffix});

    const root_target = target_blk: {
        // If no platform defined, use Zig default targetting: -Dtarget
        var root_target_query = b.standardTargetOptionsQueryOnly(.{});
        if (builtin.os.tag == .linux and root_target_query.isNative()) {
            root_target_query.os_tag = .linux;
        }

        // Change default os tag settings
        if (root_target_query.os_tag) |os_tag| switch (os_tag) {
            .linux => {
                if (root_target_query.abi) |abi| {
                    if (abi.isAndroid()) break :target_blk b.resolveTargetQuery(root_target_query);
                }

                // NOTE(jae): 2026-07-05
                // Set Glib Version to 2.29.X as its release date is "2019-01-31".
                // This should make Desk Breaker highly backwards compatible.
                var query = root_target_query;
                query.glibc_version = .{ .major = 2, .minor = 29, .patch = 0 };
                query.abi = .gnu;
                break :target_blk b.resolveTargetQuery(query);
            },
            .psp => {
                // EXPERIMENTAL: Get it working with Zig via ofmt=.c
                // zig build -Dtarget=mipsel-psp
                //
                // var feature_set = std.Target.Cpu.Feature.Set.empty;
                // feature_set.addFeature(@backingInt(std.Target.mips.Feature.single_float));
                // feature_set.addFeature(@backingInt(std.Target.mips.Feature.noabicalls));
                //
                // const query: std.Target.Query = .{
                //     .cpu_arch = .mipsel,
                //     .os_tag = .freestanding,
                //     // .abi = .musleabi, // .eabi
                //     // .abi = .default(.mipsel, .freestanding), // NOTE(jae): using this only because Zig has a "mipsel" C library for it
                //     .abi = .eabi, // PSP SDK expects this abi
                //     // Sony Allegrex is an extended Mips2 + VFPU
                //     .cpu_model = .{ .explicit = &std.Target.mips.cpu.mips2 },
                //     .cpu_features_add = feature_set,
                //     // NOTE(jae): 2026-01-17
                //     // Using ofmt=.c as Zig doesn't build the .elf/.o files with -msingle-float and ABI doesn't match either
                //     .ofmt = .c,
                // };

                // NOTE(jae): 2026-01-17
                // Using ofmt=.c as Zig doesn't build the .elf/.o files with -msingle-float and ABI doesn't match either
                //
                // NOTE(jae): 2026-10-19
                // No idea if this is still true.
                // if (query.cpu_model.explicit != &std.Target.mips.cpu.allegrex) {
                //     @panic("expected cpu_model to be allegrex");
                // }
                var query = root_target_query;
                query.ofmt = .c;
                // query.abi = .eabihf;
                // query.cpu_model = .{ .explicit = &std.Target.mips.cpu.allegrex };
                // query.cpu_arch = .mipsel;
                query.os_tag = .psp;
                const r = b.resolveTargetQuery(query);
                break :target_blk r;
            },
            .wasi => {
                // EXPERIMENT: See if I can target and build a WASM file of non-trivial application without Emscripten
                var query = root_target_query;
                query.cpu_features_add.addFeatureSet(std.Target.wasm.featureSet(&[_]std.Target.wasm.Feature{
                    .atomics,
                    .bulk_memory,
                    .exception_handling, // Added to resolve freetype setjmp/longjmp compilation issues
                }));
                break :target_blk b.resolveTargetQuery(query);
            },
            // zig build -Dtarget=wasm32-emscripten -Dcpu=mvp
            .emscripten => {
                var query = root_target_query;
                query.cpu_features_add.addFeatureSet(std.Target.wasm.featureSet(&[_]std.Target.wasm.Feature{
                    // NOTE(jae): 2025-04-06
                    // Not enabling threading (atomics+bulk_memory) because testing on my phone on the same network via "emrun"
                    // sucks without something that can serve HTTPS
                    // .atomics,
                    // .bulk_memory,
                    // .exception_handling,
                    // .reference_types,
                }));
                break :target_blk b.resolveTargetQuery(query);
            },
            else => {}, // fallthrough
        };
        break :target_blk b.resolveTargetQuery(root_target_query);
    };
    const optimize = b.standardOptimizeOption(.{});

    const targets: []std.Build.ResolvedTarget = blk: {
        var root_target_single = [_]std.Build.ResolvedTarget{root_target};
        if (!enable_android_build) break :blk root_target_single[0..];
        const android_targets = android.standardTargets(b, root_target);
        if (android_targets.len == 0) break :blk root_target_single[0..];
        break :blk android_targets;
    };

    // If building with Android, initialize the tools / build
    const android_apk = blk: {
        if (targets.len == 0 or !targets[0].result.abi.isAndroid()) break :blk null;
        if (!enable_android_build) @panic("must set 'enable_android_build' to true");

        const android_sdk = android.Sdk.create(b, .{});
        const apk = android.Apk.create(android_sdk, .{
            .name = exe_name,
            .api_level = .android15,
            .build_tools_version = "36.1.0",
            .ndk_version = "29.0.14206865",
        });

        const key_store_file = android_sdk.createKeyStore(.example);
        apk.setKeyStore(key_store_file);
        apk.setAndroidManifest(b.path("android/AndroidManifest.xml"));
        apk.addResourceDirectory(b.path("android/res"));

        // Add Java files
        apk.addJavaSourceFile(.{ .file = b.path("android/src/DeskBreakerSDLActivity.java") });

        // Add SDL3's Java files like SDL.java, SDLActivity.java, HIDDevice.java, etc
        const jt_dep = b.dependency("jaetools", .{
            .target = targets[0],
            .optimize = optimize,
        });
        const sdl_java_files = jt_dep.namedWriteFiles("sdljava");
        for (sdl_java_files.files.items) |file| {
            apk.addJavaSourceFile(.{ .file = file.contents.copy });
        }
        break :blk apk;
    };

    for (targets) |target| {
        const app = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .single_threaded = if (target.result.os.tag == .psp)
                true
            else
                null,
            //.link_libc = false,
            //.link_libcpp = false,
        });

        const library_optimize: std.builtin.OptimizeMode = switch (optimize) {
            .Debug => if (target.result.abi.isAndroid() or target.result.os.tag == .emscripten)
                // In Zig 0.14.0, for Android/Emscripten builds, make sure we build libraries with ReleaseSafe
                // otherwise we get errors relating to libubsan_rt.a either missing symbols or getting RELOCATION errors
                // https://github.com/silbinarywolf/zig-android-sdk/issues/18
                .ReleaseSafe
            else
                optimize,
            else => optimize,
        };

        const jt_dep = b.dependency("jaetools", .{
            .target = target,
            .optimize = optimize,
        });
        if (!target.query.isNative()) {
            switch (target.result.os.tag) {
                .macos, .ios => {
                    const system_framework_path = jt_dep.namedLazyPath("system_framework_path");
                    const library_path = jt_dep.namedLazyPath("library_path");
                    app.addFrameworkPath(system_framework_path);
                    app.addLibraryPath(library_path);
                },
                else => {},
            }
        }
        app.addImport("de", jt_dep.module("de"));
        const sdl_mod = jt_dep.module("sdl");
        app.addImport("sdl", sdl_mod);
        app.addImport("imgui", jt_dep.module("imgui"));

        // add wbemuuid.h for Windows
        if (target.result.os.tag == .windows) {
            const wbemuuid_c = b.addTranslateC(.{
                .root_source_file = b.path("src/c_code/windows_wbemuuid.h"),
                .target = target,
                .optimize = optimize,
            });
            app.addImport("windows_wbemuuid", wbemuuid_c.createModule());
        }

        if (target.result.os.tag == .macos) {
            // const macos_idle_time_mod = b.addTranslateC(.{
            //     .root_source_file = b.path("src/c_code/macos_idle_time.c"),
            //     .target = target,
            //     .optimize = optimize,
            // });
            // app.addImport("macos_idletime", macos_idle_time_mod.createModule());
            const macos_idle_time_mod = b.createModule(.{
                .root_source_file = b.path("src/c_code/macos_idle_time.zig"),
                .target = target,
                .optimize = optimize,
            });
            app.addImport("macos_idletime", macos_idle_time_mod);
            if (!target.query.isNative()) {
                switch (target.result.os.tag) {
                    .macos, .ios => {
                        const system_framework_path = jt_dep.namedLazyPath("system_framework_path");
                        macos_idle_time_mod.addSystemFrameworkPath(system_framework_path);
                    },
                    else => {},
                }
            }
        }

        // add wuffs
        // {
        //     const wuffs_dep = b.dependency("wuffs", .{
        //         .target = target,
        //         .optimize = library_optimize,
        //     });
        //     app.addImport("wuffs", wuffs_dep.module("wuffs"));
        // }

        // NOTE(jae): 2026-11-30
        // Look at installing Tracy for profiling
        //
        // switch (optimize) {
        //     .debug => {
        //         const tracy_dep = b.dependency("tracy", .{
        //             .target = target,
        //             .optimize = optimize,
        //         });
        //         const tracy = tracy_dep.module("tracy");
        //         app.addImport("tracy", tracy);
        //
        //         if (b.lazyImport(@This(), "tracy_options")) |tracy_options_import| {
        //             const tracy_options = tracy_options_import.standard(b, .{
        //                 .target = target,
        //                 .optimize = optimize,
        //             });
        //             app.addImport("tracy_options", tracy_options);
        //         }
        //     },
        //     else => {},
        // }

        // add Wayland module if building on Linux
        if (target.result.os.tag == .linux and !target.result.abi.isAndroid()) {
            // const wayland_sdl_ffi_module_name: [:0]const u8 = "";
            const wayland_ffi_sdl_module_name: [:0]const u8 = "wayland_sdl_ffi";
            const wayland_gen_mod: *std.Build.Module = waylandblk: {
                // NOTE(jae): Disabled until I need to re-generate the existing "wayland-gen.zig" file
                const add_generated_wayland_module = false;
                if (comptime !add_generated_wayland_module) {
                    // NOTE(jae): 2026-01-03
                    // Inlined the generated Zig file as "wayland-gen.zig" but it's cut-down to the exact deps that I need
                    break :waylandblk b.createModule(.{
                        .root_source_file = b.path("src/wayland_custom/wayland-gen-017.zig"),
                        .target = target,
                        .optimize = optimize,
                    });
                } else {
                    // NOTE(jae): 2026-06-30
                    // Cannot link wayland-client on Windows
                    const is_build_os_linux = comptime builtin.os.tag == .linux and !builtin.abi.isAndroid();
                    if (!is_build_os_linux) @panic("NOTE: Cannot build on Windows right now");

                    const wayland_protocols_dep = try b.dependencyLazy("wayland_protocols", .{});
                    const wayland = b.lazyImport(@This(), "wayland") orelse return error.LazyDependencyNeeded;
                    var scanner = wayland.Scanner.create(b, .{
                        .ffi_import = if (wayland_ffi_sdl_module_name.len > 0)
                            wayland_ffi_sdl_module_name
                        else
                            null,
                        .wayland_protocols = wayland_protocols_dep.path(""),
                    });
                    scanner.addCustomProtocol(wayland_protocols_dep.path("staging/ext-idle-notify/ext-idle-notify-v1.xml"));
                    scanner.generate("ext_idle_notifier_v1", 2);
                    scanner.generate("wl_seat", 5);

                    break :waylandblk b.createModule(.{
                        .root_source_file = scanner.result,
                        .target = target,
                        .optimize = optimize,
                    });
                }
            };

            const wayland_ffi_sdl_mod: ?*std.Build.Module = ffiblk: {
                if (wayland_ffi_sdl_module_name.len == 0) {
                    break :ffiblk null;
                }
                break :ffiblk b.createModule(.{
                    .root_source_file = b.path("src/wayland_custom/wayland_ffi_sdl.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "wayland", .module = wayland_gen_mod },
                        .{ .name = "sdl", .module = sdl_mod },
                    },
                });
            };

            const wayland_mod = b.createModule(.{
                .root_source_file = b.path("src/wayland_custom/wayland.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "wayland-gen", .module = wayland_gen_mod },
                    // .{ .name = "wayland-ffi", .module = sdl_mod },
                },
            });
            if (wayland_ffi_sdl_mod) |ffi_mod| {
                wayland_mod.addImport("wayland-ffi", ffi_mod);
                wayland_gen_mod.addImport(wayland_ffi_sdl_module_name, ffi_mod);
            } else {
                // NOTE(jae): 2026-07-05
                // We used to just link in the "wayland-client" directly, but now we load it using sdl.LoadLibrary()
                app.linkSystemLibrary("wayland-client", .{});
            }
            app.addImport("wayland", wayland_mod);
        }

        const maybe_linkage: ?std.builtin.LinkMode = if (target.result.abi.isAndroid())
            .dynamic
        else switch (target.result.os.tag) {
            .emscripten, .freestanding, .psp => .static,
            else => null,
        };

        var exe: *std.Build.Step.Compile = if (maybe_linkage) |linkage|
            // Android:    zig build -Dtarget=x86_64-linux-android && adb install ./zig-out/bin/desk-breaker.apk
            // Emscripten: zig build -Dtarget=wasm32-emscripten -Doptimize=ReleaseFast
            b.addLibrary(.{
                .name = if (target.result.abi.isAndroid()) "main" else exe_name,
                .root_module = app,
                .linkage = linkage,
            })
        else
            // Desktop: zig build
            b.addExecutable(.{
                .name = exe_name,
                .root_module = app,
                .use_llvm = use_llvm_for_debug_symbols,
                .use_lld = use_llvm_for_debug_symbols,
                // NOTE(jae): 2024-07-06
                // Fails to compile on Zig 0.13.0 with single threaded true
                // when compiling C++
                // .single_threaded = true,
            });

        if (!target.result.abi.isAndroid()) {
            const new_stack_size: ?u64 = switch (target.result.os.tag) {
                .macos => 1024 * 1024,
                .windows => 2048 * 1024,
                // NOTE(jae): 2026-07-05: 3 * 1024 would not work, but 4 * 1024 would
                // Did not seem to affect memory usage at all.
                // .linux => 4 * 1024,
                // NOTE(jae): 2026-07-05
                // Old messing around value. No idea when I tried this.
                // .psp => 256 * 1024,
                else => null, // use default for untested OS
            };
            if (new_stack_size) |stack_size| exe.stack_size = stack_size;
        }

        if (target.result.os.tag == .windows) {
            // switch (optimize) {
            //     .Debug => {},
            //     else => if (exe.subsystem == null) {
            //         exe.subsystem = .Windows;
            //     },
            // }
            app.addWin32ResourceFile(.{
                // NOTE(jae): 2025-01-27
                // RC file references "icon.ico" for the EXE icon
                .file = b.path("src/resources/win.rc"),
                // Anything that rc.exe accepts will work here
                // https://learn.microsoft.com/en-us/windows/win32/menurc/using-rc-the-rc-command-line-
                // This sets the default code page to UTF-8
                .flags = &.{"/c65001"},
            });
        }

        if (target.result.abi.isAndroid()) {
            if (!enable_android_build) @panic("must set 'enable_android_build' to true");

            const apk: *android.Apk = android_apk orelse @panic("Android APK should be initialized");
            const android_dep = b.dependency("android", .{
                .target = target,
                .optimize = library_optimize,
            });
            app.addImport("android", android_dep.module("android"));

            apk.addArtifact(exe);
        } else switch (target.result.os.tag) {
            // zig build -Dtarget=wasm32-emscripten
            .emscripten => {
                const em = emscripten.Tools.create(b, .{
                    .version = "3.1.53",
                }) orelse return;

                const run_step = b.step("run", "Run the application in browser");
                const emcc_cmd = em.addRunArtifact(exe, .{
                    .browser = .none,
                    .hostname = "192.168.0.165",
                });
                run_step.dependOn(&emcc_cmd.step);

                const installed_web_html = em.addInstallArtifact(exe);
                b.getInstallStep().dependOn(&installed_web_html.step);
            },
            // zig build -Dtarget=mipsel-psp
            .psp => {
                // if (true)
                //     @panic("TODO(jae): 2026-10-25: Zig 0.17.X broke PSP compilation process. Fix PSP compilation code");
                const psp_dep = b.lazyDependency("psp", .{
                    .target = target,
                    .optimize = optimize,
                }) orelse return;

                app.addImport("psp", psp_dep.module("psp"));

                const psptool = psp.Tools.create(b, .{}) orelse return;
                psptool.buildPBP(exe);
            },
            else => {
                // Add support for ZLS build-on-save
                // https://zigtools.org/zls/guides/build-on-save/
                const exe_check = b.addExecutable(.{
                    .name = app_name,
                    .root_module = app,
                });
                const check = b.step("check", "Check if application compiles");
                check.dependOn(&exe_check.step);

                const run_step = b.step("run", "Run the application");
                const run_cmd = b.addRunArtifact(exe);
                run_step.dependOn(&run_cmd.step);

                if (exe_suffix.len > 0) {
                    switch (target.result.os.tag) {
                        .macos => {
                            var macos_app = b.addTempFiles();
                            const macos_app_name = "DeskBreaker.app";
                            const macos_app_info_plist = "desk-breaker";
                            _ = macos_app.addCopyFile(b.path("macos/Contents/Info.plist"), b.fmt("{s}/Contents/Info.plist", .{macos_app_name}));
                            _ = macos_app.addCopyFile(exe.getEmittedBin(), b.fmt("{s}/Contents/MacOS/{s}", .{ macos_app_name, macos_app_info_plist }));
                            _ = macos_app.addCopyFile(b.path("macos/Contents/Resources/.gitignore"), b.fmt("{s}/Contents/Resources/.gitignore", .{macos_app_name}));

                            const zip_output_file = zipblk: {
                                const zip_cmd = b.addSystemCommand(&.{"zip"});
                                zip_cmd.setCwd(macos_app.getDirectory());
                                zip_cmd.addArg("-r"); // -j = dont include parent directories, -r = everything in folder
                                const output_file = zip_cmd.addOutputFileArg("mac_app_output.app");
                                zip_cmd.addDirectoryArg(macos_app.getDirectory());
                                zip_cmd.addArgs(&.{ "-x", "*.DS_Store" });
                                break :zipblk output_file;
                            };

                            const add_exec_permission = b.addSystemCommand(&.{ "chmod", "+x" });
                            add_exec_permission.addFileArg(zip_output_file);

                            const macos_app_install_dir = b.addInstallFileWithDir(
                                zip_output_file,
                                .{ .custom = "release" },
                                b.fmt("{s}.zip", .{exe.name}),
                            );
                            macos_app_install_dir.step.dependOn(&add_exec_permission.step);
                            b.getInstallStep().dependOn(&macos_app_install_dir.step);
                        },
                        else => {
                            const installed_exe = b.addInstallArtifact(exe, .{
                                .dest_dir = .{ .override = .{ .custom = "release" } },
                            });
                            b.getInstallStep().dependOn(&installed_exe.step);
                        },
                    }
                } else {
                    const installed_exe = b.addInstallArtifact(exe, .{});
                    b.getInstallStep().dependOn(&installed_exe.step);
                }
            },
        }
    }
    if (enable_android_build) {
        if (android_apk) |apk| {
            const installed_apk = apk.addInstallApk();
            b.getInstallStep().dependOn(&installed_apk.step);

            const android_sdk = apk.sdk;
            const run_step = b.step("run", "Install and run the application on an Android device");
            const adb_install = android_sdk.addAdbInstall(installed_apk.source);
            const adb_start = android_sdk.addAdbStart("com.silbinarywolf.deskbreaker/com.silbinarywolf.deskbreaker.DeskBreakerSDLActivity");
            adb_start.step.dependOn(&adb_install.step);
            run_step.dependOn(&adb_start.step);
        }
    }

    const test_step = b.step("test", "Run the test suite");
    const test_cmd = b.addRunArtifact(b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/testsuite.zig"),
            .target = root_target,
            .optimize = optimize,
        }),
    }));
    test_step.dependOn(&test_cmd.step);

    const DeployTarget = struct {
        target_name: []const u8,
        suffix: []const u8,
    };
    const deploy_targets = [_]DeployTarget{
        .{ .target_name = "x86_64-macos", .suffix = "mac-x86_64" },
        .{ .target_name = "aarch64-macos", .suffix = "mac-arm" },
        .{ .target_name = "x86_64-windows", .suffix = "windows" },
        .{ .target_name = "", .suffix = "linux" },
    };
    const all_targets_step = b.step("all-targets", "Build for all targets (must be run on Linux)");
    for (deploy_targets) |deploy_target| {
        const build_cmd = b.addSystemCommand(&.{ b.graph.zig_exe, "build" });
        // if (b.verbose) {
        //     build_cmd.addArg("--verbose");
        // }
        if (deploy_target.target_name.len > 0) {
            build_cmd.addArg(b.fmt("-Dtarget={s}", .{deploy_target.target_name}));
        }
        switch (optimize) {
            .Debug => {},
            else => build_cmd.addArg(b.fmt("-Doptimize={s}", .{@tagName(optimize)})),
        }
        if (deploy_target.suffix.len > 0) {
            build_cmd.addArg(b.fmt("-DbinSuffix={s}", .{deploy_target.suffix}));
        }
        all_targets_step.dependOn(&build_cmd.step);
    }
}

const Platform = enum {
    none,
    psp,
};
