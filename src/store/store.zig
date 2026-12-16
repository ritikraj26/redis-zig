const std = @import("std");

pub const Entry = struct {
    value: []const u8,
    expires_at_ms: ?i64, // absolute unix time in milliseconds, null = no expiry

    pub fn isExpired(self: Entry) bool {
        const exp = self.expires_at_ms orelse return false;
        return std.time.milliTimestamp() >= exp;
    }
};

pub const Store = struct {
    map: std.StringHashMap(Entry),
    mutex: std.Thread.Mutex,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) Store {
        return .{
            .map = std.StringHashMap(Entry).init(allocator),
            .mutex = .{},
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Store) void {
        self.map.deinit();
    }

    pub fn get(self: *Store, key: []const u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const entry = self.map.get(key) orelse return null;
        if (entry.isExpired()) return null;
        return entry.value;
    }

    pub fn hasKey(self: *Store, key: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        const entry = self.map.get(key) orelse return false;
        return !entry.isExpired();
    }

    pub fn set(self: *Store, key: []const u8, val: []const u8) !void {
        try self.setWithTTL(key, val, null);
    }

    pub fn setWithTTL(self: *Store, key: []const u8, val: []const u8, ttl_ms: ?u64) !void {
        const key_copy = try self.allocator.dupe(u8, key);
        const val_copy = try self.allocator.dupe(u8, val);
        const expires_at_ms: ?i64 = if (ttl_ms) |ms|
            std.time.milliTimestamp() + @as(i64, @intCast(ms))
        else
            null;
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.map.put(key_copy, Entry{ .value = val_copy, .expires_at_ms = expires_at_ms });
    }
};

pub const Waiter = struct {
    cond: std.Thread.Condition = .{},
    resolved_key: []const u8 = undefined,
    result: ?[]const u8 = null,
};

pub const List = struct {
    map: std.StringHashMap(std.ArrayList([]const u8)),
    waiters: std.StringHashMap(std.ArrayList(*Waiter)),
    mutex: std.Thread.Mutex,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) List {
        return .{
            .map = std.StringHashMap(std.ArrayList([]const u8)).init(allocator),
            .waiters = std.StringHashMap(std.ArrayList(*Waiter)).init(allocator),
            .mutex = .{},
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *List) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.map.deinit();
        var wit = self.waiters.iterator();
        while (wit.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.waiters.deinit();
    }

    // use []const []const u8 when the storage does't need to grw, read only
    // use std.ArrayList when the storage needs to grow
    pub fn rpush(self: *List, key: []const u8, vals: []const []const u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        const result = try self.map.getOrPut(key);
        if (!result.found_existing) {
            const key_copy = try self.allocator.dupe(u8, key);
            result.key_ptr.* = key_copy;
            result.value_ptr.* = std.ArrayList([]const u8){};
        }
        for (vals) |val| {
            const val_copy = try self.allocator.dupe(u8, val);
            try result.value_ptr.append(self.allocator, val_copy);
        }
        // try result.value_ptr.append(self.allocator, val_copy);
        const len = result.value_ptr.items.len;
        self.resolveWaiters(key);
        return len;
    }

    pub fn lpush(self: *List, key: []const u8, vals: []const []const u8) !usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        const result = try self.map.getOrPut(key);
        if (!result.found_existing) {
            const key_copy = try self.allocator.dupe(u8, key);
            result.key_ptr.* = key_copy;
            result.value_ptr.* = std.ArrayList([]const u8){};
        }
        // insert each val at front left-to-right: LPUSH key a b → [b, a, ...]
        for (vals) |val| {
            const val_copy = try self.allocator.dupe(u8, val);
            try result.value_ptr.insert(self.allocator, 0, val_copy);
        }

        const len = result.value_ptr.items.len;
        self.resolveWaiters(key);
        return len;
    }

    pub fn lrange(self: *List, key: []const u8, start: i64, end: i64) ?[]const []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        const items = if (self.map.get(key)) |l| l.items else return null;
        const len = @as(i64, @intCast(items.len));
        const s = if (start < 0) @max(len + start, 0) else @min(start, len);
        const e = if (end < 0) len + end + 1 else @min(end + 1, len);
        if (s >= e) return &[_][]const u8{};
        return items[@intCast(s)..@intCast(e)];
    }

    pub fn llen(self: *List, key: []const u8) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        const items = if (self.map.get(key)) |l| l.items else return 0;
        return items.len;
    }

    pub fn hasKey(self: *List, key: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.contains(key);
    }

    pub fn lpop(self: *List, key: []const u8) ?[]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        const list_ptr = self.map.getPtr(key) orelse return null;
        if (list_ptr.items.len == 0) return null;
        return list_ptr.orderedRemove(0);
    }

    // Called while self.mutex is held. Wakes the first waiter for `key` if
    // the list has an element available.
    fn resolveWaiters(self: *List, key: []const u8) void {
        const entry = self.waiters.getEntry(key) orelse return;
        const stored_key = entry.key_ptr.*;
        const waiter_list = entry.value_ptr;
        while (waiter_list.items.len > 0) {
            const list_ptr = self.map.getPtr(key) orelse return;
            if (list_ptr.items.len == 0) return;
            const w = waiter_list.orderedRemove(0);
            const val = list_ptr.orderedRemove(0);
            w.result = val;
            w.resolved_key = stored_key;
            w.cond.signal();
        }
    }

    pub fn blpop(self: *List, keys: []const []const u8, timeout_ms: u64) ?[2][]const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();

        // Fast path: check if any key already has elements.
        for (keys) |key| {
            const list_ptr = self.map.getPtr(key) orelse continue;
            if (list_ptr.items.len > 0) {
                const val = list_ptr.orderedRemove(0);
                return .{ key, val };
            }
        }

        // Register waiter on all requested keys.
        var waiter = Waiter{};
        for (keys) |key| {
            const res = self.waiters.getOrPut(key) catch continue;
            if (!res.found_existing) {
                const key_copy = self.allocator.dupe(u8, key) catch continue;
                res.key_ptr.* = key_copy;
                res.value_ptr.* = std.ArrayList(*Waiter){};
            }
            res.value_ptr.append(self.allocator, &waiter) catch {};
        }

        // Block until an element arrives or timeout expires.
        if (timeout_ms == 0) {
            while (waiter.result == null) {
                waiter.cond.wait(&self.mutex);
            }
        } else {
            const deadline = std.time.nanoTimestamp() +
                @as(i128, @intCast(timeout_ms)) * std.time.ns_per_ms;
            while (waiter.result == null) {
                const now = std.time.nanoTimestamp();
                if (now >= deadline) break;
                const remaining: u64 = @intCast(deadline - now);
                waiter.cond.timedWait(&self.mutex, remaining) catch break;
            }
        }

        // Remove waiter from all keys (handles both resolved and timed-out cases).
        for (keys) |key| {
            const wl = self.waiters.getPtr(key) orelse continue;
            for (wl.items, 0..) |w, i| {
                if (w == &waiter) {
                    _ = wl.orderedRemove(i);
                    break;
                }
            }
        }

        if (waiter.result) |val| return .{ waiter.resolved_key, val };
        return null;
    }

    /// Pops up to `buf.len` elements from the front of the list into `buf`.
    /// Returns the number of elements actually popped.
    pub fn lpopN(self: *List, key: []const u8, buf: [][]const u8) usize {
        self.mutex.lock();
        defer self.mutex.unlock();

        const list_ptr = self.map.getPtr(key) orelse return 0;
        const n = @min(buf.len, list_ptr.items.len);
        for (0..n) |i| {
            buf[i] = list_ptr.orderedRemove(0);
        }
        return n;
    }
};

pub const StreamEntry = struct {
    id: []const u8,
    ms: u64,
    seq: u64,
    fields: []const []const u8, // flat: k1, v1, k2, v2, ...
};

pub const XaddError = error{ InvalidId, IdIsZero, IdNotGreater, OutOfMemory };

pub const Stream = struct {
    map: std.StringHashMap(std.ArrayList(StreamEntry)),
    mutex: std.Thread.Mutex,
    allocator: std.mem.Allocator,
    added: std.Thread.Condition = .{},
    add_count: u64 = 0, // bumped on every XADD so waiters can't miss one

    pub fn init(allocator: std.mem.Allocator) Stream {
        return .{
            .map = std.StringHashMap(std.ArrayList(StreamEntry)).init(allocator),
            .mutex = .{},
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Stream) void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
        }
        self.map.deinit();
    }

    /// Appends an entry to the stream at `key`, creating the stream if needed.
    /// `id` is `<ms>-<seq>`, `<ms>-*` or `*`, and must be greater than the stream's last ID.
    /// Returns the stored ID, which stays valid for the lifetime of the stream.
    pub fn xadd(self: *Stream, key: []const u8, id: []const u8, fields: []const []const u8) XaddError![]const u8 {
        const auto_id = std.mem.eql(u8, id, "*");
        var ms: u64 = 0;
        var auto_seq = auto_id;
        var seq: u64 = 0;
        if (!auto_id) {
            const dash = std.mem.indexOfScalar(u8, id, '-') orelse return error.InvalidId;
            ms = std.fmt.parseInt(u64, id[0..dash], 10) catch return error.InvalidId;
            const seq_str = id[dash + 1 ..];
            auto_seq = std.mem.eql(u8, seq_str, "*");
            if (!auto_seq) {
                seq = std.fmt.parseInt(u64, seq_str, 10) catch return error.InvalidId;
                if (ms == 0 and seq == 0) return error.IdIsZero;
            }
        }

        self.mutex.lock();
        defer self.mutex.unlock();

        const last: ?StreamEntry = if (self.map.get(key)) |entries| entries.getLastOrNull() else null;
        if (auto_id) {
            ms = @intCast(@max(std.time.milliTimestamp(), 0));
            // If the clock is behind the last entry, keep its time part so IDs stay increasing.
            if (last) |l| ms = @max(ms, l.ms);
        }
        if (auto_seq) {
            // 0-0 is invalid, so the sequence under time 0 starts at 1.
            const first_seq: u64 = if (ms == 0) 1 else 0;
            seq = if (last) |l| blk: {
                if (ms < l.ms) return error.IdNotGreater;
                if (ms > l.ms) break :blk first_seq;
                break :blk std.math.add(u64, l.seq, 1) catch return error.IdNotGreater;
            } else first_seq;
        } else if (last) |l| {
            if (ms < l.ms or (ms == l.ms and seq <= l.seq)) return error.IdNotGreater;
        }

        const id_copy = try std.fmt.allocPrint(self.allocator, "{d}-{d}", .{ ms, seq });
        const fields_copy = try self.allocator.alloc([]const u8, fields.len);
        for (fields, 0..) |f, i| {
            fields_copy[i] = try self.allocator.dupe(u8, f);
        }

        const result = try self.map.getOrPut(key);
        if (!result.found_existing) {
            result.key_ptr.* = try self.allocator.dupe(u8, key);
            result.value_ptr.* = std.ArrayList(StreamEntry){};
        }
        try result.value_ptr.append(self.allocator, .{ .id = id_copy, .ms = ms, .seq = seq, .fields = fields_copy });
        self.add_count += 1;
        self.added.broadcast();
        return id_copy;
    }

    /// Snapshot to pass to `waitForAdd`; take it before reading so no XADD is missed.
    pub fn addCount(self: *Stream) u64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.add_count;
    }

    /// Blocks until an XADD happens after `seen`, or `timeout_ns` elapses (null waits forever).
    pub fn waitForAdd(self: *Stream, seen: u64, timeout_ns: ?u64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const deadline: ?i128 = if (timeout_ns) |t| std.time.nanoTimestamp() + t else null;
        while (self.add_count == seen) {
            const d = deadline orelse {
                self.added.wait(&self.mutex);
                continue;
            };
            const now = std.time.nanoTimestamp();
            if (now >= d) return;
            self.added.timedWait(&self.mutex, @intCast(d - now)) catch return;
        }
    }

    pub fn hasKey(self: *Stream, key: []const u8) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.map.contains(key);
    }

    /// ID of the last entry at `key`, or 0-0 if the stream is empty or missing.
    pub fn lastId(self: *Stream, key: []const u8) struct { ms: u64, seq: u64 } {
        self.mutex.lock();
        defer self.mutex.unlock();
        const entries = self.map.get(key) orelse return .{ .ms = 0, .seq = 0 };
        const last = entries.getLastOrNull() orelse return .{ .ms = 0, .seq = 0 };
        return .{ .ms = last.ms, .seq = last.seq };
    }

    /// Returns entries with start <= ID <= end, in order. Caller frees the slice with `self.allocator`.
    /// The entries' `id` and `fields` are never freed or moved, so they stay valid after return.
    pub fn xrange(self: *Stream, key: []const u8, start_ms: u64, start_seq: u64, end_ms: u64, end_seq: u64) ![]StreamEntry {
        self.mutex.lock();
        defer self.mutex.unlock();

        var result = std.ArrayList(StreamEntry){};
        errdefer result.deinit(self.allocator);
        const entries = self.map.get(key) orelse return result.toOwnedSlice(self.allocator);
        for (entries.items) |e| {
            const after_start = e.ms > start_ms or (e.ms == start_ms and e.seq >= start_seq);
            const before_end = e.ms < end_ms or (e.ms == end_ms and e.seq <= end_seq);
            if (after_start and before_end) try result.append(self.allocator, e);
        }
        return result.toOwnedSlice(self.allocator);
    }
};
