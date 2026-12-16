const std = @import("std");
const parser = @import("../resp/parser.zig");
const Command = parser.Command;
const Stream = @import("../store/store.zig").Stream;
const StreamEntry = @import("../store/store.zig").StreamEntry;
const writer = @import("../resp/writer.zig");
const parseBound = @import("xrange.zig").parseBound;
const Bound = @import("xrange.zig").Bound;

const max_streams = (parser.MAX_ARGS - 1) / 2;
const max_u64 = std.math.maxInt(u64);

const Range = struct { start_ms: u64, start_seq: u64, end_ms: u64, end_seq: u64 };

// XREAD is exclusive, so the range starts at the ID right after the one given.
fn rangeAfter(id: Bound) Range {
    var r = Range{ .start_ms = id.ms, .start_seq = id.seq orelse 0, .end_ms = max_u64, .end_seq = max_u64 };
    if (r.start_seq < max_u64) {
        r.start_seq += 1;
    } else if (r.start_ms < max_u64) {
        r.start_ms += 1;
        r.start_seq = 0;
    } else {
        // Nothing is greater than the maximum ID, so use an empty range.
        r.end_ms = 0;
        r.end_seq = 0;
    }
    return r;
}

pub fn handle(cmd: Command, out: []u8, stream: *Stream) ?[]const u8 {
    // XREAD [BLOCK ms] STREAMS key [key ...] id [id ...]
    var args = cmd.args[0..cmd.args_len];
    var block_ms: ?u64 = null;
    if (args.len >= 2 and std.ascii.eqlIgnoreCase(args[0], "block")) {
        block_ms = std.fmt.parseInt(u64, args[1], 10) catch return writer.err_timeout;
        args = args[2..];
    }
    if (args.len < 3 or (args.len - 1) % 2 != 0 or !std.ascii.eqlIgnoreCase(args[0], "streams")) {
        return writer.err_args;
    }

    const count = (args.len - 1) / 2;
    const keys = args[1 .. 1 + count];
    var ranges: [max_streams]Range = undefined;
    for (keys, args[1 + count ..], 0..) |key, id_str, i| {
        // `$` means only entries added after this command arrives.
        const id = if (std.mem.eql(u8, id_str, "$")) blk: {
            const last = stream.lastId(key);
            break :blk Bound{ .ms = last.ms, .seq = last.seq };
        } else parseBound(id_str) orelse return writer.err_invalid_id;
        ranges[i] = rangeAfter(id);
    }

    // BLOCK 0 waits indefinitely.
    const deadline: ?i128 = if (block_ms) |ms|
        (if (ms > 0) std.time.nanoTimestamp() + @as(i128, ms) * std.time.ns_per_ms else null)
    else
        null;

    while (true) {
        const seen = stream.addCount();

        var results: [max_streams][]StreamEntry = undefined;
        var filled: usize = 0;
        defer for (results[0..filled]) |r| stream.allocator.free(r);

        var non_empty: usize = 0;
        for (keys, ranges[0..count]) |key, r| {
            results[filled] = stream.xrange(key, r.start_ms, r.start_seq, r.end_ms, r.end_seq) catch return null;
            if (results[filled].len > 0) non_empty += 1;
            filled += 1;
        }

        if (non_empty > 0) {
            var w = std.Io.Writer.fixed(out);
            w.print("*{d}\r\n", .{non_empty}) catch return null;
            for (keys, results[0..filled]) |key, entries| {
                if (entries.len == 0) continue;
                w.print("*2\r\n${d}\r\n{s}\r\n", .{ key.len, key }) catch return null;
                writer.streamEntries(&w, entries) catch return null;
            }
            return w.buffered();
        }

        if (block_ms == null) return writer.nil_array;
        var timeout_ns: ?u64 = null;
        if (deadline) |d| {
            const now = std.time.nanoTimestamp();
            if (now >= d) return writer.nil_array;
            timeout_ns = @intCast(d - now);
        }
        stream.waitForAdd(seen, timeout_ns);
    }
}
