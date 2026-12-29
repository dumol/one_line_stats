//! Asks PipeWire for the default audio output's volume.
//!
//! PipeWire's C headers rely on macros that Zig can't translate, and that differ
//! between versions. So this declares the few parts it needs, which are part of
//! libpipewire's stable binary interface, and calls methods through their tables.

const std = @import("std");

pub const Sink = struct { percent: u32, muted: bool };

const Opaque = ?*anyopaque;
const String = ?[*:0]const u8;

extern fn pw_init(argc: ?*c_int, argv: Opaque) void;
extern fn pw_main_loop_new(props: Opaque) Opaque;
extern fn pw_main_loop_get_loop(loop: Opaque) Opaque;
extern fn pw_main_loop_run(loop: Opaque) c_int;
extern fn pw_main_loop_quit(loop: Opaque) c_int;
extern fn pw_context_new(loop: Opaque, props: Opaque, user_data_size: usize) Opaque;
extern fn pw_context_connect(context: Opaque, props: Opaque, user_data_size: usize) Opaque;

const Callbacks = extern struct { funcs: ?*const anyopaque = null, data: Opaque = null };
const Interface = extern struct { type: String, version: u32, cb: Callbacks };
const Hook = extern struct {
    next: Opaque = null,
    prev: Opaque = null,
    cb: Callbacks = .{},
    removed: Opaque = null,
    priv: Opaque = null,
};
const Dict = extern struct {
    flags: u32,
    n_items: u32,
    items: [*]const extern struct { key: String, value: String },

    fn get(dict: *const Dict, key: []const u8) ?[]const u8 {
        for (dict.items[0..dict.n_items]) |item|
            if (std.mem.eql(u8, span(item.key), key)) return span(item.value);
        return null;
    }
};

fn AddListener(Events: type) type {
    return ?*const fn (Opaque, *Hook, *const Events, Opaque) callconv(.c) c_int;
}
const Unused = ?*const anyopaque;

const core_id = 0;
const CoreMethods = extern struct {
    version: u32,
    add_listener: AddListener(CoreEvents),
    hello: Unused,
    sync: ?*const fn (Opaque, u32, c_int) callconv(.c) c_int,
    pong: Unused,
    @"error": Unused,
    get_registry: ?*const fn (Opaque, u32, usize) callconv(.c) Opaque,
};
const CoreEvents = extern struct {
    version: u32 = 0,
    info: Unused = null,
    done: ?*const fn (Opaque, u32, c_int) callconv(.c) void,
    ping: Unused = null,
    @"error": ?*const fn (Opaque, u32, c_int, c_int, String) callconv(.c) void,
    remove_id: Unused = null,
    bound_id: Unused = null,
    add_mem: Unused = null,
    remove_mem: Unused = null,
};

const registry_version = 3;
const RegistryMethods = extern struct {
    version: u32,
    add_listener: AddListener(RegistryEvents),
    bind: ?*const fn (Opaque, u32, [*:0]const u8, u32, usize) callconv(.c) Opaque,
};
const RegistryEvents = extern struct {
    version: u32 = 0,
    global: ?*const fn (Opaque, u32, u32, String, u32, ?*const Dict) callconv(.c) void,
    global_remove: Unused = null,
};

const metadata_type = "PipeWire:Interface:Metadata";
const metadata_version = 3;
const MetadataMethods = extern struct { version: u32, add_listener: AddListener(MetadataEvents) };
const MetadataEvents = extern struct {
    version: u32 = 0,
    property: ?*const fn (Opaque, u32, String, String, String) callconv(.c) c_int,
};

const node_type = "PipeWire:Interface:Node";
const node_version = 3;
const NodeMethods = extern struct {
    version: u32,
    add_listener: AddListener(NodeEvents),
    subscribe_params: Unused,
    enum_params: ?*const fn (Opaque, c_int, u32, u32, u32, ?*const Pod) callconv(.c) c_int,
};
const NodeEvents = extern struct {
    version: u32 = 0,
    info: Unused = null,
    param: ?*const fn (Opaque, c_int, u32, u32, u32, ?*align(8) const Pod) callconv(.c) void,
};

/// The header of a value: https://docs.pipewire.org/page_spa_pod.html
const Pod = extern struct {
    size: u32,
    type: u32,

    const boolean = 2;
    const float = 6;
    const array = 13;
    const object = 15;
};
const param_props = 2;
const prop_mute = 0x10004;
const prop_channel_volumes = 0x10008;

fn span(string: String) []const u8 {
    return if (string) |s| std.mem.span(s) else "";
}

fn methods(object: Opaque, Methods: type) struct { *const Methods, Opaque } {
    const interface: *const Interface = @ptrCast(@alignCast(object));
    return .{ @ptrCast(@alignCast(interface.cb.funcs)), interface.cb.data };
}

fn listen(object: Opaque, Methods: type, hook: *Hook, events: anytype, data: *Query) void {
    const table, const self = methods(object, Methods);
    _ = table.add_listener.?(self, hook, events, data);
}

const Query = struct {
    arena: std.mem.Allocator,
    loop: Opaque,
    core: Opaque = null,
    registry: Opaque = null,
    metadata: Opaque = null,
    core_hook: Hook = .{},
    registry_hook: Hook = .{},
    metadata_hook: Hook = .{},
    node_hook: Hook = .{},

    pending: c_int = 0,
    failed: bool = false,
    sinks: std.StringHashMapUnmanaged(u32) = .empty,
    default_sink: []const u8 = "",
    volume: ?f32 = null,
    muted: bool = false,

    fn from(data: Opaque) *Query {
        return @ptrCast(@alignCast(data));
    }

    /// Waits until PipeWire has answered everything asked so far.
    fn sync(q: *Query) !void {
        const table, const self = methods(q.core, CoreMethods);
        q.pending = table.sync.?(self, core_id, q.pending);
        _ = pw_main_loop_run(q.loop);
        if (q.failed) return error.PipeWire;
    }

    fn bind(q: *Query, id: u32, kind: [*:0]const u8, version: u32) Opaque {
        const table, const self = methods(q.registry, RegistryMethods);
        return table.bind.?(self, id, kind, version, 0);
    }
};

/// The volume of the default output, or null if it can't be found.
pub fn defaultSink(arena: std.mem.Allocator) ?Sink {
    return query(arena) catch null;
}

fn query(arena: std.mem.Allocator) !Sink {
    pw_init(null, null);
    const loop = pw_main_loop_new(null) orelse return error.PipeWire;
    const context = pw_context_new(pw_main_loop_get_loop(loop), null, 0) orelse return error.PipeWire;
    var q: Query = .{ .arena = arena, .loop = loop };
    q.core = pw_context_connect(context, null, 0) orelse return error.PipeWire;
    listen(q.core, CoreMethods, &q.core_hook, &CoreEvents{ .done = onDone, .@"error" = onError }, &q);

    const core, const self = methods(q.core, CoreMethods);
    q.registry = core.get_registry.?(self, registry_version, 0) orelse return error.PipeWire;
    listen(q.registry, RegistryMethods, &q.registry_hook, &RegistryEvents{ .global = onGlobal }, &q);
    try q.sync(); // lists the sinks, and asks for the metadata
    try q.sync(); // gets the metadata, which names the default sink

    const id = q.sinks.get(q.default_sink) orelse return error.NoDefaultSink;
    const proxy = q.bind(id, node_type, node_version) orelse return error.PipeWire;
    listen(proxy, NodeMethods, &q.node_hook, &NodeEvents{ .param = onParam }, &q);
    const node, const node_self = methods(proxy, NodeMethods);
    _ = node.enum_params.?(node_self, 0, param_props, 0, std.math.maxInt(u32), null);
    try q.sync();

    // Volume controls use a cubic scale.
    const volume = std.math.cbrt(q.volume orelse return error.NoVolume) * 100;
    if (!(volume >= 0 and volume < 100_000)) return error.NoVolume;
    return .{ .percent = @round(volume), .muted = q.muted };
}

fn onDone(data: Opaque, id: u32, seq: c_int) callconv(.c) void {
    const q: *Query = .from(data);
    if (id == core_id and seq == q.pending) _ = pw_main_loop_quit(q.loop);
}

fn onError(data: Opaque, id: u32, _: c_int, _: c_int, _: String) callconv(.c) void {
    const q: *Query = .from(data);
    if (id != core_id) return;
    q.failed = true;
    _ = pw_main_loop_quit(q.loop);
}

fn onGlobal(data: Opaque, id: u32, _: u32, kind: String, _: u32, props: ?*const Dict) callconv(.c) void {
    const q: *Query = .from(data);
    const dict = props orelse return;
    if (std.mem.eql(u8, span(kind), metadata_type)) {
        if (q.metadata != null or !std.mem.eql(u8, dict.get("metadata.name") orelse "", "default")) return;
        q.metadata = q.bind(id, metadata_type, metadata_version) orelse return;
        listen(q.metadata, MetadataMethods, &q.metadata_hook, &MetadataEvents{ .property = onProperty }, q);
    } else if (std.mem.eql(u8, span(kind), node_type)) {
        const class = dict.get("media.class") orelse return;
        if (!std.mem.eql(u8, class, "Audio/Sink") and !std.mem.eql(u8, class, "Audio/Duplex")) return;
        const name = q.arena.dupe(u8, dict.get("node.name") orelse return) catch return;
        q.sinks.put(q.arena, name, id) catch return;
    }
}

fn onProperty(data: Opaque, subject: u32, key: String, _: String, value: String) callconv(.c) c_int {
    const q: *Query = .from(data);
    if (subject != 0 or !std.mem.eql(u8, span(key), "default.audio.sink")) return 0;
    const json = q.arena.dupe(u8, span(value)) catch return 0;
    const Value = struct { name: []const u8 };
    const parsed = std.json.parseFromSliceLeaky(Value, q.arena, json, .{ .ignore_unknown_fields = true });
    q.default_sink = if (parsed) |v| v.name else |_| "";
    return 0;
}

fn onParam(data: Opaque, _: c_int, id: u32, _: u32, _: u32, param: ?*align(8) const Pod) callconv(.c) void {
    const q: *Query = .from(data);
    const pod = param orelse return;
    if (id != param_props or pod.type != Pod.object) return;
    const words = @as([*]const u32, @ptrCast(pod))[0 .. (@sizeOf(Pod) + pod.size) / 4];

    // After the object's header come its type and id, then its properties: key,
    // flags, the value's size and type, and the value, padded to 8 bytes.
    var at: usize = 4;
    while (at + 4 <= words.len) {
        const key, const size, const kind = .{ words[at], words[at + 2], words[at + 3] };
        const value = words[at + 4 ..];
        if (size > value.len * 4) return;
        if (key == prop_mute and kind == Pod.boolean and size >= 4) {
            q.muted = value[0] != 0;
        } else if (key == prop_channel_volumes and kind == Pod.array and size >= 12 and value[1] == Pod.float) {
            // The size and type of the elements come before them.
            q.volume = @bitCast(value[2]);
        }
        at += 4 + std.mem.alignForward(usize, size, 8) / 4;
    }
}
