//! Asks the kernel for the "Master" control of the first ALSA sound card, like
//! amixer -c 0 sget Master. The structures are from <sound/asound.h>.

const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Volume = @import("volume.zig").Volume;

const Id = extern struct {
    numid: u32 = 0,
    iface: i32 = 2, // SNDRV_CTL_ELEM_IFACE_MIXER
    device: u32 = 0,
    subdevice: u32 = 0,
    name: [44]u8,
    index: u32 = 0,
};
const Info = extern struct {
    id: Id,
    type: i32 = 0,
    access: u32 = 0,
    count: u32 = 0,
    owner: i32 = 0,
    value: extern union { integer: extern struct { min: c_long, max: c_long, step: c_long }, reserved: [128]u8 },
    reserved: [64]u8 = @splat(0),
};
const Value = extern struct {
    id: Id,
    indirect: u32 = 0,
    value: extern union { integer: [128]c_long, integer64: [64]c_longlong },
    reserved: [128]u8 = @splat(0),
};

const elem_info = linux.IOCTL.IOWR('U', 0x11, Info);
const elem_read = linux.IOCTL.IOWR('U', 0x12, Value);

pub fn read(io: Io) !Volume {
    const card = try Io.Dir.cwd().openFile(io, "/dev/snd/controlC0", .{});
    defer card.close(io);
    const level = get(card, "Master Playback Volume") catch try get(card, "Master Volume");
    // Not every card can mute.
    const on = get(card, "Master Playback Switch") catch get(card, "Master Switch") catch null;
    return .{
        .percent = try percentOf(level.value, level.min, level.max),
        .muted = if (on) |switch_| switch_.value == 0 else false,
    };
}

const Control = struct { value: c_long, min: c_long, max: c_long };

/// Reads a control's first channel.
fn get(card: Io.File, comptime name: []const u8) !Control {
    const id: Id = .{ .name = (name ++ @as([44 - name.len]u8, @splat(0))).* };
    var info: Info = .{ .id = id, .value = .{ .reserved = @splat(0) } };
    if (linux.errno(linux.ioctl(card.handle, elem_info, @intFromPtr(&info))) != .SUCCESS) return error.NoControl;
    var value: Value = .{ .id = id, .value = .{ .integer = @splat(0) } };
    if (linux.errno(linux.ioctl(card.handle, elem_read, @intFromPtr(&value))) != .SUCCESS) return error.NoControl;
    const range = info.value.integer;
    return .{ .value = value.value.integer[0], .min = range.min, .max = range.max };
}

/// Rounds like amixer: to the nearest, and halves to the even number.
fn percentOf(value: c_long, min: c_long, max: c_long) !u32 {
    if (max <= min or value < min or value > max) return error.BadRange;
    const range: u64 = @intCast(@as(i128, max) - min);
    const scaled = @as(u128, @intCast(@as(i128, value) - min)) * 100;
    const whole = scaled / range;
    const twice = scaled % range * 2;
    const up = twice > range or (twice == range and whole % 2 == 1);
    return @intCast(whole + @intFromBool(up));
}

test percentOf {
    try std.testing.expectEqual(0, percentOf(0, 0, 87));
    try std.testing.expectEqual(46, percentOf(40, 0, 87));
    try std.testing.expectEqual(100, percentOf(87, 0, 87));
    try std.testing.expectEqual(50, percentOf(25, -50, 100));
    try std.testing.expectEqual(12, percentOf(1, 0, 8)); // 12.5
    try std.testing.expectEqual(38, percentOf(3, 0, 8)); // 37.5
    try std.testing.expectError(error.BadRange, percentOf(0, 0, 0));
}

test "structures match the kernel's" {
    if (@sizeOf(c_long) != 8) return error.SkipZigTest;
    try std.testing.expectEqual(272, @sizeOf(Info));
    try std.testing.expectEqual(1224, @sizeOf(Value));
}
