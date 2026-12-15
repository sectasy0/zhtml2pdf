const builtin = @import("builtin");
const c = @import("c");

fn limitResource(resource: c.__rlimit_resource_t, value: u64) c_int {
    const limit: c.struct_rlimit = .{ .rlim_cur = value, .rlim_max = value };
    return c.setrlimit(resource, &limit);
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

pub export fn zhtml2pdf_worker_limits(memory: u64, output: u64, cpu_seconds: u64) c_int {
    return @intFromBool(limitResource(c.RLIMIT_AS, memory) != 0 or
        limitResource(c.RLIMIT_FSIZE, output) != 0 or
        limitResource(c.RLIMIT_CPU, cpu_seconds) != 0 or
        limitResource(c.RLIMIT_CORE, 0) != 0 or
        limitResource(c.RLIMIT_NOFILE, 128) != 0);
}

pub export fn zhtml2pdf_worker_close_inherited_fds() c_int {
    return @intCast(c.syscall(
        c.SYS_close_range,
        @as(c_uint, 3),
        @as(c_uint, 0xffffffff),
        @as(c_uint, 0),
    ));
}

pub export fn zhtml2pdf_worker_isolate(directory: [*:0]const u8) c_int {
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
