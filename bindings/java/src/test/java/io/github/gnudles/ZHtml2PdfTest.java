package io.github.gnudles;

import com.sun.jna.Memory;
import com.sun.jna.Pointer;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;

class ZHtml2PdfTest {
    static final class FakeBackend implements ZHtml2Pdf.Backend {
        int frees;
        int deinits;
        final Memory memory = new Memory(5);

        FakeBackend() { memory.setString(0, "UERG"); }
        public void init_zhtml2pdf() {}
        public void deinit_zhtml2pdf() { deinits++; }
        public void zhtml2pdf(String input, String settings, String css) {}
        public Pointer zhtml2pdf_base64_content() { return memory; }
        public int zhtml2pdf_base64_content_size() { return 4; }
        public void zhtml2pdf_base64_content_free() { frees++; }
        public void zhtml2pdf_cancel() {}
        public void zhtml2pdf_set_timeout_ms(int timeoutMs) {}
    }

    @Test
    void convertsAndFreesOutput() {
        var backend = new FakeBackend();
        try (var converter = new ZHtml2Pdf(backend)) {
            assertEquals("UERG", converter.convert("file:///input.html", null, null));
            assertEquals(1, backend.frees);
        }
        assertEquals(1, backend.deinits);
    }
}
