//! A spoken or typed request that is not a built-in command becomes a plan.
//! The plan is the structured reply from an agent CLI. This file only reads
//! that reply. It does not start a process.

const std = @import("std");
const command = @import("command.zig");

pub const max_steps = 8;

pub const Plan = struct {
    say: []const u8,
    steps: []const command.Step,
    /// True when a step types or presses keys. Those wait for Allow.
    confirm: bool,
    arena: *std.heap.ArenaAllocator,

    pub fn deinit(self: *Plan) void {
        const parent = self.arena.child_allocator;
        self.arena.deinit();
        parent.destroy(self.arena);
    }
};

const Envelope = struct {
    is_error: bool = false,
    result: []const u8 = "",
    structured_output: ?Body = null,
};

const Body = struct {
    say: []const u8 = "",
    steps: []const RawStep = &.{},
};

const RawStep = struct {
    action: []const u8,
    text: []const u8 = "",
    dy: i32 = 0,
};

pub fn parseReply(parent: std.mem.Allocator, stdout: []const u8) !Plan {
    const arena = try parent.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(parent);
    errdefer {
        arena.deinit();
        parent.destroy(arena);
    }
    const allocator = arena.allocator();
    const parsed = try std.json.parseFromSlice(Envelope, allocator, stdout, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    if (parsed.value.is_error) return error.AgentFailed;
    if (parsed.value.structured_output) |body| return try storePlan(arena, body);
    const result = std.mem.trim(u8, parsed.value.result, " \t\r\n");
    if (result.len == 0) return error.Empty;
    const nested = std.json.parseFromSlice(Body, allocator, result, .{
        .ignore_unknown_fields = true,
    }) catch return error.NotAPlan;
    defer nested.deinit();
    return try storePlan(arena, nested.value);
}

fn storePlan(arena: *std.heap.ArenaAllocator, body: Body) !Plan {
    const allocator = arena.allocator();
    if (body.steps.len > max_steps) return error.TooMany;
    const steps = try allocator.alloc(command.Step, body.steps.len);
    var confirm = false;
    for (body.steps, 0..) |raw, i| {
        steps[i] = try oneStep(allocator, raw);
        if (steps[i].action == .type or steps[i].action == .press) confirm = true;
    }
    return .{
        .say = try allocator.dupe(u8, body.say),
        .steps = steps,
        .confirm = confirm,
        .arena = arena,
    };
}

fn oneStep(allocator: std.mem.Allocator, raw: RawStep) !command.Step {
    if (std.mem.eql(u8, raw.action, "scroll")) {
        const step = command.Step{ .action = .scroll, .dy = if (raw.dy == 0) 600 else raw.dy };
        if (command.reject(&step) != null) return error.BadStep;
        return step;
    }
    const phrase = if (std.mem.eql(u8, raw.action, "open"))
        "open "
    else if (std.mem.eql(u8, raw.action, "press"))
        "press "
    else if (std.mem.eql(u8, raw.action, "type"))
        "type "
    else if (std.mem.eql(u8, raw.action, "label"))
        "label "
    else
        return error.BadStep;
    const owned = try std.fmt.allocPrint(allocator, "{s}{s}", .{ phrase, raw.text });
    var session: command.Session = .{};
    var step = session.match(owned, "auto", 0) orelse return error.BadStep;
    if (command.reject(&step) != null) return error.BadStep;
    if (step.text.len > 0) step.text = try allocator.dupe(u8, step.text);
    return step;
}

test "structured reply opens Safari" {
    const sample =
        \\{"type":"result","is_error":false,"result":"ok","structured_output":{"say":"Opening Safari.","steps":[{"action":"open","text":"Safari"}]}}
    ;
    var plan = try parseReply(std.testing.allocator, sample);
    defer plan.deinit();
    try std.testing.expectEqualStrings("Opening Safari.", plan.say);
    try std.testing.expectEqual(@as(usize, 1), plan.steps.len);
    try std.testing.expectEqual(command.Action.open, plan.steps[0].action);
    try std.testing.expectEqualStrings("browser", plan.steps[0].text);
    try std.testing.expect(!plan.confirm);
}

test "typing waits for allow and a bare result can carry the plan" {
    const sample =
        \\{"is_error":false,"result":"{\"say\":\"Typing the note.\",\"steps\":[{\"action\":\"type\",\"text\":\"Hello\"}]}"}
    ;
    var plan = try parseReply(std.testing.allocator, sample);
    defer plan.deinit();
    try std.testing.expect(plan.confirm);
    try std.testing.expectEqual(command.Action.type, plan.steps[0].action);
    try std.testing.expectEqualStrings("Hello", plan.steps[0].text);
}

test "an agent error is not a plan" {
    try std.testing.expectError(error.AgentFailed, parseReply(std.testing.allocator, "{\"is_error\":true,\"result\":\"no\"}"));
}
