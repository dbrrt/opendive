const std = @import("std");
const agent = @import("agent.zig");
const command = @import("command.zig");
const numbers = @import("numbers.zig");

const OD_OPEN_APP: c_int = 1;
const OD_OPEN_FOLDER: c_int = 2;
const OD_SCROLL: c_int = 3;
const OD_CLICK: c_int = 4;
const OD_PRESS: c_int = 5;
const OD_TYPE: c_int = 6;
const OD_LABEL: c_int = 7;

extern fn opendive_run() void;
extern fn opendive_set_status(utf8: [*:0]const u8) void;
extern fn opendive_set_busy(busy: bool) void;
extern fn opendive_perform(action: c_int, arg0: i32, arg1: i32, text: [*:0]const u8, ok_status: [*:0]const u8) void;
extern fn opendive_collect(kind: c_int) void;
extern fn opendive_hide_badges() void;
extern fn opendive_place_badges(indexes: [*]const i32, number_list: [*]const i32, count: i32) void;
extern fn opendive_review(index: i32, number: i32, name: [*:0]const u8, role: [*:0]const u8) void;
extern fn opendive_show_marker(x: f64, y: f64, width: f64, height: f64, text: [*:0]const u8) void;
extern fn opendive_copy_screenshot() void;
extern fn opendive_dump_controls() void;
extern fn opendive_focus_bar() void;
extern fn opendive_clear_field() void;
extern fn opendive_ask_claude(text: [*:0]const u8) void;
extern fn opendive_confirm(title: [*:0]const u8, detail: [*:0]const u8) void;

const Control = extern struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    index: i32,
    _pad: i32,
    name: [128]u8,
    role: [16]u8,
};

const Collect = enum(c_int) { numbers = 0, point = 1 };

var board: [numbers.limit]numbers.Badge = undefined;
var board_count: usize = 0;
var board_expires: i64 = 0;
var point_buf: [161]u8 = undefined;
var point_len: usize = 0;

var session: command.Session = .{};
var ticket: i32 = 0;
var plan_steps: [agent.max_steps]command.Step = undefined;
var plan_text: [agent.max_steps][command.max_input + 1]u8 = undefined;
var plan_count: usize = 0;
var plan_at: usize = 0;
var plan_say: [360]u8 = undefined;

const timespec = extern struct {
    tv_sec: isize,
    tv_nsec: isize,
};

extern "c" fn clock_gettime(clk_id: i32, tp: *timespec) c_int;
extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;

const clock_monotonic: i32 = 6;

fn nowMs() i64 {
    var ts: timespec = undefined;
    if (clock_gettime(clock_monotonic, &ts) != 0) return 0;
    return @as(i64, @intCast(ts.tv_sec)) * 1000 + @divTrunc(ts.tv_nsec, 1_000_000);
}

fn writeOut(bytes: []const u8) void {
    _ = write(1, bytes.ptr, bytes.len);
}

pub fn main(init: std.process.Init.Minimal) void {
    var it = std.process.Args.Iterator.initAllocator(init.args, std.heap.page_allocator) catch return;
    defer it.deinit();
    _ = it.skip();
    if (it.next()) |flag| {
        if (std.mem.eql(u8, flag, "--parse")) {
            const text = it.next() orelse std.process.exit(2);
            parseAndPrint(text);
            return;
        }
        if (std.mem.eql(u8, flag, "--controls")) {
            opendive_dump_controls();
            return;
        }
    }
    opendive_run();
}

fn parseAndPrint(text: []const u8) void {
    var local: command.Session = .{};
    const step = local.match(text, "auto", 0) orelse std.process.exit(1);
    if (command.reject(&step) != null) std.process.exit(1);
    writeOut(@tagName(step.action));
    writeOut("\n");
    if (step.action == .scroll) {
        var buf: [32]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "{d}\n", .{step.dy}) catch return;
        writeOut(line);
    } else if (step.payload().len != 0) {
        writeOut(step.payload());
        writeOut("\n");
    }
}

fn boardActive(now: i64) bool {
    return board_count > 0 and now < board_expires;
}

fn clearBoard() void {
    board_count = 0;
    board_expires = 0;
    opendive_hide_badges();
}

export fn opendive_numbers_expired() void {
    board_count = 0;
    board_expires = 0;
}

export fn opendive_on_submit(raw: [*:0]const u8) void {
    const input = std.mem.span(raw);
    const now = nowMs();
    if (board_count > 0 and now >= board_expires) clearBoard();
    switch (numbers.parse(input, boardActive(now), "auto")) {
        .show => {
            opendive_clear_field();
            opendive_set_status("Looking\u{2026}");
            opendive_collect(@intFromEnum(Collect.numbers));
            return;
        },
        .hide => {
            opendive_clear_field();
            clearBoard();
            opendive_set_status("Numbers hidden.");
            opendive_set_busy(false);
            return;
        },
        .miss => {
            clearBoard();
            opendive_set_status("No matching number. Try \u{201c}show numbers\u{201d}.");
            opendive_set_busy(false);
            return;
        },
        .pick => |n| {
            if (!boardActive(now) or n < 1 or @as(usize, @intCast(n)) > board_count) {
                clearBoard();
                opendive_set_status("No matching number. Try \u{201c}show numbers\u{201d}.");
                opendive_set_busy(false);
                return;
            }
            const badge = board[@as(usize, @intCast(n - 1))];
            var name_buf: [129]u8 = undefined;
            var role_buf: [17]u8 = undefined;
            const name = copyZ(&name_buf, badge.label());
            const role = copyZ(&role_buf, badge.kind());
            const index = badge.index;
            board_count = 0;
            board_expires = 0;
            opendive_clear_field();
            opendive_hide_badges();
            opendive_review(index, n, name, role);
            return;
        },
        .none => {
            if (board_count > 0) clearBoard();
            if (numbers.pointLabel(input, &point_buf)) |label| {
                point_len = label.len;
                opendive_clear_field();
                opendive_set_status("Looking\u{2026}");
                opendive_collect(@intFromEnum(Collect.point));
                return;
            }
        },
    }
    const step = session.match(input, "auto", now) orelse {
        opendive_clear_field();
        opendive_set_status("Asking Claude. The words you said leave this Mac.");
        opendive_ask_claude(raw);
        return;
    };
    if (command.reject(&step)) |message| {
        opendive_set_status(message);
        opendive_set_busy(false);
        return;
    }
    plan_count = 0;
    opendive_clear_field();
    dispatch(step);
}

export fn opendive_note_done(action: c_int, arg0: i32, arg1: i32, ok: bool) void {
    if (ok and action == OD_SCROLL and arg1 == ticket and arg0 != 0) {
        session.previous_at_ms = nowMs();
        session.previous_sign = if (arg0 > 0) 1 else -1;
    }
    if (plan_count == 0) return;
    if (!ok) {
        plan_count = 0;
        opendive_set_status("Stopped.");
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    runPlan();
}

fn runPlan() void {
    if (plan_at >= plan_count) {
        plan_count = 0;
        const said: [*:0]const u8 = if (plan_say[0] == 0) "Done" else @ptrCast(&plan_say);
        opendive_set_status(said);
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    opendive_set_busy(true);
    const step = plan_steps[plan_at];
    plan_at += 1;
    dispatch(step);
}

fn rememberPlan(plan: agent.Plan) void {
    const say_n = @min(plan.say.len, plan_say.len - 1);
    @memcpy(plan_say[0..say_n], plan.say[0..say_n]);
    plan_say[say_n] = 0;
    plan_count = @min(plan.steps.len, plan_steps.len);
    plan_at = 0;
    for (plan.steps[0..plan_count], 0..) |step, i| {
        plan_steps[i] = step;
        if (step.text.len == 0) continue;
        const n = @min(step.text.len, plan_text[i].len - 1);
        @memcpy(plan_text[i][0..n], step.text[0..n]);
        plan_text[i][n] = 0;
        plan_steps[i].text = plan_text[i][0..n];
    }
}

export fn opendive_agent_result(code: c_int, json: [*:0]const u8) void {
    if (code == 1) {
        opendive_set_status("Install the Claude CLI, then try again.");
        opendive_set_busy(false);
        return;
    }
    if (code != 0) {
        opendive_set_status("Claude didn't answer.");
        opendive_set_busy(false);
        return;
    }
    var plan = agent.parseReply(std.heap.page_allocator, std.mem.span(json)) catch {
        opendive_set_status("Claude didn't return a screen plan.");
        opendive_set_busy(false);
        return;
    };
    defer plan.deinit();
    if (plan.steps.len == 0) {
        var say_buf: [360]u8 = undefined;
        const say = copyZ(&say_buf, if (plan.say.len > 0) plan.say else "Nothing to do on screen.");
        opendive_set_status(say);
        opendive_set_busy(false);
        return;
    }
    rememberPlan(plan);
    if (!plan.confirm) {
        runPlan();
        return;
    }
    var detail: [240]u8 = undefined;
    const line = copyZ(&detail, if (plan.say.len > 0) plan.say else "Type or press keys.");
    opendive_confirm("Do this?", line);
}

export fn opendive_confirm_result(allowed: bool) void {
    if (!allowed) {
        plan_count = 0;
        opendive_set_status("Not sent.");
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    runPlan();
}

fn dispatch(step: command.Step) void {
    ticket +%= 1;
    if (ticket <= 0) ticket = 1;
    var text_buf: [command.max_input + 1]u8 = undefined;
    var status_buf: [160]u8 = undefined;
    const payload = step.payload();
    const text = copyZ(&text_buf, payload);

    switch (step.action) {
        .open => {
            if (command.folderId(step.text)) |id| {
                const title = command.folderTitle(id);
                const working = std.fmt.bufPrintZ(&status_buf, "Opening {s}\u{2026}", .{title}) catch "Opening\u{2026}";
                opendive_set_status(working);
                const done = std.fmt.bufPrintZ(&status_buf, "Opened {s}", .{title}) catch "Done";
                // `working` and `done` share status_buf. The status call copies
                // immediately, and perform copies `done` before returning.
                opendive_perform(OD_OPEN_FOLDER, id, ticket, "", done);
            } else if (command.programId(step.text)) |id| {
                const title = command.programTitle(id);
                const working = std.fmt.bufPrintZ(&status_buf, "Opening {s}\u{2026}", .{title}) catch "Opening\u{2026}";
                opendive_set_status(working);
                const done = std.fmt.bufPrintZ(&status_buf, "Opened {s}", .{title}) catch "Done";
                opendive_perform(OD_OPEN_APP, id, ticket, "", done);
            }
        },
        .scroll => {
            opendive_set_status("Scrolling\u{2026}");
            opendive_perform(OD_SCROLL, step.dy, ticket, "", "Done");
        },
        .click => opendive_perform(OD_CLICK, 0, 1, "", "Done"),
        .double_click => opendive_perform(OD_CLICK, 0, 2, "", "Done"),
        .right_click => opendive_perform(OD_CLICK, 1, 1, "", "Done"),
        .press => opendive_perform(OD_PRESS, 0, ticket, text, "Done"),
        .type => opendive_perform(OD_TYPE, 0, ticket, text, "Done"),
        .label => opendive_perform(OD_LABEL, 0, ticket, text, "Done"),
        .copy_region => {
            opendive_set_status("Copying the screen\u{2026}");
            opendive_copy_screenshot();
        },
        .record => {
            opendive_set_status("Not in this build yet.");
            opendive_set_busy(false);
        },
    }
}

export fn opendive_controls_ready(kind: c_int, code: c_int, controls: [*]const Control, count: i32) void {
    if (code == -1) {
        const denied = switch (@import("builtin").os.tag) {
            .macos => "Let OpenDive click and type. Turn it on in System Settings, then try again.",
            .windows => "Let OpenDive see controls, then try again.",
            else => "Let OpenDive see controls. The accessibility bus has to be running, then try again.",
        };
        opendive_set_status(denied);
        opendive_set_busy(false);
        return;
    }
    if (code != 0) {
        opendive_set_status("Focus a window, then try again.");
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    const total: usize = if (count > 0) @intCast(count) else 0;
    var seen: [64]numbers.Seen = undefined;
    var seen_count: usize = 0;
    for (0..total) |i| {
        if (seen_count == seen.len) break;
        const item = controls[i];
        const name = std.mem.sliceTo(&item.name, 0);
        const role = std.mem.sliceTo(&item.role, 0);
        if (numbers.cleanName(name) == null) continue;
        seen[seen_count] = .{
            .name = name,
            .role = role,
            .x = item.x,
            .y = item.y,
            .width = item.width,
            .height = item.height,
            .index = item.index,
        };
        seen_count += 1;
    }
    if (kind == @intFromEnum(Collect.point)) {
        const label = point_buf[0..point_len];
        if (numbers.findPoint(seen[0..seen_count], label)) |at| {
            const item = seen[at];
            var text: [129]u8 = undefined;
            opendive_show_marker(item.x, item.y, item.width, item.height, copyZ(&text, item.name));
            opendive_set_status("Done");
        } else {
            opendive_set_status("Could not find that control.");
        }
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    var badges: [numbers.limit]numbers.Badge = undefined;
    const placed = numbers.layout(seen[0..seen_count], &badges);
    if (placed == 0) {
        opendive_set_status("No supported controls found in the active window.");
        opendive_set_busy(false);
        opendive_focus_bar();
        return;
    }
    var indexes: [numbers.limit]i32 = undefined;
    var listed: [numbers.limit]i32 = undefined;
    for (0..placed) |i| {
        board[i] = badges[i];
        indexes[i] = badges[i].index;
        listed[i] = badges[i].number;
    }
    board_count = placed;
    board_expires = nowMs() + numbers.lifetime_ms;
    opendive_place_badges(&indexes, &listed, @intCast(placed));
    opendive_set_status("Type \u{201c}click 1\u{201d} or \u{201c}hide numbers\u{201d}.");
    opendive_set_busy(false);
    opendive_focus_bar();
}

fn copyZ(buf: []u8, text: []const u8) [*:0]const u8 {
    const n = @min(text.len, buf.len - 1);
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = 0;
    return @ptrCast(buf.ptr);
}
