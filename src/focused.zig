const std = @import("std");
const windows = std.os.windows;

const HWND = windows.HWND;
pub const EventHook = *opaque {};
const EventCallback = *const fn (EventHook, windows.DWORD, ?HWND, i32, i32, windows.DWORD, windows.DWORD) callconv(.winapi) void;
const LastInputInfo = extern struct {
    size: windows.UINT = @sizeOf(LastInputInfo),
    tick: windows.DWORD = 0,
};

extern "user32" fn GetForegroundWindow() callconv(.winapi) ?HWND;
extern "user32" fn SetWinEventHook(windows.DWORD, windows.DWORD, ?windows.HMODULE, EventCallback, windows.DWORD, windows.DWORD, windows.DWORD) callconv(.winapi) ?EventHook;
extern "user32" fn UnhookWinEvent(EventHook) callconv(.winapi) windows.BOOL;
extern "user32" fn GetLastInputInfo(*LastInputInfo) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetTickCount64() callconv(.winapi) u64;
extern "user32" fn GetWindowThreadProcessId(
    hWnd: HWND,
    lpdwProcessId: *windows.DWORD,
) callconv(.winapi) windows.DWORD;

extern "kernel32" fn OpenProcess(
    dwDesiredAccess: windows.DWORD,
    bInheritHandle: windows.BOOL,
    dwProcessId: windows.DWORD,
) callconv(.winapi) ?windows.HANDLE;

extern "kernel32" fn CloseHandle(
    hObject: windows.HANDLE,
) callconv(.winapi) windows.BOOL;

extern "kernel32" fn QueryFullProcessImageNameW(
    hProcess: windows.HANDLE,
    dwFlags: windows.DWORD,
    lpExeName: [*]windows.WCHAR,
    lpdwSize: *windows.DWORD,
) callconv(.winapi) windows.BOOL;

fn failed(value: windows.BOOL) bool {
    return value == .FALSE;
}

pub fn watchForeground(callback: EventCallback) !EventHook {
    const foreground_event = 0x0003;
    const out_of_context = 0;
    return SetWinEventHook(foreground_event, foreground_event, null, callback, 0, 0, out_of_context) orelse error.ForegroundHookFailed;
}

pub fn unwatchForeground(hook: EventHook) void {
    _ = UnhookWinEvent(hook);
}

pub fn tickMillis() u64 {
    return GetTickCount64();
}

pub fn idleMillis() ?u32 {
    var info: LastInputInfo = .{};
    if (failed(GetLastInputInfo(&info))) return null;
    return @as(u32, @truncate(tickMillis())) -% info.tick;
}

pub fn foregroundPath(buffer: []u8) ![]const u8 {
    return windowPath(GetForegroundWindow(), buffer);
}

pub fn windowPath(window: ?HWND, buffer: []u8) ![]const u8 {
    const hwnd = window orelse return error.ForegroundUnavailable;
    var pid: windows.DWORD = 0;
    _ = GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0) return error.ForegroundUnavailable;
    return processPath(pid, buffer);
}

pub fn processPath(pid: u32, buffer: []u8) ![]const u8 {
    const PROCESS_QUERY_LIMITED_INFORMATION: windows.DWORD = 0x1000;

    const hProcess = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION,
        windows.BOOL.FALSE,
        pid,
    ) orelse return error.ForegroundUnavailable;
    defer _ = CloseHandle(hProcess);

    // Keep the UTF-16 input separate from the UTF-8 output.
    var path: [32768]windows.WCHAR = undefined;
    var size: windows.DWORD = path.len;
    if (failed(QueryFullProcessImageNameW(hProcess, 0, &path, &size))) {
        return error.ForegroundUnavailable;
    }
    const len = try std.unicode.utf16LeToUtf8(buffer, path[0..size]);
    return buffer[0..len];
}
