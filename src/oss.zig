//! Asks the kernel for the main volume of the first OSS mixer. OSS version 4
//! has this older interface too, and neither tells if the output is muted.

const std = @import("std");
const linux = std.os.linux;
const Io = std.Io;
const Volume = @import("volume.zig").Volume;

const read_volume = linux.IOCTL.IOR('M', 0, c_int); // SOUND_MIXER_READ_VOLUME

pub fn read(io: Io) !Volume {
    const mixer = try Io.Dir.cwd().openFile(io, "/dev/mixer", .{});
    defer mixer.close(io);
    var levels: c_int = 0;
    if (linux.errno(linux.ioctl(mixer.handle, read_volume, @intFromPtr(&levels))) != .SUCCESS) return error.NoVolume;
    return .{ .percent = @intCast(levels & 0xff), .muted = false }; // the left channel
}
