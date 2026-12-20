const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");

const Capability = enum(u32) {
    resource_limits = 1 << 0,
    inherited_handle_close = 1 << 1,
    filesystem_confinement = 1 << 2,
    network_denial = 1 << 3,
    process_creation_denial = 1 << 4,
    linux_landlock_seccomp = 1 << 5,
    macos_seatbelt = 1 << 6,
    windows_job_object = 1 << 7,
    windows_appcontainer = 1 << 8,
};

pub export fn zhtml2pdf_worker_capabilities() u32 {
    return switch (builtin.os.tag) {
        .linux => (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5),
        .macos => (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 6),
        .windows => (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 7) | (1 << 8),
        else => 0,
    };
}

pub export fn zhtml2pdf_worker_limits(memory: u64, output: u64, cpu_seconds: u64) c_int {
    if (memory == 0 or output == 0 or cpu_seconds == 0) return 1;
    return switch (builtin.os.tag) {
        .linux, .macos => posixLimits(memory, output, cpu_seconds),
        .windows => windowsLimits(memory, cpu_seconds),
        else => 1,
    };
}

pub export fn zhtml2pdf_worker_close_inherited_fds() c_int {
    return switch (builtin.os.tag) {
        .linux => linuxCloseInheritedFds(),
        .macos => posixCloseInheritedFds(),
        .windows => windowsCloseInheritedHandles(),
        else => 1,
    };
}

pub fn prepareWorkerHandles() c_int {
    // The supervisor supplies this marker only with CreateProcess handle inheritance disabled.
    if (windowsLauncherExcludedHandles()) return 0;
    return zhtml2pdf_worker_close_inherited_fds();
}

pub export fn zhtml2pdf_worker_isolate(directory: [*:0]const u8) c_int {
    return switch (builtin.os.tag) {
        .linux => linuxIsolate(directory),
        .macos => macosIsolate(directory),
        .windows => windowsIsolate(directory),
        else => 1,
    };
}

fn posixLimits(memory: u64, output: u64, cpu_seconds: u64) c_int {
    if (builtin.os.tag == .linux) {
        var stack: c.struct_rlimit = undefined;
        if (c.getrlimit(c.RLIMIT_STACK, &stack) != 0) return 1;
        const minimum_stack = 32 * 1024 * 1024;
        if (stack.rlim_cur < minimum_stack) {
            if (stack.rlim_max < minimum_stack) return 1;
            stack.rlim_cur = minimum_stack;
            if (c.setrlimit(c.RLIMIT_STACK, &stack) != 0) return 1;
        }
        const limit: c.struct_rlimit = .{ .rlim_cur = memory, .rlim_max = memory };
        if (c.setrlimit(c.RLIMIT_AS, &limit) != 0) return 1;
    }
    const limits = .{
        .{ .resource = c.RLIMIT_FSIZE, .value = output },
        .{ .resource = c.RLIMIT_CPU, .value = cpu_seconds },
        .{ .resource = c.RLIMIT_CORE, .value = 0 },
        .{ .resource = c.RLIMIT_NOFILE, .value = 128 },
    };
    inline for (limits) |item| {
        const limit: c.struct_rlimit = .{ .rlim_cur = item.value, .rlim_max = item.value };
        if (c.setrlimit(item.resource, &limit) != 0) return 1;
    }
    return 0;
}

fn posixCloseInheritedFds() c_int {
    var limit: c.struct_rlimit = undefined;
    if (c.getrlimit(c.RLIMIT_NOFILE, &limit) != 0) return 1;
    const maximum: usize = @intCast(@min(limit.rlim_cur, @as(@TypeOf(limit.rlim_cur), 65_536)));
    var fd: c_int = 3;
    while (@as(usize, @intCast(fd)) < maximum) : (fd += 1) _ = c.close(fd);
    return 0;
}

fn linuxCloseInheritedFds() c_int {
    return if (c.syscall(
        c.SYS_close_range,
        @as(c_uint, 3),
        @as(c_uint, 0xffffffff),
        @as(c_uint, 0),
    ) == 0) 0 else posixCloseInheritedFds();
}

fn allowPath(ruleset: c_int, path: [*:0]const u8, requested_rights: u64) c_int {
    const fd = c.open(path, c.O_PATH | c.O_CLOEXEC);
    if (fd < 0) return if (c.__errno_location()[0] == c.ENOENT) 0 else -1;
    defer _ = c.close(fd);

    var info: c.struct_stat = undefined;
    if (c.fstat(fd, &info) != 0) return -1;

    var rights = requested_rights;
    if (info.st_mode & c.S_IFMT != c.S_IFDIR) {
        rights &= c.LANDLOCK_ACCESS_FS_READ_FILE | c.LANDLOCK_ACCESS_FS_WRITE_FILE;
    }

    const rule: c.struct_landlock_path_beneath_attr = .{ .allowed_access = rights, .parent_fd = fd };
    return @intCast(c.syscall(c.SYS_landlock_add_rule, ruleset, c.LANDLOCK_RULE_PATH_BENEATH, &rule, @as(c_uint, 0)));
}

fn statement(code: u16, value: u32) c.struct_sock_filter {
    return .{ .code = code, .jt = 0, .jf = 0, .k = value };
}

fn jump(code: u16, value: u32, yes: u8, no: u8) c.struct_sock_filter {
    return .{ .code = code, .jt = yes, .jf = no, .k = value };
}

fn deny(number: u32) [2]c.struct_sock_filter {
    return .{
        jump(c.BPF_JMP | c.BPF_JEQ | c.BPF_K, number, 0, 1),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_ERRNO | c.EPERM),
    };
}

fn linuxIsolate(directory: [*:0]const u8) c_int {
    if (c.syscall(c.SYS_landlock_create_ruleset, @as(?*anyopaque, null), @as(usize, 0), c.LANDLOCK_CREATE_RULESET_VERSION) < 3) return -1;
    const read: u64 = c.LANDLOCK_ACCESS_FS_READ_FILE | c.LANDLOCK_ACCESS_FS_READ_DIR;
    const all: u64 = read | c.LANDLOCK_ACCESS_FS_EXECUTE | c.LANDLOCK_ACCESS_FS_WRITE_FILE |
        c.LANDLOCK_ACCESS_FS_REMOVE_DIR | c.LANDLOCK_ACCESS_FS_REMOVE_FILE |
        c.LANDLOCK_ACCESS_FS_MAKE_CHAR | c.LANDLOCK_ACCESS_FS_MAKE_DIR |
        c.LANDLOCK_ACCESS_FS_MAKE_REG | c.LANDLOCK_ACCESS_FS_MAKE_SOCK |
        c.LANDLOCK_ACCESS_FS_MAKE_FIFO | c.LANDLOCK_ACCESS_FS_MAKE_BLOCK |
        c.LANDLOCK_ACCESS_FS_MAKE_SYM | c.LANDLOCK_ACCESS_FS_REFER | c.LANDLOCK_ACCESS_FS_TRUNCATE;
    const attr: c.struct_landlock_ruleset_attr = .{ .handled_access_fs = all };
    const descriptor = c.syscall(c.SYS_landlock_create_ruleset, &attr, @as(usize, @sizeOf(@TypeOf(attr))), @as(c_uint, 0));
    if (descriptor < 0) return -1;
    const ruleset: c_int = @intCast(descriptor);
    var result = allowPath(ruleset, directory, all & ~@as(u64, c.LANDLOCK_ACCESS_FS_EXECUTE));
    for ([_][*:0]const u8{
        "/usr/share/fonts",      "/usr/share/fontconfig", "/usr/share/mime", "/usr/local/share/fonts", "/etc/fonts",
        "/var/cache/fontconfig", "/usr/lib",              "/lib",            "/dev/urandom",
    }) |path| {
        if (result != 0) break;
        result = allowPath(ruleset, path, read);
    }
    if (result == 0) result = allowPath(ruleset, "/dev/null", c.LANDLOCK_ACCESS_FS_READ_FILE | c.LANDLOCK_ACCESS_FS_WRITE_FILE);
    if (result == 0) result = c.prctl(c.PR_SET_NO_NEW_PRIVS, @as(c_ulong, 1), @as(c_ulong, 0), @as(c_ulong, 0), @as(c_ulong, 0));
    if (result == 0) result = @intCast(c.syscall(c.SYS_landlock_restrict_self, ruleset, @as(c_uint, 0)));
    _ = c.close(ruleset);
    if (result != 0) return -1;
    const arch: u32 = switch (builtin.cpu.arch) {
        .aarch64 => @as(u32, c.EM_AARCH64) | c.__AUDIT_ARCH_64BIT | c.__AUDIT_ARCH_LE,
        .x86_64 => @as(u32, c.EM_X86_64) | c.__AUDIT_ARCH_64BIT | c.__AUDIT_ARCH_LE,
        else => @compileError("Unsupported sandbox architecture"),
    };
    var filter = [_]c.struct_sock_filter{
        statement(c.BPF_LD | c.BPF_W | c.BPF_ABS, @offsetOf(c.struct_seccomp_data, "arch")),
        jump(c.BPF_JMP | c.BPF_JEQ | c.BPF_K, arch, 1, 0),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_KILL_PROCESS),
        statement(c.BPF_LD | c.BPF_W | c.BPF_ABS, @offsetOf(c.struct_seccomp_data, "nr")),
        jump(c.BPF_JMP | c.BPF_JGE | c.BPF_K, 0x40000000, 0, 1),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_KILL_PROCESS),
        jump(c.BPF_JMP | c.BPF_JEQ | c.BPF_K, c.SYS_clone, 0, 4),
        statement(c.BPF_LD | c.BPF_W | c.BPF_ABS, @offsetOf(c.struct_seccomp_data, "args")),
        jump(c.BPF_JMP | c.BPF_JSET | c.BPF_K, c.CLONE_THREAD, 1, 0),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_ERRNO | c.EPERM),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_ALLOW),
        jump(c.BPF_JMP | c.BPF_JEQ | c.BPF_K, c.SYS_clone3, 0, 1),
        statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_ERRNO | c.ENOSYS),
    } ++ deny(c.SYS_socket) ++ deny(c.SYS_socketpair) ++ deny(c.SYS_connect) ++ deny(c.SYS_bind) ++
        deny(c.SYS_listen) ++ deny(c.SYS_accept) ++ deny(c.SYS_accept4) ++ deny(c.SYS_sendto) ++
        deny(c.SYS_execve) ++ deny(c.SYS_execveat) ++ deny(c.SYS_ptrace) ++
        deny(c.SYS_process_vm_readv) ++ deny(c.SYS_process_vm_writev) ++
        deny(c.SYS_open_by_handle_at) ++ deny(c.SYS_io_uring_setup) ++
        (if (@hasDecl(c, "SYS_fork")) deny(c.SYS_fork) else [0]c.struct_sock_filter{}) ++
        (if (@hasDecl(c, "SYS_vfork")) deny(c.SYS_vfork) else [0]c.struct_sock_filter{}) ++
        [_]c.struct_sock_filter{statement(c.BPF_RET | c.BPF_K, c.SECCOMP_RET_ALLOW)};

    var program: c.struct_sock_fprog = .{ .len = filter.len, .filter = &filter };
    return c.prctl(c.PR_SET_SECCOMP, @as(c_ulong, c.SECCOMP_MODE_FILTER), &program);
}

fn macosIsolate(directory: [*:0]const u8) c_int {
    var resolved_storage: [4096:0]u8 = undefined;
    const resolved = c.realpath(directory, &resolved_storage) orelse return 1;
    if (c.chdir(resolved) != 0) return 1;
    var profile: [16384]u8 = undefined;
    var stream = std.Io.Writer.fixed(&profile);
    const dir = std.mem.span(resolved);
    stream.writeAll("(version 1)\n(deny default)\n") catch return 1;
    stream.writeAll("(allow file-read* (subpath \"/System/Library\") (subpath \"/Library/Fonts\") (subpath \"/usr/lib\") (subpath \"/usr/share\") (subpath \"/usr/local\") (subpath \"/opt/homebrew\") (literal \"/dev/null\") (literal \"/dev/random\") (literal \"/dev/urandom\")") catch return 1;
    stream.writeAll(" (subpath \"") catch return 1;
    appendSeatbeltString(&stream, dir) catch return 1;
    stream.writeAll("\"))\n") catch return 1;
    stream.writeAll("(allow file-read-metadata)\n") catch return 1;
    stream.writeAll("(allow file-write* file-write-create file-write-unlink (subpath \"") catch return 1;
    appendSeatbeltString(&stream, dir) catch return 1;
    stream.writeAll("\"))\n(allow sysctl-read mach-lookup process-info*)\n(deny network*)\n(deny process-exec process-fork)\n\x00") catch return 1;
    var error_message: ?[*]u8 = null;
    if (c.sandbox_init(@ptrCast(profile[0..stream.end].ptr), @as(u64, 0), &error_message) != 0) {
        if (error_message) |message| c.sandbox_free_error(message);
        return 1;
    }

    // A successful policy installation is only accepted after a denied
    // operation proves that this process, rather than a launcher, is confined.
    const outside = c.open("/etc/passwd", c.O_RDONLY);
    if (outside >= 0) {
        _ = c.close(outside);
        return 1;
    }
    return 0;
}

fn appendSeatbeltString(stream: *std.Io.Writer, value: []const u8) !void {
    for (value) |byte| {
        switch (byte) {
            '\\', '"' => try stream.writeByte('\\'),
            else => {},
        }
        if (byte == 0) return error.InvalidPath;
        try stream.writeByte(byte);
    }
}

const windows = std.os.windows;
const HANDLE = if (builtin.os.tag == .windows) windows.HANDLE else ?*anyopaque;
const BOOL = i32;
const DWORD = u32;

const JobBasicLimitInformation = extern struct {
    per_process_user_time_limit: i64 = 0,
    per_job_user_time_limit: i64 = 0,
    limit_flags: DWORD = 0,
    minimum_working_set_size: usize = 0,
    maximum_working_set_size: usize = 0,
    active_process_limit: DWORD = 0,
    affinity: usize = 0,
    priority_class: DWORD = 0,
    scheduling_class: DWORD = 0,
};

const IoCounters = extern struct {
    read_operation_count: u64 = 0,
    write_operation_count: u64 = 0,
    other_operation_count: u64 = 0,
    read_transfer_count: u64 = 0,
    write_transfer_count: u64 = 0,
    other_transfer_count: u64 = 0,
};

const JobExtendedLimitInformation = extern struct {
    basic_limit_information: JobBasicLimitInformation = .{},
    io_info: IoCounters = .{},
    process_memory_limit: usize = 0,
    job_memory_limit: usize = 0,
    peak_process_memory_used: usize = 0,
    peak_job_memory_used: usize = 0,
};

const JobObjectExtendedLimitInformation: i32 = 9;
const JobObjectLimitKillOnJobClose: DWORD = 0x00002000;
const JobObjectLimitProcessMemory: DWORD = 0x00000100;
const JobObjectLimitActiveProcess: DWORD = 0x00000008;
const JobObjectLimitProcessTime: DWORD = 0x00000002;
const ObjectInherit: DWORD = 0x00000002;
const ObjectProtectClose: DWORD = 0x00000001;

const ProcessHandleEntry = extern struct {
    handle: HANDLE,
    handle_count: usize,
    pointer_count: usize,
    granted_access: DWORD,
    object_type_index: DWORD,
    attributes: DWORD,
    reserved: DWORD,
};

const ProcessHandleSnapshot = extern struct {
    count: usize,
    reserved: usize,
};

fn windowsLauncherExcludedHandles() bool {
    if (builtin.os.tag != .windows) return false;
    const kernel32 = struct {
        extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, ?[*]u16, DWORD) callconv(.winapi) DWORD;
    };
    var value: [2]u16 = undefined;
    return kernel32.GetEnvironmentVariableW(
        std.unicode.utf8ToUtf16LeStringLiteral("ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES"),
        &value,
        value.len,
    ) == 1 and value[0] == '1';
}

fn windowsElevatedAppContainerAllowed() bool {
    if (builtin.os.tag != .windows) return false;
    const kernel32 = struct {
        extern "kernel32" fn GetEnvironmentVariableW([*:0]const u16, ?[*]u16, DWORD) callconv(.winapi) DWORD;
    };
    var value: [2]u16 = undefined;
    return kernel32.GetEnvironmentVariableW(
        std.unicode.utf8ToUtf16LeStringLiteral("ZHTML2PDF_INTERNAL_ALLOW_ELEVATED_APPCONTAINER"),
        &value,
        value.len,
    ) == 1 and value[0] == '1';
}

var windows_job: if (builtin.os.tag == .windows) ?HANDLE else void = if (builtin.os.tag == .windows) null else {};
var windows_limits: JobExtendedLimitInformation = .{};

fn windowsLimits(memory: u64, cpu_seconds: u64) c_int {
    if (builtin.os.tag != .windows) return 1;
    const kernel32 = struct {
        extern "kernel32" fn CreateJobObjectW(?*anyopaque, ?[*:0]const u16) callconv(.winapi) ?HANDLE;
        extern "kernel32" fn SetInformationJobObject(HANDLE, i32, *const anyopaque, DWORD) callconv(.winapi) BOOL;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
        extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
    };
    if (windows_job == null) windows_job = kernel32.CreateJobObjectW(null, null);
    const job = windows_job orelse {
        std.log.err("CreateJobObjectW failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    };
    windows_limits.basic_limit_information.limit_flags |=
        JobObjectLimitKillOnJobClose | JobObjectLimitProcessMemory |
        JobObjectLimitActiveProcess | JobObjectLimitProcessTime;
    windows_limits.basic_limit_information.active_process_limit = 1;
    const cpu_intervals = std.math.mul(u64, cpu_seconds, 10_000_000) catch return 1;
    windows_limits.basic_limit_information.per_process_user_time_limit = std.math.cast(i64, cpu_intervals) orelse {
        _ = kernel32.CloseHandle(job);
        windows_job = null;
        return 1;
    };
    windows_limits.process_memory_limit = std.math.cast(usize, memory) orelse return 1;
    if (kernel32.SetInformationJobObject(
        job,
        JobObjectExtendedLimitInformation,
        &windows_limits,
        @sizeOf(JobExtendedLimitInformation),
    ) == 0) {
        std.log.err("SetInformationJobObject failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    return 0;
}

test "Windows job object applies and updates process limits" {
    if (builtin.os.tag != .windows or @sizeOf(usize) < 8) return error.SkipZigTest;
    const kernel32 = struct {
        extern "kernel32" fn QueryInformationJobObject(HANDLE, i32, *anyopaque, DWORD, ?*DWORD) callconv(.winapi) BOOL;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
    };
    defer {
        if (windows_job) |job| _ = kernel32.CloseHandle(job);
        windows_job = null;
        windows_limits = .{};
    }
    for ([_]struct { memory: usize, seconds: u64 }{
        .{ .memory = 8 * 1024 * 1024 * 1024, .seconds = 3600 },
        .{ .memory = 2 * 1024 * 1024 * 1024, .seconds = 61 },
    }) |limit| {
        try std.testing.expectEqual(@as(c_int, 0), zhtml2pdf_worker_limits(limit.memory, 1024, limit.seconds));
        var actual: JobExtendedLimitInformation = .{};
        try std.testing.expect(kernel32.QueryInformationJobObject(
            windows_job.?,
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

fn windowsHandleSnapshot() ![]align(@alignOf(ProcessHandleEntry)) u8 {
    // ProcessHandleInformation reports real handles and OBJ_* attributes.
    const allocator = std.heap.page_allocator;
    var size: usize = 64 * 1024;
    for (0..8) |_| {
        const buffer = try allocator.alignedAlloc(u8, .of(ProcessHandleEntry), size);
        var required: DWORD = 0;
        const status = windows.ntdll.NtQueryInformationProcess(
            windows.GetCurrentProcess(),
            .HandleInformation,
            buffer.ptr,
            @intCast(buffer.len),
            &required,
        );
        if (status == .SUCCESS) return buffer;
        allocator.free(buffer);
        if (status != .INFO_LENGTH_MISMATCH and status != .BUFFER_TOO_SMALL)
            return error.HandleSnapshotFailed;
        size = @max(size * 2, @as(usize, required));
        if (size > 16 * 1024 * 1024) return error.HandleSnapshotTooLarge;
    }
    return error.HandleSnapshotUnstable;
}

fn windowsHandleEntries(buffer: []align(@alignOf(ProcessHandleEntry)) u8) ![]const ProcessHandleEntry {
    if (buffer.len < @sizeOf(ProcessHandleSnapshot)) return error.InvalidHandleSnapshot;
    const header: *const ProcessHandleSnapshot = @ptrCast(buffer.ptr);
    const available = (buffer.len - @sizeOf(ProcessHandleSnapshot)) / @sizeOf(ProcessHandleEntry);
    if (header.count > available) return error.InvalidHandleSnapshot;
    const entries: [*]const ProcessHandleEntry = @ptrCast(buffer.ptr + @sizeOf(ProcessHandleSnapshot));
    return entries[0..header.count];
}

fn windowsCloseInheritedHandles() c_int {
    if (builtin.os.tag != .windows) return 1;
    const kernel32 = struct {
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
    };
    const buffer = windowsHandleSnapshot() catch return 1;
    defer std.heap.page_allocator.free(buffer);
    const entries = windowsHandleEntries(buffer) catch return 1;
    for (entries) |entry| {
        if (entry.attributes & ObjectInherit == 0) continue;
        if (entry.attributes & ObjectProtectClose != 0 or kernel32.CloseHandle(entry.handle) == 0)
            return 1;
    }
    return 0;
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

fn windowsIsolate(directory: [*:0]const u8) c_int {
    if (builtin.os.tag != .windows) return 1;
    const kernel32 = struct {
        extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
        extern "kernel32" fn AssignProcessToJobObject(HANDLE, HANDLE) callconv(.winapi) BOOL;
        extern "kernel32" fn IsProcessInJob(HANDLE, ?HANDLE, *BOOL) callconv(.winapi) BOOL;
        extern "kernel32" fn SetCurrentDirectoryW([*:0]const u16) callconv(.winapi) BOOL;
        extern "kernel32" fn GetCurrentDirectoryW(DWORD, ?[*]u16) callconv(.winapi) DWORD;
        extern "kernel32" fn CompareStringOrdinal([*]const u16, c_int, [*]const u16, c_int, BOOL) callconv(.winapi) c_int;
        extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
        extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
    };
    const advapi32 = struct {
        extern "advapi32" fn OpenProcessToken(HANDLE, DWORD, *HANDLE) callconv(.winapi) BOOL;
        extern "advapi32" fn GetTokenInformation(HANDLE, i32, ?*anyopaque, DWORD, *DWORD) callconv(.winapi) BOOL;
    };
    const process = kernel32.GetCurrentProcess();
    var token: HANDLE = undefined;
    if (advapi32.OpenProcessToken(process, 0x0008, &token) == 0) {
        std.log.err("OpenProcessToken failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    defer _ = kernel32.CloseHandle(token);
    var token_length: DWORD = 0;
    var elevation: DWORD = 0;
    if (advapi32.GetTokenInformation(token, 20, &elevation, @sizeOf(DWORD), &token_length) == 0) {
        std.log.err("TokenElevation query failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    var app_container: DWORD = 0;
    if (advapi32.GetTokenInformation(token, 29, &app_container, @sizeOf(DWORD), &token_length) == 0) {
        std.log.err("TokenIsAppContainer query failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    if (app_container == 0) {
        std.log.err("worker token is not an AppContainer", .{});
        return 1;
    }
    if (elevation != 0 and !windowsElevatedAppContainerAllowed()) {
        std.log.err("worker token is elevated", .{});
        return 1;
    }

    const expected = std.unicode.wtf8ToWtf16LeAllocZ(std.heap.page_allocator, std.mem.span(directory)) catch |err| {
        std.log.err("worker directory conversion failed: {s}", .{@errorName(err)});
        return 1;
    };
    defer std.heap.page_allocator.free(expected);
    if (kernel32.SetCurrentDirectoryW(expected.ptr) == 0) {
        std.log.err("SetCurrentDirectoryW failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    var current: [32768:0]u16 = undefined;
    const len = kernel32.GetCurrentDirectoryW(current.len - 1, &current);
    if (len == 0) {
        std.log.err("GetCurrentDirectoryW failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    if (len >= current.len) {
        std.log.err("GetCurrentDirectoryW returned an oversized path", .{});
        return 1;
    }
    const expected_trimmed = std.mem.trimEnd(u16, expected, &[_]u16{ '\\', '/' });
    const actual = std.mem.trimEnd(u16, current[0..len], &[_]u16{ '\\', '/' });
    if (kernel32.CompareStringOrdinal(expected_trimmed.ptr, @intCast(expected_trimmed.len), actual.ptr, @intCast(actual.len), 1) != 2) {
        std.log.err("worker current directory does not match the requested directory", .{});
        return 1;
    }

    // The supervisor launches this process in an AppContainer with no
    // capabilities. Job assignment complements that filesystem/network
    // boundary with a one-process, memory and CPU ceiling.
    const job = windows_job orelse {
        std.log.err("Windows job object was not created", .{});
        return 1;
    };
    if (kernel32.AssignProcessToJobObject(job, process) == 0) {
        std.log.err("AssignProcessToJobObject failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    var in_job: BOOL = 0;
    if (kernel32.IsProcessInJob(process, job, &in_job) == 0) {
        std.log.err("IsProcessInJob failed (Windows code {d})", .{kernel32.GetLastError()});
        return 1;
    }
    if (in_job == 0) {
        std.log.err("worker was not assigned to its job object", .{});
        return 1;
    }
    return 0;
}
