#include "../src/appcontainer.c"
#include <errno.h>
#include <stdio.h>

static int child_probe(void) {
    FILE *manifest = fopen("imports.txt", "rb");
    FILE *report = fopen("dll-probe-report.txt", "wb");
    if (!manifest || !report) {
        if (manifest) fclose(manifest);
        if (report) fclose(report);
        return 1;
    }
    char line[32768];
    int ok = 1;
    while (fgets(line, sizeof(line), manifest)) {
        char *separator = strchr(line, '\t');
        char *newline = strchr(line, '\n');
        if (!separator || !newline) {
            fprintf(report, "Invalid or truncated import manifest entry\n");
            ok = 0;
            break;
        }
        *separator = '\0';
        *newline = '\0';
        WCHAR *name = utf8_to_wide(line);
        WCHAR *path = utf8_to_wide(separator + 1);
        if (!name || !path) {
            fprintf(report, "Invalid import path or allocation failure: %lu\n", GetLastError());
            if (name) HeapFree(GetProcessHeap(), 0, name);
            if (path) HeapFree(GetProcessHeap(), 0, path);
            ok = 0;
            break;
        }
        fprintf(report, "Checking %s (%s)\n", line, separator + 1);
        fflush(report);
        HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE |
                                  FILE_SHARE_DELETE, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
        DWORD file_error = file == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
        if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
        HMODULE module = LoadLibraryW(name);
        DWORD load_error = module ? ERROR_SUCCESS : GetLastError();
        fprintf(report, "  file access: %lu; LoadLibrary: %lu\n", file_error, load_error);
        fflush(report);
        if (module) FreeLibrary(module);
        HeapFree(GetProcessHeap(), 0, name);
        HeapFree(GetProcessHeap(), 0, path);
    }
    if (ferror(manifest)) ok = 0;
    if (fclose(manifest) != 0) ok = 0;
    if (fclose(report) != 0) ok = 0;
    return ok ? 0 : 1;
}

int main(int argc, char **argv) {
    if (argc == 2) return child_probe();
    if (argc == 3 && strcmp(argv[1], "--grant-runtime") == 0) {
        WCHAR *runtime = utf8_to_wide(argv[2]);
        PSID sid = NULL;
        if (!runtime) {
            fprintf(stderr, "runtime path conversion failed: %lu\n", GetLastError());
            return 1;
        }
        HRESULT result = DeriveAppContainerSidFromAppContainerName(L"zhtml2pdf-worker-v1", &sid);
        if (FAILED(result)) {
            fprintf(stderr, "DeriveAppContainerSidFromAppContainerName failed: 0x%08lx\n",
                    (unsigned long)result);
            HeapFree(GetProcessHeap(), 0, runtime);
            return 1;
        }
        DWORD status = grant_path_access(runtime, sid, FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, 1);
        FreeSid(sid);
        HeapFree(GetProcessHeap(), 0, runtime);
        if (status != ERROR_SUCCESS) {
            fprintf(stderr, "runtime root ACL experiment failed: %lu\n", status);
            return 1;
        }
        printf("Granted the worker SID read/execute access to the CI runtime root.\n");
        return 0;
    }
    if (argc != 3 || strcmp(argv[1], "--parent") != 0) {
        fprintf(stderr, "usage: dll-probe.exe --parent JOB_DIRECTORY | --grant-runtime RUNTIME_ROOT\n");
        return 1;
    }
    WCHAR self[MAX_PATH];
    DWORD length = GetModuleFileNameW(NULL, self, MAX_PATH);
    WCHAR *job = utf8_to_wide(argv[2]);
    WCHAR *probe = job ? append_path(job, L"dll-probe.exe") : NULL;
    if (!length || length >= MAX_PATH || !job || !probe || !CopyFileW(self, probe, FALSE)) {
        fprintf(stderr, "probe setup failed: %lu\n", GetLastError());
        return 1;
    }
    int bytes = WideCharToMultiByte(CP_UTF8, 0, probe, -1, NULL, 0, NULL, NULL);
    char *probe_utf8 = bytes ? (char *)HeapAlloc(GetProcessHeap(), 0, bytes) : NULL;
    if (!probe_utf8 || !WideCharToMultiByte(CP_UTF8, 0, probe, -1, probe_utf8, bytes, NULL, NULL)) {
        fprintf(stderr, "probe path conversion failed: %lu\n", GetLastError());
        return 1;
    }
    void *context = NULL;
    const char *stage = NULL;
    unsigned long error = 0, exit_code = 0;
    int ok = zhtml2pdf_appcontainer_start(probe_utf8, argv[2], &context, &stage, &error);
    if (!ok) {
        fprintf(stderr, "probe AppContainer launch failed: %s (%lu)\n", stage, error);
    } else {
        int waited = zhtml2pdf_appcontainer_wait(context, 120000);
        if (waited != 1) {
            fprintf(stderr, "probe wait failed or timed out (%d)\n", waited);
            TerminateProcess(zhtml2pdf_appcontainer_process(context), 1);
            zhtml2pdf_appcontainer_wait(context, 5000);
            ok = 0;
        } else if (!zhtml2pdf_appcontainer_exit_code(context, &exit_code)) {
            fprintf(stderr, "GetExitCodeProcess failed: %lu\n", GetLastError());
            ok = 0;
        } else if (exit_code != 0) {
            fprintf(stderr, "probe exited with Windows code 0x%08lx\n", exit_code);
            ok = 0;
        }
        zhtml2pdf_appcontainer_close(context);
    }
    WCHAR *report_path = append_path(job, L"dll-probe-report.txt");
    FILE *report = report_path ? _wfopen(report_path, L"rb") : NULL;
    if (!report) {
        fprintf(stderr, "probe report unavailable: errno %d\n", errno);
        ok = 0;
    } else {
        char buffer[4096];
        size_t count;
        while ((count = fread(buffer, 1, sizeof(buffer), report)) != 0)
            fwrite(buffer, 1, count, stdout);
        if (ferror(report)) ok = 0;
        if (fclose(report) != 0) ok = 0;
    }
    if (report_path) HeapFree(GetProcessHeap(), 0, report_path);
    HeapFree(GetProcessHeap(), 0, probe_utf8);
    HeapFree(GetProcessHeap(), 0, probe);
    HeapFree(GetProcessHeap(), 0, job);
    return ok ? 0 : 1;
}
