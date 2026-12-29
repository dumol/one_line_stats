//! Local time without libc: reads the system's time zone files, see tzfile(5),
//! and the rules for daylight saving time that end them, see TZ in tzset(3).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Time = struct {
    year: i64,
    month: u8,
    day: u8,
    /// 0 is Sunday.
    weekday: u8,
    hour: u8,
    minute: u8,
    second: u8,

    fn fromSeconds(seconds: i64) Time {
        const days = @divFloor(seconds, std.time.s_per_day);
        const rest: u32 = @intCast(@mod(seconds, std.time.s_per_day));
        // Count years from March, so that leap days come last. See
        // https://howardhinnant.github.io/date_algorithms.html#civil_from_days
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe = @mod(z, 146097);
        const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
        const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
        const mp = @divFloor(5 * doy + 2, 153);
        const month = if (mp < 10) mp + 3 else mp - 9;
        return .{
            .year = yoe + era * 400 + @intFromBool(month <= 2),
            .month = @intCast(month),
            .day = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1),
            .weekday = weekdayOf(days),
            .hour = @intCast(rest / 3600),
            .minute = @intCast(rest / 60 % 60),
            .second = @intCast(rest % 60),
        };
    }

    /// Like date +'%a %d.%m %H:%M' in the C locale.
    pub fn format(t: Time, out: *Io.Writer) Io.Writer.Error!void {
        const names = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
        try out.print("{s} {d:0>2}.{d:0>2} {d:0>2}:{d:0>2}", .{ names[t.weekday], t.day, t.month, t.hour, t.minute });
    }
};

/// Converts a Unix time using the TZ variable's value, or else the system's
/// time zone. Falls back to UTC, like libc.
pub fn at(io: Io, arena: Allocator, tz: ?[]const u8, now: i64) Time {
    return .fromSeconds(now + (offsetAt(io, arena, tz, now) catch 0));
}

fn offsetAt(io: Io, arena: Allocator, tz: ?[]const u8, now: i64) !i64 {
    const name = std.mem.trimStart(u8, tz orelse "/etc/localtime", ":");
    if (name.len == 0) return 0;
    const path = try std.fs.path.join(arena, &.{ "/usr/share/zoneinfo", name });
    const file = if (name[0] == '/') name else path;
    const data = Io.Dir.cwd().readFileAlloc(io, file, arena, .limited(1 << 20)) catch
        return ruleOffset(name, now);
    return fileOffset(arena, data, now);
}

fn fileOffset(arena: Allocator, data: []const u8, now: i64) !i64 {
    var reader: Io.Reader = .fixed(data);
    const zone = try std.tz.Tz.parse(arena, &reader);
    const list = zone.transitions;
    if (list.len == 0 or now >= list[list.len - 1].ts) {
        if (zone.footer) |rule| return ruleOffset(rule, now);
    }
    var i = list.len;
    while (i > 0) : (i -= 1) if (now >= list[i - 1].ts) return list[i - 1].timetype.offset;
    return if (zone.timetypes.len > 0) zone.timetypes[0].offset else 0;
}

/// Evaluates a rule such as "EET-2EEST,M3.5.0/3,M10.5.0/4".
fn ruleOffset(rule: []const u8, now: i64) !i64 {
    var p: Parser = .{ .text = rule };
    try p.name();
    const standard = -try p.time();
    if (p.done()) return standard;
    try p.name();
    const daylight = if (p.done() or p.text[p.at] == ',') standard + 3600 else -try p.time();
    if (p.done()) p = .{ .text = ",M3.2.0,M11.1.0" };

    const year = Time.fromSeconds(now + standard).year;
    const start = try p.change(year) - standard;
    const end = try p.change(year) - daylight;
    if (!p.done()) return error.BadRule;
    const is_daylight = if (start < end) now >= start and now < end else now >= start or now < end;
    return if (is_daylight) daylight else standard;
}

const Parser = struct {
    text: []const u8,
    at: usize = 0,

    fn done(p: *const Parser) bool {
        return p.at == p.text.len;
    }

    fn skip(p: *Parser, char: u8) bool {
        if (p.done() or p.text[p.at] != char) return false;
        p.at += 1;
        return true;
    }

    /// A zone's name: letters, or anything between angle brackets.
    fn name(p: *Parser) !void {
        const start = p.at;
        if (p.skip('<')) {
            while (!p.skip('>')) : (p.at += 1) if (p.done()) return error.BadRule;
        } else while (!p.done() and std.ascii.isAlphabetic(p.text[p.at])) p.at += 1;
        if (p.at - start < 3) return error.BadRule;
    }

    fn number(p: *Parser) !i64 {
        const start = p.at;
        while (!p.done() and std.ascii.isDigit(p.text[p.at])) p.at += 1;
        return std.fmt.parseInt(u16, p.text[start..p.at], 10) catch error.BadRule;
    }

    /// [+-]hours[:minutes[:seconds]], in seconds.
    fn time(p: *Parser) !i64 {
        const negative = p.skip('-');
        if (!negative) _ = p.skip('+');
        var seconds = try p.number() * 3600;
        if (p.skip(':')) seconds += try p.number() * 60;
        if (p.skip(':')) seconds += try p.number();
        return if (negative) -seconds else seconds;
    }

    /// ,date[/time], as local seconds since 1970 for the given year.
    fn change(p: *Parser, year: i64) !i64 {
        if (!p.skip(',')) return error.BadRule;
        const day = if (p.skip('M')) day: {
            const month = try p.number();
            if (!p.skip('.')) return error.BadRule;
            const week = try p.number();
            if (!p.skip('.')) return error.BadRule;
            const weekday = try p.number();
            if (month < 1 or month > 12 or week < 1 or week > 5 or weekday > 6) return error.BadRule;
            const first = daysTo(year, month);
            var day = first + @mod(weekday - weekdayOf(first), 7) + 7 * (week - 1);
            const next = if (month == 12) daysTo(year + 1, 1) else daysTo(year, month + 1);
            if (day >= next) day -= 7; // week 5 means the last one
            break :day day;
        } else if (p.skip('J')) day: {
            // 1 to 365, and February 29 is never counted.
            const n = try p.number();
            const leap = daysTo(year, 3) - daysTo(year, 1) == 60;
            break :day daysTo(year, 1) + n - 1 + @intFromBool(leap and n >= 60);
        } else daysTo(year, 1) + try p.number();
        return day * std.time.s_per_day + if (p.skip('/')) try p.time() else 2 * 3600;
    }
};

fn weekdayOf(days: i64) u8 {
    return @intCast(@mod(days + 4, 7)); // 1970 began on a Thursday
}

/// Days from 1970 to the first of a month.
fn daysTo(year: i64, month: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = @mod(y, 400);
    const doy = @divFloor(153 * @mod(month + 9, 12) + 2, 5);
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}

test Time {
    try std.testing.expectFmt("Thu 01.01 00:00", "{f}", .{Time.fromSeconds(0)});
    try std.testing.expectFmt("Tue 29.12 11:57", "{f}", .{Time.fromSeconds(1798545425)});
    try std.testing.expectFmt("Tue 29.02 23:59", "{f}", .{Time.fromSeconds(951868799)});
    for ([_]i64{ 0, 951868799, 1798545425 }) |t| {
        const c: Time = .fromSeconds(t);
        try std.testing.expectEqual(@divFloor(t, 86400), daysTo(c.year, c.month) + c.day - 1);
    }
}

test ruleOffset {
    const eet = "EET-2EEST,M3.5.0/3,M10.5.0/4";
    try std.testing.expectEqual(7200, ruleOffset(eet, 1774745999)); // 2026-03-29 00:59:59 UTC
    try std.testing.expectEqual(10800, ruleOffset(eet, 1774746000));
    try std.testing.expectEqual(10800, ruleOffset(eet, 1792889999)); // 2026-10-25 00:59:59 UTC
    try std.testing.expectEqual(7200, ruleOffset(eet, 1792890000));
    try std.testing.expectEqual(20700, ruleOffset("<+0545>-5:45", 0));
    try std.testing.expectError(error.BadRule, ruleOffset("Nowhere/Land", 0));
}
