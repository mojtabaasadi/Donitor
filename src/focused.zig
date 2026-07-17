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

pub fn getFocusedAppName(buffer: []u8) ![]const u8 {
    const hwnd = GetForegroundWindow();

    if (@intFromPtr(hwnd) == 0) {
        return "failed";
    }

    var pid: windows.DWORD = 0;
    _ = GetWindowThreadProcessId(hwnd, &pid);
    if (pid == 0) {
        return "failed";
    }

    const PROCESS_QUERY_LIMITED_INFORMATION: windows.DWORD = 0x1000;

    const hProcess = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION,
        windows.BOOL.FALSE,
        pid,
    );
    if (@intFromPtr(hProcess) == 0) {
        return "failed";
    }
    defer _ = CloseHandle(hProcess);

    // Cast the buffer to WCHAR pointer with proper alignment
    const wchar_ptr: [*]windows.WCHAR = @alignCast(@ptrCast(buffer.ptr));
    
    var size: windows.DWORD = @as(windows.DWORD, @intCast(buffer.len / 2));
    const ok = QueryFullProcessImageNameW(
        hProcess,
        0,
        wchar_ptr,
        &size,
    );
    if (failed(ok)) {
        return "failed";
    }

    // Convert UTF-16 to UTF-8 in-place
    var utf8_len: usize = 0;
    var i: usize = 0;
    while (i < size) : (i += 1) {
        const codepoint = wchar_ptr[i];
        if (codepoint < 0x80) {
            // ASCII
            if (utf8_len + 1 > buffer.len) return "error";
            buffer[utf8_len] = @as(u8, @intCast(codepoint));
            utf8_len += 1;
        } else if (codepoint < 0x800) {
            // 2-byte UTF-8
            if (utf8_len + 2 > buffer.len) return "error";
            buffer[utf8_len] = @as(u8, @intCast(0xC0 | (codepoint >> 6)));
            buffer[utf8_len + 1] = @as(u8, @intCast(0x80 | (codepoint & 0x3F)));
            utf8_len += 2;
        } else {
            // 3-byte UTF-8 (simplified, assumes valid UTF-16)
            if (utf8_len + 3 > buffer.len) return "error";
            buffer[utf8_len] = @as(u8, @intCast(0xE0 | (codepoint >> 12)));
            buffer[utf8_len + 1] = @as(u8, @intCast(0x80 | ((codepoint >> 6) & 0x3F)));
            buffer[utf8_len + 2] = @as(u8, @intCast(0x80 | (codepoint & 0x3F)));
            utf8_len += 3;
        }
    }

    return buffer[0..utf8_len];
}