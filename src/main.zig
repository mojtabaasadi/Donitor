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
const MAX_APPS = 12;
const MAX_SESSIONS = 60;
const WEEK_MS: i64 = 7 * 24 * 60 * 60 * 1000;
const MAX_BAR_HEIGHT: f32 = 110;
const weekday_names = [7][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };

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
    select_app: i64,
    pub const view_unbound = .{"getapp"};
};

pub const AppRow = struct {
    id: i64 = 0,
    selected: bool = false,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,
    path_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    path_len: usize = 0,
    total_buf: [24]u8 = undefined,
    total_len: usize = 0,

    pub fn name(self: *const AppRow) []const u8 { return self.name_buf[0..self.name_len]; }
    pub fn path(self: *const AppRow) []const u8 { return self.path_buf[0..self.path_len]; }
    pub fn total(self: *const AppRow) []const u8 { return self.total_buf[0..self.total_len]; }
};

pub const SessionRow = struct {
    start_buf: [16]u8 = undefined,
    start_len: usize = 0,
    duration_buf: [16]u8 = undefined,
    duration_len: usize = 0,

    pub fn start(self: *const SessionRow) []const u8 { return self.start_buf[0..self.start_len]; }
    pub fn duration(self: *const SessionRow) []const u8 { return self.duration_buf[0..self.duration_len]; }
};

pub const DayBar = struct {
    day_buf: [4]u8 = undefined,
    day_len: usize = 0,
    total_buf: [16]u8 = undefined,
    total_len: usize = 0,
    bar_height: f32 = 4,   // renamed from `height`
    label_buf: [16]u8 = undefined,
    label_len: usize = 0,

    pub fn day(self: *const DayBar) []const u8 { return self.day_buf[0..self.day_len]; }
    pub fn total(self: *const DayBar) []const u8 { return self.total_buf[0..self.total_len]; }
    pub fn label(self: *const DayBar) []const u8 { return self.label_buf[0..self.label_len]; }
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
    
    apps: [MAX_APPS]AppRow = undefined,
    apps_len: usize = 0,
    has_selection: bool = false,
    selected_path_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    selected_path_len: usize = 0,

    sessions: [MAX_SESSIONS]SessionRow = undefined,
    sessions_len: usize = 0,

    bars: [7]DayBar = undefined,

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

    

    pub fn appRows(model: *const Model) []const AppRow { return model.apps[0..model.apps_len]; }
    pub fn sessionRows(model: *const Model) []const SessionRow { return model.sessions[0..model.sessions_len]; }
    pub fn dayBars(model: *const Model) []const DayBar { return &model.bars; }
    pub fn appCount(model: *const Model) usize { return model.apps_len; }
    pub fn sessionCount(model: *const Model) usize { return model.sessions_len; }

    fn selectedPath(model: *const Model) []const u8 { return model.selected_path_buf[0..model.selected_path_len]; }
    fn setSelectedPath(model: *Model, path: []const u8) void {
        const len = @min(path.len, model.selected_path_buf.len);
        @memcpy(model.selected_path_buf[0..len], path[0..len]);
        model.selected_path_len = len;
        model.has_selection = true;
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

fn formatDuration(buf: []u8, ms: i64) []const u8 {
    const total_min = @max(@divFloor(ms, 60000), 0);
    const h = @divFloor(total_min, 60);
    const m = @mod(total_min, 60);
    if (h > 0) return std.fmt.bufPrint(buf, "{d}h {d}m", .{ h, m }) catch "-";
    return std.fmt.bufPrint(buf, "{d}m", .{m}) catch "-";
}

fn weekdayIndex(ms: i64) usize {
    const day = @divFloor(ms, 86_400_000);
    return @intCast(@mod(day + 3, 7)); // epoch day 0 (1970-01-01) was a Thursday
}

fn formatClock(buf: []u8, ms: i64) []const u8 {
    const secs_of_day = @mod(@divFloor(ms, 1000), 86_400);
    const wd = weekdayIndex(ms);
    const hh = @divFloor(secs_of_day, 3600);
    const mm = @divFloor(@mod(secs_of_day, 3600), 60);
    return std.fmt.bufPrint(buf, "{s} {d:0>2}:{d:0>2}", .{ weekday_names[wd], hh, mm }) catch "--:--";
}

fn refreshAppList(model: *Model, now_ms: i64) void {
    const store = if (model.store) |*s| s else return;
    var totals: [MAX_APPS]store_mod.AppTotal = undefined;
    const n = store.weeklyAppTotals(now_ms - WEEK_MS, &totals) catch |err| {
        std.debug.print("weeklyAppTotals failed: {s}\n", .{@errorName(err)});
        return;
    };

    model.apps_len = n;
    var keep_selection = false;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var row: AppRow = .{ .id = @intCast(i) };
        row.name_len = @min(totals[i].name().len, row.name_buf.len);
        @memcpy(row.name_buf[0..row.name_len], totals[i].name()[0..row.name_len]);
        row.path_len = @min(totals[i].path().len, row.path_buf.len);
        @memcpy(row.path_buf[0..row.path_len], totals[i].path()[0..row.path_len]);
        row.total_len = formatDuration(&row.total_buf, totals[i].total_ms).len;
        row.selected = model.has_selection and std.mem.eql(u8, row.path_buf[0..row.path_len], model.selectedPath());
        if (row.selected) keep_selection = true;
        model.apps[i] = row;
    }

    // Default to the top app if nothing is selected yet (or the old pick fell out of the list).
    if (!keep_selection and n > 0) {
        model.apps[0].selected = true;
        model.setSelectedPath(model.apps[0].path());
    }

    refreshSessionsAndBars(model, now_ms);
}

fn refreshSessionsAndBars(model: *Model, now_ms: i64) void {
    var idx: usize = 0;
    if (!model.has_selection or model.store == null) {
        model.sessions_len = 0;
        while (idx < 7) : (idx += 1) {
            model.bars[idx].day_len = weekday_names[idx].len;
            @memcpy(model.bars[idx].day_buf[0..model.bars[idx].day_len], weekday_names[idx]);
            model.bars[idx].total_len = 0;
            model.bars[idx].bar_height = 4;
            model.bars[idx].label_len = model.bars[idx].day_len;
            @memcpy(model.bars[idx].label_buf[0..model.bars[idx].label_len], weekday_names[idx]);
        }
        return;
    }
    const store = &model.store.?;

    var infos: [MAX_SESSIONS]store_mod.SessionInfo = undefined;
    const since_ms = now_ms - WEEK_MS;
    const n = store.sessionsForApp(model.selectedPath(), since_ms, &infos) catch |err| {
        std.debug.print("sessionsForApp failed: {s}\n", .{@errorName(err)});
        return;
    };

    model.sessions_len = n;
    var day_totals = [_]i64{0} ** 7;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var row: SessionRow = .{};
        row.start_len = formatClock(&row.start_buf, infos[i].started_at_ms).len;
        row.duration_len = formatDuration(&row.duration_buf, infos[i].duration_ms).len;
        model.sessions[i] = row;
        day_totals[weekdayIndex(infos[i].started_at_ms)] += infos[i].duration_ms;
    }

    var max_total: i64 = 0;
    for (day_totals) |v| {
        if (v > max_total) max_total = v;
    }

    idx = 0;
    while (idx < 7) : (idx += 1) {
        var bar: DayBar = .{};
        bar.day_len = weekday_names[idx].len;
        @memcpy(bar.day_buf[0..bar.day_len], weekday_names[idx]);
        bar.total_len = formatDuration(&bar.total_buf, day_totals[idx]).len;
        bar.bar_height = if (max_total > 0)
            @max(4.0, (@as(f32, @floatFromInt(day_totals[idx])) / @as(f32, @floatFromInt(max_total))) * MAX_BAR_HEIGHT)
        else
            4;
        const lbl = std.fmt.bufPrint(&bar.label_buf, "{s} total {s}", .{ bar.day(), bar.total() }) catch bar.day();
        bar.label_len = lbl.len;
        model.bars[idx] = bar;
    }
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
            if (std.mem.eql(u8, result, "failed") or std.mem.eql(u8, result, "error")) {
                model.focused_app_len = 0;
                std.debug.print("Focused app: unavailable\n", .{});
                return;
            }

            model.focused_app_len = result.len;
            const now_ms = nowMillisEpoch();
            recordFocusedApp(model, result, now_ms);
            refreshAppList(model, now_ms);
            std.debug.print("Focused app: {s}\n", .{model.focusedApp()});
        },
        .select_app => |id| {
            if (id >= 0 and @as(usize, @intCast(id)) < model.apps_len) {
                const idx: usize = @intCast(id);
                model.setSelectedPath(model.apps[idx].path());
                for (model.apps[0..model.apps_len], 0..) |*row, i| {
                    row.selected = (i == idx);
                }
                refreshSessionsAndBars(model, nowMillisEpoch());
            }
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
    var model: Model = .{};
    var idx: usize = 0;
    while (idx < 7) : (idx += 1) {
        model.bars[idx].day_len = weekday_names[idx].len;
        @memcpy(model.bars[idx].day_buf[0..model.bars[idx].day_len], weekday_names[idx]);
        model.bars[idx].total_len = 0;
        model.bars[idx].bar_height = 4;
        model.bars[idx].label_len = model.bars[idx].day_len;
        @memcpy(model.bars[idx].label_buf[0..model.bars[idx].label_len], weekday_names[idx]);
    }
    return model;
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
                refreshAppList(&app_state.model, nowMillisEpoch());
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
