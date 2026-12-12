const std = @import("std");
const win = std.os.windows;
const HWND = win.HWND;
const wide = std.unicode.utf8ToUtf16LeStringLiteral;

const Point = extern struct { x: i32, y: i32 };
const NotifyIcon = extern struct {
    size: u32 = @sizeOf(NotifyIcon),
    window: HWND,
    id: u32 = 1,
    flags: u32 = 0x7, // NIF_MESSAGE | NIF_ICON | NIF_TIP
    callback: u32 = tray_message,
    icon: ?win.HICON,
    tip: [128]u16 = [_]u16{0} ** 128,
    state: u32 = 0,
    state_mask: u32 = 0,
    info: [256]u16 = [_]u16{0} ** 256,
    version: u32 = 0,
    info_title: [64]u16 = [_]u16{0} ** 64,
    info_flags: u32 = 0,
    guid: [4]u32 = [_]u32{0} ** 4,
    balloon_icon: ?win.HICON = null,
};

const tray_message = 0x8000 + 51;
const Subclass = *const fn (HWND, u32, usize, isize, usize, usize) callconv(.winapi) isize;
var dashboard: ?HWND = null;
var tray_visible = false;
var hidden = false;
var minimized = false;
var restored = false;
var taskbar_created: u32 = 0;

extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?win.HMODULE;
extern "kernel32" fn GlobalAlloc(flags: u32, size: usize) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalLock(memory: *anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GlobalUnlock(memory: *anyopaque) callconv(.winapi) win.BOOL;
extern "kernel32" fn GlobalFree(memory: *anyopaque) callconv(.winapi) ?*anyopaque;
extern "user32" fn OpenClipboard(HWND) callconv(.winapi) win.BOOL;
extern "user32" fn EmptyClipboard() callconv(.winapi) win.BOOL;
extern "user32" fn SetClipboardData(format: u32, memory: *anyopaque) callconv(.winapi) ?*anyopaque;
extern "user32" fn CloseClipboard() callconv(.winapi) win.BOOL;
extern "user32" fn EnumThreadWindows(u32, *const fn (HWND, isize) callconv(.winapi) win.BOOL, isize) callconv(.winapi) win.BOOL;
extern "user32" fn GetClassNameW(HWND, [*]u16, i32) callconv(.winapi) i32;
extern "user32" fn LoadImageW(?win.HMODULE, *const anyopaque, u32, i32, i32, u32) callconv(.winapi) ?win.HICON;
extern "user32" fn SendMessageW(HWND, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn PostMessageW(HWND, u32, usize, isize) callconv(.winapi) win.BOOL;
extern "user32" fn RegisterWindowMessageW([*:0]const u16) callconv(.winapi) u32;
extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) win.BOOL;
extern "user32" fn SetForegroundWindow(HWND) callconv(.winapi) win.BOOL;
extern "user32" fn GetCursorPos(*Point) callconv(.winapi) win.BOOL;
extern "user32" fn CreatePopupMenu() callconv(.winapi) ?win.HMENU;
extern "user32" fn AppendMenuW(win.HMENU, u32, usize, [*:0]const u16) callconv(.winapi) win.BOOL;
extern "user32" fn TrackPopupMenu(win.HMENU, u32, i32, i32, i32, HWND, ?*anyopaque) callconv(.winapi) u32;
extern "user32" fn DestroyMenu(win.HMENU) callconv(.winapi) win.BOOL;
extern "shell32" fn Shell_NotifyIconW(u32, *NotifyIcon) callconv(.winapi) win.BOOL;
extern "comctl32" fn SetWindowSubclass(HWND, Subclass, usize, usize) callconv(.winapi) win.BOOL;
extern "comctl32" fn RemoveWindowSubclass(HWND, Subclass, usize) callconv(.winapi) win.BOOL;
extern "comctl32" fn DefSubclassProc(HWND, u32, usize, isize) callconv(.winapi) isize;

fn icon(size: i32) ?win.HICON {
    const resource: *const anyopaque = @ptrFromInt(101);
    return LoadImageW(GetModuleHandleW(null), resource, 1, size, size, 0x8000); // IMAGE_ICON, LR_SHARED
}

pub fn install() void {
    if (dashboard != null) return;
    _ = EnumThreadWindows(GetCurrentThreadId(), locateDashboard, 0);
}

fn locateDashboard(window: HWND, _: isize) callconv(.winapi) win.BOOL {
    var class: [64]u16 = undefined;
    const len = GetClassNameW(window, &class, class.len);
    if (len <= 0 or !std.mem.eql(u16, class[0..@intCast(len)], wide("NativeSdkWindowsHost"))) return .TRUE;
    if (SetWindowSubclass(window, onMessage, 1, 0) == .FALSE) return .FALSE;
    dashboard = window;
    taskbar_created = RegisterWindowMessageW(wide("TaskbarCreated"));
    for ([_]i32{ 16, 32 }, 0..) |size, kind| {
        if (icon(size)) |image| _ = SendMessageW(window, 0x0080, kind, @bitCast(@intFromPtr(image))); // WM_SETICON
    }
    return .FALSE;
}

fn notify(window: HWND, action: u32) bool {
    var data: NotifyIcon = .{ .window = window, .icon = icon(16) };
    @memcpy(data.tip[0..7], wide("Donitor"));
    return Shell_NotifyIconW(action, &data) != .FALSE;
}

pub fn copyText(text: [:0]const u16) bool {
    const window = dashboard orelse return false;
    const memory = GlobalAlloc(0x0002, (text.len + 1) * @sizeOf(u16)) orelse return false; // GMEM_MOVEABLE
    var transferred = false;
    defer if (!transferred) {
        _ = GlobalFree(memory);
    };
    const locked = GlobalLock(memory) orelse return false;
    const buffer: [*]u16 = @ptrCast(@alignCast(locked));
    @memcpy(buffer[0 .. text.len + 1], text[0 .. text.len + 1]);
    _ = GlobalUnlock(memory);

    if (OpenClipboard(window) == .FALSE) return false;
    defer _ = CloseClipboard();
    if (EmptyClipboard() == .FALSE) return false;
    transferred = SetClipboardData(13, memory) != null; // CF_UNICODETEXT
    return transferred;
}

pub fn minimize() void {
    if (dashboard) |window| _ = PostMessageW(window, 0x0112, 0xF020, 0); // WM_SYSCOMMAND / SC_MINIMIZE
}

pub fn isHidden() bool {
    return hidden or minimized;
}

pub fn takeRestored() bool {
    const value = restored;
    restored = false;
    return value;
}

fn hide(window: HWND) bool {
    if (!tray_visible) tray_visible = notify(window, 0); // NIM_ADD
    if (!tray_visible) return false;
    hidden = true;
    _ = ShowWindow(window, 0); // SW_HIDE
    return true;
}

fn restore(window: HWND) void {
    hidden = false;
    restored = true;
    _ = ShowWindow(window, 9); // SW_RESTORE
    _ = SetForegroundWindow(window);
    if (tray_visible) _ = notify(window, 2); // NIM_DELETE
    tray_visible = false;
}

fn showMenu(window: HWND) void {
    var point: Point = undefined;
    if (GetCursorPos(&point) == .FALSE) return;
    const menu = CreatePopupMenu() orelse return;
    defer _ = DestroyMenu(menu);
    _ = AppendMenuW(menu, 0, 1, wide("Open Donitor"));
    _ = AppendMenuW(menu, 0, 2, wide("Quit"));
    _ = SetForegroundWindow(window);
    switch (TrackPopupMenu(menu, 0x102, point.x, point.y, 0, window, null)) {
        1 => restore(window),
        2 => _ = PostMessageW(window, 0x0010, 0, 0), // WM_CLOSE
        else => {},
    }
    _ = PostMessageW(window, 0, 0, 0);
}

fn onMessage(window: HWND, message: u32, wparam: usize, lparam: isize, _: usize, _: usize) callconv(.winapi) isize {
    switch (message) {
        0x0112 => if ((wparam & 0xFFF0) == 0xF020 and hide(window)) return 0, // WM_SYSCOMMAND / SC_MINIMIZE
        0x0005 => { // WM_SIZE
            const was_minimized = minimized;
            minimized = wparam == 1; // SIZE_MINIMIZED
            if (was_minimized and !minimized) restored = true;
        },
        tray_message => {
            switch (lparam) {
                0x0202 => restore(window), // WM_LBUTTONUP
                0x0205 => showMenu(window), // WM_RBUTTONUP
                else => {},
            }
            return 0;
        },
        0x0082 => { // WM_NCDESTROY
            if (tray_visible) _ = notify(window, 2);
            tray_visible = false;
            hidden = false;
            minimized = false;
            restored = false;
            dashboard = null;
            _ = RemoveWindowSubclass(window, onMessage, 1);
        },
        else => if (taskbar_created != 0 and message == taskbar_created and tray_visible) {
            tray_visible = notify(window, 0);
            if (!tray_visible) restore(window);
        },
    }
    return DefSubclassProc(window, message, wparam, lparam);
}
