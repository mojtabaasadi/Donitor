//! A minimal native-rendered Native SDK app: the view lives in
//! `app.native` (embedded into the binary, and watched for hot reload in
//! dev); this file is the logic: `Model`, `Msg`, and `update`.

const std = @import("std");
const runner = @import("runner");
const native_sdk = @import("native_sdk");
const focused_app = @import("focused.zig");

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

    pub fn focusedApp(model: *const Model) []const u8 {
        return model.focused_app_buf[0..model.focused_app_len];
    }
};

const CounterApp = native_sdk.UiApp(Model, Msg);
const Effects = CounterApp.Effects;
const getapp_timer_key: u64 = 1;

pub fn update(model: *Model, msg: Msg) void {
    switch (msg) {
        .increment => model.count += 1,
        .decrement => model.count -= 1,
        .reset => model.count = 0,
        .getapp => |timer| {
            if (timer.outcome != .fired) return;
            const result = focused_app.getFocusedAppName(&model.focused_app_buf) catch "error";
            model.focused_app_len = result.len;
            
            // Optional: log the result
            std.debug.print("Focused app: {s}\n", .{model.focusedApp()});
        },
    }
}

pub fn init_fx(model: *Model, fx: *Effects) void {
    _ = model;
    fx.startTimer(.{
        .key = getapp_timer_key,
        .interval_ms = 500,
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
}