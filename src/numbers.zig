//! Numbered controls and "point to" phrases.
//!
//! A number is only a target while the list from the last `show numbers` is
//! still on screen. Anything else clears that list. A click is never guessed
//! from a partial phrase.

const std = @import("std");
const command = @import("command.zig");

pub const limit = 48;
pub const lifetime_ms: i64 = 20_000;

pub const Command = union(enum) {
    none,
    show,
    hide,
    /// The phrase tried to pick a number and failed. The list is used up.
    miss,
    pick: i32,
};

pub const Seen = struct {
    name: []const u8,
    role: []const u8,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    index: i32,
};

pub const Badge = struct {
    index: i32,
    number: i32,
    x: f64,
    y: f64,
    name: [128]u8 = [_]u8{0} ** 128,
    name_len: u8 = 0,
    role: [16]u8 = [_]u8{0} ** 16,
    role_len: u8 = 0,

    pub fn label(self: *const Badge) []const u8 {
        return self.name[0..self.name_len];
    }

    pub fn kind(self: *const Badge) []const u8 {
        return self.role[0..self.role_len];
    }
};

const words = [_][]const u8{
    "zero",        "one",        "two",          "three",        "four",
    "five",        "six",        "seven",        "eight",        "nine",
    "ten",         "eleven",     "twelve",       "thirteen",     "fourteen",
    "fifteen",     "sixteen",    "seventeen",    "eighteen",     "nineteen",
    "twenty",      "twenty one", "twenty two",   "twenty three", "twenty four",
    "twenty five", "twenty six", "twenty seven", "twenty eight", "twenty nine",
    "thirty",      "thirty one", "thirty two",   "thirty three", "thirty four",
    "thirty five", "thirty six", "thirty seven", "thirty eight", "thirty nine",
    "forty",       "forty one",  "forty two",    "forty three",  "forty four",
    "forty five",  "forty six",  "forty seven",  "forty eight",
};

pub fn parse(input: []const u8, active: bool, language: []const u8) Command {
    if (command.allowsChinese(language)) {
        const trimmed = std.mem.trim(u8, input, " \t\r\n");
        const phrase = stripOnePunct(trimmed);
        if (std.mem.eql(u8, phrase, "显示编号") or std.mem.eql(u8, phrase, "顯示編號")) return .show;
        if (std.mem.eql(u8, phrase, "隐藏编号") or std.mem.eql(u8, phrase, "隱藏編號")) return .hide;
        if (eat(phrase, "点击编号") orelse eat(phrase, "點擊編號")) |rest| {
            const picked = selection(std.mem.trimStart(u8, rest, " "));
            if (picked) |index| return .{ .pick = index };
            return .miss;
        }
        if (active and (std.mem.startsWith(u8, phrase, "点击") or std.mem.startsWith(u8, phrase, "點擊"))) return .miss;
    }

    var lower: [command.max_input]u8 = undefined;
    const text = command.spokenPhrase(input, &lower);
    if (std.mem.eql(u8, text, "show numbers") or std.mem.eql(u8, text, "show the numbers")) return .show;
    if (std.mem.eql(u8, text, "hide numbers") or std.mem.eql(u8, text, "hide the numbers")) return .hide;
    const rest = eat(text, "click number ") orelse eat(text, "click ") orelse {
        return if (active and std.mem.eql(u8, text, "click")) .miss else .none;
    };
    var spaced: [160]u8 = undefined;
    const value = dashesToSpaces(rest, &spaced);
    if (selection(value)) |index| return .{ .pick = index };
    if (active or looksLikeNumber(text, value)) return .miss;
    return .none;
}

pub fn pointLabel(input: []const u8, out: []u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    const body = stripCommand(trimmed) orelse return null;
    const label = std.mem.trim(u8, body, " ");
    if (label.len == 0 or label.len > 160 or label.len > out.len) return null;
    @memcpy(out[0..label.len], label);
    return out[0..label.len];
}

pub fn findPoint(items: []const Seen, label: []const u8) ?usize {
    const query = std.mem.trim(u8, label, " ");
    if (query.len == 0) return null;
    var found: ?usize = null;
    for (items, 0..) |item, i| {
        if (!nameMatches(item, query)) continue;
        if (found != null) return null;
        found = i;
    }
    return found;
}

pub fn layout(items: []const Seen, out: []Badge) usize {
    var order: [128]usize = undefined;
    const n = @min(items.len, order.len);
    for (0..n) |i| order[i] = i;
    std.mem.sort(usize, order[0..n], items, lessTopLeft);
    var count: usize = 0;
    for (order[0..n]) |i| {
        const item = items[i];
        if (!usable(item)) continue;
        const cx = item.x + item.width / 2;
        const cy = item.y + item.height / 2;
        if (hit(items[0..n], cx, cy)) |hit_index| {
            if (hit_index != i) continue;
        } else continue;
        const place_x = item.x;
        const place_y = item.y;
        var crowded = false;
        for (out[0..count]) |badge| {
            if (@abs(badge.x - place_x) < 36 and @abs(badge.y - place_y) < 32) crowded = true;
        }
        if (crowded) continue;
        if (count == @min(out.len, limit)) break;
        out[count] = .{ .index = item.index, .number = @intCast(count + 1), .x = place_x, .y = place_y };
        const name = item.name[0..@min(item.name.len, 127)];
        const role = item.role[0..@min(item.role.len, 15)];
        @memcpy(out[count].name[0..name.len], name);
        out[count].name_len = @intCast(name.len);
        @memcpy(out[count].role[0..role.len], role);
        out[count].role_len = @intCast(role.len);
        count += 1;
    }
    return count;
}

pub fn cleanName(name: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, name, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > 96) return null;
    var space = false;
    for (trimmed) |c| {
        if (c < 0x20 or c == 0x7f) return null;
        if (c == ' ') {
            if (space) return null;
            space = true;
        } else space = false;
    }
    if (std.mem.indexOf(u8, trimmed, "://") != null) return null;
    if (std.mem.indexOf(u8, trimmed, "@") != null) return null;
    if (containsLower(trimmed, "www.")) return null;
    if (containsLower(trimmed, "password") or containsLower(trimmed, "passcode")) return null;
    if (containsLower(trimmed, "secret") or containsLower(trimmed, "token")) return null;
    if (containsLower(trimmed, "api key") or containsLower(trimmed, "api_key") or containsLower(trimmed, "api-key")) return null;
    if (containsLower(trimmed, "bearer")) return null;
    return trimmed;
}

fn stripCommand(text: []const u8) ?[]const u8 {
    const lower_prefix = struct {
        fn starts(s: []const u8, p: []const u8) bool {
            if (s.len < p.len) return false;
            for (p, s[0..p.len]) |want, got| {
                const folded = if (got >= 'A' and got <= 'Z') got + ('a' - 'A') else got;
                if (want != folded) return false;
            }
            return true;
        }
    };
    const prefixes = [_][]const u8{ "point to the ", "point at the ", "highlight the ", "point to ", "point at ", "highlight " };
    for (prefixes) |prefix| {
        if (lower_prefix.starts(text, prefix)) {
            var body = text[prefix.len..];
            while (body.len > 0 and (body[body.len - 1] == '.' or body[body.len - 1] == '?')) body = body[0 .. body.len - 1];
            while (body.len > 0 and body[body.len - 1] == ' ') body = body[0 .. body.len - 1];
            return body;
        }
    }
    return null;
}

fn nameMatches(item: Seen, query: []const u8) bool {
    if (eqlFold(item.name, query)) return true;
    var buf: [120]u8 = undefined;
    if (item.name.len + 1 + item.role.len > buf.len) return false;
    @memcpy(buf[0..item.name.len], item.name);
    buf[item.name.len] = ' ';
    @memcpy(buf[item.name.len + 1 ..][0..item.role.len], item.role);
    return eqlFold(buf[0 .. item.name.len + 1 + item.role.len], query);
}

fn usable(item: Seen) bool {
    if (cleanName(item.name) == null) return false;
    if (!(item.width >= 3 and item.height >= 3)) return false;
    const roles = [_][]const u8{ "button", "link", "tab", "radio", "checkbox", "menuitem", "switch" };
    for (roles) |role| if (std.mem.eql(u8, item.role, role)) return true;
    return false;
}

fn hit(items: []const Seen, x: f64, y: f64) ?usize {
    var found: ?usize = null;
    for (items, 0..) |item, i| {
        if (x >= item.x and y >= item.y and x < item.x + item.width and y < item.y + item.height) {
            if (found != null) return null;
            found = i;
        }
    }
    return found;
}

fn lessTopLeft(items: []const Seen, a: usize, b: usize) bool {
    if (items[a].y < items[b].y) return true;
    if (items[a].y > items[b].y) return false;
    return items[a].x < items[b].x;
}

fn selection(value: []const u8) ?i32 {
    if (value.len == 0 or value.len > 32) return null;
    if (std.mem.indexOfScalar(u8, value, ' ') == null) {
        var index: i32 = 0;
        for (value) |c| {
            if (c < '0' or c > '9') {
                index = -1;
                break;
            }
            index = index * 10 + (c - '0');
        }
        if (index > 0 and index <= limit) return index;
    }
    if (chineseSelection(value)) |index| return index;
    for (words, 0..) |word, i| {
        if (i == 0) continue;
        if (std.mem.eql(u8, value, word)) return @intCast(i);
    }
    return null;
}

fn chineseSelection(value: []const u8) ?i32 {
    const digits = [_][]const u8{ "零", "一", "二", "三", "四", "五", "六", "七", "八", "九" };
    if (std.mem.eql(u8, value, "十")) return 10;
    if (eat(value, "十")) |rest| {
        for (digits[1..], 1..) |digit, i| if (std.mem.eql(u8, rest, digit)) return @intCast(10 + i);
    }
    const tens = [_]struct { []const u8, i32 }{ .{ "二十", 20 }, .{ "三十", 30 }, .{ "四十", 40 } };
    for (tens) |pair| {
        if (std.mem.eql(u8, value, pair[0])) return pair[1];
        if (eat(value, pair[0])) |rest| {
            for (digits[1..], 1..) |digit, i| if (std.mem.eql(u8, rest, digit)) return pair[1] + @as(i32, @intCast(i));
        }
    }
    for (digits[1..], 1..) |digit, i| if (std.mem.eql(u8, value, digit)) return @intCast(i);
    return null;
}

fn looksLikeNumber(text: []const u8, value: []const u8) bool {
    if (std.mem.startsWith(u8, text, "click number")) return true;
    if (std.mem.startsWith(u8, text, "click +") or std.mem.startsWith(u8, text, "click -") or std.mem.startsWith(u8, text, "click #")) return true;
    const after = eat(text, "click ") orelse return false;
    if (after.len > 0 and after[0] >= '0' and after[0] <= '9') return true;
    const head = if (std.mem.indexOfScalar(u8, value, ' ')) |at| value[0..at] else value;
    const big = [_][]const u8{ "fifty", "sixty", "seventy", "eighty", "ninety" };
    for (big) |word| if (std.mem.eql(u8, head, word)) return true;
    for (words) |word| if (std.mem.eql(u8, head, word)) return true;
    return false;
}

fn dashesToSpaces(text: []const u8, out: []u8) []const u8 {
    const n = @min(text.len, out.len);
    for (text[0..n], 0..) |c, i| out[i] = if (c == '-') ' ' else c;
    return out[0..n];
}

fn stripOnePunct(text: []const u8) []const u8 {
    if (text.len == 0) return text;
    if (std.mem.endsWith(u8, text, "。") or std.mem.endsWith(u8, text, "！")) return text[0 .. text.len - 3];
    if (text[text.len - 1] == '.' or text[text.len - 1] == '!') return text[0 .. text.len - 1];
    return text;
}

fn eat(text: []const u8, prefix: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, text, prefix)) return text[prefix.len..];
    return null;
}

fn eqlFold(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const fa = if (ca >= 'A' and ca <= 'Z') ca + ('a' - 'A') else ca;
        const fb = if (cb >= 'A' and cb <= 'Z') cb + ('a' - 'A') else cb;
        if (fa != fb) return false;
    }
    return true;
}

fn containsLower(text: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or text.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= text.len) : (i += 1) {
        if (eqlFold(text[i..][0..needle.len], needle)) return true;
    }
    return false;
}

test "show, hide and numbered clicks" {
    try std.testing.expect(parse("show numbers", false, "auto") == .show);
    try std.testing.expect(parse("Please show the numbers", false, "auto") == .show);
    try std.testing.expect(parse("hide the numbers", true, "auto") == .hide);
    try std.testing.expectEqual(@as(i32, 2), parse("click 2", false, "auto").pick);
    try std.testing.expectEqual(@as(i32, 2), parse("click number two", false, "auto").pick);
    try std.testing.expectEqual(@as(i32, 48), parse("click forty-eight", false, "auto").pick);
    try std.testing.expect(parse("click 49", false, "auto") == .miss);
    try std.testing.expect(parse("click fifty", false, "auto") == .miss);
    try std.testing.expect(parse("click the Search button", false, "auto") == .none);
    try std.testing.expect(parse("click the Search button", true, "auto") == .miss);
    try std.testing.expect(parse("click", true, "auto") == .miss);
    try std.testing.expect(parse("scroll down", true, "auto") == .none);
    try std.testing.expect(parse("显示编号", false, "zh") == .show);
    try std.testing.expectEqual(@as(i32, 12), parse("点击编号 十二", false, "auto").pick);
}

test "point phrases and a single matching control" {
    var buf: [160]u8 = undefined;
    const label = pointLabel("point to the Search button.", &buf).?;
    try std.testing.expectEqualStrings("Search button", label);
    const items = [_]Seen{
        .{ .name = "Search", .role = "button", .x = 10, .y = 10, .width = 40, .height = 20, .index = 3 },
        .{ .name = "Cancel", .role = "button", .x = 80, .y = 10, .width = 40, .height = 20, .index = 4 },
    };
    try std.testing.expectEqual(@as(usize, 0), findPoint(&items, label).?);
    try std.testing.expect(findPoint(&items, "button") == null);
    try std.testing.expect(cleanName("password") == null);
    try std.testing.expectEqualStrings("Search", cleanName(" Search ").?);

    var badges: [8]Badge = undefined;
    const n = layout(&items, &badges);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(i32, 1), badges[0].number);
    try std.testing.expectEqual(@as(i32, 3), badges[0].index);
}
