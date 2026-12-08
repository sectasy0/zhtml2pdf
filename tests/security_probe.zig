const std = @import("std");
const c = @import("c");
const sentinel = @import("sentinel");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    std.process.exit(try probe(allocator, args));
}

fn probe(allocator: std.mem.Allocator, args: []const [:0]const u8) !u8 {
    if (c.geteuid() == 0) return 1;
    if (args.len == 3) {
        const fd = c.open(args[2].ptr, c.O_RDONLY);
        if (fd < 3) return 10;
        const descriptor = try std.fmt.allocPrintSentinel(allocator, "{d}", .{fd}, 0);
        _ = c.execl(args[0].ptr, args[0].ptr, args[1].ptr, args[2].ptr, descriptor.ptr, @as(?[*:0]const u8, null));
        return 11;
    }
    if (args.len != 4) return 1;
    const inherited = std.fmt.parseInt(c_int, args[3], 10) catch return 12;
    if (c.fcntl(inherited, c.F_GETFD) < 0) return 12;
    if (sentinel.zhtml2pdf_worker_close_inherited_fds() != 0) return 8;
    if (c.fcntl(inherited, c.F_GETFD) >= 0 or c.__errno_location()[0] != c.EBADF) return 9;
    if (sentinel.zhtml2pdf_worker_isolate(args[1].ptr) != 0) return 2;
    var fd = c.open(args[2].ptr, c.O_RDONLY);
    if (fd >= 0 or c.__errno_location()[0] != c.EACCES) return 3;
    fd = c.open(args[2].ptr, c.O_WRONLY | c.O_TRUNC);
    if (fd >= 0 or c.__errno_location()[0] != c.EACCES) return 4;
    if (c.truncate(args[2].ptr, 0) == 0 or c.__errno_location()[0] != c.EACCES) return 5;
    fd = c.socket(c.AF_INET, c.SOCK_STREAM, 0);
    if (fd >= 0 or c.__errno_location()[0] != c.EPERM) return 6;
    if (c.fork() >= 0 or c.__errno_location()[0] != c.EPERM) return 7;
    return 0;
}
