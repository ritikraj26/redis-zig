const std = @import("std");
const Command = @import("../resp/parser.zig").Command;
const Stream = @import("../store/store.zig").Stream;
const writer = @import("../resp/writer.zig");

const Bound = struct { ms: u64, seq: ?u64 };

// `<ms>` or `<ms>-<seq>`; a missing sequence is filled in by the caller.
fn parseBound(s: []const u8) ?Bound {
    const dash = std.mem.indexOfScalar(u8, s, '-') orelse {
        return .{ .ms = std.fmt.parseInt(u64, s, 10) catch return null, .seq = null };
    };
    return .{
        .ms = std.fmt.parseInt(u64, s[0..dash], 10) catch return null,
        .seq = std.fmt.parseInt(u64, s[dash + 1 ..], 10) catch return null,
    };
}

pub fn handle(cmd: Command, out: []u8, stream: *Stream) ?[]const u8 {
    // XRANGE key start end
    if (cmd.args_len != 3) return writer.err_args;

    const start = if (std.mem.eql(u8, cmd.args[1], "-"))
        Bound{ .ms = 0, .seq = 0 }
    else
        parseBound(cmd.args[1]) orelse return writer.err_invalid_id;
    const end = if (std.mem.eql(u8, cmd.args[2], "+"))
        Bound{ .ms = std.math.maxInt(u64), .seq = std.math.maxInt(u64) }
    else
        parseBound(cmd.args[2]) orelse return writer.err_invalid_id;

    const entries = stream.xrange(
        cmd.args[0],
        start.ms,
        start.seq orelse 0,
        end.ms,
        end.seq orelse std.math.maxInt(u64),
    ) catch return null;
    defer stream.allocator.free(entries);

    var w = std.Io.Writer.fixed(out);
    w.print("*{d}\r\n", .{entries.len}) catch return null;
    for (entries) |e| {
        w.print("*2\r\n${d}\r\n{s}\r\n*{d}\r\n", .{ e.id.len, e.id, e.fields.len }) catch return null;
        for (e.fields) |f| {
            w.print("${d}\r\n{s}\r\n", .{ f.len, f }) catch return null;
        }
    }
    return w.buffered();
}
