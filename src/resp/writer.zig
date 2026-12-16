const std = @import("std");
const StreamEntry = @import("../store/store.zig").StreamEntry;

pub const ok = "+OK\r\n";
pub const pong = "+PONG\r\n";
pub const nil = "$-1\r\n";
pub const nil_array = "*-1\r\n";
pub const err_unknown = "-ERR unknown command\r\n";
pub const err_args = "-ERR wrong number of arguments\r\n";
pub const err_parse = "-ERR parse error\r\n";
pub const err_xadd_not_greater = "-ERR The ID specified in XADD is equal or smaller than the target stream top item\r\n";
pub const err_xadd_zero = "-ERR The ID specified in XADD must be greater than 0-0\r\n";
pub const err_invalid_id = "-ERR Invalid stream ID specified as stream command argument\r\n";
pub const err_timeout = "-ERR timeout is not an integer or out of range\r\n";

pub fn bulkString(out: []u8, s: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(out, "${d}\r\n{s}\r\n", .{ s.len, s }) catch return null;
}

pub const emptyArray = "*0\r\n";

pub fn integer(out: []u8, n: usize) ?[]const u8 {
    return std.fmt.bufPrint(out, ":{d}\r\n", .{n}) catch return null;
}

pub fn array(out: []u8, items: []const []const u8) ?[]const u8 {
    var written: usize = 0;
    written += (std.fmt.bufPrint(out[written..], "*{d}\r\n", .{items.len}) catch return null).len;
    for (items) |item| {
        written += (std.fmt.bufPrint(out[written..], "${d}\r\n{s}\r\n", .{ item.len, item }) catch return null).len;
    }
    return out[0..written];
}

/// Encodes entries as an array of `[id, [field, value, ...]]`.
pub fn streamEntries(w: *std.Io.Writer, entries: []const StreamEntry) std.Io.Writer.Error!void {
    try w.print("*{d}\r\n", .{entries.len});
    for (entries) |e| {
        try w.print("*2\r\n${d}\r\n{s}\r\n*{d}\r\n", .{ e.id.len, e.id, e.fields.len });
        for (e.fields) |f| {
            try w.print("${d}\r\n{s}\r\n", .{ f.len, f });
        }
    }
}
