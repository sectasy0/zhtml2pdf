package io.github.gnudles;

import com.sun.jna.Memory;
import com.sun.jna.Pointer;
import com.sun.jna.Structure;
import com.sun.jna.ptr.PointerByReference;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

class ZHtml2PdfTest {
    static final byte[] PDF = {37, 80, 68, 70, 45, 0, (byte) 255};

    static final class FakeBackend implements ZHtml2Pdf.Backend {
        int frees, closes, status;
        boolean nullResult;
        int size = PDF.length;
        byte[] html;
        ZHtml2Pdf.NativeRenderPolicy policy;
        final Memory memory = new Memory(PDF.length);

        FakeBackend() { memory.write(0, PDF, 0, PDF.length); }
        public int zhtml2pdf_render_policy_init(ZHtml2Pdf.NativeRenderPolicy policy, ZHtml2Pdf.SizeT size) {
            policy.struct_size = size;
            policy.abi_version = 1;
            policy.timeout_ms = 60000;
            policy.require_sandbox = 1;
            return 0;
        }
        public void zhtml2pdf_pdf_options_init(ZHtml2Pdf.NativePdfOptions options) {
            options.struct_size = new ZHtml2Pdf.SizeT(options.size());
            options.abi_version = 1;
            options.page_width_mm = 210;
            options.page_height_mm = 297;
            options.text_color = new double[] { 0, 0, 0, 1 };
            options.page_background = new double[] { 1, 1, 1, 0 };
            options.print_backgrounds = options.print_fixed_elements = options.include_dates = 1;
        }
        public void zhtml2pdf_pdf_features_init(ZHtml2Pdf.NativePdfFeatures features, ZHtml2Pdf.SizeT size) {
            features.struct_size = size;
            features.abi_version = 1;
            features.allow_copy = features.allow_modify = features.encrypt_metadata = 1;
        }
        public Pointer zhtml2pdf_task_create() { return memory; }
        public int zhtml2pdf_task_free(Pointer task) { closes++; return 0; }
        public int zhtml2pdf_task_cancel(Pointer task) { status = 4; return 0; }
        public int zhtml2pdf_render(Pointer task, byte[] html, ZHtml2Pdf.SizeT size, Pointer options,
                                   Pointer features, ZHtml2Pdf.NativeRenderPolicy policy, PointerByReference result) {
            this.html = html.clone();
            this.policy = policy;
            assertEquals(html.length, size.longValue());
            result.setValue(nullResult ? null : memory);
            return status;
        }
        public int zhtml2pdf_render_with_stylesheets(Pointer task, byte[] html, ZHtml2Pdf.SizeT size,
                Pointer stylesheets, ZHtml2Pdf.SizeT count, Pointer options, Pointer features,
                ZHtml2Pdf.NativeRenderPolicy policy, PointerByReference result) {
            this.html = html.clone();
            this.policy = policy;
            var sheet = Structure.newInstance(ZHtml2Pdf.NativeStylesheet.class, stylesheets);
            sheet.read();
            assertEquals("print.css", sheet.name.getString(0, "UTF-8"));
            assertEquals("body{}", new String(sheet.css.getByteArray(0, (int) sheet.css_size.longValue()), StandardCharsets.UTF_8));
            assertEquals(1, count.longValue());
            var pdfOptions = Structure.newInstance(ZHtml2Pdf.NativePdfOptions.class, options);
            pdfOptions.read();
            assertEquals(2, pdfOptions.paper);
            assertEquals(15, pdfOptions.font_size_pt);
            assertArrayEquals(new double[] { .1, .2, .3, .4 }, pdfOptions.text_color);
            var pdfFeatures = Structure.newInstance(ZHtml2Pdf.NativePdfFeatures.class, features);
            pdfFeatures.read();
            assertEquals(1, pdfFeatures.encryption);
            result.setValue(memory);
            return status;
        }
        public int zhtml2pdf_render_with_resources(Pointer task, byte[] html, ZHtml2Pdf.SizeT size,
                Pointer stylesheets, ZHtml2Pdf.SizeT stylesheetCount, Pointer resources,
                ZHtml2Pdf.SizeT resourceCount, Pointer options, Pointer features,
                ZHtml2Pdf.NativeRenderPolicy policy, PointerByReference result) {
            this.html = html.clone();
            this.policy = policy;
            var resource = Structure.newInstance(ZHtml2Pdf.NativeResource.class, resources);
            resource.read();
            assertEquals("assets/logo.png", resource.name.getString(0, "UTF-8"));
            assertEquals("image/png", resource.media_type.getString(0, "UTF-8"));
            assertArrayEquals(new byte[] {0, 1, (byte) 255},
                    resource.bytes.getByteArray(0, (int) resource.byte_size.longValue()));
            assertEquals(1, resourceCount.longValue());
            result.setValue(memory);
            return status;
        }
        public Pointer zhtml2pdf_result_pdf(Pointer result) { return memory; }
        public ZHtml2Pdf.SizeT zhtml2pdf_result_pdf_size(Pointer result) { return new ZHtml2Pdf.SizeT(size); }
        public String zhtml2pdf_result_message(Pointer result) { return "worker diagnostic"; }
        public void zhtml2pdf_result_free(Pointer result) { frees++; memory.clear(); }
    }

    @Test
    void htmlSpanPolicyAndBinaryCopy() {
        var backend = new FakeBackend();
        try (var converter = new ZHtml2Pdf(backend, "/tmp/worker")) {
            converter.setTimeoutMs(250);
            String html = "<p>Żółć\0after NUL</p>";
            assertArrayEquals(PDF, converter.convert(html));
            assertArrayEquals(html.getBytes(StandardCharsets.UTF_8), backend.html);
            assertEquals(1, backend.frees);
            assertEquals(1, backend.policy.require_sandbox);
            assertEquals(250, backend.policy.timeout_ms);
            assertEquals("/tmp/worker", backend.policy.worker_path.getString(0, "UTF-8"));
        }
        assertEquals(1, backend.closes);
    }

    @Test
    void nativeErrorsAndInvalidResultsAreFreed() {
        var backend = new FakeBackend();
        try (var converter = new ZHtml2Pdf(backend, null)) {
            backend.status = 5;
            var error = assertThrows(ZHtml2Pdf.RenderException.class, () -> converter.convert("<p>Error</p>"));
            assertEquals(5, error.status);
            assertTrue(error.getMessage().contains("worker diagnostic"));
            assertEquals(1, backend.frees);
            backend.nullResult = true;
            error = assertThrows(ZHtml2Pdf.RenderException.class, () -> converter.convert("<p>Null</p>"));
            assertTrue(error.getMessage().contains("no diagnostic result"));
            backend.status = 0;
            assertThrows(IllegalStateException.class, () -> converter.convert("<p>Null</p>"));
            backend.nullResult = false;
            backend.size = 0;
            assertThrows(IllegalStateException.class, () -> converter.convert("<p>Empty</p>"));
            assertEquals(2, backend.frees);
        }

    }

    @Test
    void optionsFeaturesPolicyAndStylesheetSnapshotsAreMarshaled() {
        var backend = new FakeBackend();
        try (var converter = new ZHtml2Pdf(backend, null)) {
            var options = new ZHtml2Pdf.PdfOptions();
            options.paper = ZHtml2Pdf.Paper.A5;
            options.fontSizePt = 15.0;
            options.withTextColor(.1, .2, .3, .4);
            var features = new ZHtml2Pdf.PdfFeatures();
            features.encryption = ZHtml2Pdf.Encryption.AES_256;
            var policy = new ZHtml2Pdf.RenderPolicy();
            policy.maxNodes = 1234L;
            policy.strictCss = true;
            assertArrayEquals(PDF, converter.convert("<p>PDF</p>",
                    List.of(new ZHtml2Pdf.Stylesheet("print.css", "body{}")), options, features, policy));
            assertEquals(1234, backend.policy.max_nodes.longValue());
            assertEquals(1, backend.policy.strict_css);
        }

        @Test
        void resourceSnapshotsAreMarshaledAndValidated() {
            var backend = new FakeBackend();
            try (var converter = new ZHtml2Pdf(backend, null)) {
                var resource = new ZHtml2Pdf.Resource("assets/logo.png", "image/png",
                        new byte[] {0, 1, (byte) 255});
                assertArrayEquals(PDF, converter.convert("<img src='assets/logo.png'>", List.of(),
                        List.of(resource), null, null, null));
                assertThrows(IllegalArgumentException.class,
                        () -> new ZHtml2Pdf.Resource("../escape.png", "image/png", new byte[] {1}));
                assertThrows(IllegalArgumentException.class,
                        () -> new ZHtml2Pdf.Resource("asset.png", "image", new byte[] {1}));
                assertThrows(IllegalArgumentException.class,
                        () -> new ZHtml2Pdf.RenderRequest("<p/>", List.of(),
                                List.of(new ZHtml2Pdf.Resource("empty.png", "image/png", new byte[0]))));
                assertThrows(IllegalArgumentException.class,
                        () -> new ZHtml2Pdf.RenderRequest("<p/>", List.of(), List.of(resource, resource)));
            }
        }
    }

    @Test
    void closeIsIdempotentAndTimeoutIsBounded() {
        var backend = new FakeBackend();
        var converter = new ZHtml2Pdf(backend, null);
        for (int timeout : new int[]{0, -1, 3600001}) {
            assertThrows(IllegalArgumentException.class, () -> converter.setTimeoutMs(timeout));
        }
        converter.close();
        converter.close();
        assertEquals(1, backend.closes);
        assertThrows(IllegalStateException.class, () -> converter.convert("<p>Closed</p>"));
        assertThrows(IllegalStateException.class, converter::cancel);
    }

    @Test
    void nativePageCounterPdfAndStickyCancellation() throws Exception {
        assumeTrue(System.getenv("ZHTML2PDF_LIBRARY") != null, "native Linux library not configured");
        try (var converter = new ZHtml2Pdf(System.getenv("ZHTML2PDF_LIBRARY"), System.getenv("ZHTML2PDF_WORKER"))) {
            String html = Files.readString(Path.of(System.getenv("ZHTML2PDF_FIXTURE")));
            byte[] pdf = converter.convert(html);
            assertEquals("%PDF-", new String(pdf, 0, 5, StandardCharsets.US_ASCII));
            Files.write(Path.of(System.getenv("ZHTML2PDF_OUTPUT"), "java.pdf"), pdf);
            converter.cancel();
            var error = assertThrows(ZHtml2Pdf.RenderException.class, () -> converter.convert(html));
            assertEquals(4, error.status);
        }
    }
}
