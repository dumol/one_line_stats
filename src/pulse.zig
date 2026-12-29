//! Asks PulseAudio for the default output's volume over its socket. PipeWire
//! has the same socket through pipewire-pulse. For the protocol, see
//! https://gitlab.freedesktop.org/pulseaudio/pulseaudio/-/blob/master/PROTOCOL

const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const Reader = Io.Reader;
const Volume = @import("volume.zig").Volume;

/// The oldest version that has all that is needed here, for shorter replies.
const protocol_version = 13;
const cookie_len = 256;
const no_index = 0xffffffff;
/// Marks a packet as a command, not audio.
const command_channel = 0xffffffff;

const Command = enum(u32) { @"error" = 0, reply = 2, auth = 8, set_client_name = 9, get_sink_info = 21, _ };

/// Every value in a packet starts with its type.
const Tag = struct {
    const uint32 = 'L';
    const string = 't';
    const null_string = 'N';
    const arbitrary = 'x';
    const proplist = 'P';
    const sample_spec = 'a';
    const channel_map = 'm';
    const volumes = 'v';
    const yes = '1';
    const no = '0';
};

pub fn read(io: Io, socket: []const u8) !Volume {
    const address = try Io.net.UnixAddress.init(socket);
    const stream = try address.connect(io);
    defer stream.close(io);
    var write_buffer: [512]u8 = undefined;
    var read_buffer: [4096]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);
    var reader = stream.reader(io, &read_buffer);
    return query(&writer.interface, &reader.interface);
}

fn query(out: *Writer, in: *Reader) !Volume {
    var buffer: [400]u8 = undefined;

    // The kernel tells the server which user this is, so the cookie can be empty.
    var auth: Writer = .fixed(&buffer);
    try putInt(&auth, protocol_version);
    try auth.writeByte(Tag.arbitrary);
    try auth.writeInt(u32, cookie_len, .big);
    try auth.splatByteAll(0, cookie_len);
    try request(out, in, .auth, auth.buffered());

    var name: Writer = .fixed(&buffer);
    try name.writeByte(Tag.proplist);
    try putString(&name, "application.name");
    const value = "one_line_stats\x00";
    try putInt(&name, value.len);
    try name.writeByte(Tag.arbitrary);
    try name.writeInt(u32, value.len, .big);
    try name.writeAll(value);
    try name.writeByte(Tag.null_string);
    try request(out, in, .set_client_name, name.buffered());

    var sink: Writer = .fixed(&buffer);
    try putInt(&sink, no_index);
    try putString(&sink, "@DEFAULT_SINK@");
    try request(out, in, .get_sink_info, sink.buffered());

    _ = try takeInt(in); // index
    try skipString(in); // name
    try skipString(in); // description
    try expect(in, Tag.sample_spec);
    try in.discardAll(6);
    try expect(in, Tag.channel_map);
    try in.discardAll(try in.takeByte());
    _ = try takeInt(in); // module
    try expect(in, Tag.volumes);
    const channels = try in.takeByte();
    if (channels == 0) return error.Protocol;
    const first = try in.takeInt(u32, .big);
    try in.discardAll(4 * (@as(usize, channels) - 1));
    const muted = switch (try in.takeByte()) {
        Tag.yes => true,
        Tag.no => false,
        else => return error.Protocol,
    };
    // 0x10000 is 100%, on the same scale that volume controls show.
    return .{ .percent = @intCast((@as(u64, first) * 100 + 0x8000) / 0x10000), .muted = muted };
}

/// Sends a command, and reads up to the values in its reply.
fn request(out: *Writer, in: *Reader, command: Command, values: []const u8) !void {
    const tag = @backingInt(command); // any number that is not used twice
    const header = 10;
    try out.writeInt(u32, @intCast(header + values.len), .big);
    try out.writeInt(u32, command_channel, .big);
    try out.splatByteAll(0, 12); // offset and flags
    try putInt(out, @backingInt(command));
    try putInt(out, tag);
    try out.writeAll(values);
    try out.flush();

    while (true) {
        // What is left of the previous reply is not skipped, so read these whole.
        const len = try in.takeInt(u32, .big);
        const channel = try in.takeInt(u32, .big);
        try in.discardAll(12);
        if (channel != command_channel or len < header) {
            try in.discardAll(len);
            continue;
        }
        const kind: Command = @fromBackingInt(try takeInt(in));
        const reply_tag = try takeInt(in);
        if (reply_tag == tag) switch (kind) {
            .reply => {
                if (command == .get_sink_info) return;
                return in.discardAll(len - header);
            },
            else => return error.Refused,
        };
        try in.discardAll(len - header);
    }
}

fn putInt(out: *Writer, value: u32) !void {
    try out.writeByte(Tag.uint32);
    try out.writeInt(u32, value, .big);
}

fn putString(out: *Writer, value: []const u8) !void {
    try out.writeByte(Tag.string);
    try out.writeAll(value);
    try out.writeByte(0);
}

fn expect(in: *Reader, tag: u8) !void {
    if (try in.takeByte() != tag) return error.Protocol;
}

fn takeInt(in: *Reader) !u32 {
    try expect(in, Tag.uint32);
    return in.takeInt(u32, .big);
}

fn skipString(in: *Reader) !void {
    switch (try in.takeByte()) {
        Tag.string => _ = try in.discardDelimiterInclusive(0),
        Tag.null_string => {},
        else => return error.Protocol,
    }
}

fn putReply(out: *Writer, kind: Command, to: Command, values: []const u8) !void {
    try out.writeInt(u32, @intCast(10 + values.len), .big);
    try out.writeInt(u32, command_channel, .big);
    try out.splatByteAll(0, 12);
    try putInt(out, @backingInt(kind));
    try putInt(out, @backingInt(to));
    try out.writeAll(values);
}

test query {
    const info = "L\x00\x00\x00\x01" ++ "tsink\x00" ++ "N" ++ "a\x03\x02\x00\x00\xbb\x80" ++ "m\x02\x01\x02" ++
        "L\xff\xff\xff\xff" ++ "v\x02\x00\x00\x66\x66\x00\x01\x00\x00" ++ "1" ++ "L\x00\x00\x00\x00";
    var buffer: [512]u8 = undefined;
    var replies: Writer = .fixed(&buffer);
    try putReply(&replies, .reply, .auth, "L\x00\x00\x00\x23");
    try putReply(&replies, @fromBackingInt(66), @fromBackingInt(no_index), "N"); // not a reply
    try putReply(&replies, .reply, .set_client_name, "L\x00\x00\x00\x07");
    try putReply(&replies, .reply, .get_sink_info, info);
    const all = replies.buffered();

    var sent: [1024]u8 = undefined;
    var out: Writer = .fixed(&sent);
    var in: Reader = .fixed(all);
    try std.testing.expectEqual(Volume{ .percent = 40, .muted = true }, query(&out, &in));

    // A reply that is cut short is an error.
    for (0..all.len - 6) |len| {
        out = .fixed(&sent);
        in = .fixed(all[0..len]);
        try std.testing.expectError(error.EndOfStream, query(&out, &in));
    }
}

test "refused by the server" {
    var buffer: [64]u8 = undefined;
    var replies: Writer = .fixed(&buffer);
    try putReply(&replies, .@"error", .auth, "L\x00\x00\x00\x01");
    var sent: [1024]u8 = undefined;
    var out: Writer = .fixed(&sent);
    var in: Reader = .fixed(replies.buffered());
    try std.testing.expectError(error.Refused, query(&out, &in));
}
