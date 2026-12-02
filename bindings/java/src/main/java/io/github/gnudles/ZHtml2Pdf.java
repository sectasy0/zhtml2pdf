package io.github.gnudles;

import com.sun.jna.Library;
import com.sun.jna.Native;
import com.sun.jna.Pointer;
import java.nio.charset.StandardCharsets;

public final class ZHtml2Pdf implements AutoCloseable {
    public interface Backend {
        void init_zhtml2pdf();
        void deinit_zhtml2pdf();
        void zhtml2pdf(String input, String settings, String css);
        Pointer zhtml2pdf_base64_content();
        int zhtml2pdf_base64_content_size();
        void zhtml2pdf_base64_content_free();
        void zhtml2pdf_cancel();
        void zhtml2pdf_set_timeout_ms(int timeoutMs);
    }

    private interface NativeBackend extends Library, Backend {}
    private final Backend backend;
    private boolean closed;

    public ZHtml2Pdf(String libraryName) {
        this(Native.load(libraryName, NativeBackend.class));
    }

    ZHtml2Pdf(Backend backend) {
        this.backend = backend;
        backend.init_zhtml2pdf();
    }

    public synchronized String convert(String input, String settings, String css) {
        if (closed) throw new IllegalStateException("converter is closed");
        backend.zhtml2pdf(input, settings, css);
        int size = backend.zhtml2pdf_base64_content_size();
        if (size <= 0) throw new IllegalStateException("HTML to PDF conversion failed");
        try {
            Pointer content = backend.zhtml2pdf_base64_content();
            if (content == null) throw new IllegalStateException("HTML to PDF conversion returned no data");
            return new String(content.getByteArray(0, size), StandardCharsets.UTF_8);
        } finally {
            backend.zhtml2pdf_base64_content_free();
        }

        public void cancel() {
            backend.zhtml2pdf_cancel();
        }

        public void setTimeoutMs(int timeoutMs) {
            if (timeoutMs <= 0) throw new IllegalArgumentException("timeout must be positive");
            backend.zhtml2pdf_set_timeout_ms(timeoutMs);
        }
    }

    @Override
    public synchronized void close() {
        if (closed) return;
        closed = true;
        backend.deinit_zhtml2pdf();
    }
}
