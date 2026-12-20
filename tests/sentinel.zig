const std = @import("std");
const builtin = @import("builtin");
const sentinel = @import("source");
const HANDLE = sentinel.HANDLE;
const BOOL = sentinel.BOOL;
const DWORD = sentinel.DWORD;
const JobExtendedLimitInformation = sentinel.JobExtendedLimitInformation;
const JobObjectExtendedLimitInformation = sentinel.JobObjectExtendedLimitInformation;
const ProcessHandleEntry = sentinel.ProcessHandleEntry;
const ObjectInherit = sentinel.ObjectInherit;
const prepareWorkerHandles = sentinel.prepareWorkerHandles;
const windowsLauncherExcludedHandles = sentinel.windowsLauncherExcludedHandles;
const windowsHandleSnapshot = sentinel.windowsHandleSnapshot;
const windowsHandleEntries = sentinel.windowsHandleEntries;
const zhtml2pdf_worker_limits = sentinel.zhtml2pdf_worker_limits;

test "Windows job object applies and updates process limits" {
    if (builtin.os.tag != .windows or @sizeOf(usize) < 8) return error.SkipZigTest;
    const kernel32 = struct {
        extern "kernel32" fn QueryInformationJobObject(HANDLE, i32, *anyopaque, DWORD, ?*DWORD) callconv(.winapi) BOOL;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
    };
    defer {
        if (sentinel.windows_job) |job| _ = kernel32.CloseHandle(job);
        sentinel.windows_job = null;
        sentinel.windows_limits = .{};
    }
    for ([_]struct { memory: usize, seconds: u64 }{
        .{ .memory = 8 * 1024 * 1024 * 1024, .seconds = 3600 },
        .{ .memory = 2 * 1024 * 1024 * 1024, .seconds = 61 },
    }) |limit| {
        try std.testing.expectEqual(@as(c_int, 0), zhtml2pdf_worker_limits(limit.memory, 1024, limit.seconds));
        var actual: JobExtendedLimitInformation = .{};
        try std.testing.expect(kernel32.QueryInformationJobObject(
            sentinel.windows_job.?,
            JobObjectExtendedLimitInformation,
            &actual,
            @sizeOf(JobExtendedLimitInformation),
            null,
        ) != 0);
        const flags = actual.basic_limit_information.limit_flags;
        // Check the returned flags against SDK values independently of our constants.
        const expected_flags: DWORD = 0x00002000 | 0x00000100 | 0x00000008 | 0x00000002;
        try std.testing.expectEqual(expected_flags, flags & (expected_flags | 0x00000004));
        try std.testing.expectEqual(@as(i64, @intCast(limit.seconds * 10_000_000)), actual.basic_limit_information.per_process_user_time_limit);
        try std.testing.expectEqual(limit.memory, actual.process_memory_limit);
        try std.testing.expectEqual(@as(DWORD, 1), actual.basic_limit_information.active_process_limit);
    }
}

test "Windows handle cleanup avoids invalid handles and closes inheritable handles" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const kernel32 = struct {
        const SecurityAttributes = extern struct {
            length: DWORD,
            descriptor: ?*anyopaque,
            inherit: BOOL,
        };
        extern "kernel32" fn CreateEventW(?*const SecurityAttributes, BOOL, BOOL, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
        extern "kernel32" fn GetStdHandle(DWORD) callconv(.winapi) ?HANDLE;
        extern "kernel32" fn GetHandleInformation(HANDLE, *DWORD) callconv(.winapi) BOOL;
        extern "kernel32" fn SetHandleInformation(HANDLE, DWORD, DWORD) callconv(.winapi) BOOL;
        extern "kernel32" fn SetProcessMitigationPolicy(i32, *const anyopaque, usize) callconv(.winapi) BOOL;
    };
    const Snapshot = struct {
        fn contains(entries: []const ProcessHandleEntry, handle: HANDLE) bool {
            for (entries) |entry| if (entry.handle == handle) return true;
            return false;
        }
    };
    const attributes: kernel32.SecurityAttributes = .{
        .length = @sizeOf(kernel32.SecurityAttributes),
        .descriptor = null,
        .inherit = 1,
    };
    const inherited = kernel32.CreateEventW(&attributes, 0, 0, null) orelse return error.CreateEventFailed;
    const retained = kernel32.CreateEventW(null, 0, 0, null) orelse return error.CreateEventFailed;
    defer _ = kernel32.CloseHandle(retained);
    {
        const buffer = try windowsHandleSnapshot();
        defer std.heap.page_allocator.free(buffer);
        const entries = try windowsHandleEntries(buffer);
        try std.testing.expect(Snapshot.contains(entries, inherited));
        try std.testing.expect(Snapshot.contains(entries, retained));
        var flagged = false;
        for (entries) |entry| {
            if (entry.handle == inherited) flagged = entry.attributes & ObjectInherit != 0;
        }
        try std.testing.expect(flagged);
    }
    for ([_]i32{ -10, -11, -12 }) |which| {
        const handle = kernel32.GetStdHandle(@bitCast(which)) orelse continue;
        var flags: DWORD = 0;
        if (kernel32.GetHandleInformation(handle, &flags) != 0 and flags & 1 != 0)
            try std.testing.expect(kernel32.SetHandleInformation(handle, 1, 0) != 0);
    }
    const strict_policy: DWORD = 3;
    try std.testing.expect(kernel32.SetProcessMitigationPolicy(3, &strict_policy, @sizeOf(DWORD)) != 0);
    const environment = struct {
        extern "kernel32" fn SetEnvironmentVariableW([*:0]const u16, ?[*:0]const u16) callconv(.winapi) BOOL;
    };
    const marker = std.unicode.utf8ToUtf16LeStringLiteral("ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES");
    try std.testing.expect(environment.SetEnvironmentVariableW(marker, std.unicode.utf8ToUtf16LeStringLiteral("1")) != 0);
    try std.testing.expectEqual(@as(c_int, 0), prepareWorkerHandles());
    {
        const buffer = try windowsHandleSnapshot();
        defer std.heap.page_allocator.free(buffer);
        try std.testing.expect(Snapshot.contains(try windowsHandleEntries(buffer), inherited));
    }
    try std.testing.expect(environment.SetEnvironmentVariableW(marker, null) != 0);
    try std.testing.expect(!windowsLauncherExcludedHandles());
    try std.testing.expectEqual(@as(c_int, 0), prepareWorkerHandles());
    const buffer = try windowsHandleSnapshot();
    defer std.heap.page_allocator.free(buffer);
    const entries = try windowsHandleEntries(buffer);
    try std.testing.expect(!Snapshot.contains(entries, inherited));
    try std.testing.expect(Snapshot.contains(entries, retained));
}
