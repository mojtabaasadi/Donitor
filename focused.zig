const std = @import("std");
const windows = std.os.windows;

const HWND = windows.HWND;

extern "user32" fn GetForegroundWindow() callconv(.winapi) HWND;
extern "user32" fn GetWindowThreadProcessId(
    hWnd: HWND,
    lpdwProcessId: *windows.DWORD,
) callconv(.winapi) windows.DWORD;

extern "kernel32" fn OpenProcess(
    dwDesiredAccess: windows.DWORD,
    bInheritHandle: windows.BOOL,
    dwProcessId: windows.DWORD,
) callconv(.winapi) windows.HANDLE;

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
    return value == @as(windows.BOOL, @enumFromInt(0));
}

pub fn main() !void {
    const hwnd = GetForegroundWindow();

    // HWND is an opaque handle; check for null via integer value
    if (@intFromPtr(hwnd) == 0) {
        std.debug.print("No foreground window\n", .{});
        return;
    }

    var pid: windows.DWORD = 0;
    _ = GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0) {
        std.debug.print("Could not get PID\n", .{});
        return;
    }

    const PROCESS_QUERY_LIMITED_INFORMATION: windows.DWORD = 0x1000;

    // Use windows.FALSE (or @as(windows.BOOL, 0)) for the BOOL parameter
    const hProcess = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION,
        windows.BOOL.FALSE,
        pid,
    );
    if (@intFromPtr(hProcess) == 0) {
        std.debug.print("OpenProcess failed (pid={d})\n", .{pid});
        return;
    }
    defer _ = CloseHandle(hProcess);

    var buf: [260]windows.WCHAR = undefined;
    var size: windows.DWORD = buf.len;
    const ok = QueryFullProcessImageNameW(
        hProcess,
        0,
        &buf,
        &size,
    );
    if (failed(ok)) {
        std.debug.print("QueryFullProcessImageNameW failed\n", .{});
        return;
    }

    const slice_w = buf[0..size];
    const utf8_name = try std.unicode.utf16LeToUtf8Alloc(std.heap.page_allocator, slice_w);
    defer std.heap.page_allocator.free(utf8_name);

    std.debug.print("Foreground PID={d}, exe={s}\n", .{ pid, utf8_name });
}