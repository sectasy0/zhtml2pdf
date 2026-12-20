#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <aclapi.h>
#include <userenv.h>
#include <tlhelp32.h>
#include <psapi.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

typedef struct {
    PROCESS_INFORMATION process;
    PSID app_container_sid;
    WCHAR profile_name[65];
} zhtml2pdf_appcontainer_context;

static SRWLOCK acl_lock = SRWLOCK_INIT;
static int modules_granted;
static WCHAR *granted_runtime_root;

static void report_failure(const char **stage_out, unsigned long *code_out,
                           const char *stage, DWORD code) {
    if (stage_out) *stage_out = stage;
    if (code_out) *code_out = code;
}

static WCHAR *utf8_to_wide(const char *text) {
    int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    if (size <= 0) return NULL;
    WCHAR *value = (WCHAR *)HeapAlloc(GetProcessHeap(), 0, (SIZE_T)size * sizeof(WCHAR));
    if (!value) {
        SetLastError(ERROR_NOT_ENOUGH_MEMORY);
        return NULL;
    }
    if (MultiByteToWideChar(CP_UTF8, 0, text, -1, value, size) != size) {
        DWORD status = GetLastError();
        HeapFree(GetProcessHeap(), 0, value);
        SetLastError(status);
        return NULL;
    }
    return value;
}

static DWORD grant_path_access(const WCHAR *path, PSID sid,
                               DWORD permissions, int inheritable) {
    PACL old_acl = NULL;
    PACL new_acl = NULL;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    EXPLICIT_ACCESSW access;
    ZeroMemory(&access, sizeof(access));
    access.grfAccessPermissions = permissions;
    access.grfAccessMode = GRANT_ACCESS;
    access.grfInheritance = inheritable
        ? SUB_CONTAINERS_AND_OBJECTS_INHERIT
        : NO_INHERITANCE;
    access.Trustee.pMultipleTrustee = NULL;
    access.Trustee.MultipleTrusteeOperation = NO_MULTIPLE_TRUSTEE;
    access.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    access.Trustee.TrusteeType = TRUSTEE_IS_GROUP;
    access.Trustee.ptstrName = (LPWSTR)sid;
    DWORD status = GetNamedSecurityInfoW(path, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                                         NULL, NULL, &old_acl, NULL, &descriptor);
    if (status != ERROR_SUCCESS) return status;
    status = SetEntriesInAclW(1, &access, old_acl, &new_acl);
    if (status == ERROR_SUCCESS)
        status = SetNamedSecurityInfoW((LPWSTR)path, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                                       NULL, NULL, new_acl, NULL);
    if (new_acl) LocalFree(new_acl);
    if (descriptor) LocalFree(descriptor);
    return status;
}

static int grant_loaded_modules(PSID sid, const char **failure_stage,
                                unsigned long *failure_code) {
    AcquireSRWLockExclusive(&acl_lock);
    if (modules_granted) {
        ReleaseSRWLockExclusive(&acl_lock);
        return 1;
    }
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32,
                                              GetCurrentProcessId());
    if (snapshot == INVALID_HANDLE_VALUE) {
        report_failure(failure_stage, failure_code, "CreateToolhelp32Snapshot", GetLastError());
        ReleaseSRWLockExclusive(&acl_lock);
        return 0;
    }
    MODULEENTRY32W module;
    module.dwSize = sizeof(module);
    int ok = 1;
    if (Module32FirstW(snapshot, &module)) {
        do {
            (void)grant_path_access(module.szExePath, sid,
                FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 0);
            const WCHAR *filename = wcsrchr(module.szExePath, L'\\');
            if (filename > module.szExePath + 4 &&
                _wcsnicmp(filename - 3, L"bin", 3) == 0) {
                size_t root_length = (size_t)(filename - module.szExePath) - 4;
                WCHAR root[MAX_PATH];
                if (root_length && root_length < MAX_PATH) {
                    wcsncpy_s(root, MAX_PATH, module.szExePath, root_length);
                    DWORD status = grant_path_access(root, sid,
                            FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 1);
                    if (status != ERROR_SUCCESS) {
                        report_failure(failure_stage, failure_code, "dependency root ACL", status);
                        ok = 0;
                        break;
                    }
                }
            }
        } while (Module32NextW(snapshot, &module));
        if (ok && GetLastError() != ERROR_NO_MORE_FILES) {
            report_failure(failure_stage, failure_code, "Module32NextW", GetLastError());
            ok = 0;
        }
    } else {
        report_failure(failure_stage, failure_code, "Module32FirstW", GetLastError());
        ok = 0;
    }
    CloseHandle(snapshot);
    if (ok) modules_granted = 1;
    ReleaseSRWLockExclusive(&acl_lock);
    return ok;
}

static int grant_configured_runtime(PSID sid, const char **failure_stage,
                                    unsigned long *failure_code) {
    SetLastError(ERROR_SUCCESS);
    DWORD length = GetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", NULL, 0);
    if (!length) {
        DWORD status = GetLastError();
        if (status == ERROR_ENVVAR_NOT_FOUND) return 1;
        report_failure(failure_stage, failure_code, "runtime root environment",
                       status == ERROR_SUCCESS ? ERROR_INVALID_PARAMETER : status);
        return 0;
    }
    WCHAR *path = (WCHAR *)HeapAlloc(GetProcessHeap(), 0, (SIZE_T)length * sizeof(WCHAR));
    if (!path) {
        report_failure(failure_stage, failure_code, "runtime root allocation", ERROR_NOT_ENOUGH_MEMORY);
        return 0;
    }
    DWORD copied = GetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", path, length);
    if (!copied || copied >= length) {
        DWORD status = copied ? ERROR_INSUFFICIENT_BUFFER : GetLastError();
        report_failure(failure_stage, failure_code, "runtime root environment",
                       status == ERROR_SUCCESS ? ERROR_INVALID_PARAMETER : status);
        HeapFree(GetProcessHeap(), 0, path);
        return 0;
    }
    if (!((copied >= 3 && path[1] == L':' && (path[2] == L'\\' || path[2] == L'/')) ||
          (copied >= 3 && path[0] == L'\\' && path[1] == L'\\'))) {
        report_failure(failure_stage, failure_code, "runtime root must be absolute", ERROR_INVALID_NAME);
        HeapFree(GetProcessHeap(), 0, path);
        return 0;
    }
    DWORD attributes = GetFileAttributesW(path);
    if (attributes == INVALID_FILE_ATTRIBUTES || !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
        DWORD status = attributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : ERROR_DIRECTORY;
        report_failure(failure_stage, failure_code, "runtime root directory", status);
        HeapFree(GetProcessHeap(), 0, path);
        return 0;
    }
    AcquireSRWLockExclusive(&acl_lock);
    DWORD status = ERROR_SUCCESS;
    if (!granted_runtime_root || _wcsicmp(granted_runtime_root, path) != 0) {
        status = grant_path_access(path, sid, FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 1);
        if (status == ERROR_SUCCESS) {
            if (granted_runtime_root) HeapFree(GetProcessHeap(), 0, granted_runtime_root);
            granted_runtime_root = path;
            path = NULL;
        }
    }
    ReleaseSRWLockExclusive(&acl_lock);
    if (path) HeapFree(GetProcessHeap(), 0, path);
    if (status != ERROR_SUCCESS) {
        report_failure(failure_stage, failure_code, "runtime root ACL", status);
        return 0;
    }
    return 1;
}

static WCHAR *append_path(const WCHAR *directory, const WCHAR *name) {
    size_t directory_len = wcslen(directory);
    size_t name_len = wcslen(name);
    WCHAR *path = (WCHAR *)HeapAlloc(GetProcessHeap(), 0,
        (directory_len + name_len + 2) * sizeof(WCHAR));
    if (!path) return NULL;
    wcscpy(path, directory);
    if (directory_len && directory[directory_len - 1] != L'\\' &&
        directory[directory_len - 1] != L'/')
        wcscat(path, L"\\");
    wcscat(path, name);
    return path;
}

static WCHAR *build_environment(const WCHAR *directory) {
    WCHAR system_root[MAX_PATH];
    DWORD root_length = GetEnvironmentVariableW(L"SystemRoot", system_root, MAX_PATH);
    if (!root_length) return NULL;
    if (root_length >= MAX_PATH) {
        SetLastError(ERROR_INSUFFICIENT_BUFFER);
        return NULL;
    }
    /* AppContainer creation needs LOCALAPPDATA, which Windows redirects to its profile. */
    SetLastError(ERROR_SUCCESS);
    DWORD local_length = GetEnvironmentVariableW(L"LOCALAPPDATA", NULL, 0);
    if (!local_length) {
        if (GetLastError() == ERROR_SUCCESS) SetLastError(ERROR_ENVVAR_NOT_FOUND);
        return NULL;
    }
    WCHAR *local_appdata = (WCHAR *)HeapAlloc(
        GetProcessHeap(), 0, (SIZE_T)local_length * sizeof(WCHAR));
    if (!local_appdata) {
        SetLastError(ERROR_NOT_ENOUGH_MEMORY);
        return NULL;
    }
    SetLastError(ERROR_SUCCESS);
    DWORD local_copied = GetEnvironmentVariableW(L"LOCALAPPDATA", local_appdata, local_length);
    if (!local_copied || local_copied >= local_length) {
        DWORD reason = local_copied ? ERROR_INSUFFICIENT_BUFFER : GetLastError();
        if (reason == ERROR_SUCCESS) reason = ERROR_ENVVAR_NOT_FOUND;
        HeapFree(GetProcessHeap(), 0, local_appdata);
        SetLastError(reason);
        return NULL;
    }
    DWORD path_length = GetEnvironmentVariableW(L"PATH", NULL, 0);
    if (!path_length) path_length = 1;
    WCHAR *search_path = (WCHAR *)HeapAlloc(
        GetProcessHeap(), HEAP_ZERO_MEMORY, (SIZE_T)path_length * sizeof(WCHAR));
    if (!search_path) {
        HeapFree(GetProcessHeap(), 0, local_appdata);
        SetLastError(ERROR_NOT_ENOUGH_MEMORY);
        return NULL;
    }
    if (path_length > 1)
        GetEnvironmentVariableW(L"PATH", search_path, path_length);
    WCHAR actions_value[6];
    DWORD actions_length = GetEnvironmentVariableW(L"GITHUB_ACTIONS", actions_value,
                                                   sizeof(actions_value) / sizeof(actions_value[0]));
    const WCHAR *allow_elevated =
        actions_length == 4 && CompareStringOrdinal(actions_value, 4, L"true", 4, TRUE) == CSTR_EQUAL
        ? L"1"
        : L"0";
    size_t capacity = 180 + wcslen(directory) * 2 + root_length + path_length + local_length;
    WCHAR *environment = (WCHAR *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY,
                                             capacity * sizeof(WCHAR));
    if (!environment) {
        HeapFree(GetProcessHeap(), 0, search_path);
        HeapFree(GetProcessHeap(), 0, local_appdata);
        SetLastError(ERROR_NOT_ENOUGH_MEMORY);
        return NULL;
    }
    WCHAR *cursor = environment;
    /* CreateProcessW requires environment entries sorted by name, case-insensitively. */
    const WCHAR *entries[][2] = {
        { L"HOME=", directory },
        { L"LANG=", L"C.UTF-8" },
        { L"LOCALAPPDATA=", local_appdata },
        { L"PATH=", search_path },
        { L"SystemRoot=", system_root },
        { L"TMPDIR=", directory },
        { L"ZHTML2PDF_INTERNAL_ALLOW_ELEVATED_APPCONTAINER=", allow_elevated },
        { L"ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES=", L"1" },
    };
    for (size_t index = 0; index < sizeof(entries) / sizeof(entries[0]); ++index) {
        wcscpy(cursor, entries[index][0]);
        wcscat(cursor, entries[index][1]);
        cursor += wcslen(cursor) + 1;
    }
    *cursor = L'\0';
    HeapFree(GetProcessHeap(), 0, search_path);
    HeapFree(GetProcessHeap(), 0, local_appdata);
    return environment;
}

static BOOL create_appcontainer_process(const WCHAR *executable, WCHAR *command,
                                        WCHAR *environment, const WCHAR *directory,
                                        STARTUPINFOEXW *startup, PROCESS_INFORMATION *process) {
    return CreateProcessW(executable, command, NULL, NULL, FALSE,
                          CREATE_SUSPENDED | CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT |
                              CREATE_UNICODE_ENVIRONMENT,
                          environment, directory, &startup->StartupInfo, process);
}

int zhtml2pdf_appcontainer_start(const char *executable_path,
                                  const char *directory_path,
                                  void **context_out,
                                  const char **failure_stage,
                                  unsigned long *failure_code) {
    report_failure(failure_stage, failure_code, "invalid arguments", ERROR_INVALID_PARAMETER);
    if (!context_out || !executable_path || !directory_path) return 0;
    *context_out = NULL;
    WCHAR *executable = utf8_to_wide(executable_path);
    if (!executable) {
        report_failure(failure_stage, failure_code, "executable path conversion", GetLastError());
        return 0;
    }
    WCHAR *directory = utf8_to_wide(directory_path);
    if (!directory) {
        report_failure(failure_stage, failure_code, "directory path conversion", GetLastError());
        goto failed;
    }
    WCHAR profile_name[65];
    wcscpy_s(profile_name, 65, L"zhtml2pdf-worker-v1");
    PSID sid = NULL;
    HRESULT profile_status = CreateAppContainerProfile(
        profile_name, L"zhtml2pdf worker", L"isolated HTML to PDF worker", NULL, 0, &sid);
    if (FAILED(profile_status)) {
        HRESULT derive_status = DeriveAppContainerSidFromAppContainerName(profile_name, &sid);
        if (FAILED(derive_status)) {
            if (profile_status == HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS))
                report_failure(failure_stage, failure_code, "DeriveAppContainerSidFromAppContainerName", (DWORD)derive_status);
            else
                report_failure(failure_stage, failure_code, "CreateAppContainerProfile", (DWORD)profile_status);
            goto failed;
        }
    }
    WCHAR *request = append_path(directory, L"request.json");
    if (!request) {
        report_failure(failure_stage, failure_code, "request path allocation", ERROR_NOT_ENOUGH_MEMORY);
        goto profile_failed;
    }
    DWORD status = grant_path_access(directory, sid, GENERIC_ALL, 1);
    if (status != ERROR_SUCCESS)
        report_failure(failure_stage, failure_code, "job directory ACL", status);
    if (status == ERROR_SUCCESS) {
        status = grant_path_access(executable, sid, FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 0);
        if (status != ERROR_SUCCESS)
            report_failure(failure_stage, failure_code, "worker executable ACL", status);
    }
    if (status == ERROR_SUCCESS) {
        status = grant_path_access(request, sid, FILE_GENERIC_READ, 0);
        if (status != ERROR_SUCCESS)
            report_failure(failure_stage, failure_code, "request ACL", status);
    }
    HeapFree(GetProcessHeap(), 0, request);
    if (status != ERROR_SUCCESS || !grant_loaded_modules(sid, failure_stage, failure_code) ||
        !grant_configured_runtime(sid, failure_stage, failure_code))
        goto profile_failed;
    WCHAR *command = (WCHAR *)HeapAlloc(
        GetProcessHeap(), 0,
        (wcslen(executable) + wcslen(directory) + 8) * sizeof(WCHAR));
    WCHAR *environment = build_environment(directory);
    if (!command || !environment) {
        DWORD reason = command ? GetLastError() : ERROR_NOT_ENOUGH_MEMORY;
        report_failure(failure_stage, failure_code, "worker command or environment", reason);
        if (command) HeapFree(GetProcessHeap(), 0, command);
        if (environment) HeapFree(GetProcessHeap(), 0, environment);
        goto profile_failed;
    }
    _snwprintf_s(command, wcslen(executable) + wcslen(directory) + 8, _TRUNCATE,
                 L"\"%s\" \"%s\"", executable, directory);
    SIZE_T attribute_size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &attribute_size);
    LPPROC_THREAD_ATTRIBUTE_LIST attributes =
        (LPPROC_THREAD_ATTRIBUTE_LIST)HeapAlloc(GetProcessHeap(), 0, attribute_size);
    if (!attributes) {
        report_failure(failure_stage, failure_code, "process attributes allocation", ERROR_NOT_ENOUGH_MEMORY);
        HeapFree(GetProcessHeap(), 0, command);
        HeapFree(GetProcessHeap(), 0, environment);
        goto profile_failed;
    }
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &attribute_size)) {
        report_failure(failure_stage, failure_code, "InitializeProcThreadAttributeList", GetLastError());
        HeapFree(GetProcessHeap(), 0, attributes);
        HeapFree(GetProcessHeap(), 0, command);
        HeapFree(GetProcessHeap(), 0, environment);
        goto profile_failed;
    }
    SECURITY_CAPABILITIES capabilities;
    ZeroMemory(&capabilities, sizeof(capabilities));
    capabilities.AppContainerSid = sid;
    if (!UpdateProcThreadAttribute(attributes, 0,
            PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES,
            &capabilities, sizeof(capabilities), NULL, NULL)) {
        report_failure(failure_stage, failure_code, "UpdateProcThreadAttribute", GetLastError());
        DeleteProcThreadAttributeList(attributes);
        HeapFree(GetProcessHeap(), 0, attributes);
        HeapFree(GetProcessHeap(), 0, command);
        HeapFree(GetProcessHeap(), 0, environment);
        goto profile_failed;
    }
    STARTUPINFOEXW startup;
    ZeroMemory(&startup, sizeof(startup));
    startup.StartupInfo.cb = sizeof(startup);
    startup.lpAttributeList = attributes;
    PROCESS_INFORMATION process;
    ZeroMemory(&process, sizeof(process));
    BOOL created = create_appcontainer_process(executable, command, environment, directory,
                                               &startup, &process);
    if (!created) report_failure(failure_stage, failure_code, "CreateProcessW", GetLastError());
    DeleteProcThreadAttributeList(attributes);
    HeapFree(GetProcessHeap(), 0, attributes);
    HeapFree(GetProcessHeap(), 0, command);
    HeapFree(GetProcessHeap(), 0, environment);
    if (!created) goto profile_failed;
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)HeapAlloc(
            GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*context));
    if (!context) {
        report_failure(failure_stage, failure_code, "worker context allocation", ERROR_NOT_ENOUGH_MEMORY);
        TerminateProcess(process.hProcess, 1);
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        goto profile_failed;
    }
    context->process = process;
    context->app_container_sid = sid;
    wcscpy_s(context->profile_name, 65, profile_name);
    if (ResumeThread(process.hThread) == (DWORD)-1) {
        report_failure(failure_stage, failure_code, "ResumeThread", GetLastError());
        TerminateProcess(process.hProcess, 1);
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        HeapFree(GetProcessHeap(), 0, context);
        goto profile_failed;
    }
    *context_out = context;
    HeapFree(GetProcessHeap(), 0, executable);
    HeapFree(GetProcessHeap(), 0, directory);
    return 1;

profile_failed:
    FreeSid(sid);
failed:
    HeapFree(GetProcessHeap(), 0, executable);
    HeapFree(GetProcessHeap(), 0, directory);
    return 0;
}

int zhtml2pdf_appcontainer_wait(void *context_value, unsigned long timeout_ms) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    DWORD result = WaitForSingleObject(context->process.hProcess, timeout_ms);
    if (result == WAIT_OBJECT_0) return 1;
    if (result == WAIT_TIMEOUT) return 0;
    return -1;
}

int zhtml2pdf_appcontainer_exit_code(void *context_value, unsigned long *code_out) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    return code_out && GetExitCodeProcess(
        context->process.hProcess, (DWORD *)code_out);
}

unsigned long long zhtml2pdf_appcontainer_peak_rss(void *context_value) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    PROCESS_MEMORY_COUNTERS counters;
    ZeroMemory(&counters, sizeof(counters));
    counters.cb = sizeof(counters);
    return GetProcessMemoryInfo(
        context->process.hProcess, &counters, sizeof(counters))
        ? (unsigned long long)counters.PeakWorkingSetSize
        : 0;
}

void *zhtml2pdf_appcontainer_process(void *context_value) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    return context->process.hProcess;
}

unsigned long zhtml2pdf_appcontainer_pid(void *context_value) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    return (unsigned long)context->process.dwProcessId;
}

void zhtml2pdf_appcontainer_close(void *context_value) {
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)context_value;
    if (!context) return;
    if (context->process.hThread) CloseHandle(context->process.hThread);
    if (context->process.hProcess) CloseHandle(context->process.hProcess);
    if (context->app_container_sid) FreeSid(context->app_container_sid);
    HeapFree(GetProcessHeap(), 0, context);
}
#endif
