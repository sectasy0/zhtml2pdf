#include "../src/appcontainer.c"
#include <stdio.h>

int main(void) {
    const WCHAR *directory = L"C:\\isolated job";
    const WCHAR *search_path = L"C:\\worker\\bin;C:\\other path";
    const WCHAR *system_root = L"C:\\Windows";
    if (!SetEnvironmentVariableW(L"PATH", search_path) ||
        !SetEnvironmentVariableW(L"SystemRoot", system_root)) {
        fprintf(stderr, "setting test environment failed: %lu\n", GetLastError());
        return 1;
    }
    WCHAR *environment = build_environment(directory);
    if (!environment) {
        fprintf(stderr, "build_environment failed: %lu\n", GetLastError());
        return 1;
    }

    const WCHAR *expected[] = { L"HOME=", L"LANG=", L"PATH=", L"SystemRoot=", L"TMPDIR=" };
    const WCHAR *values[] = { directory, L"C.UTF-8", search_path, system_root, directory };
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
    return ok ? 0 : 1;
}
