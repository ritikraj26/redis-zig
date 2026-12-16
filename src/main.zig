const std = @import("std");
const Store = @import("store/store.zig").Store;
const List = @import("store/store.zig").List;
const Stream = @import("store/store.zig").Stream;
const server = @import("server/server.zig");

var gpa = std.heap.GeneralPurposeAllocator(.{}){};

pub fn main() !void {
    var store = Store.init(gpa.allocator());
    defer store.deinit();
    var list = List.init(gpa.allocator());
    defer list.deinit();
    var stream = Stream.init(gpa.allocator());
    defer stream.deinit();
    try server.run(&store, &list, &stream);
}
