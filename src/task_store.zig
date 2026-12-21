const std = @import("std");
const storage = @import("storage.zig");
const sqlite = storage.sqlite;
const c = @cImport({
    @cInclude("macos_app.h");
});

pub const Event = c.MZTaskEvent;

// Optional data must never make the primary database migration fail. Create
// the log only on the first opted-in write, inside its transaction.
fn exists(db: *storage.Db) !bool {
    const stmt = try db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='task_events';");
    defer _ = sqlite.sqlite3_finalize(stmt);
    return storage.stepRow(stmt);
}

pub fn save(db: *storage.Db, event: Event, hash: []const u8) !void {
    if (event.token <= 0 or hash.len == 0 or (event.stage != c.MZ_TASK_CHOSEN and event.stage != c.MZ_TASK_COPY)) return error.InvalidTaskEvent;
    try db.exec("BEGIN IMMEDIATE;");
    errdefer db.exec("ROLLBACK;") catch {};
    try db.exec(
        \\CREATE TABLE IF NOT EXISTS task_events (
        \\ id INTEGER PRIMARY KEY, token INTEGER NOT NULL UNIQUE,
        \\ item INTEGER NOT NULL REFERENCES history_items(id) ON DELETE CASCADE,
        \\ previous INTEGER REFERENCES history_items(id) ON DELETE SET NULL,
        \\ rejected INTEGER REFERENCES history_items(id) ON DELETE SET NULL,
        \\ stamp INTEGER NOT NULL, app INTEGER NOT NULL, site INTEGER NOT NULL,
        \\ page INTEGER NOT NULL, field INTEGER NOT NULL, shape INTEGER NOT NULL,
        \\ stage INTEGER NOT NULL, manual INTEGER NOT NULL, rank INTEGER NOT NULL
        \\);
        \\CREATE INDEX IF NOT EXISTS task_events_item ON task_events(item);
        \\CREATE INDEX IF NOT EXISTS task_events_previous ON task_events(previous);
        \\CREATE INDEX IF NOT EXISTS task_events_rejected ON task_events(rejected);
    );
    const stmt = try db.prepare(
        \\INSERT INTO task_events(token,item,previous,rejected,stamp,app,site,page,field,shape,stage,manual,rank)
        \\SELECT ?1,id,(SELECT id FROM history_items WHERE id=?3),(SELECT id FROM history_items WHERE id=?4),
        \\       ?5,?6,?7,?8,?9,?10,?11,?12,?13
        \\FROM history_items WHERE hash=?14 AND (?2=0 OR id=?2);
    );
    defer _ = sqlite.sqlite3_finalize(stmt);
    inline for (std.meta.fields(Event), 1..) |field, index| {
        _ = sqlite.sqlite3_bind_int64(stmt, index, @field(event, field.name));
    }
    try storage.bindText(stmt, 14, hash);
    try storage.stepDone(stmt);
    if (sqlite.sqlite3_changes(db.handle) == 0) return error.StaleTaskItem;
    try db.exec(std.fmt.comptimePrint(
        \\DELETE FROM task_events WHERE id <= (SELECT MAX(id) FROM task_events) - {d};
    , .{c.MZ_TASK_MAX_EVENTS}));
    try db.exec("COMMIT;");
}

pub fn advance(db: *storage.Db, token: i64, stage: c_int) !void {
    if (stage < c.MZ_TASK_WRITTEN or stage > c.MZ_TASK_OBSERVED) return error.InvalidTaskStage;
    const stmt = try db.prepare("UPDATE task_events SET stage=?2 WHERE token=?1 AND stage=?2-1;");
    defer _ = sqlite.sqlite3_finalize(stmt);
    _ = sqlite.sqlite3_bind_int64(stmt, 1, token);
    _ = sqlite.sqlite3_bind_int(stmt, 2, stage);
    try storage.stepDone(stmt);
    if (sqlite.sqlite3_changes(db.handle) == 0) return error.StaleTaskEvent;
}

pub fn load(db: *storage.Db, out: []Event) !usize {
    if (!try exists(db)) return 0;
    const stmt = try db.prepare(
        \\SELECT token,item,previous,rejected,stamp,app,site,page,field,shape,stage,manual,rank
        \\FROM task_events ORDER BY id DESC LIMIT ?1;
    );
    defer _ = sqlite.sqlite3_finalize(stmt);
    _ = sqlite.sqlite3_bind_int64(stmt, 1, @intCast(@min(out.len, c.MZ_TASK_MAX_EVENTS)));
    var count: usize = 0;
    while (try storage.stepRow(stmt)) : (count += 1) {
        inline for (std.meta.fields(Event), 0..) |field, index| {
            @field(out[count], field.name) = std.math.cast(field.type, sqlite.sqlite3_column_int64(stmt, index)) orelse return error.InvalidTaskEvent;
        }
    }
    return count;
}

pub fn forget(db: *storage.Db) !void {
    if (try exists(db)) try db.exec("DELETE FROM task_events;");
}

test "local task log is opt-in, bounded to live rows and advances only in order" {
    var db = try storage.Db.open(":memory:");
    defer db.close();
    try db.migrate();
    var records: [3]Event = undefined;
    try std.testing.expectEqual(@as(usize, 0), try load(&db, &records));
    try std.testing.expect(!try exists(&db));
    const a = [_]u8{'a'} ** 64;
    const b = [_]u8{'b'} ** 64;
    try std.testing.expect(try db.insertImported(&.{}, &a, "first", "app", "", 1, 1, 1, .text));
    try std.testing.expect(try db.insertImported(&.{}, &b, "second", "app", "pin", 1, 1, 1, .text));
    const choice: Event = .{ .item = 2, .previous = 1, .rejected = 1, .token = 54, .app = 41, .site = 11, .page = 9, .field = 77, .shape = 5, .stamp = 50, .manual = 1, .rank = 32 };
    try std.testing.expectError(error.StaleTaskItem, save(&db, choice, &a));
    try save(&db, choice, &b);
    try std.testing.expectError(error.StaleTaskEvent, advance(&db, 54, c.MZ_TASK_OBSERVED));
    try advance(&db, 54, c.MZ_TASK_WRITTEN);
    try advance(&db, 54, c.MZ_TASK_POSTED);
    try advance(&db, 54, c.MZ_TASK_OBSERVED);
    try save(&db, .{ .token = 55, .stage = c.MZ_TASK_COPY }, &a);
    try std.testing.expectEqual(@as(usize, 2), try load(&db, &records));
    try std.testing.expectEqual(@as(i64, 1), records[0].item);
    var observed = choice;
    observed.stage = c.MZ_TASK_OBSERVED;
    try std.testing.expectEqual(observed, records[1]);
    try db.clearUnpinned();
    try std.testing.expectEqual(@as(usize, 1), try load(&db, &records));
    try std.testing.expectEqual(@as(i64, 0), records[0].previous);
    try std.testing.expectEqual(@as(i64, 0), records[0].rejected);
    try forget(&db);
    try std.testing.expectEqual(@as(usize, 0), try load(&db, &records));
    try std.testing.expectError(error.StaleTaskEvent, advance(&db, 54, c.MZ_TASK_WRITTEN));
    try save(&db, choice, &b);
    try db.clearAll();
    try std.testing.expectEqual(@as(usize, 0), try load(&db, &records));
}
