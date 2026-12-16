const std = @import("std");
const parser = @import("../resp/parser.zig");
const Command = parser.Command;
const Stream = @import("../store/store.zig").Stream;
const StreamEntry = @import("../store/store.zig").StreamEntry;
const writer = @import("../resp/writer.zig");
const parseBound = @import("xrange.zig").parseBound;

const max_streams = (parser.MAX_ARGS - 1) / 2;
const max_u64 = std.math.maxInt(u64);

pub fn handle(cmd: Command, out: []u8, stream: *Stream) ?[]const u8 {
    // XREAD STREAMS key [key ...] id [id ...]
    if (cmd.args_len < 3 or (cmd.args_len - 1) % 2 != 0 or !std.ascii.eqlIgnoreCase(cmd.args[0], "streams")) {
        return writer.err_args;
    }

    const count = (cmd.args_len - 1) / 2;
    const keys = cmd.args[1 .. 1 + count];
    const ids = cmd.args[1 + count .. cmd.args_len];

    var results: [max_streams][]StreamEntry = undefined;
    var filled: usize = 0;
    defer for (results[0..filled]) |r| stream.allocator.free(r);

    var non_empty: usize = 0;
    for (keys, ids) |key, id_str| {
        const id = parseBound(id_str) orelse return writer.err_invalid_id;

        // XREAD is exclusive, so start from the ID right after the one given.
        var start_ms = id.ms;
        var start_seq = id.seq orelse 0;
        var end_ms: u64 = max_u64;
        var end_seq: u64 = max_u64;
        if (start_seq < max_u64) {
            start_seq += 1;
        } else if (start_ms < max_u64) {
            start_ms += 1;
            start_seq = 0;
        } else {
            // Nothing is greater than the maximum ID, so use an empty range.
            end_ms = 0;
            end_seq = 0;
        }

        results[filled] = stream.xrange(key, start_ms, start_seq, end_ms, end_seq) catch return null;
        if (results[filled].len > 0) non_empty += 1;
        filled += 1;
    }
    if (non_empty == 0) return writer.nil_array;

    var w = std.Io.Writer.fixed(out);
    w.print("*{d}\r\n", .{non_empty}) catch return null;
    for (keys, results[0..filled]) |key, entries| {
        if (entries.len == 0) continue;
        w.print("*2\r\n${d}\r\n{s}\r\n", .{ key.len, key }) catch return null;
        writer.streamEntries(&w, entries) catch return null;
    }
    return w.buffered();
}
