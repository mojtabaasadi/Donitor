//! A minimal native-rendered Native SDK app: the view lives in
//! `app.native` (embedded into the binary, and watched for hot reload in
//! dev); this file is the logic: `Model`, `Msg`, and `update`.

const std = @import("std");
const runner = @import("runner");
const native_sdk = @import("native_sdk");
const focused_app = @import("focused.zig");
const store_mod = @import("store.zig");
const tray = @import("tray.zig");
const browser_receiver = @import("browser_receiver.zig");

pub const panic = std.debug.FullPanic(native_sdk.debug.capturePanic);

const canvas = native_sdk.canvas;
const geometry = native_sdk.geometry;

const canvas_label = "main-canvas";
const window_width: f32 = 920;
const window_height: f32 = 500;
const MAX_APPS = 12;
const MAX_SESSIONS = 60;
const visit_page_size = 20;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;
const WEEK_MS: i64 = 7 * DAY_MS;
const MAX_BAR_HEIGHT: f32 = 110;
const weekday_names = [7][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };

const app_permissions = [_][]const u8{ native_sdk.security.permission_command, native_sdk.security.permission_view };
const shell_views = [_]native_sdk.ShellView{
    .{ .label = canvas_label, .kind = .gpu_surface, .fill = true, .role = "Activity dashboard", .accessibility_label = "Donitor activity dashboard", .gpu_backend = .software, .gpu_pixel_format = .bgra8_unorm, .gpu_present_mode = .timer, .gpu_alpha_mode = .@"opaque", .gpu_color_space = .srgb, .gpu_vsync = true },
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
const idle_check_ms: u64 = 1_000;
const idle_limit_ms: u32 = 5 * 60 * 1_000;
const max_checkpoint_gap_ms: u64 = 5_000;

pub const Msg = union(enum) {
    minimize_to_tray,
    checkpoint: native_sdk.EffectTimer,
    browser_poll: native_sdk.EffectTimer,
    select_app: i64,
    toggle_session: i64,
    open_visit: i64,
    previous_visits,
    next_visits,
    pub const view_unbound = .{ "checkpoint", "browser_poll" };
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
    id: i64 = 0,
    has_browser_visits: bool = false,
    expanded: bool = false,
    start_buf: [16]u8 = undefined,
    start_len: usize = 0,
    duration_buf: [16]u8 = undefined,
    duration_len: usize = 0,

    pub fn start(self: *const SessionRow) []const u8 { return self.start_buf[0..self.start_len]; }
    pub fn duration(self: *const SessionRow) []const u8 { return self.duration_buf[0..self.duration_len]; }
    pub fn disclosure(self: *const SessionRow) []const u8 {
        return if (self.expanded) "Hide links" else "Show links";
    }
};

pub const VisitRow = struct {
    id: i64,
    url: []const u8,
    duration_buf: [24]u8 = undefined,
    duration_len: usize = 0,

    pub fn duration(self: *const VisitRow) []const u8 {
        return self.duration_buf[0..self.duration_len];
    }
};

pub const DayBar = struct {
    day_buf: [4]u8 = undefined,
    day_len: usize = 0,
    total_buf: [16]u8 = undefined,
    total_len: usize = 0,
    bar_height: f32 = 4,   // renamed from `height`
    label_buf: [32]u8 = undefined,
    label_len: usize = 0,

    pub fn day(self: *const DayBar) []const u8 { return self.day_buf[0..self.day_len]; }
    pub fn total(self: *const DayBar) []const u8 { return self.total_buf[0..self.total_len]; }
    pub fn label(self: *const DayBar) []const u8 { return self.label_buf[0..self.label_len]; }
};

pub const Model = struct {
    focused_app_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    focused_app_len: usize = 0,

    store: ?store_mod.Store = null,
    receiver: ?browser_receiver.Receiver = null,
    browser_port_text: [5]u8 = undefined,
    browser_port_len: usize = 0,
    /// Active session row id in SQLite, if any.
    session_id: ?i64 = null,
    session_path_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    session_path_len: usize = 0,
    last_tick_ms: i64 = 0,
    last_checkpoint: ?u64 = null,
    last_refresh_ms: i64 = 0,
    refresh_pending: bool = false,
    storage_write_failed: bool = false,
    idle: bool = false,
    
    apps: [MAX_APPS]AppRow = undefined,
    apps_len: usize = 0,
    has_selection: bool = false,
    selected_path_buf: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined,
    selected_path_len: usize = 0,

    sessions: [MAX_SESSIONS]SessionRow = undefined,
    expanded_session: ?i64 = null,
    visit_offset: usize = 0,
    visits: [visit_page_size + 1]store_mod.BrowserVisit = undefined,
    visit_rows: [visit_page_size]VisitRow = undefined,
    visit_count: usize = 0,
    has_more_visits: bool = false,
    sessions_len: usize = 0,

    bars: [7]DayBar = undefined,

    pub fn focusedApp(model: *const Model) []const u8 {
        if (model.focused_app_len == 0) return "None";
        return store_mod.appNameFromPath(model.focused_app_buf[0..model.focused_app_len]);
    }

    pub fn selectedApp(model: *const Model) []const u8 {
        return store_mod.appNameFromPath(model.selectedPath());
    }

    pub fn trackingStatus(model: *const Model) []const u8 {
        if (model.store == null) return "Storage unavailable";
        if (model.storage_write_failed) return "Could not save sessions";
        if (model.idle) return "Idle";
        if (model.session_id == null) return "Waiting for a foreground app";
        return "Saving sessions";
    }

    pub fn browserPort(model: *const Model) []const u8 {
        return if (model.browser_port_len == 0) "Unavailable" else model.browser_port_text[0..model.browser_port_len];
    }

    pub fn browserToken(model: *const Model) []const u8 {
        return if (model.receiver) |*receiver| &receiver.token else "Unavailable";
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
    pub fn visitRows(model: *const Model) []const VisitRow { return model.visit_rows[0..model.visit_count]; }
    pub fn hasPreviousVisits(model: *const Model) bool { return model.visit_offset > 0; }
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

const TrackerApp = native_sdk.UiApp(Model, Msg);
const Effects = TrackerApp.Effects;
var foreground_model: ?*Model = null;
var processing_foreground_event = false;

const windows = std.os.windows;
const SystemTime = extern struct {
    year: u16,
    month: u16,
    weekday: u16,
    day: u16,
    hour: u16,
    minute: u16,
    second: u16,
    millisecond: u16,
};
const epoch_diff_100ns: u64 = 116444736000000000;
extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *windows.FILETIME) callconv(.winapi) void;
extern "kernel32" fn FileTimeToSystemTime(*const windows.FILETIME, *SystemTime) callconv(.winapi) windows.BOOL;
extern "kernel32" fn SystemTimeToFileTime(*const SystemTime, *windows.FILETIME) callconv(.winapi) windows.BOOL;
extern "kernel32" fn SystemTimeToTzSpecificLocalTimeEx(?*const anyopaque, *const SystemTime, *SystemTime) callconv(.winapi) windows.BOOL;

fn nowMillisEpoch() i64 {
    var ft: windows.FILETIME = undefined;
    GetSystemTimeAsFileTime(&ft);
    return fileTimeMillis(ft);
}

fn fileTimeMillis(ft: windows.FILETIME) i64 {
    const ticks: u64 = (@as(u64, ft.dwHighDateTime) << 32) | @as(u64, ft.dwLowDateTime);
    return @as(i64, @intCast(ticks / 10_000)) - @as(i64, @intCast(epoch_diff_100ns / 10_000));
}

fn localWallMillis(ms: i64) i64 {
    const ticks: u64 = @intCast(ms * 10_000 + @as(i64, @intCast(epoch_diff_100ns)));
    var file_time: windows.FILETIME = .{ .dwHighDateTime = @intCast(ticks >> 32), .dwLowDateTime = @truncate(ticks) };
    var utc: SystemTime = undefined;
    var local: SystemTime = undefined;
    if (FileTimeToSystemTime(&file_time, &utc) == .FALSE or
        SystemTimeToTzSpecificLocalTimeEx(null, &utc, &local) == .FALSE or
        SystemTimeToFileTime(&local, &file_time) == .FALSE) return ms;
    return fileTimeMillis(file_time);
}

fn localDayEnd(start: i64, end: i64, local_day: i64) i64 {
    // Search UTC instants for the first instant of the next local date. The
    // elapsed length of the local day can vary across DST transitions.
    var low = start + 1;
    var high = @min(end, start + 2 * DAY_MS);
    while (low < high) {
        const mid = low + @divFloor(high - low, 2);
        if (@divFloor(localWallMillis(mid), DAY_MS) == local_day) {
            low = mid + 1;
        } else {
            high = mid;
        }
    }
    return low;
}

const ForegroundSource = union(enum) {
    checkpoint,
    changed: ?windows.HWND,
};

fn elapsedToCredit(previous_wall: i64, wall: i64, monotonic_elapsed: u64, idle_ms: u32) i64 {
    const elapsed = wall - previous_wall;
    if (monotonic_elapsed > max_checkpoint_gap_ms or elapsed <= 0 or
        @abs(elapsed - @as(i64, @intCast(monotonic_elapsed))) > 500) return 0;
    return @max(0, elapsed - @as(i64, idle_ms -| idle_limit_ms));
}

fn trackForeground(model: *Model, source: ForegroundSource) void {
    const tick = focused_app.tickMillis();
    const now_ms = nowMillisEpoch();
    const idle_ms = focused_app.idleMillis();
    const previous_wall = model.last_tick_ms;
    const previous_tick = model.last_checkpoint;
    model.last_tick_ms = now_ms;
    model.last_checkpoint = tick;

    if (model.session_id) |sid| {
        if (previous_tick != null and idle_ms != null) {
            const elapsed = elapsedToCredit(previous_wall, now_ms, tick - previous_tick.?, idle_ms.?);
            if (elapsed > 0) {
                model.store.?.addDuration(sid, elapsed, previous_wall + elapsed) catch |err| {
                    std.log.err("Could not save focused time: {s}", .{@errorName(err)});
                    model.storage_write_failed = true;
                    model.session_id = null;
                };
            } else if (now_ms != previous_wall or tick != previous_tick.?) {
                model.session_id = null;
            }
        }
    }

    model.idle = if (idle_ms) |ms| ms >= idle_limit_ms else false;
    if (idle_ms == null or model.idle) {
        model.session_id = null;
        model.focused_app_len = 0;
        return;
    }
    if (source == .checkpoint and model.session_id != null) return;

    const path = (switch (source) {
        .changed => |window| focused_app.windowPath(window, &model.focused_app_buf),
        .checkpoint => focused_app.foregroundPath(&model.focused_app_buf),
    }) catch {
        model.session_id = null;
        model.focused_app_len = 0;
        return;
    };
    model.focused_app_len = path.len;
    if (model.session_id != null and std.mem.eql(u8, model.sessionPath(), path)) return;

    model.session_id = null;
    if (model.store) |*store| {
        const name = store_mod.appNameFromPath(path);
        model.session_id = store.startSession(path, name, now_ms) catch |err| {
            std.log.err("Could not start a focus session: {s}", .{@errorName(err)});
            model.storage_write_failed = true;
            return;
        };
        model.storage_write_failed = false;
        model.refresh_pending = true;
        model.setSessionPath(path);
    }
}

fn foregroundChanged(_: focused_app.EventHook, _: windows.DWORD, hwnd: ?windows.HWND, _: i32, _: i32, _: windows.DWORD, _: windows.DWORD) callconv(.winapi) void {
    // Out-of-context WinEvents run on the thread that installed the hook.
    const model = foreground_model orelse return;
    if (processing_foreground_event) return;
    processing_foreground_event = true;
    defer processing_foreground_event = false;
    trackForeground(model, .{ .changed = hwnd });
    pollBrowserReceiver(model);
}

fn pollBrowserReceiver(model: *Model) void {
    const receiver = if (model.receiver) |*value| value else return;
    if (model.session_id == null or model.idle) {
        receiver.pause();
        return;
    }
    receiver.pump(model.sessionPath(), model, saveBrowserEvent);
}

fn saveBrowserEvent(model: *Model, url: []const u8) bool {
    const session_id = model.session_id orelse return false;
    const idle = focused_app.idleMillis() orelse return false;
    if (idle >= idle_limit_ms) return false;
    var path: [FOCUSED_APP_BUFFER_SIZE]u8 = undefined;
    const foreground = focused_app.foregroundPath(&path) catch return false;
    if (!std.ascii.eqlIgnoreCase(foreground, model.sessionPath())) return false;
    const store = if (model.store) |*value| value else return false;
    store.recordBrowserEvent(session_id, nowMillisEpoch(), url) catch |err| {
        std.log.err("Could not save browser event: {s}", .{@errorName(err)});
        return false;
    };
    return true;
}

test "elapsed time stops at the idle boundary and ignores long or discontinuous gaps" {
    try std.testing.expectEqual(@as(i64, 1000), elapsedToCredit(10_000, 11_000, 1000, 0));
    try std.testing.expectEqual(@as(i64, 750), elapsedToCredit(10_000, 11_000, 1000, idle_limit_ms + 250));
    try std.testing.expectEqual(@as(i64, 0), elapsedToCredit(10_000, 70_000, 60000, 0));
    try std.testing.expectEqual(@as(i64, 0), elapsedToCredit(10_000, 70_000, 1000, 0));
}
fn formatDuration(buf: []u8, ms: i64) []const u8 {
    const total_min = @max(@divFloor(ms, 60000), 0);
    if (total_min == 0) return std.fmt.bufPrint(buf, "{d}s", .{@max(@divFloor(ms, 1000), 0)}) catch "-";
    const h = @divFloor(total_min, 60);
    const m = @mod(total_min, 60);
    if (h > 0) return std.fmt.bufPrint(buf, "{d}h {d}m", .{ h, m }) catch "-";
    return std.fmt.bufPrint(buf, "{d}m", .{m}) catch "-";
}

fn weekdayIndex(ms: i64) usize {
    const day = @divFloor(ms, DAY_MS);
    return @intCast(@mod(day + 3, 7)); // epoch day 0 (1970-01-01) was a Thursday
}

fn formatClock(buf: []u8, ms: i64) []const u8 {
    const local_ms = localWallMillis(ms);
    const secs_of_day = @mod(@divFloor(local_ms, 1000), 86_400);
    const wd = weekdayIndex(local_ms);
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
        var row: SessionRow = .{
            .id = infos[i].id,
            .has_browser_visits = infos[i].has_browser_visits,
            .expanded = model.expanded_session == infos[i].id,
        };
        row.start_len = formatClock(&row.start_buf, infos[i].started_at_ms).len;
        row.duration_len = formatDuration(&row.duration_buf, infos[i].duration_ms).len;
        model.sessions[i] = row;
    }
    refreshVisits(model, since_ms);

    // Chart totals include every matching session, including those outside the list limit.
    var segment_start = since_ms;
    while (segment_start < now_ms) {
        const local_ms = localWallMillis(segment_start);
        const segment_end = localDayEnd(segment_start, now_ms, @divFloor(local_ms, DAY_MS));
        const total = store.appDurationInRange(model.selectedPath(), segment_start, segment_end) catch |err| {
            std.debug.print("appDurationInRange failed: {s}\n", .{@errorName(err)});
            return;
        };
        day_totals[weekdayIndex(local_ms)] += total;
        segment_start = segment_end;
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

fn refreshVisits(model: *Model, since_ms: i64) void {
    model.visit_count = 0;
    model.has_more_visits = false;
    const id = model.expanded_session orelse return;
    const store = if (model.store) |*value| value else return;
    const count = store.browserVisits(id, since_ms, model.visit_offset, &model.visits) catch |err| {
        std.log.err("Could not read browser visits: {s}", .{@errorName(err)});
        return;
    };
    model.has_more_visits = count > visit_page_size;
    model.visit_count = @min(count, visit_page_size);
    for (0..model.visit_count) |i| {
        const visit = &model.visits[i];
        var row: VisitRow = .{ .id = @intCast(i), .url = visit.url() };
        row.duration_len = formatDuration(&row.duration_buf, visit.duration_ms).len;
        model.visit_rows[i] = row;
    }
}

extern "shell32" fn ShellExecuteW(?windows.HWND, [*:0]const u16, [*:0]const u16, ?[*:0]const u16, ?[*:0]const u16, i32) callconv(.winapi) isize;

fn openVisit(url: []const u8) void {
    const parsed = std.Uri.parse(url) catch return;
    if (parsed.host == null or !(std.mem.eql(u8, parsed.scheme, "https") or
        std.mem.eql(u8, parsed.scheme, "http"))) return;
    const allocator = std.heap.page_allocator;
    const wide = std.unicode.utf8ToUtf16LeAllocZ(allocator, url) catch return;
    defer allocator.free(wide);
    _ = ShellExecuteW(null, std.unicode.utf8ToUtf16LeStringLiteral("open"), wide.ptr, null, null, 1);
}

pub fn update(model: *Model, msg: Msg) void {
    switch (msg) {
        .toggle_session => |id| {
            for (model.sessions[0..model.sessions_len]) |*row| {
                if (row.id == id and row.has_browser_visits) {
                    model.expanded_session = if (model.expanded_session == id) null else id;
                    model.visit_offset = 0;
                    break;
                }
            }
            for (model.sessions[0..model.sessions_len]) |*row| row.expanded = row.id == model.expanded_session;
            refreshVisits(model, nowMillisEpoch() - WEEK_MS);
        },
        .previous_visits, .next_visits => {
            if (msg == .previous_visits) {
                model.visit_offset -|= visit_page_size;
            } else if (model.has_more_visits) {
                model.visit_offset += visit_page_size;
            }
            refreshVisits(model, nowMillisEpoch() - WEEK_MS);
        },
        .open_visit => |id| {
            if (id >= 0 and @as(usize, @intCast(id)) < model.visit_count) openVisit(model.visit_rows[@intCast(id)].url);
        },
        .browser_poll => |timer| if (timer.outcome == .fired) pollBrowserReceiver(model),
        .minimize_to_tray => tray.minimize(),
        .checkpoint => |timer| {
            if (timer.outcome != .fired) return;
            trackForeground(model, .checkpoint);
            const now_ms = model.last_tick_ms;
            if (model.refresh_pending or @abs(now_ms - model.last_refresh_ms) >= 10_000) {
                model.refresh_pending = false;
                model.last_refresh_ms = now_ms;
                refreshAppList(model, now_ms);
            }
        },
        .select_app => |id| {
            if (id >= 0 and @as(usize, @intCast(id)) < model.apps_len) {
                const idx: usize = @intCast(id);
                model.expanded_session = null;
                model.visit_offset = 0;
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
        .key = 1,
        .interval_ms = idle_check_ms,
        .mode = .repeating,
        .on_fire = Effects.timerMsg(.checkpoint),
    });
    fx.startTimer(.{
        .key = 2,
        .interval_ms = 100,
        .mode = .repeating,
        .on_fire = Effects.timerMsg(.browser_poll),
    });
}

// ------------------------------------------------------------------- view

pub const AppUi = canvas.Ui(Msg);
pub const app_markup = @embedFile("app.native");

fn syncWindow(_: *Model, _: canvas.WidgetLayoutTree) void {
    tray.install();
}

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
    const app_state = try TrackerApp.create(std.heap.page_allocator, .{
        .name = "donitor",
        .scene = shell_scene,
        .canvas_label = canvas_label,
        .init_fx = init_fx,
        .update = update,
        .sync = syncWindow,
        .markup = .{ .source = app_markup, .watch_path = "src/app.native", .io = init.io },
    });
    defer app_state.destroy();
    app_state.model = initialModel();

    // Open SQLite after the model is in place (create/init_fx may run first).
    var db_path_buf: [4096]u8 = undefined;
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

    const foreground_hook = try focused_app.watchForeground(foregroundChanged);
    if (app_state.model.store) |*store| {
        if (store.browserToken()) |token| {
            app_state.model.receiver = browser_receiver.Receiver.init(token) catch |err| blk: {
                std.log.err("Browser receiver unavailable: {s}", .{@errorName(err)});
                break :blk null;
            };
            if (app_state.model.receiver) |receiver| {
                app_state.model.browser_port_len = (std.fmt.bufPrint(&app_state.model.browser_port_text, "{d}", .{receiver.port}) catch unreachable).len;
            }
        } else |err| std.log.err("Browser pairing unavailable: {s}", .{@errorName(err)});
    }
    defer if (app_state.model.receiver) |*receiver| receiver.deinit();
    foreground_model = &app_state.model;
    defer {
        foreground_model = null;
        focused_app.unwatchForeground(foreground_hook);
    }
    trackForeground(&app_state.model, .checkpoint);
    pollBrowserReceiver(&app_state.model);
    app_state.model.last_refresh_ms = app_state.model.last_tick_ms;
    refreshAppList(&app_state.model, app_state.model.last_tick_ms);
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
