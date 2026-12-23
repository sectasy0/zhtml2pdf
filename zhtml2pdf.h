#ifndef ZHTML2PDF_H
#define ZHTML2PDF_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifdef ZHTML2PDF_ENABLE_WEBKIT
/* Only available in libraries built with -Dwebkit=true. */
void init_zhtml2pdf(void);
void deinit_zhtml2pdf(void);

/* Transitional WebKit comparison renderer. Native applications use zhtml2pdf_render(). */
void zhtml2pdf(const char* input, const char* settings_ini, const char* css_override);
#endif

typedef enum {
    ZHTML2PDF_PAPER_AUTO = 0,
    ZHTML2PDF_PAPER_A4 = 1,
    ZHTML2PDF_PAPER_A5 = 2,
    ZHTML2PDF_PAPER_LETTER = 3,
    ZHTML2PDF_PAPER_LEGAL = 4,
    ZHTML2PDF_PAPER_CUSTOM = 5
} zhtml2pdf_paper;

typedef enum {
    ZHTML2PDF_ORIENTATION_AUTO = 0,
    ZHTML2PDF_ORIENTATION_PORTRAIT = 1,
    ZHTML2PDF_ORIENTATION_LANDSCAPE = 2
} zhtml2pdf_orientation;

typedef enum {
    ZHTML2PDF_PDF_AUTO = 0,
    ZHTML2PDF_PDF_1_4 = 1,
    ZHTML2PDF_PDF_1_5 = 2,
    ZHTML2PDF_PDF_1_6 = 3,
    ZHTML2PDF_PDF_1_7 = 4,
    ZHTML2PDF_PDF_2_0 = 5
} zhtml2pdf_pdf_version;

typedef enum {
    ZHTML2PDF_COMPRESSION_PRESERVE = 0,
    ZHTML2PDF_COMPRESSION_COMPRESS = 1,
    ZHTML2PDF_COMPRESSION_UNCOMPRESSED = 2
} zhtml2pdf_compression;

/* Native PDF render options.
 * Initialize with zhtml2pdf_pdf_options_init(), not zero initialization.
 * AUTO/-1 retain CSS page settings. Explicit paper/orientation/margins override CSS.
 * Strings are borrowed UTF-8 and must remain valid until conversion returns.
 * Colors are RGBA components in [0,1]; flags must be 0 or 1. */
typedef struct {
    size_t struct_size;
    unsigned int abi_version;
    zhtml2pdf_paper paper;
    zhtml2pdf_orientation orientation;
    double page_width_mm;
    double page_height_mm;
    double margin_top_mm;
    double margin_right_mm;
    double margin_bottom_mm;
    double margin_left_mm;
    const char* font_family;
    double font_size_pt;
    double line_height;
    double text_color[4];
    double page_background[4];
    unsigned int print_backgrounds;
    unsigned int print_fixed_elements;
    const char* css_override;
    const char* title;
    const char* author;
    const char* subject;
    const char* keywords;
    const char* creator;
    const char* creation_date;
    const char* modification_date;
    unsigned int include_dates;
    zhtml2pdf_pdf_version pdf_version;
    zhtml2pdf_compression compression;
    unsigned int linearize;
    size_t max_input_bytes;
    size_t max_image_bytes;
    size_t max_total_image_bytes;
    size_t max_image_pixels;
    size_t max_total_image_pixels;
    unsigned int max_image_dimension;
    /* Retained for ABI; native worker always disables local images. */
    unsigned int allow_local_images;
    unsigned int allow_data_images;
} zhtml2pdf_pdf_options;

typedef enum {
    ZHTML2PDF_OBJECT_STREAMS_PRESERVE = 0,
    ZHTML2PDF_OBJECT_STREAMS_DISABLE = 1,
    ZHTML2PDF_OBJECT_STREAMS_GENERATE = 2
} zhtml2pdf_object_streams;

typedef enum {
    ZHTML2PDF_ENCRYPTION_NONE = 0,
    ZHTML2PDF_ENCRYPTION_AES_256 = 1
} zhtml2pdf_encryption;

typedef enum {
    ZHTML2PDF_PRINT_FULL = 0,
    ZHTML2PDF_PRINT_LOW_RESOLUTION = 1,
    ZHTML2PDF_PRINT_NONE = 2
} zhtml2pdf_printing;

typedef enum {
    ZHTML2PDF_CONFORMANCE_NONE = 0,
    ZHTML2PDF_CONFORMANCE_PDFA_2B = 1,
    ZHTML2PDF_CONFORMANCE_PDFUA_1 = 2,
    ZHTML2PDF_CONFORMANCE_PDFA_2B_PDFUA_1 = 3,
    ZHTML2PDF_CONFORMANCE_PDFX_4 = 4
} zhtml2pdf_conformance;

/* Separate from pdf_options to preserve its ABI. Initialize with the sized
 * initializer. Passwords are borrowed printable ASCII (1..127 bytes),
 * distinct and nonempty; Unicode password normalization is not implemented.
 * AES-256/R6 requires PDF 1.7 extension 8 or 2.0; AUTO selects 2.0.
 * Permissions require encryption and depend on reader enforcement.
 * PDF/A-2b and PDF/UA-1 require PDF 1.7/AUTO; PDF/X-4 requires PDF 1.6/AUTO.
 * PDF/A and PDF/X forbid encryption; PDF/X also requires include_dates=1.
 * PDF/X-4 is currently unavailable pending a printer color workflow. */
typedef struct {
    size_t struct_size;
    unsigned int abi_version;
    zhtml2pdf_object_streams object_streams;
    zhtml2pdf_encryption encryption;
    const char* user_password;
    const char* owner_password;
    unsigned int allow_copy;
    unsigned int allow_modify;
    zhtml2pdf_printing printing;
    unsigned int encrypt_metadata;
    zhtml2pdf_conformance conformance;
} zhtml2pdf_pdf_features;

void zhtml2pdf_pdf_options_init(zhtml2pdf_pdf_options* options);
void zhtml2pdf_pdf_features_init(zhtml2pdf_pdf_features* features, size_t struct_size);

typedef enum {
    ZHTML2PDF_OK = 0, 
    ZHTML2PDF_INVALID_REQUEST = 1, 
    ZHTML2PDF_BUSY = 2,
    ZHTML2PDF_TIMEOUT = 3, 
    ZHTML2PDF_CANCELLED = 4, 
    ZHTML2PDF_SANDBOX_UNAVAILABLE = 5,
    ZHTML2PDF_RESOURCE_LIMIT = 6, 
    ZHTML2PDF_UNSUPPORTED = 7,
    ZHTML2PDF_RENDER_FAILED = 8, 
    ZHTML2PDF_WORKER_FAILED = 9, 
    ZHTML2PDF_INTERNAL_ERROR = 10
} zhtml2pdf_status;

typedef struct {
    size_t struct_size;
    unsigned int abi_version;
    unsigned int timeout_ms;
    size_t max_memory_bytes;
    size_t max_output_bytes;
    size_t max_nodes;
    size_t max_depth;
    size_t max_pages;
    unsigned int strict_css;
    unsigned int strict_fonts;
    /* Must be 1; disabling isolation is rejected. */
    unsigned int require_sandbox;
    const char* worker_path;
} zhtml2pdf_render_policy;

typedef struct zhtml2pdf_render_result zhtml2pdf_render_result;
typedef struct zhtml2pdf_render_task zhtml2pdf_render_task;

/* Linux supervised API. HTML is copied into a private job directory.
 * Images must be embedded; local files are disabled. Default sandbox requires
 * Landlock/seccomp and a non-root worker; isolation cannot be disabled.
 * Failure is explicit, never an in-process or unsandboxed fallback.
 * At most four workers run per library instance; excess calls return BUSY.
 * A null worker_path starts the matching worker embedded in this library in an
 * isolated process. No external worker executable path is required.
 * A non-null override is trusted application configuration, not document input.
 * Results are independent raw PDF buffers, not the legacy shared Base64 buffer.
 * A task may be cancelled from another thread. Free it only after render returns;
 * each task supports one active call and cancellation is sticky. */
zhtml2pdf_status zhtml2pdf_render_policy_init(zhtml2pdf_render_policy* policy, size_t size);
zhtml2pdf_render_task* zhtml2pdf_task_create(void);
zhtml2pdf_status zhtml2pdf_task_cancel(zhtml2pdf_render_task* task);
zhtml2pdf_status zhtml2pdf_task_free(zhtml2pdf_render_task* task);
zhtml2pdf_status zhtml2pdf_render(
    zhtml2pdf_render_task* task, 
    const unsigned char* html, 
    size_t html_size,
    const zhtml2pdf_pdf_options* options, 
    const zhtml2pdf_pdf_features* features,
    const zhtml2pdf_render_policy* policy, 
    zhtml2pdf_render_result** output
);
/* Run the complete supervised render and PDF finalizer without retaining PDF
 * bytes. The result message is a versioned JSON preflight report. */
zhtml2pdf_status zhtml2pdf_preflight(
    zhtml2pdf_render_task* task,
    const unsigned char* html,
    size_t html_size,
    const zhtml2pdf_pdf_options* options,
    const zhtml2pdf_pdf_features* features,
    const zhtml2pdf_render_policy* policy,
    zhtml2pdf_render_result** output
);
/* Explicit in-memory local stylesheet snapshots. No caller filesystem or
 * network access is granted to the worker. Names are relative URL paths.
 * The strings and bytes are borrowed until the call returns. */
typedef struct {
    const char* name;
    const unsigned char* css;
    size_t css_size;
} zhtml2pdf_local_stylesheet;
/* Explicit in-memory binary resource snapshot. Names are canonical relative URL
 * paths and media types use token/token MIME syntax. Bytes are binary-safe. */
typedef struct {
    const char* name;
    const char* media_type;
    const unsigned char* bytes;
    size_t byte_size;
} zhtml2pdf_resource;
zhtml2pdf_status zhtml2pdf_render_with_stylesheets(
    zhtml2pdf_render_task* task,
    const unsigned char* html,
    size_t html_size,
    const zhtml2pdf_local_stylesheet* stylesheets,
    size_t stylesheet_count,
    const zhtml2pdf_pdf_options* options,
    const zhtml2pdf_pdf_features* features,
    const zhtml2pdf_render_policy* policy,
    zhtml2pdf_render_result** output
);
zhtml2pdf_status zhtml2pdf_render_with_resources(
    zhtml2pdf_render_task* task,
    const unsigned char* html,
    size_t html_size,
    const zhtml2pdf_local_stylesheet* stylesheets,
    size_t stylesheet_count,
    const zhtml2pdf_resource* resources,
    size_t resource_count,
    const zhtml2pdf_pdf_options* options,
    const zhtml2pdf_pdf_features* features,
    const zhtml2pdf_render_policy* policy,
    zhtml2pdf_render_result** output
);
zhtml2pdf_status zhtml2pdf_preflight_with_resources(
    zhtml2pdf_render_task* task,
    const unsigned char* html,
    size_t html_size,
    const zhtml2pdf_local_stylesheet* stylesheets,
    size_t stylesheet_count,
    const zhtml2pdf_resource* resources,
    size_t resource_count,
    const zhtml2pdf_pdf_options* options,
    const zhtml2pdf_pdf_features* features,
    const zhtml2pdf_render_policy* policy,
    zhtml2pdf_render_result** output
);
const unsigned char* zhtml2pdf_result_pdf(const zhtml2pdf_render_result* result);
size_t zhtml2pdf_result_pdf_size(const zhtml2pdf_render_result* result);
/* Successful renders can also report PDF finalization warnings here. */
const char* zhtml2pdf_result_message(const zhtml2pdf_render_result* result);
/* Null unless the result came from zhtml2pdf_preflight[_with_resources].
 * A successful report can contain warning-severity issues. */
const char* zhtml2pdf_preflight_json(const zhtml2pdf_render_result* result);
uint64_t zhtml2pdf_result_duration_ms(const zhtml2pdf_render_result* result);
size_t zhtml2pdf_result_peak_rss(const zhtml2pdf_render_result* result);
void zhtml2pdf_result_free(zhtml2pdf_render_result* result);
typedef struct {
    size_t active_workers;
    size_t capacity;
    uint64_t submitted;
    uint64_t completed;
    uint64_t failures;
    uint64_t timeouts;
    uint64_t rejected_busy;
} zhtml2pdf_worker_metrics;

/* Concurrent approximate snapshot; counters cover validated supervised calls. */
zhtml2pdf_status zhtml2pdf_worker_stats(zhtml2pdf_worker_metrics* output, size_t size);

#ifdef ZHTML2PDF_ENABLE_WEBKIT
void zhtml2pdf_cancel(void);
int zhtml2pdf_is_converting(void);
void zhtml2pdf_set_timeout_ms(unsigned int timeout_ms);

/* The returned buffer remains valid until the next call to
 * zhtml2pdf_base64_content_free(). Copy it before freeing. */
unsigned char* zhtml2pdf_base64_content(void);
void zhtml2pdf_base64_content_free(void);
int zhtml2pdf_base64_content_size(void);

void init_loop_zhtml2pdf(void);
void deinit_loop_zhtml2pdf(void);
#endif

#ifdef __cplusplus
}
#endif

#endif
