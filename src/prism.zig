const std = @import("std");
const worker = @import("worker.zig");
const c = @import("c");

pub fn main(init: std.process.Init) !void {
    std.log.warn("Prism: UNSANDBOXED diagnostic worker; trusted synthetic inputs only; never use as the production worker", .{});
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidWorkerArguments;
    const report = try worker.run(init.arena.allocator(), args[1], false);
    if (report.status != .ok) return error.DiagnosticRenderFailed;
    std.log.info("{s}", .{report.message});
    // Only clear this thread's map; background Pango jobs may still own global caches.
    c.pango_cairo_font_map_set_default(null);
}
