//! Persists focused-app sessions in a SQLite database.
//! Loads `sqlite3.dll` at runtime (must be on PATH or next to the exe).

const std = @import("std");
const windows = std.os.windows;
const builtin = @import("builtin");

const SQLITE_OK: c_int = 0;
const SQLITE_ROW: c_int = 100;
const SQLITE_DONE: c_int = 101;
const SQLITE_OPEN_READWRITE: c_int = 0x00000002;
const SQLITE_OPEN_CREATE: c_int = 0x00000004;
const SQLITE_TRANSIENT: isize = -1;

const Sqlite3 = opaque {};
const Sqlite3Stmt = opaque {};

const OpenV2Fn = *const fn ([*:0]const u8, *?*Sqlite3, c_int, ?[*:0]const u8) callconv(.c) c_int;
const CloseFn = *const fn (?*Sqlite3) callconv(.c) c_int;
const ExecFn = *const fn (?*Sqlite3, [*:0]const u8, ?*anyopaque, ?*anyopaque, *?[*:0]u8) callconv(.c) c_int;
const PrepareV2Fn = *const fn (?*Sqlite3, [*:0]const u8, c_int, *?*Sqlite3Stmt, *?[*:0]const u8) callconv(.c) c_int;
const BindTextFn = *const fn (?*Sqlite3Stmt, c_int, [*:0]const u8, c_int, ?*anyopaque) callconv(.c) c_int;
const BindInt64Fn = *const fn (?*Sqlite3Stmt, c_int, i64) callconv(.c) c_int;
const StepFn = *const fn (?*Sqlite3Stmt) callconv(.c) c_int;
const FinalizeFn = *const fn (?*Sqlite3Stmt) callconv(.c) c_int;
const LastInsertRowidFn = *const fn (?*Sqlite3) callconv(.c) i64;
const ErrmsgFn = *const fn (?*Sqlite3) callconv(.c) [*:0]const u8;
const FreeFn = *const fn (?*anyopaque) callconv(.c) void;
const ColumnTextFn = *const fn (?*Sqlite3Stmt, c_int) callconv(.c) ?[*:0]const u8;
const ColumnInt64Fn = *const fn (?*Sqlite3Stmt, c_int) callconv(.c) i64;

const SqliteApi = struct {
    open_v2: OpenV2Fn,
    close: CloseFn,
    exec: ExecFn,
    prepare_v2: PrepareV2Fn,
    bind_text: BindTextFn,
    bind_int64: BindInt64Fn,
    step: StepFn,
    finalize: FinalizeFn,
    last_insert_rowid: LastInsertRowidFn,
    errmsg: ErrmsgFn,
    free: FreeFn,
    column_text: ColumnTextFn,
    column_int64: ColumnInt64Fn,
};
// var api_once = std.once(loadApi);
var api_loaded = false;

var api_cell: ?SqliteApi = null;
var api_error: ?anyerror = null;
var dll_handle: ?windows.HMODULE = null;

extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hLibModule: windows.HMODULE) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetEnvironmentVariableA(lpName: [*:0]const u8, lpBuffer: ?[*]u8, nSize: windows.DWORD) callconv(.winapi) windows.DWORD;
extern "kernel32" fn CreateDirectoryA(lpPathName: [*:0]const u8, lpSecurityAributes: ?*anyopaque) callconv(.winapi) windows.BOOL;



fn getEnvVar(name: [*:0]const u8, buf: []u8) ?[]const u8 {
    const len = GetEnvironmentVariableA(name, buf.ptr, @intCast(buf.len));
    if (len == 0 or len >= buf.len) return null;
    return buf[0..len];
}

fn loadApi() void {
    
    if (builtin.os.tag != .windows) {
        api_error = error.UnsupportedOs;
        return;
    }

    const handle = LoadLibraryA("sqlite3.dll") orelse {
        api_error = error.SqliteDllNotFound;
        return;
    };
    dll_handle = handle;

    const open_v2: OpenV2Fn = @ptrCast(GetProcAddress(handle, "sqlite3_open_v2") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const close: CloseFn = @ptrCast(GetProcAddress(handle, "sqlite3_close") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const exec: ExecFn = @ptrCast(GetProcAddress(handle, "sqlite3_exec") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const prepare_v2: PrepareV2Fn = @ptrCast(GetProcAddress(handle, "sqlite3_prepare_v2") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const bind_text: BindTextFn = @ptrCast(GetProcAddress(handle, "sqlite3_bind_text") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const bind_int64: BindInt64Fn = @ptrCast(GetProcAddress(handle, "sqlite3_bind_int64") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const step: StepFn = @ptrCast(GetProcAddress(handle, "sqlite3_step") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const finalize: FinalizeFn = @ptrCast(GetProcAddress(handle, "sqlite3_finalize") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const last_insert_rowid: LastInsertRowidFn = @ptrCast(GetProcAddress(handle, "sqlite3_last_insert_rowid") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const errmsg: ErrmsgFn = @ptrCast(GetProcAddress(handle, "sqlite3_errmsg") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });
    const free: FreeFn = @ptrCast(GetProcAddress(handle, "sqlite3_free") orelse {
        api_error = error.SqliteSymbolMissing;
            return;
    });
    const column_text: ColumnTextFn = @ptrCast(GetProcAddress(handle, "sqlite3_column_text") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });

    const column_int64: ColumnInt64Fn = @ptrCast(GetProcAddress(handle, "sqlite3_column_int64") orelse {
        api_error = error.SqliteSymbolMissing;
        return;
    });

    api_cell = .{
        .open_v2 = open_v2,
        .close = close,
        .exec = exec,
        .prepare_v2 = prepare_v2,
        .bind_text = bind_text,
        .bind_int64 = bind_int64,
        .step = step,
        .finalize = finalize,
        .last_insert_rowid = last_insert_rowid,
        .errmsg = errmsg,
        .free = free,
        .column_text = column_text,
        .column_int64 = column_int64,
    };
}

fn api() !SqliteApi {
    if (!api_loaded) {
        loadApi();
        api_loaded = true;
    }
    if (api_error) |err| return err;
    return api_cell orelse error.SqliteDllNotFound;
}

pub const AppTotal = struct {
    path_buf: [512]u8 = undefined,
    path_len: usize = 0,
    name_buf: [128]u8 = undefined,
    name_len: usize = 0,
    total_ms: i64 = 0,

    pub fn path(self: *const AppTotal) []const u8 {
        return self.path_buf[0..self.path_len];
    }
    pub fn name(self: *const AppTotal) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

pub const SessionInfo = struct {
    started_at_ms: i64 = 0,
    duration_ms: i64 = 0,
};

fn copyColumnText(stmt: ?*Sqlite3Stmt, sqlite: SqliteApi, col: c_int, buf: []u8) usize {
    const ptr = sqlite.column_text(stmt, col) orelse return 0;
    const text = std.mem.span(ptr);
    const len = @min(text.len, buf.len);
    @memcpy(buf[0..len], text[0..len]);
    return len;
}

pub const Store = struct {
    db: *Sqlite3,
    path_z: [:0]u8,

    const schema =
        \\CREATE TABLE IF NOT EXISTS sessions (
        \\  id INTEGER PRIMARY KEY AUTOINCREMENT,
        \\  app_path TEXT NOT NULL,
        \\  app_name TEXT NOT NULL,
        \\  started_at INTEGER NOT NULL,
        \\  ended_at INTEGER,
        \\  duration_ms INTEGER NOT NULL DEFAULT 0
        \\);
    ;

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !Store {
        const sqlite = try api();
        const path_z = try allocator.dupeZ(u8, path);
        errdefer allocator.free(path_z);

        var db: ?*Sqlite3 = null;
        const rc = sqlite.open_v2(path_z.ptr, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, null);
        if (rc != SQLITE_OK or db == null) {
            allocator.free(path_z);
            return error.SqliteOpenFailed;
        }

        var store: Store = .{ .db = db.?, .path_z = path_z };
        errdefer store.close(allocator);

        try store.exec(schema);
        return store;
    }

    pub fn close(self: *Store, allocator: std.mem.Allocator) void {
        const sqlite = api() catch return;
        _ = sqlite.close(self.db);
        allocator.free(self.path_z);
        self.* = undefined;
    }

    fn exec(self: *Store, sql: [*:0]const u8) !void {
        const sqlite = try api();
        var err_msg: ?[*:0]u8 = null;
        const rc = sqlite.exec(self.db, sql, null, null, &err_msg);
        if (err_msg) |msg| {
            std.debug.print("sqlite error: {s}\n", .{msg});
            sqlite.free(msg);
        }
        if (rc != SQLITE_OK) return error.SqliteExecFailed;
    }

    /// Start a new focused-app session; returns the new row id.
    pub fn startSession(self: *Store, app_path: []const u8, app_name: []const u8, started_at_ms: i64) !i64 {
        const sqlite = try api();
        const sql = "INSERT INTO sessions (app_path, app_name, started_at, duration_ms) VALUES (?1, ?2, ?3, 0)";

        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        var path_z_buf: [1024]u8 = undefined;
        var name_z_buf: [256]u8 = undefined;
        const path_z = try toZ(&path_z_buf, app_path);
        const name_z = try toZ(&name_z_buf, app_name);

        if (sqlite.bind_text(stmt, 1, path_z.ptr, -1, @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_text(stmt, 2, name_z.ptr, -1, @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 3, started_at_ms) != SQLITE_OK) return error.SqliteBindFailed;

        const step_rc = sqlite.step(stmt);
        if (step_rc != SQLITE_DONE) {
            std.debug.print("sqlite insert failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqliteStepFailed;
        }
        return sqlite.last_insert_rowid(self.db);
    }

    /// Add elapsed time to an open session and refresh `ended_at`.
    pub fn addDuration(self: *Store, session_id: i64, duration_ms: i64, ended_at_ms: i64) !void {
        const sqlite = try api();
        const sql =
            \\UPDATE sessions
            \\SET duration_ms = duration_ms + ?1,
            \\    ended_at = ?2
            \\WHERE id = ?3
        ;

        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        if (sqlite.bind_int64(stmt, 1, duration_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 2, ended_at_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 3, session_id) != SQLITE_OK) return error.SqliteBindFailed;

        const step_rc = sqlite.step(stmt);
        if (step_rc != SQLITE_DONE) {
            std.debug.print("sqlite update failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqliteStepFailed;
        }
    }

    /// Per-app total focused time since `since_ms`, sorted highest-first.
    /// Returns how many rows were written into `out`.
    pub fn weeklyAppTotals(self: *Store, since_ms: i64, out: []AppTotal) !usize {
        const sqlite = try api();
        const sql =
            \\SELECT app_path, app_name, SUM(duration_ms) AS total
            \\FROM sessions
            \\WHERE started_at >= ?1
            \\GROUP BY app_path
            \\ORDER BY total DESC
            \\LIMIT ?2
        ;
        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        if (sqlite.bind_int64(stmt, 1, since_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 2, @intCast(out.len)) != SQLITE_OK) return error.SqliteBindFailed;

        var count: usize = 0;
        while (count < out.len) {
            const rc = sqlite.step(stmt);
            if (rc == SQLITE_DONE) break;
            if (rc != SQLITE_ROW) {
                std.debug.print("sqlite step failed: {s}\n", .{sqlite.errmsg(self.db)});
                return error.SqliteStepFailed;
            }
            var row: AppTotal = .{};
            row.path_len = copyColumnText(stmt, sqlite, 0, &row.path_buf);
            row.name_len = copyColumnText(stmt, sqlite, 1, &row.name_buf);
            row.total_ms = sqlite.column_int64(stmt, 2);
            out[count] = row;
            count += 1;
        }
        return count;
    }

    /// Sessions for one app since `since_ms`, most recent first.
    pub fn sessionsForApp(self: *Store, app_path: []const u8, since_ms: i64, out: []SessionInfo) !usize {
        const sqlite = try api();
        const sql =
            \\SELECT started_at, duration_ms
            \\FROM sessions
            \\WHERE app_path = ?1 AND started_at >= ?2
            \\ORDER BY started_at DESC
            \\LIMIT ?3
        ;
        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        var path_buf: [512]u8 = undefined;
        const path_z = try toZ(&path_buf, app_path);
        if (sqlite.bind_text(stmt, 1, path_z.ptr, -1, @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 2, since_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 3, @intCast(out.len)) != SQLITE_OK) return error.SqliteBindFailed;

        var count: usize = 0;
        while (count < out.len) {
            const rc = sqlite.step(stmt);
            if (rc == SQLITE_DONE) break;
            if (rc != SQLITE_ROW) {
                std.debug.print("sqlite step failed: {s}\n", .{sqlite.errmsg(self.db)});
                return error.SqliteStepFailed;
            }
            out[count] = .{
                .started_at_ms = sqlite.column_int64(stmt, 0),
                .duration_ms = sqlite.column_int64(stmt, 1),
            };
            count += 1;
        }
        return count;
    }
};

fn toZ(buf: []u8, text: []const u8) ![:0]u8 {
    if (text.len + 1 > buf.len) return error.NameTooLong;
    @memcpy(buf[0..text.len], text);
    buf[text.len] = 0;
    return buf[0..text.len :0];
}

pub fn appNameFromPath(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.endsWith(u8, base, ".exe") or std.mem.endsWith(u8, base, ".EXE")) {
        return base[0 .. base.len - 4];
    }
    return base;
}

pub fn defaultDbPath(buf: []u8) ![:0]u8 {
    // Prefer %LOCALAPPDATA%\donitor\donitor.db, fall back to ./donitor.db
    if (builtin.os.tag == .windows) {
        var env_buf: [512]u8 = undefined;
        if (getEnvVar("LOCALAPPDATA", &env_buf)) |local| {
            var dir_buf: [512]u8 = undefined;
            const dir_z = try std.fmt.bufPrintZ(&dir_buf, "{s}\\donitor", .{local});
            _ = CreateDirectoryA(dir_z.ptr, null); // ignore result: fine if it already exists
            const path = try std.fmt.bufPrint(buf[0 .. buf.len - 1], "{s}\\donitor.db", .{dir_z});
            buf[path.len] = 0;
            return buf[0..path.len :0];
        }
    }
    const fallback = "donitor.db";
    if (fallback.len + 1 > buf.len) return error.NameTooLong;
    @memcpy(buf[0..fallback.len], fallback);
    buf[fallback.len] = 0;
    return buf[0..fallback.len :0];
}

test "appNameFromPath strips exe" {
    try std.testing.expectEqualStrings("Code", appNameFromPath("C:\\Users\\me\\AppData\\Local\\Programs\\Microsoft VS Code\\Code.exe"));
    try std.testing.expectEqualStrings("notes", appNameFromPath("/Applications/notes"));
}
