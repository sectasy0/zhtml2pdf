#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#elif defined(__APPLE__)
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#endif

#if defined(_WIN32)
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <direct.h>
#include <io.h>
#include <process.h>
#else
#include <signal.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <netinet/in.h>
#endif

#include <gdk/gdk.h>
#include <cairo-pdf.h>
#include <pango/pangocairo.h>
#include <lexbor/html/html.h>
#include <lexbor/html/serialize.h>
#include <lexbor/dom/interfaces/document.h>
#include <lexbor/dom/interfaces/character_data.h>
#include <qpdf/qpdf-c.h>
#include <librsvg/rsvg.h>
#include <stdlib.h>
#include <errno.h>
#include <fontconfig/fontconfig.h>
#include <fontconfig/fcfreetype.h>
#include <fcntl.h>

#if defined(__linux__)
#include <sys/syscall.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/landlock.h>
#ifndef LANDLOCK_ACCESS_FS_TRUNCATE
#define LANDLOCK_ACCESS_FS_TRUNCATE (1ULL << 14)
#endif
#include <linux/seccomp.h>
#include <linux/sched.h>
#include <sys/prctl.h>
#ifndef SYS_pidfd_open
#define SYS_pidfd_open 434
#endif
#ifndef SYS_pidfd_send_signal
#define SYS_pidfd_send_signal 424
#endif
#endif

#if defined(__APPLE__)
#include <sandbox.h>
static inline int *__errno_location(void) { return __error(); }
#endif

#if defined(_WIN32)
#include <stdint.h>
/* worker.c only asks this to reject privileged POSIX supervisors.  Windows
 * privilege and job-object checks are performed by zhtml2pdf_worker_isolate. */
static inline unsigned int geteuid(void) { return 1; }
#define close _close
#define SIGKILL 9
#define SIGXCPU 24
#define SIGXFSZ 25
#define __errno_location() (_errno())
#ifndef SYS_pidfd_open
#define SYS_pidfd_open 0
#endif
#ifndef SYS_pidfd_send_signal
#define SYS_pidfd_send_signal 0
#endif
#endif

#if defined(__APPLE__)
#ifndef SYS_pidfd_open
#define SYS_pidfd_open 0
#endif
#ifndef SYS_pidfd_send_signal
#define SYS_pidfd_send_signal 0
#endif
#endif

#if defined(_WIN32)
#ifndef ENOSYS
#define ENOSYS 88
#endif
/* Maestro's Linux pidfd supervision is deliberately unavailable elsewhere.
 * Keeping the ABI here makes all public renderer paths compile; callers get an
 * explicit ProcessSupervisionUnavailable error rather than a fake pid handle. */
static inline long syscall(long number, ...) {
    (void)number;
    errno = ENOSYS;
    return -1;
}
#endif

#if defined(_WIN32)
int zhtml2pdf_appcontainer_start(
    const char *executable_path,
    const char *directory_path,
    void **context_out,
    const char **failure_stage,
    unsigned long *failure_code);
void *zhtml2pdf_appcontainer_process(void *context);
int zhtml2pdf_appcontainer_wait(void *context, unsigned long timeout_ms);
int zhtml2pdf_appcontainer_exit_code(void *context, unsigned long *code_out);
unsigned long long zhtml2pdf_appcontainer_peak_rss(void *context);
unsigned long zhtml2pdf_appcontainer_pid(void *context);
void zhtml2pdf_appcontainer_close(void *context);
#endif

/* PangoGlyphInfo's bitfields are opaque to Zig's C importer. */
typedef struct {
    PangoGlyph glyph;
    PangoGlyphGeometry geometry;
    guint attributes;
} zhtml2pdf_pango_glyph_info;
_Static_assert(sizeof(zhtml2pdf_pango_glyph_info) == sizeof(PangoGlyphInfo), "Pango glyph ABI");
_Static_assert(offsetof(zhtml2pdf_pango_glyph_info, geometry) == offsetof(PangoGlyphInfo, geometry), "Pango geometry ABI");

#if !defined(__linux__) && defined(ZHTML2PDF_COMPAT_IMPLEMENTATION)
#include <string.h>
/*
 * libfontconfig accepts a regular file descriptor path as well as an anonymous
 * Linux memfd.  Render paths using embedded fonts must be made portable by the
 * caller; this compatibility implementation primarily preserves the symbol and
 * build ABI for the platforms which have no memfd_create.
 */
int memfd_create(const char *name, unsigned int flags) {
    (void)name;
#if defined(_WIN32)
    char path[L_tmpnam_s];
    if (tmpnam_s(path, sizeof(path)) != 0) {
        errno = EIO;
        return -1;
    }
    int fd = _open(path, _O_CREAT | _O_RDWR | _O_TEMPORARY | _O_BINARY, _S_IREAD | _S_IWRITE);
#else
    char path[] = "/tmp/zhtml2pdf-font-XXXXXX";
    int fd = mkstemp(path);
    if (fd >= 0) unlink(path);
#endif
    if (fd < 0) return -1;
#if !defined(_WIN32)
    if ((flags & 1) != 0 && fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) {
        int saved = errno;
        close(fd);
        errno = saved;
        return -1;
    }
#else
    (void)flags;
#endif
    return fd;
}
#endif
