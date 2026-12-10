const std = @import("std");
const native_sdk = @import("native_sdk");

pub fn build(b: *std.Build) void {
    const app = native_sdk.addAppArtifacts(b, b.dependency("native_sdk", .{}), .{ .name = "donitor" });
    if (app.exe.root_module.resolved_target.?.result.os.tag == .windows) {
        app.exe.root_module.addWin32ResourceFile(.{ .file = b.path("assets/donitor.rc") });
        if (app.exe.root_module.optimize != .Debug) app.exe.subsystem = .windows;
    }
}
