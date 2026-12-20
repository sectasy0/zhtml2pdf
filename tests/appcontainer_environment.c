#include "../src/appcontainer.c"
#include <stdio.h>

static int test_runtime_root(void) {
    WCHAR temp[MAX_PATH], directory[MAX_PATH], profile[80];
    PSID sid = NULL;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    PACL acl = NULL;
    int created = 0, profile_created = 0, ok = 0;
    const char *stage = NULL;
    unsigned long error = 0;
    DWORD length = GetTempPathW(MAX_PATH, temp);
    if (!length || length >= MAX_PATH || !GetTempFileNameW(temp, L"zhr", 0, directory) ||
        !DeleteFileW(directory) || !CreateDirectoryW(directory, NULL)) goto done;
    created = 1;
    swprintf_s(profile, 80, L"zhtml2pdf-runtime-test-%lu-%llu",
               GetCurrentProcessId(), (unsigned long long)GetTickCount64());
    if (FAILED(CreateAppContainerProfile(profile, L"zhtml2pdf runtime test",
                                         L"Runtime ACL test", NULL, 0, &sid))) goto done;
    profile_created = 1;
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", NULL) ||
        !grant_configured_runtime(sid, &stage, &error)) goto done;
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", L"relative")) goto done;
    if (grant_configured_runtime(sid, &stage, &error) || error != ERROR_INVALID_NAME) goto done;
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", directory)) goto done;
    if (!grant_configured_runtime(sid, &stage, &error)) goto done;
    error = GetNamedSecurityInfoW(directory, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
                                  NULL, NULL, &acl, NULL, &descriptor);
    if (error != ERROR_SUCCESS) goto done;
    int found = 0;
    for (DWORD i = 0; i < acl->AceCount; ++i) {
        ACCESS_ALLOWED_ACE *ace = NULL;
        if (!GetAce(acl, i, (void **)&ace)) goto done;
        if (ace->Header.AceType == ACCESS_ALLOWED_ACE_TYPE &&
            EqualSid(&ace->SidStart, sid) &&
            (ace->Mask & (FILE_GENERIC_READ | FILE_GENERIC_EXECUTE)) ==
                (FILE_GENERIC_READ | FILE_GENERIC_EXECUTE) &&
            (ace->Header.AceFlags & (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE)) ==
                (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE)) {
            found = 1;
            break;
        }
    }
    if (!found) goto done;
    ok = 1;
done:
    if (!ok) fprintf(stderr, "runtime root ACL test failed at %s: %lu\n",
                     stage ? stage : "setup or ACL verification", error);
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", NULL)) ok = 0;
    if (descriptor) LocalFree(descriptor);
    if (sid) FreeSid(sid);
    if (profile_created && FAILED(DeleteAppContainerProfile(profile))) ok = 0;
    if (created && !RemoveDirectoryW(directory)) ok = 0;
    return ok;
}

static int child_check(void) {
    HANDLE token = NULL;
    DWORD is_appcontainer = 0, size = 0;
    WCHAR local_appdata[MAX_PATH];
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return 1;
    BOOL queried = GetTokenInformation(token, TokenIsAppContainer, &is_appcontainer,
                                       sizeof(is_appcontainer), &size);
    CloseHandle(token);
    if (!queried || !is_appcontainer) return 2;
    DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", local_appdata, MAX_PATH);
    if (!length || length >= MAX_PATH) return 3;
    SetLastError(ERROR_SUCCESS);
    if (GetEnvironmentVariableW(L"ZHTML2PDF_TEST_SECRET", NULL, 0) != 0 ||
        GetLastError() != ERROR_ENVVAR_NOT_FOUND) return 4;
    WCHAR marker[2];
    if (GetEnvironmentVariableW(L"ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES", marker, 2) != 1 ||
        marker[0] != L'1') return 10;
    WCHAR runtime_file[MAX_PATH];
    HANDLE runtime_path = CreateFileW(L"runtime-path", GENERIC_READ, FILE_SHARE_READ, NULL,
                                      OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (runtime_path == INVALID_HANDLE_VALUE) return 7;
    DWORD read_bytes = 0;
    BOOL read = ReadFile(runtime_path, runtime_file, sizeof(runtime_file), &read_bytes, NULL);
    CloseHandle(runtime_path);
    if (!read || read_bytes < sizeof(WCHAR) || read_bytes % sizeof(WCHAR) ||
        runtime_file[read_bytes / sizeof(WCHAR) - 1] != L'\0') return 8;
    HANDLE runtime = CreateFileW(runtime_file, GENERIC_READ, FILE_SHARE_READ, NULL,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (runtime == INVALID_HANDLE_VALUE) return 9;
    CloseHandle(runtime);
    HANDLE output = CreateFileW(L"child-local-appdata", GENERIC_WRITE, 0, NULL,
                                CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (output == INVALID_HANDLE_VALUE) return 5;
    DWORD written = 0, bytes = (length + 1) * sizeof(WCHAR);
    BOOL wrote = WriteFile(output, local_appdata, bytes, &written, NULL);
    CloseHandle(output);
    if (!wrote || written != bytes) return 6;
    return 0;
}

static int test_appcontainer_launch(void) {
    WCHAR profile[80], temp_path[MAX_PATH], directory[MAX_PATH], runtime_root[MAX_PATH], self[MAX_PATH];
    WCHAR *executable = NULL, *output_path = NULL, *runtime_path = NULL, *runtime_file = NULL;
    WCHAR *environment = NULL, *command = NULL;
    PSID sid = NULL;
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = NULL;
    PROCESS_INFORMATION process = {0};
    HANDLE parent_inheritable = INVALID_HANDLE_VALUE;
    int directory_created = 0, runtime_created = 0, profile_created = 0;
    int attributes_initialized = 0, resumed = 0, ok = 0;
    const char *stage = "test setup";
    DWORD error = ERROR_SUCCESS;

    DWORD temp_length = GetTempPathW(MAX_PATH, temp_path);
    if (!temp_length || temp_length >= MAX_PATH ||
        !GetTempFileNameW(temp_path, L"zhp", 0, directory)) goto done;
    if (!DeleteFileW(directory) || !CreateDirectoryW(directory, NULL)) goto done;
    directory_created = 1;
    if (!GetTempFileNameW(temp_path, L"zrd", 0, runtime_root) ||
        !DeleteFileW(runtime_root) || !CreateDirectoryW(runtime_root, NULL)) goto done;
    runtime_created = 1;
    DWORD self_length = GetModuleFileNameW(NULL, self, MAX_PATH);
    if (!self_length || self_length >= MAX_PATH) goto done;
    executable = append_path(directory, L"test.exe");
    output_path = append_path(directory, L"child-local-appdata");
    runtime_path = append_path(directory, L"runtime-path");
    runtime_file = append_path(runtime_root, L"runtime.dat");
    if (!executable || !output_path || !runtime_path || !runtime_file) {
        error = ERROR_NOT_ENOUGH_MEMORY;
        goto done;
    }
    HANDLE fixture = CreateFileW(runtime_file, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fixture == INVALID_HANDLE_VALUE) goto done;
    CloseHandle(fixture);
    SECURITY_ATTRIBUTES inheritable = { sizeof(inheritable), NULL, TRUE };
    parent_inheritable = CreateFileW(runtime_file, GENERIC_READ,
                                     FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                     &inheritable, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (parent_inheritable == INVALID_HANDLE_VALUE) goto done;
    fixture = CreateFileW(runtime_path, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (fixture == INVALID_HANDLE_VALUE) goto done;
    DWORD bytes = (DWORD)((wcslen(runtime_file) + 1) * sizeof(WCHAR)), written = 0;
    BOOL wrote = WriteFile(fixture, runtime_file, bytes, &written, NULL);
    CloseHandle(fixture);
    if (!wrote || written != bytes) goto done;
    if (!CopyFileW(self, executable, TRUE)) goto done;
    swprintf_s(profile, 80, L"zhtml2pdf-test-%lu-%llu",
               GetCurrentProcessId(), (unsigned long long)GetTickCount64());
    HRESULT hr = CreateAppContainerProfile(profile, L"zhtml2pdf test",
                                            L"AppContainer launch test", NULL, 0, &sid);
    if (FAILED(hr)) {
        stage = "CreateAppContainerProfile";
        error = (DWORD)hr;
        goto done;
    }
    profile_created = 1;
    stage = "configured runtime ACL";
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", runtime_root) ||
        !grant_configured_runtime(sid, &stage, &error)) goto done;
    stage = "test directory ACL";
    error = grant_path_access(directory, sid, GENERIC_ALL, 1);
    if (error != ERROR_SUCCESS) goto done;
    stage = "test executable ACL";
    error = grant_path_access(executable, sid, FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 0);
    if (error != ERROR_SUCCESS) goto done;
    stage = "test environment";
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_TEST_SECRET", L"must-not-be-inherited")) goto done;
    environment = build_environment(directory);
    if (!environment) goto done;
    size_t command_size = wcslen(executable) + 16;
    command = (WCHAR *)HeapAlloc(GetProcessHeap(), 0, command_size * sizeof(WCHAR));
    if (!command) {
        error = ERROR_NOT_ENOUGH_MEMORY;
        goto done;
    }
    swprintf_s(command, command_size, L"\"%ls\" --child", executable);

    SIZE_T attribute_size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &attribute_size);
    attributes = (LPPROC_THREAD_ATTRIBUTE_LIST)HeapAlloc(GetProcessHeap(), 0, attribute_size);
    if (!attributes) {
        error = ERROR_NOT_ENOUGH_MEMORY;
        goto done;
    }
    stage = "InitializeProcThreadAttributeList";
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &attribute_size)) goto done;
    attributes_initialized = 1;
    SECURITY_CAPABILITIES capabilities = {0};
    capabilities.AppContainerSid = sid;
    stage = "UpdateProcThreadAttribute";
    if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES,
                                   &capabilities, sizeof(capabilities), NULL, NULL)) goto done;
    STARTUPINFOEXW startup = {0};
    startup.StartupInfo.cb = sizeof(startup);
    startup.lpAttributeList = attributes;
    stage = "CreateProcessW";
    if (!create_appcontainer_process(executable, command, environment, directory, &startup, &process)) goto done;
    stage = "inherited handle check";
    HANDLE duplicate = NULL;
    if (DuplicateHandle(process.hProcess, parent_inheritable, GetCurrentProcess(), &duplicate,
                        0, FALSE, DUPLICATE_SAME_ACCESS)) {
        BY_HANDLE_FILE_INFORMATION original_info, duplicate_info;
        if (!GetFileInformationByHandle(parent_inheritable, &original_info)) {
            CloseHandle(duplicate);
            goto done;
        }
        BOOL same_file = GetFileInformationByHandle(duplicate, &duplicate_info) &&
            original_info.dwVolumeSerialNumber == duplicate_info.dwVolumeSerialNumber &&
            original_info.nFileIndexHigh == duplicate_info.nFileIndexHigh &&
            original_info.nFileIndexLow == duplicate_info.nFileIndexLow;
        CloseHandle(duplicate);
        if (same_file) {
            error = ERROR_INVALID_DATA;
            goto done;
        }
    } else if (GetLastError() != ERROR_INVALID_HANDLE) {
        goto done;
    }
    stage = "ResumeThread";
    if (ResumeThread(process.hThread) == (DWORD)-1) goto done;
    resumed = 1;
    stage = "AppContainer child";
    DWORD wait = WaitForSingleObject(process.hProcess, 30000);
    if (wait != WAIT_OBJECT_0) {
        error = wait == WAIT_TIMEOUT ? ERROR_TIMEOUT : GetLastError();
        if (!TerminateProcess(process.hProcess, 1) ||
            WaitForSingleObject(process.hProcess, 5000) != WAIT_OBJECT_0)
            fprintf(stderr, "failed to terminate AppContainer test child\n");
        goto done;
    }
    DWORD exit_code = 0;
    if (!GetExitCodeProcess(process.hProcess, &exit_code)) goto done;
    if (exit_code != 0) {
        error = exit_code;
        goto done;
    }
    stage = "AppContainer LOCALAPPDATA redirection";
    WCHAR host_local[MAX_PATH], child_local[MAX_PATH];
    DWORD host_length = GetEnvironmentVariableW(L"LOCALAPPDATA", host_local, MAX_PATH);
    if (!host_length || host_length >= MAX_PATH) goto done;
    HANDLE output = CreateFileW(output_path, GENERIC_READ, FILE_SHARE_READ, NULL,
                                OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (output == INVALID_HANDLE_VALUE) goto done;
    DWORD bytes_read = 0;
    BOOL read = ReadFile(output, child_local, sizeof(child_local), &bytes_read, NULL);
    CloseHandle(output);
    if (!read || bytes_read < sizeof(WCHAR) || bytes_read % sizeof(WCHAR) != 0 ||
        child_local[bytes_read / sizeof(WCHAR) - 1] != L'\0' ||
        _wcsicmp(host_local, child_local) == 0) {
        error = ERROR_INVALID_DATA;
        goto done;
    }
    ok = 1;

done:
    if (!ok) {
        if (error == ERROR_SUCCESS) error = GetLastError();
        fprintf(stderr, "%s failed: %lu\n", stage, error);
    }
    if (process.hProcess && !resumed &&
        (!TerminateProcess(process.hProcess, 1) ||
         WaitForSingleObject(process.hProcess, 5000) != WAIT_OBJECT_0)) {
        fprintf(stderr, "failed to terminate suspended AppContainer test child\n");
        ok = 0;
    }
    if (parent_inheritable != INVALID_HANDLE_VALUE) CloseHandle(parent_inheritable);
    if (process.hThread) CloseHandle(process.hThread);
    if (process.hProcess) CloseHandle(process.hProcess);
    if (!SetEnvironmentVariableW(L"ZHTML2PDF_WINDOWS_RUNTIME_ROOT", NULL)) ok = 0;
    if (attributes_initialized) DeleteProcThreadAttributeList(attributes);
    if (attributes) HeapFree(GetProcessHeap(), 0, attributes);
    if (command) HeapFree(GetProcessHeap(), 0, command);
    if (environment) HeapFree(GetProcessHeap(), 0, environment);
    if (sid) FreeSid(sid);
    if (profile_created && FAILED(DeleteAppContainerProfile(profile))) {
        fprintf(stderr, "DeleteAppContainerProfile failed\n");
        ok = 0;
    }
    if (output_path) {
        if (directory_created && !DeleteFileW(output_path) && GetLastError() != ERROR_FILE_NOT_FOUND) {
            fprintf(stderr, "test output cleanup failed: %lu\n", GetLastError());
            ok = 0;
        }
        HeapFree(GetProcessHeap(), 0, output_path);
    }
    if (runtime_path) {
        if (directory_created && !DeleteFileW(runtime_path) && GetLastError() != ERROR_FILE_NOT_FOUND) ok = 0;
        HeapFree(GetProcessHeap(), 0, runtime_path);
    }
    if (runtime_file) {
        if (runtime_created && !DeleteFileW(runtime_file) && GetLastError() != ERROR_FILE_NOT_FOUND) ok = 0;
        HeapFree(GetProcessHeap(), 0, runtime_file);
    }
    if (runtime_created && !RemoveDirectoryW(runtime_root)) ok = 0;
    if (executable) {
        if (directory_created && !DeleteFileW(executable) && GetLastError() != ERROR_FILE_NOT_FOUND) {
            fprintf(stderr, "test executable cleanup failed: %lu\n", GetLastError());
            ok = 0;
        }
        HeapFree(GetProcessHeap(), 0, executable);
    }
    if (directory_created && !RemoveDirectoryW(directory)) {
        fprintf(stderr, "test directory cleanup failed: %lu\n", GetLastError());
        ok = 0;
    }
    return ok;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--child") == 0) return child_check();
    if (!test_runtime_root()) return 1;
    if (!test_appcontainer_launch()) return 1;
    const WCHAR *directory = L"C:\\isolated job";
    const WCHAR *search_path = L"C:\\worker\\bin;C:\\other path";
    const WCHAR *system_root = L"C:\\Windows";
    const WCHAR *local_appdata = L"C:\\user\\AppData\\Local";
    if (!SetEnvironmentVariableW(L"PATH", search_path) ||
        !SetEnvironmentVariableW(L"SystemRoot", system_root) ||
        !SetEnvironmentVariableW(L"LOCALAPPDATA", local_appdata) ||
        !SetEnvironmentVariableW(L"GITHUB_ACTIONS", L"true") ||
        !SetEnvironmentVariableW(L"ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES", L"untrusted")) {
        fprintf(stderr, "setting test environment failed: %lu\n", GetLastError());
        return 1;
    }
    WCHAR *environment = build_environment(directory);
    if (!environment) {
        fprintf(stderr, "build_environment failed: %lu\n", GetLastError());
        return 1;
    }

    const WCHAR *expected[] = { L"HOME=", L"LANG=", L"LOCALAPPDATA=", L"PATH=", L"SystemRoot=", L"TMPDIR=",
                                L"ZHTML2PDF_INTERNAL_ALLOW_ELEVATED_APPCONTAINER=",
                                L"ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES=" };
    const WCHAR *values[] = { directory, L"C.UTF-8", local_appdata, search_path, system_root, directory,
                              L"1", L"1" };
    const WCHAR *previous = NULL;
    const WCHAR *cursor = environment;
    int ok = 1;
    for (size_t i = 0; i < sizeof(expected) / sizeof(expected[0]); ++i) {
        size_t length = wcslen(expected[i]);
        if (!*cursor || wcsncmp(cursor, expected[i], length) != 0 ||
            (previous && CompareStringOrdinal(previous, -1, cursor, -1, TRUE) != CSTR_LESS_THAN)) {
            fprintf(stderr, "invalid or unsorted worker environment at entry %zu\n", i);
            ok = 0;
            break;
        }
        if (wcscmp(cursor + length, values[i]) != 0) {
            fprintf(stderr, "worker environment value does not match at entry %zu\n", i);
            ok = 0;
            break;
        }
        previous = cursor;
        cursor += wcslen(cursor) + 1;
    }
    if (ok && *cursor != L'\0') {
        fprintf(stderr, "unexpected worker environment entry\n");
        ok = 0;
    }
    HeapFree(GetProcessHeap(), 0, environment);
    if (!SetEnvironmentVariableW(L"LOCALAPPDATA", NULL)) {
        fprintf(stderr, "removing test LOCALAPPDATA failed: %lu\n", GetLastError());
        return 1;
    }
    SetLastError(ERROR_SUCCESS);
    environment = build_environment(directory);
    if (environment || GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        fprintf(stderr, "missing LOCALAPPDATA was not reported\n");
        if (environment) HeapFree(GetProcessHeap(), 0, environment);
        ok = 0;
    }
    return ok ? 0 : 1;
}
