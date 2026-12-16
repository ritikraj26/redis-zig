const std = @import("std");
const Command = @import("../resp/parser.zig").Command;
const Stream = @import("../store/store.zig").Stream;
const writer = @import("../resp/writer.zig");
const parseBound = @import("xrange.zig").parseBound;

pub fn handle(cmd: Command, out: []u8, stream: *Stream) ?[]const u8 {
    // XREAD STREAMS key id
    if (cmd.args_len != 3 or !std.ascii.eqlIgnoreCase(cmd.args[0], "streams")) return writer.err_args;

    const key = cmd.args[1];
    const id = parseBound(cmd.args[2]) orelse return writer.err_invalid_id;

    // XREAD is exclusive, so start from the ID right after the one given.
    var start_ms = id.ms;
    var start_seq = id.seq orelse 0;
    if (start_seq == std.math.maxInt(u64)) {
        if (start_ms == std.math.maxInt(u64)) return writer.nil_array;
        start_ms += 1;
        start_seq = 0;
    } else {
        start_seq += 1;
    }

    const entries = stream.xrange(key, start_ms, start_seq, std.math.maxInt(u64), std.math.maxInt(u64)) catch return null;
    defer stream.allocator.free(entries);
    if (entries.len == 0) return writer.nil_array;

    var w = std.Io.Writer.fixed(out);
    w.print("*1\r\n*2\r\n${d}\r\n{s}\r\n", .{ key.len, key }) catch return null;
    writer.streamEntries(&w, entries) catch return null;
    return w.buffered();
}
