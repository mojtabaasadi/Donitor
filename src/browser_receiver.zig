const std = @import("std");
const focused = @import("focused.zig");

const Socket = usize;
const invalid = std.math.maxInt(Socket);
const preferred_port = 43127;
const loopback = 0x0100007f; // 127.0.0.1 in network byte order on Windows
const Address = extern struct {
    family: u16 = 2,
    port: u16 = 0,
    ip: u32 = loopback,
    padding: [8]u8 = @splat(0),
};

extern "ws2_32" fn WSAStartup(u16, *anyopaque) callconv(.winapi) i32;
extern "ws2_32" fn WSACleanup() callconv(.winapi) i32;
extern "ws2_32" fn socket(i32, i32, i32) callconv(.winapi) Socket;
extern "ws2_32" fn closesocket(Socket) callconv(.winapi) i32;
extern "ws2_32" fn setsockopt(Socket, i32, i32, *const i32, i32) callconv(.winapi) i32;
extern "ws2_32" fn ioctlsocket(Socket, u32, *u32) callconv(.winapi) i32;
extern "ws2_32" fn bind(Socket, *const Address, i32) callconv(.winapi) i32;
extern "ws2_32" fn getsockname(Socket, *Address, *i32) callconv(.winapi) i32;
extern "ws2_32" fn listen(Socket, i32) callconv(.winapi) i32;
extern "ws2_32" fn accept(Socket, *Address, *i32) callconv(.winapi) Socket;
extern "ws2_32" fn connect(Socket, *const Address, i32) callconv(.winapi) i32;
extern "ws2_32" fn recv(Socket, [*]u8, i32, i32) callconv(.winapi) i32;
extern "ws2_32" fn send(Socket, [*]const u8, i32, i32) callconv(.winapi) i32;
extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
extern "iphlpapi" fn GetExtendedTcpTable(?*anyopaque, *u32, i32, u32, i32, u32) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

const TcpRow = extern struct {
    state: u32,
    local_ip: u32,
    local_port: u32,
    remote_ip: u32,
    remote_port: u32,
    pid: u32,
};

fn clientOwner(peer: Address, server_port: u16) ?u32 {
    var size: u32 = 0;
    const owner_pid_connections = 4;
    if (GetExtendedTcpTable(null, &size, 0, 2, owner_pid_connections, 0) != 122) return null;
    if (size == 0 or size > 2 * 1024 * 1024) return null;
    const allocator = std.heap.page_allocator;
    const words = allocator.alloc(u32, (@as(usize, size) + 3) / 4) catch return null;
    defer allocator.free(words);
    if (GetExtendedTcpTable(words.ptr, &size, 0, 2, owner_pid_connections, 0) != 0) return null;
    const rows: [*]const TcpRow = @ptrCast(words.ptr + 1);
    const count = @min(words[0], (words.len - 1) / 6);
    for (rows[0..count]) |row| {
        if (row.local_ip == loopback and row.remote_ip == loopback and
            row.local_port == peer.port and row.remote_port == @byteSwap(server_port))
            return row.pid;
    }
    return null;
}

pub fn isBrowser(path: []const u8) bool {
    const name = std.fs.path.basename(path);
    for ([_][]const u8{
        "firefox.exe", "chrome.exe", "msedge.exe", "brave.exe",
        "chromium.exe", "vivaldi.exe", "opera.exe", "waterfox.exe",
        "librewolf.exe", "zen.exe",
    }) |browser| {
        if (std.ascii.eqlIgnoreCase(name, browser)) return true;
    }
    return false;
}

fn nonblocking(handle: Socket) bool {
    var enabled: u32 = 1;
    return ioctlsocket(handle, 0x8004667e, &enabled) == 0; // FIONBIO
}

pub const Receiver = struct {
    listener: Socket,
    port: u16,
    token: [32]u8,
    listening: bool = false,
    connection: ?Connection = null,

    const Connection = struct {
        socket: Socket,
        peer: Address,
        accepted_at: u64,
        len: usize = 0,
        buffer: [12288]u8 = undefined,
    };

    pub fn init(token: [32]u8) !Receiver {
        var data: [512]u8 align(@alignOf(usize)) = undefined;
        if (WSAStartup(0x0202, &data) != 0) return error.WinsockUnavailable;
        errdefer _ = WSACleanup();
        const listener = bindPort(preferred_port) catch try bindPort(0);
        errdefer _ = closesocket(listener);
        var address: Address = .{};
        var length: i32 = @sizeOf(Address);
        if (getsockname(listener, &address, &length) != 0)
            return error.BrowserListenerUnavailable;
        return .{ .listener = listener, .port = @byteSwap(address.port), .token = token };
    }

    pub fn deinit(self: *Receiver) void {
        self.finish(null);
        if (self.listener != invalid) _ = closesocket(self.listener);
        _ = WSACleanup();
    }

    pub fn pause(self: *Receiver) void {
        self.finish(null);
        if (!self.listening) return;
        _ = closesocket(self.listener);
        self.listening = false;
        self.listener = bindPort(self.port) catch invalid;
    }

    fn finish(self: *Receiver, reply: ?[]const u8) void {
        const client = self.connection orelse return;
        if (reply) |bytes| _ = send(client.socket, bytes.ptr, @intCast(bytes.len), 0);
        _ = closesocket(client.socket);
        self.connection = null;
    }

    pub fn pump(self: *Receiver, session_path: []const u8, context: anytype, comptime save: fn (@TypeOf(context), []const u8) bool) void {
        var foreground_path: [512]u8 = undefined;
        const foreground = focused.foregroundPath(&foreground_path) catch "";
        if (!isBrowser(foreground) or !std.ascii.eqlIgnoreCase(foreground, session_path)) {
            self.pause();
            return;
        }
        if (!self.listening) {
            if (self.listener == invalid) self.listener = bindPort(self.port) catch return;
            if (listen(self.listener, 8) != 0) return;
            self.listening = true;
        }

        const now = focused.tickMillis();
        if (self.connection == null) {
            var peer: Address = .{};
            var length: i32 = @sizeOf(Address);
            const client = accept(self.listener, &peer, &length);
            if (client == invalid) return;
            if (!nonblocking(client) or peer.ip != loopback) {
                _ = closesocket(client);
                return;
            }
            self.connection = .{ .socket = client, .peer = peer, .accepted_at = now };
        }
        const client = &self.connection.?;
        if (now - client.accepted_at > 2000 or client.len == client.buffer.len) {
            self.finish(null);
            return;
        }
        const available = client.buffer[client.len..];
        const read = recv(client.socket, available.ptr, @intCast(available.len), 0);
        if (read <= 0) {
            if (read == 0 or WSAGetLastError() != 10035) self.finish(null);
            return;
        }
        client.len += @intCast(read);
        const url = parse(client.buffer[0..client.len], &self.token) catch {
            self.finish(forbidden);
            return;
        } orelse return;
        const pid = clientOwner(client.peer, self.port) orelse {
            self.finish(forbidden);
            return;
        };
        var client_path: [512]u8 = undefined;
        const sender = focused.processPath(pid, &client_path) catch "";
        if (!std.ascii.eqlIgnoreCase(sender, session_path)) {
            self.finish(forbidden);
            return;
        }
        self.finish(if (save(context, url)) ok else unavailable);
    }
};

fn bindPort(port: u16) !Socket {
    const listener = socket(2, 1, 6);
    if (listener == invalid) return error.BrowserSocketUnavailable;
    errdefer _ = closesocket(listener);
    const exclusive: i32 = 1;
    const address: Address = .{ .port = @byteSwap(port) };
    if (setsockopt(listener, 0xffff, -5, &exclusive, @sizeOf(i32)) != 0 or
        bind(listener, &address, @sizeOf(Address)) != 0 or !nonblocking(listener))
        return error.BrowserPortUnavailable;
    return listener;
}

const ok = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n";
const forbidden = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
const unavailable = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

fn parse(bytes: []const u8, token: *const [32]u8) !?[]const u8 {
    const boundary = std.mem.indexOf(u8, bytes, "\r\n\r\n") orelse {
        if (bytes.len > 4096) return error.BadRequest;
        return null;
    };
    if (boundary > 4096) return error.BadRequest;
    var lines = std.mem.splitSequence(u8, bytes[0..boundary], "\r\n");
    if (!std.mem.eql(u8, lines.first(), "POST /browser-events HTTP/1.1")) return error.BadRequest;
    var length: ?usize = null;
    var authenticated = false;
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.BadRequest;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "Transfer-Encoding")) return error.BadRequest;
        if (std.ascii.eqlIgnoreCase(name, "Content-Length")) {
            if (length != null) return error.BadRequest;
            length = try std.fmt.parseUnsigned(usize, value, 10);
        }
        if (std.ascii.eqlIgnoreCase(name, "X-Donitor-Token")) {
            if (authenticated or !std.mem.eql(u8, value, token)) return error.BadRequest;
            authenticated = true;
        }
    }
    const size = length orelse return error.BadRequest;
    if (!authenticated or size == 0 or size > 8192) return error.BadRequest;
    const body = bytes[boundary + 4 ..];
    if (body.len < size) return null;
    if (body.len != size or !std.unicode.utf8ValidateSlice(body)) return error.BadRequest;
    for (body) |byte| if (byte <= ' ' or byte == 127) return error.BadRequest;
    const uri = std.Uri.parse(body) catch return error.BadRequest;
    if (uri.host == null or !(std.mem.eql(u8, uri.scheme, "https") or std.mem.eql(u8, uri.scheme, "http")))
        return error.BadRequest;
    return body;
}

test "browser requests require a token, a bounded complete body, and a web URL" {
    const token = "0123456789abcdef0123456789abcdef";
    const prefix = "POST /browser-events HTTP/1.1\r\nX-Donitor-Token: " ++ token ++ "\r\n";
    const headers = prefix ++ "Content-Length: 17\r\n\r\n";
    try std.testing.expectEqual(@as(?[]const u8, null), try parse(headers ++ "https://", token));
    try std.testing.expectEqualStrings("https://example.x", (try parse(headers ++ "https://example.x", token)).?);
    try std.testing.expectError(error.BadRequest, parse(headers ++ "file:///example.x", token));
    try std.testing.expectError(error.BadRequest, parse(headers, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));
}

test "Windows identifies the process owning the loopback connection" {
    var receiver = try Receiver.init("0123456789abcdef0123456789abcdef".*);
    defer receiver.deinit();
    const address: Address = .{ .port = @byteSwap(receiver.port) };
    var blocking: u32 = 0;
    try std.testing.expectEqual(@as(i32, 0), ioctlsocket(receiver.listener, 0x8004667e, &blocking));
    try std.testing.expectEqual(@as(i32, 0), listen(receiver.listener, 8));
    receiver.listening = true;

    const client = socket(2, 1, 6);
    try std.testing.expect(client != invalid);
    try std.testing.expectEqual(@as(i32, 0), connect(client, &address, @sizeOf(Address)));
    var peer: Address = .{};
    var length: i32 = @sizeOf(Address);
    const accepted = accept(receiver.listener, &peer, &length);
    try std.testing.expect(accepted != invalid);
    try std.testing.expectEqual(@as(?u32, GetCurrentProcessId()), clientOwner(peer, receiver.port));
    _ = closesocket(accepted);
    _ = closesocket(client);
    receiver.pause();
    try std.testing.expect(!receiver.listening);
    try std.testing.expect(receiver.listener != invalid);
    const probe = socket(2, 1, 6);
    defer _ = closesocket(probe);
    try std.testing.expect(connect(probe, &address, @sizeOf(Address)) != 0);
}
