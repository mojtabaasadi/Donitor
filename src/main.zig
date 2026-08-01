//! A minimal native-rendered Native SDK app: the view lives in
//! `app.native` (embedded into the binary, and watched for hot reload in
//! dev); this file is the logic: `Model`, `Msg`, and `update`.

const std = @import("std");
const runner = @import("runner");
const native_sdk = @import("native_sdk");
const focused_app = @import("focused.zig");
const store_mod = @import("store.zig");

pub const panic = std.debug.FullPanic(native_sdk.debug.capturePanic);

const canvas = native_sdk.canvas;
const geometry = native_sdk.geometry;

const canvas_label = "main-canvas";
const window_width: f32 = 480;
const window_height: f32 = 320;

const app_permissions = [_][]const u8{ native_sdk.security.permission_command, native_sdk.security.permission_view };
const shell_views = [_]native_sdk.ShellView{
    .{ .label = canvas_label, .kind = .gpu_surface, .fill = true, .role = "Counter canvas", .accessibility_label = "Counter", .gpu_backend = .metal, .gpu_pixel_format = .bgra8_unorm, .gpu_present_mode = .timer, .gpu_alpha_mode = .@"opaque", .gpu_color_space = .srgb, .gpu_vsync = true },
};
const shell_windows = [_]native_sdk.ShellWindow{.{
    .label = "main",
    .title = "Donitor",
    .width = window_width,
    .height = window_height,
    .restore_state = false,
    .views = &shell_views,
}};
const shell_scene: native_sdk.ShellConfig = .{ .windows = &shell_windows };

// ------------------------------------------------------------------ model

const FOCUSED_APP_BUFFER_SIZE = 512;
const poll_interval_ms: u64 = 10_000;

pub const Msg = union(enum) {
    increment,
    decrement,
    reset,
    getapp: native_sdk.EffectTimer,
    pub const view_unbound = .{"getapp"};
};

pub const Model = struct {
    count: i64 = 0,
    focused_app_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    focused_app_len: usize = 0,

    store: ?store_mod.Store = null,
    /// Active session row id in SQLite, if any.
    session_id: ?i64 = null,
    session_path_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    session_path_len: usize = 0,
    /// Wall-clock ms of the last successful poll (for duration deltas).
    last_tick_ms: i64 = 0,

    pub fn focusedApp(model: *const Model) []const u8 {
        return model.focused_app_buf[0..model.focused_app_len];
    }

    fn sessionPath(model: *const Model) []const u8 {
        return model.session_path_buf[0..model.session_path_len];
    }

    fn setSessionPath(model: *Model, path: []const u8) void {
        const len = @min(path.len, model.session_path_buf.len);
        @memcpy(model.session_path_buf[0..len], path[0..len]);
        model.session_path_len = len;
    }
};

const CounterApp = native_sdk.UiApp(Model, Msg);
const Effects = CounterApp.Effects;
const getapp_timer_key: u64 = 1;

const windows = std.os.windows;
extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *windows.FILETIME) callconv(.winapi) void;

fn nowMillisEpoch() i64 {
    var ft: windows.FILETIME = undefined;
    GetSystemTimeAsFileTime(&ft);
    const ticks: u64 = (@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime);
    // 100ns intervals between 1601-01-01 (FILETIME epoch) and 1970-01-01 (Unix epoch)
    const epoch_diff_100ns: u64 = 116444736000000000;
    const unix_100ns = ticks - epoch_diff_100ns;
    return @intCast(unix_100ns / 10_000);
}

fn recordFocusedApp(model: *Model, app_path: []const u8, now_ms: i64) void {
    const store = if (model.store) |*s| s else return;

    // Credit elapsed time to the session that was active since the last tick.
    if (model.session_id) |sid| {
        if (model.last_tick_ms > 0) {
            const elapsed = now_ms - model.last_tick_ms;
            if (elapsed > 0) {
                store.addDuration(sid, elapsed, now_ms) catch |err| {
                    std.debug.print("store addDuration failed: {s}\n", .{@errorName(err)});
                };
            }
        }
    }

    const same_app = model.session_id != null and std.mem.eql(u8, model.sessionPath(), app_path);
    if (!same_app) {
        const name = store_mod.appNameFromPath(app_path);
        const sid = store.startSession(app_path, name, now_ms) catch |err| {
            std.debug.print("store startSession failed: {s}\n", .{@errorName(err)});
            return;
        };
        model.session_id = sid;
        model.setSessionPath(app_path);
        std.debug.print("session {d} started: {s}\n", .{ sid, name });
    }

    model.last_tick_ms = now_ms;
}

pub fn update(model: *Model, msg: Msg) void {
    switch (msg) {
        .increment => model.count += 1,
        .decrement => model.count -= 1,
        .reset => model.count = 0,
        .getapp => |timer| {
            if (timer.outcome != .fired) return;

            const result = focused_app.getFocusedAppName(&model.focused_app_buf) catch {
                model.focused_app_len = 0;
                return;
            };
            // On failure the helper returns string literals, not buffer slices.
            if (std.mem.eql(u8, result, "failed") or std.mem.eql(u8, result, "error")) {
                model.focused_app_len = 0;
                std.debug.print("Focused app: unavailable\n", .{});
                return;
            }

            model.focused_app_len = result.len;
            const now_ms = nowMillisEpoch();
            recordFocusedApp(model, result, now_ms);
            std.debug.print("Focused app: {s}\n", .{model.focusedApp()});
        },
    }
}

pub fn init_fx(model: *Model, fx: *Effects) void {
    _ = model;
    fx.startTimer(.{
        .key = getapp_timer_key,
        .interval_ms = poll_interval_ms,
        .mode = .repeating,
        .on_fire = Effects.timerMsg(.getapp),
    });
}

// ------------------------------------------------------------------- view

pub const AppUi = canvas.Ui(Msg);
pub const app_markup = @embedFile("app.native");

// -------------------------------------------------------------------- app

pub fn initialModel() Model {
    return .{};
}

pub fn main(init: std.process.Init) !void {
    // The app struct (and any real Model) is multi-MB: `create`
    // heap-allocates and constructs everything in place, so neither
    // ever rides the stack. Mutate `app_state.model` through the
    // pointer before running if boot state is not the default.
    const app_state = try CounterApp.create(std.heap.page_allocator, .{
        .name = "donitor",
        .scene = shell_scene,
        .canvas_label = canvas_label,
        .init_fx = init_fx,
        .update = update,
        .markup = .{ .source = app_markup, .watch_path = "src/app.native", .io = init.io },
    });
    defer app_state.destroy();
    app_state.model = initialModel();

    // Open SQLite after the model is in place (create/init_fx may run first).
    var db_path_buf: [512]u8 = undefined;
    if (store_mod.defaultDbPath(&db_path_buf)) |db_path| {
        app_state.model.store = store_mod.Store.open(std.heap.page_allocator, db_path) catch |err| blk: {
            std.debug.print("sqlite open failed ({s}): {s}\n", .{ db_path, @errorName(err) });
            break :blk null;
        };
        if (app_state.model.store != null) {
            std.debug.print("tracking sessions in {s}\n", .{db_path});
        }
    } else |err| {
        std.debug.print("db path failed: {s}\n", .{@errorName(err)});
    }
    defer {
        if (app_state.model.store) |*s| {
            s.close(std.heap.page_allocator);
            app_state.model.store = null;
        }
    }

    // First sample immediately so a session exists before the 10s tick.
    {
        if (focused_app.getFocusedAppName(&app_state.model.focused_app_buf)) |path| {
            if (!std.mem.eql(u8, path, "failed") and !std.mem.eql(u8, path, "error")) {
                app_state.model.focused_app_len = path.len;
                recordFocusedApp(&app_state.model, path, nowMillisEpoch());
            }
        } else |_| {}
    }

    try runner.runWithOptions(app_state.app(), .{
        .app_name = "donitor",
        .window_title = "Donitor",
        .bundle_id = "dev.native_sdk.donitor",
        .icon_path = "assets/icon.png",
        .default_frame = geometry.RectF.init(0, 0, window_width, window_height),
        .restore_state = false,
        .js_window_api = false,
        .security = .{
            .permissions = &app_permissions,
            .navigation = .{ .allowed_origins = &.{ "zero://inline", "zero://app" } },
        },
    }, init);
}

test {
    _ = @import("tests.zig");
    _ = @import("store.zig");
}
