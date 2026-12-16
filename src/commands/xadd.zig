const Command = @import("../resp/parser.zig").Command;
const Stream = @import("../store/store.zig").Stream;
const writer = @import("../resp/writer.zig");

pub fn handle(cmd: Command, out: []u8, stream: *Stream) ?[]const u8 {
    // XADD key id field value [field value ...]
    if (cmd.args_len < 4 or cmd.args_len % 2 != 0) return writer.err_args;

    const id = cmd.args[1];
    stream.xadd(cmd.args[0], id, cmd.args[2..cmd.args_len]) catch return null;
    return writer.bulkString(out, id);
}
