package io.github.gnudles;

import com.sun.jna.IntegerType;
import com.sun.jna.Library;
import com.sun.jna.Memory;
import com.sun.jna.Native;
import com.sun.jna.Pointer;
import com.sun.jna.Structure;
import com.sun.jna.ptr.PointerByReference;
import java.nio.charset.StandardCharsets;

public final class ZHtml2Pdf implements AutoCloseable {
    public static final class SizeT extends IntegerType {
        public SizeT() { this(0); }
        public SizeT(long value) { super(Native.SIZE_T_SIZE, value, true); }
    }

    @Structure.FieldOrder({
        "struct_size", "abi_version", "timeout_ms", "max_memory_bytes", "max_output_bytes",
        "max_nodes", "max_depth", "max_pages", "strict_css", "strict_fonts", "require_sandbox", "worker_path"
    })
    public static final class RenderPolicy extends Structure {
        public SizeT struct_size = new SizeT();
        public int abi_version;
        public int timeout_ms;
        public SizeT max_memory_bytes = new SizeT();
        public SizeT max_output_bytes = new SizeT();
        public SizeT max_nodes = new SizeT();
        public SizeT max_depth = new SizeT();
        public SizeT max_pages = new SizeT();
        public int strict_css;
        public int strict_fonts;
        public int require_sandbox;
        public Pointer worker_path;
    }

    public static final class RenderException extends RuntimeException {
        public final int status;
        public RenderException(int status, String message) {
            super("HTML to PDF conversion failed (status " + status + "): " + message);
            this.status = status;
        }
    }

    public interface Backend {
        int zhtml2pdf_render_policy_init(RenderPolicy policy, SizeT size);
        Pointer zhtml2pdf_task_create();
        int zhtml2pdf_task_cancel(Pointer task);
        int zhtml2pdf_task_free(Pointer task);
        int zhtml2pdf_render(Pointer task, byte[] html, SizeT size, Pointer options, Pointer features,
                            RenderPolicy policy, PointerByReference result);
        Pointer zhtml2pdf_result_pdf(Pointer result);
        SizeT zhtml2pdf_result_pdf_size(Pointer result);
        String zhtml2pdf_result_message(Pointer result);
        void zhtml2pdf_result_free(Pointer result);
    }

    private interface NativeBackend extends Library, Backend {}
    private final Backend backend;
    private final RenderPolicy policy = new RenderPolicy();
    private final Object taskLock = new Object();
    private final Memory workerPath;
    private final Pointer task;
    private boolean closed;

    public ZHtml2Pdf(String libraryName) { this(libraryName, null); }

    public ZHtml2Pdf(String libraryName, String workerPath) {
        this(Native.load(libraryName, NativeBackend.class), workerPath);
    }

    ZHtml2Pdf(Backend backend, String worker) {
        this.backend = backend;
        int status = backend.zhtml2pdf_render_policy_init(policy, new SizeT(policy.size()));
        if (status != 0) throw new RenderException(status, "incompatible render policy ABI");
        if (worker != null && worker.indexOf('\0') >= 0) {
            throw new IllegalArgumentException("worker path contains a NUL byte");
        }
        if (worker == null) {
            workerPath = null;
        } else {
            byte[] data = worker.getBytes(StandardCharsets.UTF_8);
            workerPath = new Memory(data.length + 1L);
            workerPath.write(0, data, 0, data.length);
            workerPath.setByte(data.length, (byte) 0);
        }
        policy.worker_path = workerPath;
        task = backend.zhtml2pdf_task_create();
        if (task == null) throw new IllegalStateException("could not allocate render task");
    }

    public synchronized byte[] convert(String html) {
        ensureOpen();
        byte[] data = html.getBytes(StandardCharsets.UTF_8);
        var result = new PointerByReference();
        try {
            int status = backend.zhtml2pdf_render(task, data, new SizeT(data.length), null, null, policy, result);
            Pointer pointer = result.getValue();
            if (status != 0) {
                String message = pointer == null ? null : backend.zhtml2pdf_result_message(pointer);
                throw new RenderException(status, message == null ? "no diagnostic result" : message);
            }
            if (pointer == null) throw new IllegalStateException("HTML to PDF conversion returned no result");
            long size = backend.zhtml2pdf_result_pdf_size(pointer).longValue();
            Pointer pdf = backend.zhtml2pdf_result_pdf(pointer);
            if (pdf == null || size <= 0 || size > Integer.MAX_VALUE) {
                throw new IllegalStateException("HTML to PDF conversion returned invalid PDF data");
            }
            return pdf.getByteArray(0, (int) size);
        } finally {
            if (result.getValue() != null) backend.zhtml2pdf_result_free(result.getValue());
        }
    }

    public void cancel() {
        synchronized (taskLock) {
            ensureOpen();
            int status = backend.zhtml2pdf_task_cancel(task);
            if (status != 0) throw new RenderException(status, "could not cancel render task");
        }
    }

    public synchronized void setTimeoutMs(int timeoutMs) {
        ensureOpen();
        if (timeoutMs <= 0 || timeoutMs > 3600000) {
            throw new IllegalArgumentException("timeout must be in 1..3600000");
        }
        policy.timeout_ms = timeoutMs;
    }

    @Override
    public synchronized void close() {
        synchronized (taskLock) {
            if (closed) return;
            int status = backend.zhtml2pdf_task_free(task);
            if (status != 0) throw new RenderException(status, "could not free render task");
            closed = true;
            if (workerPath != null) workerPath.close();
        }
    }

    private void ensureOpen() {
        if (closed) throw new IllegalStateException("converter is closed");
    }
}
