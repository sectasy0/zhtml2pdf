#include <dlfcn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

int main(void)
{
    void *library = dlopen("libGL.so.1", RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        fprintf(stderr, "dlopen: %s\n", dlerror());
        return 1;
    }
    pid_t child = fork();
    if (child < 0) {
        perror("fork");
        dlclose(library);
        return 1;
    }
    if (child == 0)
        _exit(0);
    int status;
    if (waitpid(child, &status, 0) != child) {
        perror("waitpid");
        dlclose(library);
        return 1;
    }
    dlclose(library);
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        fprintf(stderr, "worker exit status: %d\n", status);
        return 1;
    }
    return 0;
}
