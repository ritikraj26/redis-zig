const std = @import("std");
const parser = @import("../resp/parser.zig");
const writer = @import("../resp/writer.zig");
const Store = @import("../store/store.zig").Store;
const List = @import("../store/store.zig").List;
const Stream = @import("../store/store.zig").Stream;
const ping = @import("ping.zig");
const echo = @import("echo.zig");
const set = @import("set.zig");
const get = @import("get.zig");
const rpush = @import("rpush.zig");
const lpush = @import("lpush.zig");
const type_cmd = @import("type.zig");
const lrange = @import("lrange.zig");
const llen = @import("llen.zig");
const lpop = @import("lpop.zig");
const blpop = @import("blpop.zig");
const xadd = @import("xadd.zig");
const xrange = @import("xrange.zig");
const xread = @import("xread.zig");

pub fn dispatch(data: []const u8, out: []u8, store: *Store, list: *List, stream: *Stream) ?[]const u8 {
    const cmd = parser.parse(data) orelse return null;

    if (std.ascii.eqlIgnoreCase(cmd.name, "ping")) {
        return ping.handle(cmd, out, store);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "echo")) {
        return echo.handle(cmd, out, store);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "set")) {
        return set.handle(cmd, out, store);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "get")) {
        return get.handle(cmd, out, store);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "rpush")) {
        return rpush.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "lpush")) {
        return lpush.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "lrange")) {
        return lrange.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "llen")) {
        return llen.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "lpop")) {
        return lpop.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "blpop")) {
        return blpop.handle(cmd, out, store, list);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "type")) {
        return type_cmd.handle(cmd, out, store, list, stream);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "xadd")) {
        return xadd.handle(cmd, out, stream);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "xrange")) {
        return xrange.handle(cmd, out, stream);
    } else if (std.ascii.eqlIgnoreCase(cmd.name, "xread")) {
        return xread.handle(cmd, out, stream);
    }

    return writer.err_unknown;
}
