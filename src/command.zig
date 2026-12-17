//! Local desktop commands.
//!
//! The phrases match the built-in command language in vendors/opensky:
//! a request is either one exact local action, or it is left untouched.
//! Nothing here launches a process or posts input. The Mac shell does that
//! after `reject` returns null.

const std = @import("std");

pub const max_input: usize = 5000;

pub const Action = enum {
    open,
    click,
    double_click,
    right_click,
    scroll,
    press,
    type,
    label,
    copy_region,
    record,
};

pub const Step = struct {
    action: Action,
    /// Points at the caller's input, or at a static canonical name.
    /// Press chords live in `chord` instead, so a copied step stays valid.
    text: []const u8 = "",
    chord: [96]u8 = undefined,
    chord_len: u8 = 0,
    dy: i32 = 0,
    seconds: i32 = 0,

    pub fn payload(self: *const Step) []const u8 {
        if (self.chord_len != 0) return self.chord[0..self.chord_len];
        return self.text;
    }
};

pub const Session = struct {
    previous_at_ms: ?i64 = null,
    previous_sign: i32 = 0,

    pub fn reset(self: *Session) void {
        self.previous_at_ms = null;
        self.previous_sign = 0;
    }

    pub fn match(self: *Session, input: []const u8, language: []const u8, now_ms: i64) ?Step {
        const previous_at = self.previous_at_ms;
        const previous_sign = self.previous_sign;
        self.reset();
        if (input.len > max_input) return null;
        if (previous_at) |at| {
            if (previous_sign != 0 and now_ms - at >= 0 and now_ms - at < 15_000 and isFollowUp(input, language)) {
                return .{ .action = .scroll, .dy = previous_sign * 200 };
            }
        }
        var step: Step = .{ .action = .click };
        if (!local(input, language, &step)) return null;
        return step;
    }

    pub fn completed(self: *Session, step: Step, now_ms: i64) void {
        if (step.action == .scroll and step.dy != 0) {
            self.previous_at_ms = now_ms;
            self.previous_sign = if (step.dy > 0) 1 else -1;
        }
    }
};

pub fn reject(step: *const Step) ?[:0]const u8 {
    switch (step.action) {
        .open => {
            if (folderId(step.text) == null and programId(step.text) == null) return "Unsupported app";
        },
        .type, .label => {
            const text = std.mem.trim(u8, step.text, " \t\r\n");
            if (text.len == 0 or step.text.len > max_input) return "Invalid text";
        },
        .press => {
            if (!chordOnly(step.payload())) return "Unsupported shortcut";
        },
        .scroll => {
            if (@abs(step.dy) > 3000) return "Invalid scroll amount";
        },
        .record => {
            if (step.seconds < 1 or step.seconds > 15) return "Record 1–15 seconds";
        },
        .click, .double_click, .right_click, .copy_region => {},
    }
    return null;
}

/// Canonical folder name to the id `appkit.m` opens. Videos is the command
/// name; the Mac folder is Movies.
pub fn folderId(name: []const u8) ?i32 {
    const names = [_][]const u8{ "desktop", "downloads", "documents", "pictures", "videos" };
    for (names, 0..) |folder, i| {
        if (std.mem.eql(u8, name, folder)) return @intCast(i);
    }
    return null;
}

pub fn programId(name: []const u8) ?i32 {
    const canonical = if (std.mem.eql(u8, name, "notepad")) "textedit" else name;
    const names = [_][]const u8{
        "calendar", "mail",    "calculator", "notes",
        "files",    "browser", "settings",   "music",
        "camera",   "spotify", "chrome",     "slack",
        "textedit",
    };
    for (names, 0..) |program, i| {
        if (std.mem.eql(u8, canonical, program)) return @intCast(i);
    }
    return null;
}

pub fn programTitle(id: i32) []const u8 {
    return switch (id) {
        0 => "Calendar",
        1 => "Mail",
        2 => "Calculator",
        3 => "Notes",
        4 => "Finder",
        5 => "Safari",
        6 => "System Settings",
        7 => "Music",
        8 => "Photo Booth",
        9 => "Spotify",
        10 => "Google Chrome",
        11 => "Slack",
        12 => "TextEdit",
        else => "that app",
    };
}

pub fn folderTitle(id: i32) []const u8 {
    return switch (id) {
        0 => "Desktop",
        1 => "Downloads",
        2 => "Documents",
        3 => "Pictures",
        4 => "Videos",
        else => "that folder",
    };
}

pub fn allowsChinese(language: []const u8) bool {
    return chineseLanguage(language);
}

/// Lowercased, with the wake phrase and polite padding removed.
/// `out` must hold at least `trimmed.len` bytes. Returns "" if it does not fit.
pub fn spokenPhrase(input: []const u8, out: []u8) []const u8 {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (trimmed.len > max_input or trimmed.len > out.len) return "";
    return spoken(trimmed, out);
}

fn local(input: []const u8, language: []const u8, step: *Step) bool {
    const typed = std.mem.trimStart(u8, input, " \t\r\n");
    if (startsWithIgnoreCase(typed, "type ")) {
        const rest = typed["type ".len..];
        if (std.mem.trim(u8, rest, " \t\r\n").len != 0) {
            step.* = .{ .action = .type, .text = rest };
            return true;
        }
    }

    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (startsWithIgnoreCase(trimmed, "label ")) {
        const rest = trimmed["label ".len..];
        if (rest.len != 0) {
            step.* = .{ .action = .label, .text = rest };
            return true;
        }
    }

    if (chineseLanguage(language)) {
        if (chineseChrome(trimmed)) {
            step.* = .{ .action = .open, .text = "chrome" };
            return true;
        }
        if (chineseArrow(trimmed)) |direction| {
            return storePress(step, direction);
        }
    }

    var lower: [max_input]u8 = undefined;
    const text = spoken(trimmed, &lower);

    if (parseOpen(text)) |name| {
        step.* = .{ .action = .open, .text = name };
        return true;
    }
    if (shortcut(text, step)) return true;

    var folded: [max_input]u8 = undefined;
    // Prefix stripping is case-insensitive, and trailing punctuation stays so
    // "press primary+." is not eaten before the chord is checked.
    const folded_spaced = collapseLower(trimmed, &folded);
    const candidates = [_][]const u8{ trimmed, stripWakeAndPolite(folded_spaced), text };
    for (candidates) |candidate| {
        const rest = pressRest(candidate) orelse continue;
        if (storePress(step, rest)) return true;
    }

    if (std.mem.eql(u8, text, "click")) {
        step.* = .{ .action = .click };
        return true;
    }
    if (parseRecord(text)) |seconds| {
        step.* = .{ .action = .record, .seconds = seconds };
        return true;
    }
    return false;
}

fn isFollowUp(input: []const u8, language: []const u8) bool {
    var lower: [max_input]u8 = undefined;
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    const text = spoken(trimmed, &lower);
    if (std.mem.eql(u8, text, "a little more") or
        std.mem.eql(u8, text, "a bit more") or
        std.mem.eql(u8, text, "scroll a little more"))
        return true;
    if (!chineseLanguage(language)) return false;
    const phrases = [_][]const u8{ "再滚动一点", "再滾動一點", "再捲動一點" };
    for (phrases) |phrase| {
        const rest = eat(trimmed, phrase) orelse continue;
        if (onePunct(rest).len == 0) return true;
    }
    return false;
}

fn shortcut(text: []const u8, step: *Step) bool {
    const keys = [_]struct { []const u8, []const u8 }{
        .{ "new tab", "primary+t" },
        .{ "open a new tab", "primary+t" },
        .{ "open new tab", "primary+t" },
        .{ "next tab", "ctrl+tab" },
        .{ "previous tab", "ctrl+shift+tab" },
        .{ "last tab", "primary+9" },
        .{ "reopen closed tab", "primary+shift+t" },
        .{ "reopen the last tab", "primary+shift+t" },
        .{ "address bar", "primary+l" },
        .{ "select the address bar", "primary+l" },
        .{ "focus the address bar", "primary+l" },
        .{ "find on page", "primary+f" },
        .{ "find on this page", "primary+f" },
        .{ "zoom in", "primary+=" },
        .{ "zoom out", "primary+-" },
        .{ "reset zoom", "primary+0" },
        .{ "actual size", "primary+0" },
        .{ "page down", "pagedown" },
        .{ "page up", "pageup" },
        .{ "select all", "primary+a" },
        .{ "copy selection", "primary+c" },
        .{ "copy the selection", "primary+c" },
        .{ "copy selected text", "primary+c" },
        .{ "bold the selection", "primary+b" },
        .{ "bold selected text", "primary+b" },
        .{ "italicize the selection", "primary+i" },
        .{ "italicize selected text", "primary+i" },
        .{ "underline the selection", "primary+u" },
        .{ "underline selected text", "primary+u" },
    };
    // The second column is the Windows and Linux chord. primary stays Command on macOS.
    const mac_navigation = [_]struct { []const u8, []const u8 }{
        .{ "go back", "primary+[" },
        .{ "go forward", "primary+]" },
        .{ "switch apps", "primary+tab" },
        .{ "scroll to the top", "primary+up" },
        .{ "scroll to the bottom", "primary+down" },
        .{ "start of line", "primary+left" },
        .{ "end of line", "primary+right" },
        .{ "select to the start of the line", "primary+shift+left" },
        .{ "select to the end of the line", "primary+shift+right" },
        .{ "select previous word", "alt+shift+left" },
        .{ "select next word", "alt+shift+right" },
    };
    const other_navigation = [_]struct { []const u8, []const u8 }{
        .{ "go back", "alt+left" },
        .{ "go forward", "alt+right" },
        .{ "switch apps", "alt+tab" },
        .{ "scroll to the top", "ctrl+home" },
        .{ "scroll to the bottom", "ctrl+end" },
        .{ "start of line", "home" },
        .{ "end of line", "end" },
        .{ "select to the start of the line", "shift+home" },
        .{ "select to the end of the line", "shift+end" },
        .{ "select previous word", "ctrl+shift+left" },
        .{ "select next word", "ctrl+shift+right" },
    };
    const navigation = if (@import("builtin").os.tag == .macos) mac_navigation else other_navigation;
    for (navigation) |row| {
        if (std.mem.eql(u8, text, row[0])) return storePress(step, row[1]);
    }
    for (keys) |row| {
        if (std.mem.eql(u8, text, row[0])) return storePress(step, row[1]);
    }
    if (relativeTab(text)) |phrase| {
        for (keys) |row| {
            if (std.mem.eql(u8, phrase, row[0])) return storePress(step, row[1]);
        }
    }
    if (numberedTab(text)) |digit| {
        var buf: [16]u8 = undefined;
        const chord = std.fmt.bufPrint(&buf, "primary+{c}", .{digit}) catch return false;
        return storePress(step, chord);
    }
    if (arrowKey(text)) |direction| return storePress(step, direction);
    if (parseScroll(text, step)) return true;
    if (std.mem.eql(u8, text, "right click") or std.mem.eql(u8, text, "right-click")) {
        step.* = .{ .action = .right_click };
        return true;
    }
    if (std.mem.eql(u8, text, "double click") or std.mem.eql(u8, text, "double-click")) {
        step.* = .{ .action = .double_click };
        return true;
    }
    if (std.mem.eql(u8, text, "screenshot") or
        std.mem.eql(u8, text, "take a screenshot") or
        std.mem.eql(u8, text, "copy a screenshot"))
    {
        step.* = .{ .action = .copy_region };
        return true;
    }
    return false;
}

fn relativeTab(text: []const u8) ?[]const u8 {
    const rest = eat(text, "go to ") orelse eat(text, "switch to ") orelse return null;
    const phrase = eat(rest, "the ") orelse rest;
    if (std.mem.eql(u8, phrase, "next tab") or
        std.mem.eql(u8, phrase, "previous tab") or
        std.mem.eql(u8, phrase, "last tab"))
        return phrase;
    return null;
}

fn numberedTab(text: []const u8) ?u8 {
    const rest = eat(text, "go to tab ") orelse eat(text, "switch to tab ") orelse eat(text, "tab ") orelse return null;
    if (rest.len == 1 and rest[0] >= '1' and rest[0] <= '9') return rest[0];
    return null;
}

fn arrowKey(text: []const u8) ?[]const u8 {
    const rest = eat(text, "press ") orelse return null;
    const body = eat(rest, "the ") orelse rest;
    const dirs = [_]struct { []const u8, []const u8 }{
        .{ "left", "left" },
        .{ "right", "right" },
        .{ "up", "up" },
        .{ "down", "down" },
    };
    for (dirs) |dir| {
        const after = eat(body, dir[0]) orelse continue;
        if (std.mem.eql(u8, after, " arrow") or std.mem.eql(u8, after, " arrow key")) return dir[1];
    }
    return null;
}

fn parseScroll(text: []const u8, step: *Step) bool {
    const rest = eat(text, "scroll ") orelse return false;
    var sign: i32 = 1;
    var amount_text: []const u8 = undefined;
    if (eat(rest, "up")) |after| {
        sign = -1;
        amount_text = after;
    } else if (eat(rest, "down")) |after| {
        amount_text = after;
    } else return false;

    var amount: i32 = 600;
    if (amount_text.len != 0) {
        if (amount_text[0] != ' ') return false;
        const amount_word = amount_text[1..];
        if (amount_word.len == 0) return false;
        if (std.mem.eql(u8, amount_word, "more") or std.mem.eql(u8, amount_word, "again")) {
            amount = 600;
        } else if (isLittle(amount_word)) {
            amount = 200;
        } else if (parseAmount(amount_word)) |value| {
            amount = value;
        } else return false;
    }
    step.* = .{ .action = .scroll, .dy = sign * amount };
    return true;
}

fn isLittle(text: []const u8) bool {
    var rest = eat(text, "a ") orelse return false;
    if (eat(rest, "little")) |after| {
        rest = after;
        if (eat(rest, " bit")) |bit| rest = bit;
    } else if (eat(rest, "bit")) |after| {
        rest = after;
    } else return false;
    if (eat(rest, " more")) |after| rest = after;
    return rest.len == 0;
}

fn parseAmount(text: []const u8) ?i32 {
    if (text.len == 0 or text.len > 6) return null;
    var value: i32 = 0;
    for (text) |c| {
        if (c < '0' or c > '9') return null;
        value = value * 10 + (c - '0');
    }
    return value;
}

fn parseRecord(text: []const u8) ?i32 {
    const rest = eat(text, "record ") orelse return null;
    var i: usize = 0;
    while (i < rest.len and rest[i] >= '0' and rest[i] <= '9') i += 1;
    if (i == 0 or i > 6) return null;
    const tail = rest[i..];
    if (tail.len != 0 and !std.mem.eql(u8, tail, " second") and !std.mem.eql(u8, tail, " seconds")) return null;
    return parseAmount(rest[0..i]);
}

fn parseOpen(text: []const u8) ?[]const u8 {
    var rest = eat(text, "open ") orelse return null;
    if (eat(rest, "up ")) |after| rest = after;
    if (eat(rest, "my ")) |after| {
        rest = after;
    } else if (eat(rest, "the ")) |after| rest = after;

    var kind: enum { any, app, folder } = .any;
    var name = rest;
    if (std.mem.endsWith(u8, rest, " folder")) {
        kind = .folder;
        name = rest[0 .. rest.len - " folder".len];
    } else if (std.mem.endsWith(u8, rest, " app")) {
        kind = .app;
        name = rest[0 .. rest.len - " app".len];
    }
    if (name.len == 0) return null;
    for (name) |c| {
        if (!((c >= 'a' and c <= 'z') or c == ' ')) return null;
    }
    const canonical = appName(name);
    const folder = folderId(canonical) != null;
    const program = programId(canonical) != null;
    if (kind != .app and folder) return canonical;
    if (kind != .folder and program) return canonical;
    return null;
}

fn appName(name: []const u8) []const u8 {
    var text = name;
    if (std.mem.endsWith(u8, text, ".app")) text = text[0 .. text.len - ".app".len];
    const aliases = [_]struct { []const u8, []const u8 }{
        .{ "safari", "browser" },
        .{ "web browser", "browser" },
        .{ "default browser", "browser" },
        .{ "google chrome", "chrome" },
        .{ "finder", "files" },
        .{ "file explorer", "files" },
        .{ "system settings", "settings" },
        .{ "system preferences", "settings" },
        .{ "photo booth", "camera" },
        .{ "apple music", "music" },
    };
    for (aliases) |alias| {
        if (std.mem.eql(u8, text, alias[0])) return alias[1];
    }
    return text;
}

fn storePress(step: *Step, raw: []const u8) bool {
    var chord: [96]u8 = undefined;
    const normalized = normalizeShortcut(raw, &chord) orelse return false;
    if (!chordOnly(normalized)) return false;
    step.* = .{ .action = .press };
    @memcpy(step.chord[0..normalized.len], normalized);
    step.chord_len = @intCast(normalized.len);
    if (normalized.len < step.chord.len) step.chord[normalized.len] = 0;
    return true;
}

fn normalizeShortcut(value: []const u8, out: []u8) ?[]const u8 {
    var collapsed: [max_input]u8 = undefined;
    if (value.len > collapsed.len) return null;
    const spaced = collapseLower(value, &collapsed);
    var joined: [max_input]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < spaced.len) : (i += 1) {
        if (spaced[i] == ' ' and ((i + 1 < spaced.len and spaced[i + 1] == '+') or (i > 0 and spaced[i - 1] == '+'))) continue;
        if (n >= joined.len) return null;
        joined[n] = spaced[i];
        n += 1;
    }
    var w: usize = 0;
    var part_start: usize = 0;
    var first = true;
    while (part_start <= n) {
        var part_end = part_start;
        while (part_end < n and joined[part_end] != '+') part_end += 1;
        const part = aliasKey(joined[part_start..part_end]);
        if (!first) {
            if (w >= out.len) return null;
            out[w] = '+';
            w += 1;
        }
        first = false;
        if (w + part.len > out.len) return null;
        @memcpy(out[w..][0..part.len], part);
        w += part.len;
        if (part_end >= n) break;
        part_start = part_end + 1;
    }
    return out[0..w];
}

fn aliasKey(part: []const u8) []const u8 {
    const aliases = [_]struct { []const u8, []const u8 }{
        .{ "control", "ctrl" },
        .{ "ctl", "ctrl" },
        .{ "cmd", "primary" },
        .{ "command", "primary" },
        .{ "win", "meta" },
        .{ "windows", "meta" },
        .{ "super", "meta" },
        .{ "os", "meta" },
        .{ "gui", "meta" },
        .{ "option", "alt" },
        .{ "opt", "alt" },
        .{ "return", "enter" },
        .{ "cr", "enter" },
        .{ "esc", "escape" },
        .{ "del", "delete" },
        .{ "bs", "backspace" },
        .{ "spacebar", "space" },
        .{ "space bar", "space" },
        .{ "arrowup", "up" },
        .{ "arrow up", "up" },
        .{ "arrowdown", "down" },
        .{ "arrow down", "down" },
        .{ "arrowleft", "left" },
        .{ "arrow left", "left" },
        .{ "arrowright", "right" },
        .{ "arrow right", "right" },
        .{ "pgup", "pageup" },
        .{ "page up", "pageup" },
        .{ "prior", "pageup" },
        .{ "pgdn", "pagedown" },
        .{ "page down", "pagedown" },
        .{ "next", "pagedown" },
        .{ "equal", "=" },
        .{ "equals", "=" },
        .{ "minus", "-" },
        .{ "dash", "-" },
        .{ "hyphen", "-" },
        .{ "comma", "," },
        .{ "period", "." },
        .{ "dot", "." },
        .{ "slash", "/" },
        .{ "forwardslash", "/" },
        .{ "bracketleft", "[" },
        .{ "leftbracket", "[" },
        .{ "bracketright", "]" },
        .{ "rightbracket", "]" },
    };
    for (aliases) |alias| {
        if (std.mem.eql(u8, part, alias[0])) return alias[1];
    }
    return part;
}

fn chordOnly(chord: []const u8) bool {
    if (chord.len == 0) return false;
    var parts: [5][]const u8 = undefined;
    var count: usize = 0;
    var start: usize = 0;
    for (chord, 0..) |c, i| {
        if (c != '+') continue;
        if (count >= 4) return false;
        parts[count] = chord[start..i];
        count += 1;
        start = i + 1;
    }
    if (count >= 5) return false;
    parts[count] = chord[start..];
    count += 1;
    var i: usize = 0;
    while (i + 1 < count) : (i += 1) {
        if (!isModifier(parts[i])) return false;
    }
    return isKey(parts[count - 1]);
}

fn isModifier(part: []const u8) bool {
    return std.mem.eql(u8, part, "primary") or
        std.mem.eql(u8, part, "ctrl") or
        std.mem.eql(u8, part, "alt") or
        std.mem.eql(u8, part, "shift") or
        std.mem.eql(u8, part, "meta");
}

fn isKey(part: []const u8) bool {
    if (part.len == 1) {
        const c = part[0];
        return (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == ',' or c == '.' or c == '/' or c == '=' or c == '[' or c == ']' or c == '-';
    }
    const named = [_][]const u8{
        "space", "enter", "tab", "escape", "backspace", "delete", "home", "end", "left", "right", "up", "down", "pageup", "pagedown",
    };
    for (named) |name| if (std.mem.eql(u8, part, name)) return true;
    return false;
}

fn pressRest(candidate: []const u8) ?[]const u8 {
    if (!startsWithIgnoreCase(candidate, "press ")) return null;
    const rest = candidate["press ".len..];
    if (rest.len == 0) return null;
    return rest;
}

fn spoken(trimmed: []const u8, out: []u8) []const u8 {
    const bare = stripTrailingPunct(collapseLower(trimmed, out));
    return stripTrailingPlease(stripWakeAndPolite(bare));
}

fn stripWakeAndPolite(text: []const u8) []const u8 {
    return stripPolite(stripWake(text));
}

fn stripWake(text: []const u8) []const u8 {
    if (stripSky(text)) |rest| return rest;
    if (stripDive(text)) |rest| return rest;
    if (stripHey(text)) |after_hey| {
        if (stripSky(after_hey)) |rest| return rest;
        if (stripDive(after_hey)) |rest| return rest;
    }
    return text;
}

fn stripPolite(text: []const u8) []const u8 {
    var out = text;
    if (stripPleaseCanYou(out)) |rest| out = rest;
    if (stripWord(out, "please")) |rest| out = rest;
    return out;
}

fn stripPleaseCanYou(text: []const u8) ?[]const u8 {
    const body = stripWord(text, "please") orelse text;
    const verb = eat(body, "can ") orelse eat(body, "could ") orelse return null;
    return eat(verb, "you ");
}

fn stripHey(text: []const u8) ?[]const u8 {
    return stripWord(text, "hey");
}

fn stripWord(text: []const u8, word: []const u8) ?[]const u8 {
    var body = eat(text, word) orelse return null;
    if (body.len > 0 and body[0] == ',') body = body[1..];
    if (body.len == 0 or body[0] != ' ') return null;
    return trimLeftSpace(body);
}

fn stripSky(text: []const u8) ?[]const u8 {
    const rest = eat(text, "open") orelse return null;
    return wakeTail(rest, "sky");
}

fn stripDive(text: []const u8) ?[]const u8 {
    if (eat(text, "opendive")) |rest| return wakeTail(rest, "");
    const rest = eat(text, "open") orelse return null;
    const spaced = trimLeftSpace(rest);
    if (spaced.len == rest.len) return null;
    return wakeTail(eat(spaced, "dive") orelse return null, "");
}

fn wakeTail(rest: []const u8, name: []const u8) ?[]const u8 {
    var body = trimLeftSpace(rest);
    if (name.len != 0) {
        body = eat(body, name) orelse return null;
    }
    if (body.len > 0 and body[0] == ',') body = body[1..];
    if (body.len == 0 or body[0] != ' ') return null;
    return trimLeftSpace(body);
}

fn stripTrailingPlease(text: []const u8) []const u8 {
    const suffix = " please";
    if (!std.mem.endsWith(u8, text, suffix)) return text;
    var cut = text[0 .. text.len - suffix.len];
    if (std.mem.endsWith(u8, cut, ",")) cut = cut[0 .. cut.len - 1];
    return cut;
}

fn stripTrailingPunct(text: []const u8) []const u8 {
    var end = text.len;
    while (end > 0 and (text[end - 1] == '.' or text[end - 1] == '!' or text[end - 1] == '?')) end -= 1;
    while (end > 0 and text[end - 1] == ' ') end -= 1;
    return text[0..end];
}

fn collapseLower(text: []const u8, out: []u8) []const u8 {
    var n: usize = 0;
    var pending_space = false;
    var started = false;
    for (text) |c| {
        if (isSpace(c)) {
            if (started) pending_space = true;
            continue;
        }
        if (pending_space) {
            if (n >= out.len) break;
            out[n] = ' ';
            n += 1;
            pending_space = false;
        }
        if (n >= out.len) break;
        out[n] = asciiLower(c);
        n += 1;
        started = true;
    }
    return out[0..n];
}

fn chineseLanguage(language: []const u8) bool {
    return std.mem.eql(u8, language, "auto") or
        std.mem.eql(u8, language, "zh") or
        std.mem.eql(u8, language, "zh-Hans") or
        std.mem.eql(u8, language, "zh-Hant");
}

fn chineseChrome(text: []const u8) bool {
    var rest = eat(text, "打开") orelse eat(text, "打開") orelse eat(text, "开启") orelse eat(text, "開啟") orelse return false;
    rest = trimLeftSpace(rest);
    if (startsWithIgnoreCase(rest, "google")) {
        rest = rest["google".len..];
        if (rest.len == 0 or rest[0] != ' ') return false;
        rest = trimLeftSpace(rest);
    }
    if (!startsWithIgnoreCase(rest, "chrome")) return false;
    rest = onePunct(rest["chrome".len..]);
    return rest.len == 0;
}

fn chineseArrow(text: []const u8) ?[]const u8 {
    var rest = eat(text, "按") orelse return null;
    if (eat(rest, "下")) |after| rest = after;
    rest = eat(rest, "向") orelse return null;
    const dirs = [_]struct { []const u8, []const u8 }{
        .{ "左", "left" },
        .{ "右", "right" },
        .{ "上", "up" },
        .{ "下", "down" },
    };
    for (dirs) |dir| {
        const after = eat(rest, dir[0]) orelse continue;
        const keyed = eat(after, "键") orelse eat(after, "鍵") orelse return null;
        if (onePunct(keyed).len == 0) return dir[1];
        return null;
    }
    return null;
}

fn onePunct(text: []const u8) []const u8 {
    if (eat(text, "。")) |rest| return rest;
    if (eat(text, "！")) |rest| return rest;
    if (eat(text, "？")) |rest| return rest;
    if (text.len > 0 and (text[0] == '.' or text[0] == '!' or text[0] == '?')) return text[1..];
    return text;
}

fn eat(text: []const u8, prefix: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, text, prefix)) return text[prefix.len..];
    return null;
}

fn trimLeftSpace(text: []const u8) []const u8 {
    return std.mem.trimStart(u8, text, " ");
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == '\x0b' or c == '\x0c';
}

fn asciiLower(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + ('a' - 'A') else c;
}

fn startsWithIgnoreCase(text: []const u8, prefix: []const u8) bool {
    if (text.len < prefix.len) return false;
    for (prefix, text[0..prefix.len]) |want, got| {
        if (asciiLower(want) != asciiLower(got)) return false;
    }
    return true;
}

fn expectOpen(input: []const u8, name: []const u8) !void {
    var session: Session = .{};
    const step = session.match(input, "auto", 0) orelse return error.NoMatch;
    try std.testing.expectEqual(Action.open, step.action);
    try std.testing.expectEqualStrings(name, step.text);
    try std.testing.expect(reject(&step) == null);
}

fn expectNone(input: []const u8) !void {
    var session: Session = .{};
    try std.testing.expect(session.match(input, "auto", 0) == null);
}

test "named apps and folders, including polite requests" {
    const opens = [_]struct { []const u8, []const u8 }{
        .{ "Hey Opensky, can you open Chrome?", "chrome" },
        .{ "Hey, Open Sky, can you open Chrome?", "chrome" },
        .{ "Opensky, please open my Downloads folder.", "downloads" },
        .{ "Open the desktop", "desktop" },
        .{ "Open my documents", "documents" },
        .{ "Could you open pictures, please?", "pictures" },
        .{ "Please can you open Chrome?", "chrome" },
        .{ "Hey Opensky, please could you please open my Downloads folder", "downloads" },
        .{ "open videos", "videos" },
        .{ "Open Safari", "browser" },
        .{ "open Google Chrome", "chrome" },
        .{ "Open up Finder.", "files" },
        .{ "open the calculator app", "calculator" },
        .{ "Can you open System Settings?", "settings" },
        .{ "open up my downloads", "downloads" },
        .{ "Hey OpenDive, can you open Notes?", "notes" },
        .{ "OpenDive, open Mail", "mail" },
    };
    for (opens) |row| try expectOpen(row[0], row[1]);

    const rejected = [_][]const u8{
        "open ../Documents",
        "open the chrome folder",
        "open https://example.com",
        "don't open Chrome",
        "open constructor",
        "open the downloads app",
        "open the safari folder",
        "open app",
        "open up",
        "open google chrome and safari",
        "click and scroll down",
        "press enter then click",
        "Please don't press primary+.",
        "Please can you not open Chrome",
        "Please press primary+. then click",
        "Could you press primary+",
        "scroll more",
        "scroll up if needed",
        "open downloads and erase them",
        "double click the second one",
        "open my work folder",
        "Hey, Open Sky, don't open Chrome",
        "scroll down, then go back up",
        "go to the next tab and close it",
        "switch to the previous tab if it is open",
    };
    for (rejected) |input| try expectNone(input);
}

test "typing, scrolling and chords keep their literal meaning" {
    var session: Session = .{};
    const typed = session.match("type Hi, Sky!", "auto", 0).?;
    try std.testing.expectEqual(Action.type, typed.action);
    try std.testing.expectEqualStrings("Hi, Sky!", typed.text);

    const label = session.match("label Hello", "auto", 0).?;
    try std.testing.expectEqualStrings("Hello", label.text);

    const up = session.match("scroll up 200", "auto", 0).?;
    try std.testing.expectEqual(@as(i32, -200), up.dy);
    const down = session.match("scroll down a little", "auto", 0).?;
    try std.testing.expectEqual(@as(i32, 200), down.dy);
    const page = session.match("scroll down", "auto", 0).?;
    try std.testing.expectEqual(@as(i32, 600), page.dy);

    const chord = session.match("press Command + page up", "auto", 0).?;
    try std.testing.expectEqualStrings("primary+pageup", chord.payload());
    const dotted = session.match("press primary+.", "auto", 0).?;
    try std.testing.expectEqualStrings("primary+.", dotted.payload());

    try expectNone("open mail and find lunch");
    try expectNone("open constructor");

    const huge = session.match("scroll down 3001", "auto", 0).?;
    try std.testing.expectEqualStrings("Invalid scroll amount", reject(&huge).?);
    const recorded = session.match("record 3", "auto", 0).?;
    try std.testing.expectEqual(@as(i32, 3), recorded.seconds);
    const too_long = session.match("record 60", "auto", 0).?;
    try std.testing.expectEqualStrings("Record 1–15 seconds", reject(&too_long).?);
}

test "mac shortcuts and a scroll follow-up" {
    var session: Session = .{};
    const zoom = session.match("zoom in", "auto", 0).?;
    try std.testing.expectEqualStrings("primary+=", zoom.payload());
    const back = session.match("go back", "auto", 0).?;
    const back_chord = if (@import("builtin").os.tag == .macos) "primary+[" else "alt+left";
    try std.testing.expectEqualStrings(back_chord, back.payload());
    const tab = session.match("switch to tab 3", "auto", 0).?;
    try std.testing.expectEqualStrings("primary+3", tab.payload());
    const arrow = session.match("press the left arrow key", "auto", 0).?;
    try std.testing.expectEqualStrings("left", arrow.payload());
    const shot = session.match("take a screenshot", "auto", 0).?;
    try std.testing.expectEqual(Action.copy_region, shot.action);

    const first = session.match("scroll up", "auto", 1_000).?;
    session.completed(first, 1_000);
    const more = session.match("a little more", "auto", 2_000).?;
    try std.testing.expectEqual(Action.scroll, more.action);
    try std.testing.expectEqual(@as(i32, -200), more.dy);
    try std.testing.expect(session.match("a little more", "auto", 2_100) == null);
}

test "exact chinese chrome and arrow commands" {
    var session: Session = .{};
    for ([_][]const u8{ "打开chrome", "  打開 Chrome。 ", "开启 Google Chrome!", "開啟Google Chrome！" }) |input| {
        for ([_][]const u8{ "auto", "zh", "zh-Hans", "zh-Hant" }) |language| {
            const step = session.match(input, language, 0) orelse return error.NoMatch;
            try std.testing.expectEqual(Action.open, step.action);
            try std.testing.expectEqualStrings("chrome", step.text);
        }
    }
    try std.testing.expect(session.match("打开chrome", "en", 0) == null);
    const left = session.match("按向左键", "zh", 0).?;
    try std.testing.expectEqualStrings("left", left.payload());
    const right = session.match("按下向右鍵", "auto", 0).?;
    try std.testing.expectEqualStrings("right", right.payload());
}
