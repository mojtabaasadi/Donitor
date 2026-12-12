//! Persists focused-app sessions in a SQLite database.
//! Loads the Windows-provided SQLite library from System32.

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
const PrepareV2Fn = *const fn (?*Sqlite3, [*:0]const u8, c_int, *?*Sqlite3Stmt, ?*?[*:0]const u8) callconv(.c) c_int;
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
var api_loaded = false;

var api_cell: ?SqliteApi = null;
var api_error: ?anyerror = null;
extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?windows.HANDLE, windows.DWORD) callconv(.winapi) ?windows.HMODULE;
extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hLibModule: windows.HMODULE) callconv(.winapi) windows.BOOL;
extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, [*]u16, windows.DWORD) callconv(.winapi) windows.DWORD;
extern "kernel32" fn CreateDirectoryW([*:0]const u16, ?*anyopaque) callconv(.winapi) windows.BOOL;

fn loadApi() void {
    
    if (builtin.os.tag != .windows) {
        api_error = error.UnsupportedOs;
        return;
    }

    const system32_only = 0x00000800;
    const handle = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("winsqlite3.dll"), null, system32_only) orelse {
        api_error = error.SqliteDllNotFound;
        return;
    };
    defer if (api_cell == null) {
        _ = FreeLibrary(handle);
    };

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
    id: i64 = 0,
    has_browser_visits: bool = false,
    started_at_ms: i64 = 0,
    duration_ms: i64 = 0,
};

pub const BrowserVisit = struct {
    url_buf: [8192]u8 = undefined,
    url_len: usize = 0,
    duration_ms: i64 = 0,

    pub fn url(self: *const BrowserVisit) []const u8 {
        return self.url_buf[0..self.url_len];
    }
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
        \\CREATE INDEX IF NOT EXISTS sessions_app_start ON sessions (app_path, started_at);
        \\CREATE INDEX IF NOT EXISTS sessions_start ON sessions (started_at);
        \\CREATE INDEX IF NOT EXISTS sessions_end ON sessions (ended_at);
        \\CREATE INDEX IF NOT EXISTS sessions_app_end ON sessions (app_path, ended_at);
        \\CREATE TABLE IF NOT EXISTS browser_events (
        \\  id INTEGER PRIMARY KEY,
        \\  session_id INTEGER NOT NULL REFERENCES sessions(id),
        \\  observed_at INTEGER NOT NULL,
        \\  url TEXT NOT NULL
        \\);
        \\CREATE INDEX IF NOT EXISTS browser_events_session ON browser_events(session_id, observed_at);
        \\CREATE TABLE IF NOT EXISTS browser_receiver_settings (id INTEGER PRIMARY KEY CHECK (id = 1), token TEXT NOT NULL);
        \\INSERT OR IGNORE INTO browser_receiver_settings VALUES (1, lower(hex(randomblob(16))));
    ;

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !Store {
        const sqlite = try api();
        const path_z = try allocator.dupeZ(u8, path);
        errdefer allocator.free(path_z);

        var db: ?*Sqlite3 = null;
        const rc = sqlite.open_v2(path_z.ptr, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, null);
        if (rc != SQLITE_OK or db == null) {
            if (db) |handle| _ = sqlite.close(handle);
            return error.SqliteOpenFailed;
        }

        var store: Store = .{ .db = db.?, .path_z = path_z };
        errdefer _ = sqlite.close(store.db);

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

    pub fn browserToken(self: *Store) ![32]u8 {
        const sqlite = try api();
        const stmt = try self.prepare("SELECT token FROM browser_receiver_settings WHERE id = 1");
        defer _ = sqlite.finalize(stmt);
        if (sqlite.step(stmt) != SQLITE_ROW) return error.SqliteStepFailed;
        var token: [32]u8 = undefined;
        if (copyColumnText(stmt, sqlite, 0, &token) != token.len) return error.InvalidBrowserToken;
        return token;
    }

    pub fn recordBrowserEvent(self: *Store, session_id: i64, observed_at: i64, url: []const u8) !void {
        var url_buffer: [8193]u8 = undefined;
        const url_z = try toZ(&url_buffer, url);
        const sqlite = try api();
        const stmt = try self.prepare(
            "INSERT INTO browser_events (session_id, observed_at, url) " ++
                "SELECT ?1, ?2, ?3 WHERE ?3 IS NOT " ++
                "(SELECT url FROM browser_events WHERE session_id = ?1 ORDER BY id DESC LIMIT 1)",
        );
        defer _ = sqlite.finalize(stmt);
        if (sqlite.bind_int64(stmt, 1, session_id) != SQLITE_OK or
            sqlite.bind_int64(stmt, 2, observed_at) != SQLITE_OK or
            sqlite.bind_text(stmt, 3, url_z.ptr, @intCast(url.len), @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK)
            return error.SqliteBindFailed;
        if (sqlite.step(stmt) != SQLITE_DONE) return error.SqliteStepFailed;
    }

    fn prepare(self: *Store, sql: [*:0]const u8) !*Sqlite3Stmt {
        const sqlite = try api();
        var stmt: ?*Sqlite3Stmt = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, null) != SQLITE_OK) return error.SqlitePrepareFailed;
        return stmt orelse error.SqlitePrepareFailed;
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

    /// Save an absolute checkpoint so retrying the same write cannot double-count time.
    pub fn saveCheckpoint(self: *Store, session_id: i64, duration_ms: i64, ended_at_ms: i64) !void {
        const sqlite = try api();
        const sql =
            \\UPDATE sessions
            \\SET duration_ms = ?1,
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
    pub fn weeklyAppTotals(self: *Store, since_ms: i64, until_ms: i64, out: []AppTotal) !usize {
        const sqlite = try api();
        const sql =
            \\WITH recent AS (
            \\    SELECT app_path, app_name, started_at, ended_at, duration_ms
            \\    FROM sessions WHERE started_at >= ?1 AND started_at <= ?2
            \\    UNION ALL
            \\    SELECT app_path, app_name, started_at, ended_at, duration_ms
            \\    FROM sessions WHERE ended_at > ?1 AND started_at < ?1
            \\)
            \\SELECT app_path, app_name, SUM(MIN(duration_ms, MAX(0, MIN(COALESCE(ended_at, started_at), ?2) - MAX(started_at, ?1)))) AS total
            \\FROM recent
            \\GROUP BY app_path
            \\ORDER BY total DESC
            \\LIMIT ?3
        ;
        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        if (sqlite.bind_int64(stmt, 1, since_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 2, until_ms) != SQLITE_OK or sqlite.bind_int64(stmt, 3, @intCast(out.len)) != SQLITE_OK) return error.SqliteBindFailed;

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

    pub const ReportRange = struct {
        start_ms: i64,
        end_ms: i64,
        total_ms: i64 = 0,
    };

    /// Fill totals for contiguous, chronological ranges using one pass over overlapping sessions.
    pub fn appDurationsInRanges(self: *Store, app_path: []const u8, ranges: []ReportRange) !void {
        if (ranges.len == 0) return;
        const sqlite = try api();
        const stmt = try self.prepare(
            \\SELECT MAX(started_at, ended_at - duration_ms), ended_at
            \\FROM sessions
            \\WHERE app_path = ?1 AND started_at >= ?2 AND started_at < ?3 AND ended_at > ?2
            \\UNION ALL
            \\SELECT MAX(started_at, ended_at - duration_ms), ended_at
            \\FROM sessions
            \\WHERE app_path = ?1 AND ended_at > ?2 AND started_at < ?2
        );
        defer _ = sqlite.finalize(stmt);

        var path_buf: [513]u8 = undefined;
        const path_z = try toZ(&path_buf, app_path);
        if (sqlite.bind_text(stmt, 1, path_z.ptr, -1, @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK or
            sqlite.bind_int64(stmt, 2, ranges[0].start_ms) != SQLITE_OK or
            sqlite.bind_int64(stmt, 3, ranges[ranges.len - 1].end_ms) != SQLITE_OK) return error.SqliteBindFailed;

        for (ranges) |*range| range.total_ms = 0;
        while (true) {
            switch (sqlite.step(stmt)) {
                SQLITE_DONE => return,
                SQLITE_ROW => {
                    const start_ms = sqlite.column_int64(stmt, 0);
                    const end_ms = sqlite.column_int64(stmt, 1);
                    for (ranges) |*range| {
                        range.total_ms += @max(0, @min(end_ms, range.end_ms) - @max(start_ms, range.start_ms));
                    }
                },
                else => return error.SqliteStepFailed,
            }
        }
    }

    /// Sessions for one app since `since_ms`, most recent first.
    pub fn sessionsForApp(self: *Store, app_path: []const u8, since_ms: i64, until_ms: i64, out: []SessionInfo) !usize {
        const sqlite = try api();
        const sql =
            \\WITH recent AS (
            \\    SELECT id, started_at, ended_at, duration_ms
            \\    FROM sessions WHERE app_path = ?1 AND started_at >= ?2 AND started_at <= ?3
            \\    UNION ALL
            \\    SELECT id, started_at, ended_at, duration_ms
            \\    FROM sessions WHERE app_path = ?1 AND ended_at > ?2 AND started_at < ?2
            \\)
            \\SELECT MAX(started_at, ?2),
            \\       MIN(duration_ms, MAX(0, MIN(COALESCE(ended_at, started_at), ?3) - MAX(started_at, ?2))),
            \\       id, EXISTS(SELECT 1 FROM browser_events WHERE session_id = recent.id)
            \\FROM recent
            \\ORDER BY started_at DESC, id DESC
            \\LIMIT ?4
        ;
        var stmt: ?*Sqlite3Stmt = null;
        var tail: ?[*:0]const u8 = null;
        if (sqlite.prepare_v2(self.db, sql, -1, &stmt, &tail) != SQLITE_OK) {
            std.debug.print("sqlite prepare failed: {s}\n", .{sqlite.errmsg(self.db)});
            return error.SqlitePrepareFailed;
        }
        defer _ = sqlite.finalize(stmt);

        var path_buf: [513]u8 = undefined;
        const path_z = try toZ(&path_buf, app_path);
        if (sqlite.bind_text(stmt, 1, path_z.ptr, -1, @ptrFromInt(@as(usize, @bitCast(SQLITE_TRANSIENT)))) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 2, since_ms) != SQLITE_OK) return error.SqliteBindFailed;
        if (sqlite.bind_int64(stmt, 3, until_ms) != SQLITE_OK or sqlite.bind_int64(stmt, 4, @intCast(out.len)) != SQLITE_OK) return error.SqliteBindFailed;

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
                .id = sqlite.column_int64(stmt, 2),
                .has_browser_visits = sqlite.column_int64(stmt, 3) != 0,
            };
            count += 1;
        }
        return count;
    }

    pub fn browserVisits(self: *Store, session_id: i64, since_ms: i64, offset: usize, out: []BrowserVisit) !usize {
        const sqlite = try api();
        const stmt = try self.prepare(
            \\WITH timeline AS (
            \\    SELECT e.url, e.observed_at, e.id,
            \\           LEAD(e.observed_at) OVER (ORDER BY e.observed_at, e.id) AS next_at,
            \\           MAX(s.started_at, COALESCE(s.ended_at, s.started_at) - s.duration_ms, ?2) AS begins,
            \\           COALESCE(s.ended_at, s.started_at) AS ends
            \\    FROM browser_events e JOIN sessions s ON s.id = e.session_id
            \\    WHERE e.session_id = ?1
            \\)
            \\SELECT url, MAX(0, MIN(COALESCE(next_at, ends), ends) - MAX(observed_at, begins))
            \\FROM timeline
            \\WHERE COALESCE(next_at, MAX(ends, observed_at)) >= begins
            \\ORDER BY observed_at, id
            \\LIMIT ?3 OFFSET ?4
        );
        defer _ = sqlite.finalize(stmt);
        if (sqlite.bind_int64(stmt, 1, session_id) != SQLITE_OK or
            sqlite.bind_int64(stmt, 2, since_ms) != SQLITE_OK or
            sqlite.bind_int64(stmt, 3, @intCast(out.len)) != SQLITE_OK or
            sqlite.bind_int64(stmt, 4, @intCast(offset)) != SQLITE_OK) return error.SqliteBindFailed;
        var count: usize = 0;
        while (count < out.len) : (count += 1) {
            switch (sqlite.step(stmt)) {
                SQLITE_DONE => break,
                SQLITE_ROW => {
                    out[count].url_len = copyColumnText(stmt, sqlite, 0, &out[count].url_buf);
                    out[count].duration_ms = sqlite.column_int64(stmt, 1);
                },
                else => return error.SqliteStepFailed,
            }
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
    if (builtin.os.tag != .windows) return error.UnsupportedOs;
    var path: [1024]u16 = undefined;
    const directory = std.unicode.utf8ToUtf16LeStringLiteral("\\donitor");
    const filename = std.unicode.utf8ToUtf16LeStringLiteral("\\donitor.db");
    const name = std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA");
    const len = GetEnvironmentVariableW(name, &path, path.len);
    if (len == 0) return error.LocalAppDataUnavailable;
    if (len + directory.len + filename.len >= path.len or buf.len == 0) return error.PathTooLong;

    const dir_len = len + directory.len;
    @memcpy(path[len..dir_len], directory);
    path[dir_len] = 0;
    _ = CreateDirectoryW(path[0..dir_len :0], null);

    const full_len = dir_len + filename.len;
    @memcpy(path[dir_len..full_len], filename);
    const utf8_len = try std.unicode.utf16LeToUtf8(buf[0 .. buf.len - 1], path[0..full_len]);
    buf[utf8_len] = 0;
    return buf[0..utf8_len :0];
}

test "appNameFromPath strips exe" {
    try std.testing.expectEqualStrings("Code", appNameFromPath("C:\\Users\\me\\AppData\\Local\\Programs\\Microsoft VS Code\\Code.exe"));
    try std.testing.expectEqualStrings("notes", appNameFromPath("/Applications/notes"));
}

test "weekly usage includes overlap and chart totals ignore the session list limit" {
    const allocator = std.testing.allocator;
    var store = try Store.open(allocator, ":memory:");
    defer store.close(allocator);

    try std.testing.expectError(error.SqliteOpenFailed, Store.open(allocator, "."));
    const first = try store.startSession("editor.exe", "editor", 0);
    try store.saveCheckpoint(first, 100, 100);
    // Retrying the same checkpoint must preserve the window totals.
    try store.saveCheckpoint(first, 100, 100);
    const old = try store.startSession("editor.exe", "editor", -100);
    try store.saveCheckpoint(old, 190, 90);
    for (100..165) |started_at| {
        const start: i64 = @intCast(started_at);
        const session = try store.startSession("editor.exe", "editor", start);
        try store.saveCheckpoint(session, 1, start + 1);
    }

    const future = try store.startSession("editor.exe", "editor", 166);
    try store.saveCheckpoint(future, 20, 186);
    var apps: [1]AppTotal = undefined;
    try std.testing.expectEqual(@as(usize, 1), try store.weeklyAppTotals(90, 165, &apps));
    try std.testing.expectEqual(@as(i64, 75), apps[0].total_ms);
    var sessions: [60]SessionInfo = undefined;
    try std.testing.expectEqual(sessions.len, try store.sessionsForApp("editor.exe", 90, 165, &sessions));
    var ranges = [_]Store.ReportRange{
        .{ .start_ms = 90, .end_ms = 101 },
        .{ .start_ms = 101, .end_ms = 165 },
    };
    try store.appDurationsInRanges("editor.exe", &ranges);
    try std.testing.expectEqual(@as(i64, 11), ranges[0].total_ms);
    try std.testing.expectEqual(@as(i64, 64), ranges[1].total_ms);
}

test "browser events belong to sessions and repeated reports are deduplicated" {
    var store = try Store.open(std.testing.allocator, ":memory:");
    defer store.close(std.testing.allocator);
    const first = try store.startSession("chrome.exe", "chrome", 1);
    const second = try store.startSession("chrome.exe", "chrome", 2);
    const token = try store.browserToken();
    try std.testing.expectEqualStrings(&token, &(try store.browserToken()));
    try store.recordBrowserEvent(first, 1, "https://example.test/one");
    try store.recordBrowserEvent(first, 2, "https://example.test/one");
    try store.recordBrowserEvent(first, 3, "https://example.test/two");
    try store.recordBrowserEvent(second, 4, "https://example.test/two");
    const sqlite = try api();
    const statement = try store.prepare("SELECT session_id, count(*) FROM browser_events GROUP BY session_id ORDER BY session_id");
    defer _ = sqlite.finalize(statement);
    try std.testing.expectEqual(SQLITE_ROW, sqlite.step(statement));
    try std.testing.expectEqual(first, sqlite.column_int64(statement, 0));
    try std.testing.expectEqual(@as(i64, 2), sqlite.column_int64(statement, 1));
    try std.testing.expectEqual(SQLITE_ROW, sqlite.step(statement));
    try std.testing.expectEqual(second, sqlite.column_int64(statement, 0));
    try std.testing.expectEqual(@as(i64, 1), sqlite.column_int64(statement, 1));
    try std.testing.expectEqual(SQLITE_DONE, sqlite.step(statement));
    try store.saveCheckpoint(first, 9, 10);
    var visits: [2]BrowserVisit = undefined;
    try std.testing.expectEqual(@as(usize, 2), try store.browserVisits(first, 2, 0, &visits));
    try std.testing.expectEqualStrings("https://example.test/one", visits[0].url());
    try std.testing.expectEqual(@as(i64, 1), visits[0].duration_ms);
    try std.testing.expectEqualStrings("https://example.test/two", visits[1].url());
    try std.testing.expectEqual(@as(i64, 7), visits[1].duration_ms);
    try std.testing.expectEqual(@as(usize, 1), try store.browserVisits(second, 0, 0, &visits));
    try std.testing.expectEqual(@as(i64, 0), visits[0].duration_ms);
}
