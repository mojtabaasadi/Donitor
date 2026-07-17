//! A minimal native-rendered Native SDK app: the view lives in
//! `app.native` (embedded into the binary, and watched for hot reload in
//! dev); this file is the logic: `Model`, `Msg`, and `update`.

const std = @import("std");
const builtin = @import("builtin");
const runner = @import("runner");
const native_sdk = @import("native_sdk");

pub const panic = std.debug.FullPanic(native_sdk.debug.capturePanic);

const canvas = native_sdk.canvas;
const geometry = native_sdk.geometry;

const canvas_label = "main-canvas";
const window_width: f32 = 480;
const window_height: f32 = 320;

const poll_spawn_key: u64 = 1;
const poll_timer_key: u64 = 2;
const poll_interval_ms: u64 = 500;

const win_foreground_script =
    \\$a=Add-Type -MemberDefinition '[DllImport("user32.dll")]public static extern IntPtr GetForegroundWindow();[DllImport("user32.dll")]public static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);' -Name U -PassThru;$h=$a::GetForegroundWindow();$p=0;[void]$a::GetWindowThreadProcessId($h,[ref]$p);if($p){(Get-Process -Id $p -EA 0).ProcessName}else{'Unknown'}
;

const linux_foreground_script =
    \\pid=$(xdotool getwindowfocus getwindowpid 2>/dev/null); if [ -n "$pid" ]; then ps -p "$pid" -o comm= 2>/dev/null || echo Unknown; else echo Unknown; fi
;

fn foregroundArgv() []const []const u8 {
    return switch (builtin.os.tag) {
        .windows => &.{ "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", win_foreground_script },
        .macos => &.{ "osascript", "-e", "tell application \"System Events\" to get name of first application process whose frontmost is true" },
        else => &.{ "sh", "-c", linux_foreground_script },
    };
}

const app_permissions = [_][]const u8{ native_sdk.security.permission_command, native_sdk.security.permission_view };
const shell_views = [_]native_sdk.ShellView{
    .{ .label = canvas_label, .kind = .gpu_surface, .fill = true, .role = "Focused app monitor", .accessibility_label = "Focused app", .gpu_backend = .metal, .gpu_pixel_format = .bgra8_unorm, .gpu_present_mode = .timer, .gpu_alpha_mode = .@"opaque", .gpu_color_space = .srgb, .gpu_vsync = true },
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

fn initBuf(comptime text: []const u8) [128]u8 {
    var buf: [128]u8 = undefined;
    @memcpy(buf[0..text.len], text);
    return buf;
}

pub const Msg = union(enum) {
    tick: native_sdk.EffectTimer,
    focused_updated: native_sdk.EffectExit,
};

pub const Model = struct {
    focused_app_buf: [128]u8 = initBuf("Loading..."),
    focused_app_len: usize = "Loading...".len,
    polling: bool = false,

    pub fn focused_app(self: *const Model) []const u8 {
        return self.focused_app_buf[0..self.focused_app_len];
    }

    fn setFocusedApp(self: *Model, name: []const u8) void {
        const trimmed = std.mem.trim(u8, name, " \t\r\n");
        const source = if (trimmed.len > 0) trimmed else "Unknown";
        const len = @min(source.len, self.focused_app_buf.len);
        @memcpy(self.focused_app_buf[0..len], source[0..len]);
        self.focused_app_len = len;
    }
};

const MonitorApp = native_sdk.UiApp(Model, Msg);
const MonitorEffects = MonitorApp.Effects;

fn pollFocusedApp(model: *Model, fx: *MonitorEffects) void {
    if (model.polling) return;
    model.polling = true;
    fx.spawn(.{
        .key = poll_spawn_key,
        .argv = foregroundArgv(),
        .output = .collect,
        .on_exit = MonitorEffects.exitMsg(.focused_updated),
    });
}

pub fn update(model: *Model, msg: Msg, fx: *MonitorEffects) void {
    switch (msg) {
        .tick => |timer| {
            if (timer.outcome == .fired) pollFocusedApp(model, fx);
        },
        .focused_updated => |exit| {
            model.polling = false;
            if (exit.reason == .exited and exit.code == 0) {
                model.setFocusedApp(exit.output);
            } else if (model.focused_app_len == 0) {
                model.setFocusedApp("Unknown");
            }
        },
    }
}

fn initFx(model: *Model, fx: *MonitorEffects) void {
    fx.startTimer(.{
        .key = poll_timer_key,
        .interval_ms = poll_interval_ms,
        .mode = .repeating,
        .on_fire = MonitorEffects.timerMsg(.tick),
    });
    pollFocusedApp(model, fx);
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
    const app_state = try MonitorApp.create(std.heap.page_allocator, .{
        .name = "donitor",
        .scene = shell_scene,
        .canvas_label = canvas_label,
        .update_fx = update,
        .init_fx = initFx,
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