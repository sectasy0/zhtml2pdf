package io.github.gnudles;

import com.sun.jna.Memory;
import com.sun.jna.Pointer;
import com.sun.jna.ptr.PointerByReference;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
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
        ZHtml2Pdf.RenderPolicy policy;
        final Memory memory = new Memory(PDF.length);

        FakeBackend() { memory.write(0, PDF, 0, PDF.length); }
        public int zhtml2pdf_render_policy_init(ZHtml2Pdf.RenderPolicy policy, ZHtml2Pdf.SizeT size) {
            policy.struct_size = size;
            policy.abi_version = 1;
            policy.require_sandbox = 1;
            return 0;
        }
        public Pointer zhtml2pdf_task_create() { return memory; }
        public int zhtml2pdf_task_free(Pointer task) { closes++; return 0; }
        public int zhtml2pdf_task_cancel(Pointer task) { status = 4; return 0; }
        public int zhtml2pdf_render(Pointer task, byte[] html, ZHtml2Pdf.SizeT size, Pointer options,
                                   Pointer features, ZHtml2Pdf.RenderPolicy policy, PointerByReference result) {
            this.html = html.clone();
            this.policy = policy;
            assertEquals(html.length, size.longValue());
            result.setValue(nullResult ? null : memory);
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
