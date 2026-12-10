const std = @import("std");
const native_sdk = @import("native_sdk");
const main = @import("main.zig");

const canvas = native_sdk.canvas;
const testing = std.testing;

const AppUi = main.AppUi;
const Model = main.Model;
const Msg = main.Msg;

const AppMarkup = canvas.MarkupView(Model, Msg);

fn buildTree(arena: std.mem.Allocator, model: *const Model) !AppUi.Tree {
    var view = try AppMarkup.init(arena, main.app_markup);
    var ui = AppUi.init(arena);
    const node = view.build(&ui, model) catch |err| {
        // Name the app.native position instead of leaving a bare error
        // trace: the usual causes are a binding without a matching
        // Model field or an on-* message without a Msg arm.
        if (err == error.MarkupBuild) {
            std.debug.print("app.native:{d}:{d}: {s}\n", .{ view.diagnostic.line, view.diagnostic.column, view.diagnostic.message });
        }
        return err;
    };
    return ui.finalize(node);
}

fn findByText(widget: canvas.Widget, kind: canvas.WidgetKind, text: []const u8) ?canvas.Widget {
    if (widget.kind == kind and std.mem.eql(u8, widget.text, text)) return widget;
    for (widget.children) |child| {
        if (findByText(child, kind, text)) |found| return found;
    }
    return null;
}

/// A miss fails the test with the mismatch spelled out instead of a
/// null-unwrap panic: the usual cause is app.native and this test
/// drifting apart after an edit.
fn expectByText(widget: canvas.Widget, kind: canvas.WidgetKind, text: []const u8) !canvas.Widget {
    return findByText(widget, kind, text) orelse {
        std.debug.print("no {t} with text \"{s}\" in the view - if you changed app.native, update this test to match\n", .{ kind, text });
        return error.WidgetNotFound;
    };
}

test "selecting an app dispatches through the tracker view" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var model = main.initialModel();
    model.apps_len = 2;
    for ([_][]const u8{ "Editor", "Browser" }, 0..) |name, index| {
        var row: main.AppRow = .{ .id = @intCast(index), .selected = index == 0 };
        @memcpy(row.name_buf[0..name.len], name);
        @memcpy(row.path_buf[0..name.len], name);
        row.name_len = name.len;
        row.path_len = name.len;
        model.apps[index] = row;
    }

    const tree = try buildTree(arena, &model);
    _ = try expectByText(tree.root, .text, "Browser");
    const browser = findAction(tree.root, tree, 1) orelse return error.SelectionActionNotFound;
    main.update(&model, tree.msgForPointer(browser.id, .up).?);
    try testing.expect(!model.apps[0].selected);
    try testing.expect(model.apps[1].selected);
}

fn findAction(widget: canvas.Widget, tree: AppUi.Tree, app_id: i64) ?canvas.Widget {
    if (tree.msgForPointer(widget.id, .up)) |message| {
        if (message == .select_app and message.select_app == app_id) return widget;
    }
    for (widget.children) |child| {
        if (findAction(child, tree, app_id)) |found| return found;
    }
    return null;
}

test "the tracker empty state lays out through the canvas engine" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();

    const model = main.initialModel();
    const tree = try buildTree(arena_state.allocator(), &model);

    var nodes: [128]canvas.WidgetLayoutNode = undefined;
    const layout = try canvas.layoutWidgetTree(tree.root, native_sdk.geometry.RectF.init(0, 0, 920, 500), &nodes);
    try testing.expect(layout.nodes.len > 0);
    _ = try expectByText(tree.root, .text, "No sessions recorded in the last 7 days.");
    _ = try expectByText(tree.root, .text, "Pick an app to see its sessions.");
}

test "browser links appear only inside an expanded session" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var model = main.initialModel();
    const url = "https://example.test/visit";
    model.sessions_len = 2;
    model.sessions[0] = .{ .id = 15, .has_browser_visits = true };
    model.sessions[1] = .{ .id = 16 };

    const collapsed = try buildTree(arena, &model);
    const toggle = try expectByText(collapsed.root, .button, "Show links");
    try testing.expect(findByText(collapsed.root, .text, url) == null);
    main.update(&model, collapsed.msgForPointer(toggle.id, .up).?);
    try testing.expect(model.sessions[0].expanded);
    try testing.expect(!model.sessions[1].expanded);
    model.visit_count = 1;
    model.visit_rows[0] = .{ .id = 0, .url = url };
    @memcpy(model.visit_rows[0].duration_buf[0..3], "12s");
    model.visit_rows[0].duration_len = 3;
    const expanded = try buildTree(arena, &model);
    _ = try expectByText(expanded.root, .text, url);
    _ = try expectByText(expanded.root, .text, "12s");
    const hide = try expectByText(expanded.root, .button, "Hide links");
    main.update(&model, expanded.msgForPointer(hide.id, .up).?);
    const closed = try buildTree(arena, &model);
    try testing.expect(findByText(closed.root, .text, url) == null);
}
