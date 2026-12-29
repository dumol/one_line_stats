//! Asks Sway for the focused window over its socket. See sway-ipc(7).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const magic = "i3-ipc";
const get_tree = 4;

const Node = struct {
    name: ?[]const u8 = null,
    focused: bool = false,
    nodes: []const Node = &.{},
    floating_nodes: []const Node = &.{},
};

/// The name of the focused window, or of the workspace if that is empty.
pub fn focusedName(io: Io, arena: Allocator, socket: []const u8) ![]const u8 {
    const address = try Io.net.UnixAddress.init(socket);
    const stream = try address.connect(io);
    defer stream.close(io);

    var write_buffer: [32]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    try writer.interface.writeAll(magic);
    try writer.interface.writeInt(u32, 0, .native); // no payload
    try writer.interface.writeInt(u32, get_tree, .native);
    try writer.interface.flush();

    var read_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    if (!std.mem.eql(u8, try reader.interface.take(magic.len), magic)) return error.NotSway;
    const len = try reader.interface.takeInt(u32, .native);
    try reader.interface.discardAll(4); // the reply's type
    return parse(arena, try reader.interface.readAlloc(arena, len));
}

fn parse(arena: Allocator, tree: []const u8) ![]const u8 {
    // Window titles can hold invalid UTF-8, which the JSON parser refuses.
    const json = if (std.unicode.utf8ValidateSlice(tree))
        tree
    else
        try std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(tree)});
    const root = try std.json.parseFromSliceLeaky(Node, arena, json, .{ .ignore_unknown_fields = true });
    const name = find(root) orelse return "";
    // Keep the status on one line.
    const line = try arena.dupe(u8, std.mem.trimEnd(u8, name, "\n"));
    std.mem.replaceScalar(u8, line, '\n', ' ');
    return line;
}

fn find(node: Node) ?[]const u8 {
    if (node.focused) return node.name orelse "";
    for ([_][]const Node{ node.nodes, node.floating_nodes }) |children| {
        for (children) |child| if (find(child)) |name| return name;
    }
    return null;
}

fn expect(expected: []const u8, tree: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(expected, try parse(arena.allocator(), tree));
}

test parse {
    try expect("b", "{\"name\":\"a\",\"focused\":false,\"nodes\":[{\"name\":\"b\",\"focused\":true,\"pid\":1}]}");
    try expect("f", "{\"name\":null,\"nodes\":[],\"floating_nodes\":[{\"name\":\"f\",\"focused\":true}]}");
    try expect("", "{\"name\":null,\"focused\":true}");
    try expect("", "{\"name\":\"a\",\"focused\":false}");
    try expect("say \"hé\" \\ now", "{\"name\":\"say \\\"h\\u00e9\\\" \\\\\\nnow\\n\",\"focused\":true}");
    try expect("a\u{FFFD}b", "{\"name\":\"a\xffb\",\"focused\":true}");
}
