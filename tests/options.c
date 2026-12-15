#include "zhtml2pdf.h"
#include <string.h>
#include <stdio.h>

static int render_to_path(
    const unsigned char* html, 
    size_t size,
    const zhtml2pdf_pdf_options* options, 
    const zhtml2pdf_pdf_features* features,
    const char* output
) {
    zhtml2pdf_render_policy policy;
    if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) {
        fprintf(stderr, "[FAIL] C ABI: incompatible policy ABI\n");
        return 0;
    }

    policy.worker_path = "./zig-out/bin/zhtml2pdf";
    zhtml2pdf_render_result* result = NULL;
    zhtml2pdf_status status = zhtml2pdf_render(NULL, html, size, options, features, &policy, &result);
    if (status != ZHTML2PDF_OK || result == NULL) {
        const char* message = zhtml2pdf_result_message(result);
        fprintf(stderr, "[FAIL] C ABI: render failed (%d): %s\n", (int)status, message ? message : "no result");
        zhtml2pdf_result_free(result);
        return 0;
    }

    FILE* file = fopen(output, "wb");
    if (file == NULL) {
        perror("[FAIL] C ABI: output");
        zhtml2pdf_result_free(result);
        return 0;
    }

    const unsigned char* pdf = zhtml2pdf_result_pdf(result);
    size_t length = zhtml2pdf_result_pdf_size(result);
    int ok = pdf && length > 0 && fwrite(pdf, 1, length, file) == length;
    if (fclose(file) != 0) ok = 0;
    zhtml2pdf_result_free(result);

    if (!ok) fprintf(stderr, "[FAIL] C ABI: cannot write PDF\n");

    return ok;
}

int zhtml2pdf_test_production_from_c(void) {
    zhtml2pdf_render_policy policy;
    memset(&policy, 0xa5, sizeof(policy));
    unsigned char unchanged[sizeof(policy)];
    memcpy(unchanged, &policy, sizeof(policy));

    if (zhtml2pdf_render_policy_init(&policy, 1) != ZHTML2PDF_INVALID_REQUEST ||
        memcmp(&policy, unchanged, sizeof(policy)) != 0) return 0;

    if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) return 0;

    policy.worker_path = "./zig-out/bin/zhtml2pdf";
    const unsigned char html[] = "<p>CProductionABI</p>";
    zhtml2pdf_render_result* result = NULL;
    zhtml2pdf_status status = zhtml2pdf_render(NULL, html, sizeof(html) - 1, NULL, NULL, &policy, &result);
    int ok = status == ZHTML2PDF_OK && result &&
        zhtml2pdf_result_pdf_size(result) > 5 &&
        memcmp(zhtml2pdf_result_pdf(result), "%PDF-", 5) == 0 &&
        zhtml2pdf_result_message(result) != NULL;
    zhtml2pdf_result_free(result);
    if (!ok) return 0;

    const unsigned char linked_html[] = "<link rel=\"stylesheet\" href=\"report.css\"><p>CStylesheetABI</p>";
    const unsigned char css[] = "p { color: red }";
    const zhtml2pdf_local_stylesheet sheet = { "report.css", css, sizeof(css) - 1 };
    result = NULL;
    status = zhtml2pdf_render_with_stylesheets(
        NULL, linked_html, sizeof(linked_html) - 1, &sheet, 1, NULL, NULL, &policy, &result);
    ok = status == ZHTML2PDF_OK && result &&
        zhtml2pdf_result_pdf_size(result) > 5 &&
        memcmp(zhtml2pdf_result_pdf(result), "%PDF-", 5) == 0;
    zhtml2pdf_result_free(result);
    if (!ok) return 0;

    const unsigned char resource_html[] = "<img src=\"tiny.svg\">";
    const unsigned char svg[] =
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\">"
        "<rect width=\"4\" height=\"4\" fill=\"red\"/></svg>";
    const zhtml2pdf_resource resource = {
        "tiny.svg", "image/svg+xml", svg, sizeof(svg) - 1
    };
    result = NULL;
    status = zhtml2pdf_render_with_resources(
        NULL, resource_html, sizeof(resource_html) - 1, NULL, 0,
        &resource, 1, NULL, NULL, &policy, &result);
    ok = status == ZHTML2PDF_OK && result &&
        zhtml2pdf_result_pdf_size(result) > 5 &&
        memcmp(zhtml2pdf_result_pdf(result), "%PDF-", 5) == 0;
    zhtml2pdf_result_free(result);
    return ok;
}

int zhtml2pdf_test_options_from_c(const unsigned char* html, size_t size, const char* output) {
    zhtml2pdf_pdf_options options;
    zhtml2pdf_pdf_options_init(&options);

    if (options.struct_size != sizeof(options)) return 0;

    options.paper = ZHTML2PDF_PAPER_CUSTOM;
    options.page_width_mm = 120;
    options.page_height_mm = 180;
    options.orientation = ZHTML2PDF_ORIENTATION_LANDSCAPE;
    options.margin_left_mm = 9;
    options.font_family = "DejaVu Sans";
    options.font_size_pt = 18;
    options.text_color[0] = 0.2;
    options.title = "C ABI options";
    options.author = "Document service";
    options.pdf_version = ZHTML2PDF_PDF_1_4;
    options.linearize = 1;
    options.max_input_bytes = 1024 * 1024;
    options.allow_data_images = 0;

    return render_to_path(html, size, &options, NULL, output);
}

int zhtml2pdf_test_pdf_features_from_c(const unsigned char* html, size_t size, const char* output) {
    zhtml2pdf_pdf_options options;
    zhtml2pdf_pdf_options_init(&options);
    options.pdf_version = ZHTML2PDF_PDF_2_0;

    zhtml2pdf_pdf_features features;
    zhtml2pdf_pdf_features_init(&features, sizeof(features));

    if (features.struct_size != sizeof(features) || features.abi_version != 1) return 0;
    features.object_streams = ZHTML2PDF_OBJECT_STREAMS_GENERATE;
    
    return render_to_path(html, size, &options, &features, output);
}
