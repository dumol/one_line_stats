//! Prints desktop stats in one line, for the status line of tmux or Sway.

const std = @import("std");
const Io = std.Io;
const battery = @import("battery.zig");
const localtime = @import("localtime.zig");
const pipewire = @import("pipewire.zig");
const sway = @import("sway.zig");

pub fn main(init: std.process.Init) void {
    const status: u8 = if (run(init)) 0 else |err| status: {
        std.log.err("{t}", .{err});
        break :status 1;
    };
    // PipeWire leaves a thread running, and returning from main only ends this
    // one in a single-threaded build, so end the whole process.
    std.os.linux.exit_group(status);
}

fn run(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const now: i64 = @intCast(@divFloor(Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
    const time = localtime.at(io, arena, init.environ_map.get("TZ"), now);
    const bat = battery.read(io);

    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    try out.print("{s} • 💻 {s} • {f} • ", .{ window(init), loadavg(io, arena), bat });
    if (pipewire.defaultSink(arena)) |sink|
        try out.print("{s} {d}%", .{ if (sink.muted) "🔇" else "🔊", sink.percent })
    else
        try out.writeAll("🔊 N/A");
    try out.print(" • 📅 {f}\n", .{time});
    try out.flush();

    // This runs once per second, so this notifies at most once per minute.
    if (time.second == 0) if (bat.alert()) |alert| notify(io, arena, bat, alert);
}

/// The focused window's name, or nothing inside tmux.
fn window(init: std.process.Init) []const u8 {
    if (variable(init, "TMUX") != null) return "";
    const socket = variable(init, "SWAYSOCK") orelse return "N/A";
    return sway.focusedName(init.io, init.arena.allocator(), socket) catch "";
}

/// An environment variable's value, unless it is empty or missing.
fn variable(init: std.process.Init, name: []const u8) ?[]const u8 {
    const value = init.environ_map.get(name) orelse return null;
    return if (value.len > 0) value else null;
}

/// The three load averages, and the running and total threads.
fn loadavg(io: Io, arena: std.mem.Allocator) []const u8 {
    const buffer = arena.alloc(u8, 128) catch return "N/A";
    const text = Io.Dir.cwd().readFile(io, "/proc/loadavg", buffer) catch return "N/A";
    return text[0 .. std.mem.findScalarLast(u8, text, ' ') orelse text.len];
}

fn notify(io: Io, arena: std.mem.Allocator, bat: battery.Battery, alert: battery.Alert) void {
    const message = std.fmt.allocPrint(arena, "Battery level: {f}", .{bat}) catch return;
    var child = std.process.spawn(io, .{
        .argv = &.{ "notify-send", "--icon", alert.icon, "--urgency", @tagName(alert.urgency), message },
        .stdin = .ignore,
        .stdout = .ignore,
    }) catch return;
    _ = child.wait(io) catch {};
}
