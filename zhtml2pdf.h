#ifndef ZHTML2PDF_H
#define ZHTML2PDF_H

#ifdef __cplusplus
extern "C" {
#endif

void init_zhtml2pdf(void);
void deinit_zhtml2pdf(void);

void zhtml2pdf(const char* input, const char* settings_ini, const char* css_override);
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

#ifdef __cplusplus
}
#endif

#endif
