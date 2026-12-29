//! The battery's level, and when to warn about it.

const std = @import("std");
const Io = std.Io;

const capacity_path = "/sys/class/power_supply/BAT0/capacity";
const plugged_path = "/sys/class/power_supply/ADP1/online";
const icons = "/usr/share/icons/Adwaita/symbolic/status/";

pub const Alert = struct {
    icon: []const u8,
    urgency: enum { normal, critical },
};

pub const Battery = struct {
    /// Null if there is no battery.
    percent: ?u8,
    plugged: bool,

    pub fn format(bat: Battery, out: *Io.Writer) Io.Writer.Error!void {
        const percent = bat.percent orelse return out.writeAll("🔌");
        const icon = if (bat.plugged)
            if (percent < 80) "🔌" else "⚡"
        else if (percent > 20) "🔋" else "🪫";
        try out.print("{s} {d}%", .{ icon, percent });
    }

    /// Set when it is time to unplug the charger, or to plug it in.
    pub fn alert(bat: Battery) ?Alert {
        const percent = bat.percent orelse return null;
        if (bat.plugged) {
            if (percent < 80) return null;
            return .{
                .icon = icons ++ "battery-caution-symbolic.svg",
                .urgency = if (percent < 90) .normal else .critical,
            };
        }
        if (percent > 20) return null;
        return .{
            .icon = icons ++ "battery-action-symbolic.svg",
            .urgency = if (percent > 10) .normal else .critical,
        };
    }
};

pub fn read(io: Io) Battery {
    var buffer: [16]u8 = undefined;
    const plugged = if (Io.Dir.cwd().readFile(io, plugged_path, &buffer)) |text|
        std.mem.startsWith(u8, text, "1")
    else |_|
        false;
    const percent = if (Io.Dir.cwd().readFile(io, capacity_path, &buffer)) |text|
        std.fmt.parseInt(u8, std.mem.trim(u8, text, " \n"), 10) catch null
    else |_|
        null;
    return .{ .percent = percent, .plugged = plugged };
}

fn expect(percent: ?u8, plugged: bool, text: []const u8, urgency: ?[]const u8) !void {
    const bat: Battery = .{ .percent = percent, .plugged = plugged };
    try std.testing.expectFmt(text, "{f}", .{bat});
    if (bat.alert()) |a|
        try std.testing.expectEqualStrings(urgency orelse return error.UnexpectedAlert, @tagName(a.urgency))
    else
        try std.testing.expect(urgency == null);
}

test Battery {
    try expect(null, true, "🔌", null);
    try expect(79, true, "🔌 79%", null);
    try expect(80, true, "⚡ 80%", "normal");
    try expect(89, true, "⚡ 89%", "normal");
    try expect(90, true, "⚡ 90%", "critical");
    try expect(21, false, "🔋 21%", null);
    try expect(20, false, "🪫 20%", "normal");
    try expect(11, false, "🪫 11%", "normal");
    try expect(10, false, "🪫 10%", "critical");
}
