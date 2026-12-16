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

static WCHAR *utf8_to_wide(const char *text) {
    int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    if (size <= 0) return NULL;
    WCHAR *value = (WCHAR *)HeapAlloc(GetProcessHeap(), 0, (SIZE_T)size * sizeof(WCHAR));
    if (value && MultiByteToWideChar(CP_UTF8, 0, text, -1, value, size) != size) {
        HeapFree(GetProcessHeap(), 0, value);
        return NULL;
    }
    return value;
}

static int grant_path_access(const WCHAR *path, PSID sid,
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
    if (GetNamedSecurityInfoW(path, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                              NULL, NULL, &old_acl, NULL, &descriptor) != ERROR_SUCCESS)
        return 0;
    int ok = SetEntriesInAclW(1, &access, old_acl, &new_acl) == ERROR_SUCCESS &&
        SetNamedSecurityInfoW((LPWSTR)path, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                              NULL, NULL, new_acl, NULL) == ERROR_SUCCESS;
    if (new_acl) LocalFree(new_acl);
    if (descriptor) LocalFree(descriptor);
    return ok;
}

static int grant_loaded_modules(PSID sid) {
    AcquireSRWLockExclusive(&acl_lock);
    if (modules_granted) {
        ReleaseSRWLockExclusive(&acl_lock);
        return 1;
    }
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32,
                                              GetCurrentProcessId());
    if (snapshot == INVALID_HANDLE_VALUE) {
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
                    if (!grant_path_access(root, sid,
                            FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 1)) {
                        ok = 0;
                        break;
                    }
                }
            }
        } while (Module32NextW(snapshot, &module));
    } else {
        ok = 0;
    }
    CloseHandle(snapshot);
    if (ok) modules_granted = 1;
    ReleaseSRWLockExclusive(&acl_lock);
    return ok;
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
    if (!root_length || root_length >= MAX_PATH) return NULL;
    DWORD path_length = GetEnvironmentVariableW(L"PATH", NULL, 0);
    if (!path_length) path_length = 1;
    WCHAR *search_path = (WCHAR *)HeapAlloc(
        GetProcessHeap(), HEAP_ZERO_MEMORY, (SIZE_T)path_length * sizeof(WCHAR));
    if (!search_path) return NULL;
    if (path_length > 1)
        GetEnvironmentVariableW(L"PATH", search_path, path_length);
    size_t capacity = 72 + wcslen(directory) * 2 + root_length + path_length;
    WCHAR *environment = (WCHAR *)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY,
                                             capacity * sizeof(WCHAR));
    if (!environment) {
        HeapFree(GetProcessHeap(), 0, search_path);
        return NULL;
    }
    WCHAR *cursor = environment;
    const WCHAR *entries[] = {
        L"LANG=C.UTF-8",
        L"HOME=",
        L"TMPDIR=",
        L"SystemRoot=",
        L"PATH=",
    };
    for (size_t index = 0; index < 5; ++index) {
        if (index == 1 || index == 2) {
            wcscpy(cursor, entries[index]);
            wcscat(cursor, directory);
        } else if (index == 3) {
            wcscpy(cursor, entries[index]);
            wcscat(cursor, system_root);
        } else if (index == 4) {
            wcscpy(cursor, entries[index]);
            wcscat(cursor, search_path);
        } else {
            wcscpy(cursor, entries[index]);
        }
        cursor += wcslen(cursor) + 1;
    }
    *cursor = L'\0';
    HeapFree(GetProcessHeap(), 0, search_path);
    return environment;
}

int zhtml2pdf_appcontainer_start(const char *executable_path,
                                  const char *directory_path,
                                  void **context_out) {
    if (!context_out) return 0;
    *context_out = NULL;
    WCHAR *executable = utf8_to_wide(executable_path);
    WCHAR *directory = utf8_to_wide(directory_path);
    if (!executable || !directory) goto failed;
    WCHAR profile_name[65];
    wcscpy_s(profile_name, 65, L"zhtml2pdf-worker-v1");
    PSID sid = NULL;
    HRESULT profile_status = CreateAppContainerProfile(
        profile_name, L"zhtml2pdf worker", L"isolated HTML to PDF worker", NULL, 0, &sid);
    if (FAILED(profile_status)) {
        if (DeriveAppContainerSidFromAppContainerName(profile_name, &sid) != S_OK)
            goto failed;
    }
    WCHAR *request = append_path(directory, L"request.json");
    if (!request) goto profile_failed;
    int allowed = grant_path_access(directory, sid, GENERIC_ALL, 1) &&
                  grant_path_access(executable, sid,
                                    FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 0) &&
                  grant_path_access(request, sid, FILE_GENERIC_READ, 0) &&
                  grant_loaded_modules(sid);
    HeapFree(GetProcessHeap(), 0, request);
    if (!allowed) goto profile_failed;
    WCHAR *command = (WCHAR *)HeapAlloc(
        GetProcessHeap(), 0,
        (wcslen(executable) + wcslen(directory) + 8) * sizeof(WCHAR));
    WCHAR *environment = build_environment(directory);
    if (!command || !environment) {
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
        HeapFree(GetProcessHeap(), 0, command);
        HeapFree(GetProcessHeap(), 0, environment);
        goto profile_failed;
    }
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &attribute_size)) {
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
    BOOL created = CreateProcessW(
        executable, command, NULL, NULL, FALSE,
        CREATE_SUSPENDED | CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT |
            CREATE_UNICODE_ENVIRONMENT,
        environment, directory, &startup.StartupInfo, &process);
    DeleteProcThreadAttributeList(attributes);
    HeapFree(GetProcessHeap(), 0, attributes);
    HeapFree(GetProcessHeap(), 0, command);
    HeapFree(GetProcessHeap(), 0, environment);
    if (!created) goto profile_failed;
    zhtml2pdf_appcontainer_context *context =
        (zhtml2pdf_appcontainer_context *)HeapAlloc(
            GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*context));
    if (!context) {
        TerminateProcess(process.hProcess, 1);
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        goto profile_failed;
    }
    context->process = process;
    context->app_container_sid = sid;
    wcscpy_s(context->profile_name, 65, profile_name);
    if (ResumeThread(process.hThread) == (DWORD)-1) {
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
