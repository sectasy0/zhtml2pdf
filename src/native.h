#define _GNU_SOURCE
#include <gdk/gdk.h>
#include <cairo-pdf.h>
#include <pango/pangocairo.h>
#include <libxml/HTMLparser.h>
#include <libxml/tree.h>
#include <qpdf/qpdf-c.h>
#include <librsvg/rsvg.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <errno.h>
#include <fontconfig/fontconfig.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/landlock.h>
#ifndef LANDLOCK_ACCESS_FS_TRUNCATE
#define LANDLOCK_ACCESS_FS_TRUNCATE (1ULL << 14)
#endif
#include <linux/seccomp.h>
#include <linux/sched.h>
#include <sys/prctl.h>
#include <sys/resource.h>

/* PangoGlyphInfo's bitfields are opaque to Zig's C importer. */
typedef struct {
    PangoGlyph glyph;
    PangoGlyphGeometry geometry;
    guint attributes;
} zhtml2pdf_pango_glyph_info;
_Static_assert(sizeof(zhtml2pdf_pango_glyph_info) == sizeof(PangoGlyphInfo), "Pango glyph ABI");
_Static_assert(offsetof(zhtml2pdf_pango_glyph_info, geometry) == offsetof(PangoGlyphInfo, geometry), "Pango geometry ABI");
