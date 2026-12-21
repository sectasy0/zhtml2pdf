package io.github.gnudles;

import com.sun.jna.IntegerType;
import com.sun.jna.Library;
import com.sun.jna.Memory;
import com.sun.jna.Native;
import com.sun.jna.Pointer;
import com.sun.jna.Structure;
import com.sun.jna.ptr.PointerByReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;

public final class ZHtml2Pdf implements AutoCloseable {
    public enum Paper { AUTO, A4, A5, LETTER, LEGAL, CUSTOM }
    public enum Orientation { AUTO, PORTRAIT, LANDSCAPE }
    public enum PdfVersion { AUTO, V1_4, V1_5, V1_6, V1_7, V2_0 }
    public enum Compression { PRESERVE, COMPRESS, UNCOMPRESSED }
    public enum ObjectStreams { PRESERVE, DISABLE, GENERATE }
    public enum Encryption { NONE, AES_256 }
    public enum Printing { FULL, LOW_RESOLUTION, NONE }
    public enum Conformance { NONE, PDFA_2B, PDFUA_1, PDFA_2B_PDFUA_1, PDFX_4 }

    public static String defaultLibraryName() {
        String os = System.getProperty("os.name").toLowerCase(java.util.Locale.ROOT);
        if (os.contains("win")) return "zhtml2pdf.dll";
        if (os.contains("mac")) return "libzhtml2pdf.dylib";
        return "libzhtml2pdf.so";
    }

    public static String defaultWorkerName() {
        return System.getProperty("os.name").toLowerCase(java.util.Locale.ROOT).contains("win")
            ? "zhtml2pdf.exe" : "zhtml2pdf";
    }

    public static final class PdfOptions {
        public Paper paper;
        public Orientation orientation;
        public Double pageWidthMm, pageHeightMm;
        public Double marginTopMm, marginRightMm, marginBottomMm, marginLeftMm;
        public String fontFamily;
        public Double fontSizePt, lineHeight;
        public double[] textColor, pageBackground;
        public Boolean printBackgrounds, printFixedElements;
        public String cssOverride, title, author, subject, keywords, creator, creationDate, modificationDate;
        public Boolean includeDates;
        public PdfVersion pdfVersion;
        public Compression compression;
        public Boolean linearize;
        public Long maxInputBytes, maxImageBytes, maxTotalImageBytes, maxImagePixels, maxTotalImagePixels;
        public Integer maxImageDimension;
        public Boolean allowLocalImages, allowDataImages;

        public PdfOptions withTextColor(double red, double green, double blue, double alpha) {
            textColor = new double[] { red, green, blue, alpha };
            return this;
        }
        public PdfOptions withPageBackground(double red, double green, double blue, double alpha) {
            pageBackground = new double[] { red, green, blue, alpha };
            return this;
        }
    }

    public static final class PdfFeatures {
        public ObjectStreams objectStreams;
        public Encryption encryption;
        public String userPassword, ownerPassword;
        public Boolean allowCopy, allowModify;
        public Printing printing;
        public Boolean encryptMetadata;
        public Conformance conformance;
    }

    public static final class RenderPolicy {
        public Integer timeoutMs;
        public Long maxMemoryBytes, maxOutputBytes, maxNodes, maxDepth, maxPages;
        public Boolean strictCss, strictFonts, requireSandbox;
        public String workerPath;
    }

    public static final class Stylesheet {
        private final String name;
        private final byte[] css;
        public Stylesheet(String name, String css) {
            this(name, Objects.requireNonNull(css, "css").getBytes(StandardCharsets.UTF_8));
        }
        public Stylesheet(String name, byte[] css) {
            this.name = canonicalName(name, "stylesheet name");
            this.css = Objects.requireNonNull(css, "css").clone();
            for (byte value : this.css)
                if (value == 0) throw new IllegalArgumentException("stylesheet contains a NUL byte");
        }
        public String name() { return name; }
        public byte[] css() { return css.clone(); }
    }

    public static final class Resource {
        private final String name;
        private final String mediaType;
        private final byte[] bytes;
        public Resource(String name, String mediaType, byte[] bytes) {
            this.name = canonicalName(name, "resource name");
            this.mediaType = ZHtml2Pdf.mediaType(mediaType);
            this.bytes = Objects.requireNonNull(bytes, "bytes").clone();
        }
        public String name() { return name; }
        public String mediaType() { return mediaType; }
        public byte[] bytes() { return bytes.clone(); }
    }

    public static final class RenderRequest {
        private final String html;
        private final List<Stylesheet> stylesheets;
        private final List<Resource> resources;
        public PdfOptions options;
        public PdfFeatures features;
        public RenderPolicy policy;

        public RenderRequest(String html) { this(html, List.of(), List.of()); }
        public RenderRequest(String html, List<Stylesheet> stylesheets) {
            this(html, stylesheets, List.of());
        }
        public RenderRequest(String html, List<Stylesheet> stylesheets, List<Resource> resources) {
            this.html = Objects.requireNonNull(html, "html");
            this.stylesheets = List.copyOf(Objects.requireNonNull(stylesheets, "stylesheets"));
            this.resources = List.copyOf(Objects.requireNonNull(resources, "resources"));
            validateSnapshots(this.stylesheets, this.resources);
        }
        public String html() { return html; }
        public List<Stylesheet> stylesheets() { return stylesheets; }
        public List<Resource> resources() { return resources; }
    }

    public static final class SizeT extends IntegerType {
        public SizeT() { this(0); }
        public SizeT(long value) { super(Native.SIZE_T_SIZE, value, true); }
    }

    @Structure.FieldOrder({
        "struct_size", "abi_version", "paper", "orientation", "page_width_mm", "page_height_mm",
        "margin_top_mm", "margin_right_mm", "margin_bottom_mm", "margin_left_mm", "font_family",
        "font_size_pt", "line_height", "text_color", "page_background", "print_backgrounds",
        "print_fixed_elements", "css_override", "title", "author", "subject", "keywords", "creator",
        "creation_date", "modification_date", "include_dates", "pdf_version", "compression",
        "linearize", "max_input_bytes", "max_image_bytes", "max_total_image_bytes", "max_image_pixels",
        "max_total_image_pixels", "max_image_dimension", "allow_local_images", "allow_data_images"
    })
    public static final class NativePdfOptions extends Structure {
        public SizeT struct_size = new SizeT();
        public int abi_version, paper, orientation;
        public double page_width_mm, page_height_mm, margin_top_mm, margin_right_mm, margin_bottom_mm, margin_left_mm;
        public Pointer font_family;
        public double font_size_pt, line_height;
        public double[] text_color = new double[4], page_background = new double[4];
        public int print_backgrounds, print_fixed_elements;
        public Pointer css_override, title, author, subject, keywords, creator, creation_date, modification_date;
        public int include_dates, pdf_version, compression, linearize;
        public SizeT max_input_bytes = new SizeT(), max_image_bytes = new SizeT(), max_total_image_bytes = new SizeT();
        public SizeT max_image_pixels = new SizeT(), max_total_image_pixels = new SizeT();
        public int max_image_dimension, allow_local_images, allow_data_images;
    }

    @Structure.FieldOrder({
        "struct_size", "abi_version", "object_streams", "encryption", "user_password", "owner_password",
        "allow_copy", "allow_modify", "printing", "encrypt_metadata", "conformance"
    })
    public static final class NativePdfFeatures extends Structure {
        public SizeT struct_size = new SizeT();
        public int abi_version, object_streams, encryption;
        public Pointer user_password, owner_password;
        public int allow_copy, allow_modify, printing, encrypt_metadata, conformance;
    }

    @Structure.FieldOrder({ "struct_size", "abi_version", "timeout_ms", "max_memory_bytes", "max_output_bytes",
        "max_nodes", "max_depth", "max_pages", "strict_css", "strict_fonts", "require_sandbox", "worker_path" })
    public static final class NativeRenderPolicy extends Structure {
        public SizeT struct_size = new SizeT();
        public int abi_version, timeout_ms;
        public SizeT max_memory_bytes = new SizeT(), max_output_bytes = new SizeT(), max_nodes = new SizeT();
        public SizeT max_depth = new SizeT(), max_pages = new SizeT();
        public int strict_css, strict_fonts, require_sandbox;
        public Pointer worker_path;
    }

    @Structure.FieldOrder({ "name", "css", "css_size" })
    public static final class NativeStylesheet extends Structure {
        public Pointer name, css;
        public SizeT css_size = new SizeT();
    }

    @Structure.FieldOrder({ "name", "media_type", "bytes", "byte_size" })
    public static final class NativeResource extends Structure {
        public Pointer name, media_type, bytes;
        public SizeT byte_size = new SizeT();
    }

    public static final class RenderException extends RuntimeException {
        public final int status;
        public RenderException(int status, String message) {
            super("HTML to PDF conversion failed (status " + status + "): " + message);
            this.status = status;
        }
    }

    public interface Backend {
        int zhtml2pdf_render_policy_init(NativeRenderPolicy policy, SizeT size);
        void zhtml2pdf_pdf_options_init(NativePdfOptions options);
        void zhtml2pdf_pdf_features_init(NativePdfFeatures features, SizeT size);
        Pointer zhtml2pdf_task_create();
        int zhtml2pdf_task_cancel(Pointer task);
        int zhtml2pdf_task_free(Pointer task);
        int zhtml2pdf_render(Pointer task, byte[] html, SizeT size, Pointer options, Pointer features,
                             NativeRenderPolicy policy, PointerByReference result);
        int zhtml2pdf_render_with_stylesheets(Pointer task, byte[] html, SizeT htmlSize, Pointer stylesheets,
                                               SizeT stylesheetCount, Pointer options, Pointer features,
                                               NativeRenderPolicy policy, PointerByReference result);
        int zhtml2pdf_render_with_resources(Pointer task, byte[] html, SizeT htmlSize,
                Pointer stylesheets, SizeT stylesheetCount, Pointer resources, SizeT resourceCount,
                Pointer options, Pointer features, NativeRenderPolicy policy, PointerByReference result);
        default int zhtml2pdf_preflight(Pointer task, byte[] html, SizeT size, Pointer options, Pointer features,
                                        NativeRenderPolicy policy, PointerByReference result) {
            throw new UnsupportedOperationException("backend does not support preflight");
        }
        default int zhtml2pdf_preflight_with_resources(Pointer task, byte[] html, SizeT htmlSize,
                Pointer stylesheets, SizeT stylesheetCount, Pointer resources, SizeT resourceCount,
                Pointer options, Pointer features, NativeRenderPolicy policy, PointerByReference result) {
            throw new UnsupportedOperationException("backend does not support preflight");
        }
        Pointer zhtml2pdf_result_pdf(Pointer result);
        SizeT zhtml2pdf_result_pdf_size(Pointer result);
        String zhtml2pdf_result_message(Pointer result);
        default String zhtml2pdf_preflight_json(Pointer result) { return null; }
        void zhtml2pdf_result_free(Pointer result);
    }

    private interface NativeBackend extends Library, Backend {}
    private final Backend backend;
    private final Object taskLock = new Object();
    private final Memory configuredWorkerPath;
    private final Pointer configuredWorkerPointer;
    private final Pointer task;
    private NativeRenderPolicy basePolicy = new NativeRenderPolicy();
    private boolean closed;

    public ZHtml2Pdf() { this(defaultLibraryName(), null); }
    public ZHtml2Pdf(String libraryName) { this(libraryName, null); }
    public ZHtml2Pdf(String libraryName, String workerPath) {
        this(Native.load(libraryName == null ? defaultLibraryName() : libraryName,
                         NativeBackend.class),
             workerPath);
    }
    ZHtml2Pdf(Backend backend, String worker) {
        this.backend = Objects.requireNonNull(backend, "backend");
        check(backend.zhtml2pdf_render_policy_init(basePolicy, new SizeT(basePolicy.size())),
              "incompatible render policy ABI");
        configuredWorkerPath = worker == null ? null : utf8(worker, "worker path");
        configuredWorkerPointer = configuredWorkerPath;
        basePolicy.worker_path = configuredWorkerPointer;
        task = backend.zhtml2pdf_task_create();
        if (task == null) throw new IllegalStateException("could not allocate render task");
    }

    public byte[] convert(String html) { return convert(new RenderRequest(html)); }
    public byte[] convert(String html, List<Stylesheet> stylesheets) {
        return convert(new RenderRequest(html, stylesheets));
    }
    public byte[] convert(String html, PdfOptions options, PdfFeatures features, RenderPolicy policy) {
        var request = new RenderRequest(html);
        request.options = options;
        request.features = features;
        request.policy = policy;
        return convert(request);
    }
    public byte[] convert(String html, List<Stylesheet> stylesheets, PdfOptions options,
                          PdfFeatures features, RenderPolicy policy) {
        var request = new RenderRequest(html, stylesheets);
        request.options = options;
        request.features = features;
        request.policy = policy;
        return convert(request);
    }
    public byte[] convert(String html, List<Stylesheet> stylesheets, List<Resource> resources,
                          PdfOptions options, PdfFeatures features, RenderPolicy policy) {
        var request = new RenderRequest(html, stylesheets, resources);
        request.options = options;
        request.features = features;
        request.policy = policy;
        return convert(request);
    }
    public byte[] convert(RenderRequest request) { return execute(request, false); }
    public String preflight(RenderRequest request) { return executePreflight(request); }

    private String executePreflight(RenderRequest request) {
        Object value = executeInternal(request, true);
        return (String) value;
    }

    private byte[] execute(RenderRequest request, boolean preflight) {
        Object value = executeInternal(request, preflight);
        return (byte[]) value;
    }

    private synchronized Object executeInternal(RenderRequest request, boolean preflight) {
        ensureOpen();
        Objects.requireNonNull(request, "request");
        validateImageBudgets(request.resources(), request.options);
        byte[] html = request.html().getBytes(StandardCharsets.UTF_8);
        var buffers = new ArrayList<Memory>();
        NativePdfOptions nativeOptions = request.options == null ? null : makeOptions(request.options, buffers);
        NativePdfFeatures nativeFeatures = request.features == null ? null : makeFeatures(request.features, buffers);
        NativeRenderPolicy policy = makePolicy(request.policy, buffers);
        NativeStylesheet[] sheets = makeStylesheets(request.stylesheets(), buffers);
        NativeResource[] resources = makeResources(request.resources(), buffers);
        var result = new PointerByReference();
        try {
            int status;
            if (preflight && (resources != null || sheets != null)) {
                if (resources != null) resources[0].write();
                status = backend.zhtml2pdf_preflight_with_resources(task, html, new SizeT(html.length),
                        sheets == null ? null : sheets[0].getPointer(),
                        new SizeT(sheets == null ? 0 : sheets.length),
                        resources == null ? null : resources[0].getPointer(),
                        new SizeT(resources == null ? 0 : resources.length),
                        pointer(nativeOptions), pointer(nativeFeatures), policy, result);
            } else if (resources != null) {
                resources[0].write();
                status = backend.zhtml2pdf_render_with_resources(task, html, new SizeT(html.length),
                        sheets == null ? null : sheets[0].getPointer(),
                        new SizeT(sheets == null ? 0 : sheets.length), resources[0].getPointer(),
                        new SizeT(resources.length), pointer(nativeOptions), pointer(nativeFeatures),
                        policy, result);
            } else if (preflight) {
                status = backend.zhtml2pdf_preflight(task, html, new SizeT(html.length),
                        pointer(nativeOptions), pointer(nativeFeatures), policy, result);
            } else if (sheets == null) {
                status = backend.zhtml2pdf_render(task, html, new SizeT(html.length),
                        pointer(nativeOptions), pointer(nativeFeatures), policy, result);
            } else {
                sheets[0].write();
                status = backend.zhtml2pdf_render_with_stylesheets(task, html, new SizeT(html.length),
                        sheets[0].getPointer(), new SizeT(sheets.length), pointer(nativeOptions),
                        pointer(nativeFeatures), policy, result);
            }
            Pointer value = result.getValue();
            if (status != 0 && !preflight) {
                String message = value == null ? null : backend.zhtml2pdf_result_message(value);
                throw new RenderException(status, message == null ? "no diagnostic result" : message);
            }
            if (value == null) throw new IllegalStateException("HTML to PDF conversion returned no result");
            if (preflight) {
                String report = backend.zhtml2pdf_preflight_json(value);
                if (report == null) throw new IllegalStateException("preflight returned no JSON report");
                return report;
            }
            long size = backend.zhtml2pdf_result_pdf_size(value).longValue();
            Pointer pdf = backend.zhtml2pdf_result_pdf(value);
            if (pdf == null || size <= 0 || size > Integer.MAX_VALUE)
                throw new IllegalStateException("HTML to PDF conversion returned invalid PDF data");
            return pdf.getByteArray(0, (int) size);
        } finally {
            if (result.getValue() != null) backend.zhtml2pdf_result_free(result.getValue());
        }
    }

    private NativePdfOptions makeOptions(PdfOptions value, List<Memory> buffers) {
        var result = new NativePdfOptions();
        backend.zhtml2pdf_pdf_options_init(result);
        if (result.struct_size.longValue() != result.size() || result.abi_version != 1)
            throw new IllegalStateException("incompatible PDF options ABI");
        if (value.paper != null) result.paper = value.paper.ordinal();
        if (value.orientation != null) result.orientation = value.orientation.ordinal();
        if (value.pageWidthMm != null) result.page_width_mm = value.pageWidthMm;
        if (value.pageHeightMm != null) result.page_height_mm = value.pageHeightMm;
        if (value.marginTopMm != null) result.margin_top_mm = value.marginTopMm;
        if (value.marginRightMm != null) result.margin_right_mm = value.marginRightMm;
        if (value.marginBottomMm != null) result.margin_bottom_mm = value.marginBottomMm;
        if (value.marginLeftMm != null) result.margin_left_mm = value.marginLeftMm;
        result.font_family = string(value.fontFamily, "font family", buffers);
        if (value.fontSizePt != null) result.font_size_pt = value.fontSizePt;
        if (value.lineHeight != null) result.line_height = value.lineHeight;
        color(value.textColor, result.text_color, "text color");
        color(value.pageBackground, result.page_background, "page background");
        if (value.printBackgrounds != null) result.print_backgrounds = flag(value.printBackgrounds);
        if (value.printFixedElements != null) result.print_fixed_elements = flag(value.printFixedElements);
        result.css_override = string(value.cssOverride, "CSS override", buffers);
        result.title = string(value.title, "title", buffers);
        result.author = string(value.author, "author", buffers);
        result.subject = string(value.subject, "subject", buffers);
        result.keywords = string(value.keywords, "keywords", buffers);
        result.creator = string(value.creator, "creator", buffers);
        result.creation_date = string(value.creationDate, "creation date", buffers);
        result.modification_date = string(value.modificationDate, "modification date", buffers);
        if (value.includeDates != null) result.include_dates = flag(value.includeDates);
        if (value.pdfVersion != null) result.pdf_version = value.pdfVersion.ordinal();
        if (value.compression != null) result.compression = value.compression.ordinal();
        if (value.linearize != null) result.linearize = flag(value.linearize);
        if (value.maxInputBytes != null) result.max_input_bytes = new SizeT(value.maxInputBytes);
        if (value.maxImageBytes != null) result.max_image_bytes = new SizeT(value.maxImageBytes);
        if (value.maxTotalImageBytes != null) result.max_total_image_bytes = new SizeT(value.maxTotalImageBytes);
        if (value.maxImagePixels != null) result.max_image_pixels = new SizeT(value.maxImagePixels);
        if (value.maxTotalImagePixels != null) result.max_total_image_pixels = new SizeT(value.maxTotalImagePixels);
        if (value.maxImageDimension != null) result.max_image_dimension = value.maxImageDimension;
        if (value.allowLocalImages != null) result.allow_local_images = flag(value.allowLocalImages);
        if (value.allowDataImages != null) result.allow_data_images = flag(value.allowDataImages);
        result.write();
        return result;
    }

    private NativePdfFeatures makeFeatures(PdfFeatures value, List<Memory> buffers) {
        var result = new NativePdfFeatures();
        backend.zhtml2pdf_pdf_features_init(result, new SizeT(result.size()));
        if (result.struct_size.longValue() != result.size() || result.abi_version != 1)
            throw new IllegalStateException("incompatible PDF features ABI");
        if (value.objectStreams != null) result.object_streams = value.objectStreams.ordinal();
        if (value.encryption != null) result.encryption = value.encryption.ordinal();
        result.user_password = string(value.userPassword, "user password", buffers);
        result.owner_password = string(value.ownerPassword, "owner password", buffers);
        if (value.allowCopy != null) result.allow_copy = flag(value.allowCopy);
        if (value.allowModify != null) result.allow_modify = flag(value.allowModify);
        if (value.printing != null) result.printing = value.printing.ordinal();
        if (value.encryptMetadata != null) result.encrypt_metadata = flag(value.encryptMetadata);
        if (value.conformance != null) result.conformance = value.conformance.ordinal();
        result.write();
        return result;
    }

    private NativeRenderPolicy makePolicy(RenderPolicy value, List<Memory> buffers) {
        var result = new NativeRenderPolicy();
        check(backend.zhtml2pdf_render_policy_init(result, new SizeT(result.size())),
              "incompatible render policy ABI");
        copyPolicy(basePolicy, result);
        if (value != null) {
            if (value.timeoutMs != null) result.timeout_ms = value.timeoutMs;
            if (value.maxMemoryBytes != null) result.max_memory_bytes = new SizeT(value.maxMemoryBytes);
            if (value.maxOutputBytes != null) result.max_output_bytes = new SizeT(value.maxOutputBytes);
            if (value.maxNodes != null) result.max_nodes = new SizeT(value.maxNodes);
            if (value.maxDepth != null) result.max_depth = new SizeT(value.maxDepth);
            if (value.maxPages != null) result.max_pages = new SizeT(value.maxPages);
            if (value.strictCss != null) result.strict_css = flag(value.strictCss);
            if (value.strictFonts != null) result.strict_fonts = flag(value.strictFonts);
            if (value.requireSandbox != null) result.require_sandbox = flag(value.requireSandbox);
            if (value.workerPath != null) result.worker_path = string(value.workerPath, "worker path", buffers);
        }
        result.write();
        return result;
    }

    private static NativeStylesheet[] makeStylesheets(List<Stylesheet> values, List<Memory> buffers) {
        if (values == null || values.isEmpty()) return null;
        if (values.size() > 256) throw new IllegalArgumentException("at most 256 stylesheets are supported");
        var first = new NativeStylesheet();
        NativeStylesheet[] array = (NativeStylesheet[]) first.toArray(values.size());
        for (int i = 0; i < array.length; i++) {
            byte[] name = values.get(i).name().getBytes(StandardCharsets.UTF_8);
            Memory nameMemory = terminated(name);
            buffers.add(nameMemory);
            byte[] css = values.get(i).css();
            Memory cssMemory = new Memory(Math.max(1, css.length));
            cssMemory.write(0, css, 0, css.length);
            buffers.add(cssMemory);
            array[i].name = nameMemory;
            array[i].css = cssMemory;
            array[i].css_size = new SizeT(css.length);
            array[i].write();
        }
        return array;
    }

    private static NativeResource[] makeResources(List<Resource> values, List<Memory> buffers) {
        if (values == null || values.isEmpty()) return null;
        var first = new NativeResource();
        NativeResource[] array = (NativeResource[]) first.toArray(values.size());
        for (int i = 0; i < array.length; i++) {
            Resource value = values.get(i);
            Memory name = terminated(value.name().getBytes(StandardCharsets.UTF_8));
            Memory mime = terminated(value.mediaType().getBytes(StandardCharsets.UTF_8));
            byte[] bytes = value.bytes();
            Memory data = new Memory(Math.max(1, bytes.length));
            data.write(0, bytes, 0, bytes.length);
            buffers.add(name);
            buffers.add(mime);
            buffers.add(data);
            array[i].name = name;
            array[i].media_type = mime;
            array[i].bytes = data;
            array[i].byte_size = new SizeT(bytes.length);
            array[i].write();
        }
        return array;
    }

    private static Pointer pointer(Structure value) { return value == null ? null : value.getPointer(); }
    private static int flag(boolean value) { return value ? 1 : 0; }
    private static void color(double[] value, double[] target, String name) {
        if (value == null) return;
        if (value.length != 4) throw new IllegalArgumentException(name + " must contain RGBA values");
        System.arraycopy(value, 0, target, 0, 4);
    }
    private static Pointer string(String value, String name, List<Memory> buffers) {
        if (value == null) return null;
        Memory memory = utf8(value, name);
        buffers.add(memory);
        return memory;
    }
    private static Memory utf8(String value, String name) {
        byte[] bytes = noNul(value, name).getBytes(StandardCharsets.UTF_8);
        return terminated(bytes);
    }
    private static String noNul(String value, String name) {
        Objects.requireNonNull(value, name);
        if (value.indexOf('\0') >= 0) throw new IllegalArgumentException(name + " contains a NUL byte");
        return value;
    }
    private static String canonicalName(String value, String name) {
        noNul(value, name);
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        if (bytes.length == 0 || bytes.length > 4096 || value.startsWith("/") ||
            value.startsWith("//") || value.indexOf(':') >= 0 || value.indexOf('\\') >= 0 ||
            value.indexOf('?') >= 0 || value.indexOf('#') >= 0)
            throw new IllegalArgumentException(name + " is not a canonical relative URL path");
        for (String part : value.split("/", -1))
            if (part.isEmpty() || part.equals(".") || part.equals(".."))
                throw new IllegalArgumentException(name + " is not a canonical relative URL path");
        return value;
    }
    private static String mediaType(String value) {
        noNul(value, "media type");
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        int slash = value.indexOf('/');
        if (bytes.length == 0 || bytes.length > 1024 || slash <= 0 ||
            slash == value.length() - 1 || value.indexOf('/', slash + 1) >= 0)
            throw new IllegalArgumentException("invalid resource media type");
        if (!mimeToken(value.substring(0, slash)) || !mimeToken(value.substring(slash + 1)))
            throw new IllegalArgumentException("invalid resource media type");
        return value;
    }
    private static boolean mimeToken(String value) {
        if (value.isEmpty()) return false;
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            if (!(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' ||
                  "!#$%&'*+-.^_`|~".indexOf(c) >= 0)) return false;
        }
        return true;
    }
    private static void validateSnapshots(List<Stylesheet> stylesheets, List<Resource> resources) {
        if (stylesheets.size() > 256 || resources.size() > 256)
            throw new IllegalArgumentException("at most 256 stylesheets and resources are supported");
        var styleNames = new HashSet<String>();
        long styleBytes = 0;
        for (var stylesheet : stylesheets) {
            if (!styleNames.add(stylesheet.name()))
                throw new IllegalArgumentException("duplicate stylesheet name");
            styleBytes += stylesheet.css().length;
            if (styleBytes > 16L * 1024 * 1024)
                throw new IllegalArgumentException("stylesheet data exceeds 16 MiB");
        }
        var resourceNames = new HashSet<String>();
        long total = 0, fontTotal = 0;
        int fontCount = 0;
        for (var resource : resources) {
            if (!resourceNames.add(resource.name()))
                throw new IllegalArgumentException("duplicate resource name");
            byte[] bytes = resource.bytes();
            total += bytes.length;
            String type = resource.mediaType().toLowerCase(java.util.Locale.ROOT);
            if (total > 96L * 1024 * 1024 ||
                type.startsWith("image/") && bytes.length == 0)
                throw new IllegalArgumentException("resource data exceeds limits");
            if (type.startsWith("font/") || type.startsWith("application/font-") ||
                type.equals("application/vnd.ms-fontobject")) {
                fontCount++;
                fontTotal += bytes.length;
                if (bytes.length == 0 || bytes.length > 16L * 1024 * 1024 ||
                    fontTotal > 64L * 1024 * 1024 || fontCount > 32)
                    throw new IllegalArgumentException("font resource exceeds limits");
            }
        }
    }
    private static void validateImageBudgets(List<Resource> resources, PdfOptions options) {
        long maxImage = options != null && options.maxImageBytes != null
                ? options.maxImageBytes : 8L * 1024 * 1024;
        long maxTotal = options != null && options.maxTotalImageBytes != null
                ? options.maxTotalImageBytes : 32L * 1024 * 1024;
        long total = 0;
        for (var resource : resources) {
            if (!resource.mediaType().toLowerCase(java.util.Locale.ROOT).startsWith("image/")) continue;
            long length = resource.bytes().length;
            total += length;
            if (length == 0 || length >= maxImage || total > maxTotal)
                throw new IllegalArgumentException("image resource exceeds image limits or is empty");
        }
    }
    private static Memory terminated(byte[] bytes) {
        Memory memory = new Memory(bytes.length + 1L);
        memory.write(0, bytes, 0, bytes.length);
        memory.setByte(bytes.length, (byte) 0);
        return memory;
    }
    private static void copyPolicy(NativeRenderPolicy from, NativeRenderPolicy to) {
        to.struct_size = from.struct_size;
        to.abi_version = from.abi_version;
        to.timeout_ms = from.timeout_ms;
        to.max_memory_bytes = from.max_memory_bytes;
        to.max_output_bytes = from.max_output_bytes;
        to.max_nodes = from.max_nodes;
        to.max_depth = from.max_depth;
        to.max_pages = from.max_pages;
        to.strict_css = from.strict_css;
        to.strict_fonts = from.strict_fonts;
        to.require_sandbox = from.require_sandbox;
        to.worker_path = from.worker_path;
    }
    private static void check(int status, String message) {
        if (status != 0) throw new RenderException(status, message);
    }
    public void cancel() {
        synchronized (taskLock) {
            ensureOpen();
            check(backend.zhtml2pdf_task_cancel(task), "could not cancel render task");
        }
    }
    public synchronized void setTimeoutMs(int timeoutMs) {
        ensureOpen();
        if (timeoutMs <= 0 || timeoutMs > 3600000)
            throw new IllegalArgumentException("timeout must be in 1..3600000");
        basePolicy.timeout_ms = timeoutMs;
    }
    @Override
    public synchronized void close() {
        synchronized (taskLock) {
            if (closed) return;
            check(backend.zhtml2pdf_task_free(task), "could not free render task");
            closed = true;
            if (configuredWorkerPath != null) configuredWorkerPath.close();
        }
    }
    private void ensureOpen() {
        if (closed) throw new IllegalStateException("converter is closed");
    }
}
