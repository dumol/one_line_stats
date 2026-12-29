//! Finds the volume of the default audio output on any sound system.

const std = @import("std");
const Io = std.Io;
const alsa = @import("alsa.zig");
const oss = @import("oss.zig");
const pulse = @import("pulse.zig");

pub const Volume = struct {
    percent: u32,
    muted: bool,

    pub fn format(volume: Volume, out: *Io.Writer) Io.Writer.Error!void {
        try out.print("{s} {d}%", .{ if (volume.muted) "🔇" else "🔊", volume.percent });
    }
};

pub fn read(io: Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map) ?Volume {
    // PulseAudio, or PipeWire through pipewire-pulse.
    if (pulseSocket(arena, env) catch null) |socket|
        if (pulse.read(io, socket)) |volume| return volume else |_| {};
    // PipeWire without pipewire-pulse.
    if (wpctl(io, arena)) |volume| return volume else |_| {}
    if (alsa.read(io)) |volume| return volume else |_| {}
    if (oss.read(io)) |volume| return volume else |_| {}
    return null;
}

/// Where PulseAudio's clients look first. Servers on other machines, and lists
/// of servers, are not supported.
fn pulseSocket(arena: std.mem.Allocator, env: *const std.process.Environ.Map) !?[]const u8 {
    if (env.get("PULSE_SERVER")) |server| if (server.len > 0) {
        const path = if (std.mem.cutPrefix(u8, server, "unix:")) |rest| rest else server;
        return if (path.len > 0 and path[0] == '/') path else null;
    };
    if (env.get("PULSE_RUNTIME_PATH")) |dir| return try std.fmt.allocPrint(arena, "{s}/native", .{dir});
    const dir = env.get("XDG_RUNTIME_DIR") orelse return null;
    return try std.fmt.allocPrint(arena, "{s}/pulse/native", .{dir});
}

fn wpctl(io: Io, arena: std.mem.Allocator) !Volume {
    const result = try std.process.run(arena, io, .{
        .argv = &.{ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" },
    });
    return parseWpctl(result.stdout);
}

/// Reads a line such as "Volume: 0.40 [MUTED]". Some locales have a comma.
fn parseWpctl(line: []const u8) !Volume {
    var words = std.mem.tokenizeAny(u8, line, " \n");
    if (!std.mem.eql(u8, words.next() orelse "", "Volume:")) return error.NoVolume;
    const number = words.next() orelse return error.NoVolume;
    // There are always two decimals, so without the separator it's a percentage.
    var percent: u32 = 0;
    for (number) |char| switch (char) {
        '0'...'9' => percent = percent *| 10 +| (char - '0'),
        '.', ',' => {},
        else => return error.NoVolume,
    };
    return .{ .percent = percent, .muted = std.mem.eql(u8, words.next() orelse "", "[MUTED]") };
}

test parseWpctl {
    try std.testing.expectEqual(Volume{ .percent = 5, .muted = false }, parseWpctl("Volume: 0.05\n"));
    try std.testing.expectEqual(Volume{ .percent = 130, .muted = true }, parseWpctl("Volume: 1,30 [MUTED]\n"));
    try std.testing.expectError(error.NoVolume, parseWpctl(""));
    try std.testing.expectError(error.NoVolume, parseWpctl("Translate ID error\n"));
}
