using System.Runtime.InteropServices;
using System.Text;

namespace ZHtml2Pdf;

public enum Paper { Auto, A4, A5, Letter, Legal, Custom }
public enum Orientation { Auto, Portrait, Landscape }
public enum PdfVersion { Auto, Pdf14, Pdf15, Pdf16, Pdf17, Pdf20 }
public enum Compression { Preserve, Compress, Uncompressed }
public enum ObjectStreams { Preserve, Disable, Generate }
public enum Encryption { None, Aes256 }
public enum Printing { Full, LowResolution, None }
public enum Conformance { None, PdfA2B, PdfUa1, PdfA2BPdfUa1, PdfX4 }

public sealed class PdfOptions
{
    public Paper? Paper { get; set; }
    public Orientation? Orientation { get; set; }
    public double? PageWidthMm { get; set; }
    public double? PageHeightMm { get; set; }
    public double? MarginTopMm { get; set; }
    public double? MarginRightMm { get; set; }
    public double? MarginBottomMm { get; set; }
    public double? MarginLeftMm { get; set; }
    public string? FontFamily { get; set; }
    public double? FontSizePt { get; set; }
    public double? LineHeight { get; set; }
    public double[]? TextColor { get; set; }
    public double[]? PageBackground { get; set; }
    public bool? PrintBackgrounds { get; set; }
    public bool? PrintFixedElements { get; set; }
    public string? CssOverride { get; set; }
    public string? Title { get; set; }
    public string? Author { get; set; }
    public string? Subject { get; set; }
    public string? Keywords { get; set; }
    public string? Creator { get; set; }
    public string? CreationDate { get; set; }
    public string? ModificationDate { get; set; }
    public bool? IncludeDates { get; set; }
    public PdfVersion? PdfVersion { get; set; }
    public Compression? Compression { get; set; }
    public bool? Linearize { get; set; }
    public nuint? MaxInputBytes { get; set; }
    public nuint? MaxImageBytes { get; set; }
    public nuint? MaxTotalImageBytes { get; set; }
    public nuint? MaxImagePixels { get; set; }
    public nuint? MaxTotalImagePixels { get; set; }
    public uint? MaxImageDimension { get; set; }
    public bool? AllowLocalImages { get; set; }
    public bool? AllowDataImages { get; set; }
}

public sealed class PdfFeatures
{
    public ObjectStreams? ObjectStreams { get; set; }
    public Encryption? Encryption { get; set; }
    public string? UserPassword { get; set; }
    public string? OwnerPassword { get; set; }
    public bool? AllowCopy { get; set; }
    public bool? AllowModify { get; set; }
    public Printing? Printing { get; set; }
    public bool? EncryptMetadata { get; set; }
    public Conformance? Conformance { get; set; }
}

public sealed class RenderPolicy
{
    public uint? TimeoutMs { get; set; }
    public nuint? MaxMemoryBytes { get; set; }
    public nuint? MaxOutputBytes { get; set; }
    public nuint? MaxNodes { get; set; }
    public nuint? MaxDepth { get; set; }
    public nuint? MaxPages { get; set; }
    public bool? StrictCss { get; set; }
    public bool? StrictFonts { get; set; }
    public bool? RequireSandbox { get; set; }
    public string? WorkerPath { get; set; }
}

public sealed class Stylesheet
{
    public Stylesheet(string name, string css)
        : this(name, Encoding.UTF8.GetBytes(css ?? throw new ArgumentNullException(nameof(css)))) { }

    public Stylesheet(string name, ReadOnlySpan<byte> css)
    {
        ArgumentNullException.ThrowIfNull(name);
        ValidateName(name, nameof(name));
        Name = name;
        _css = css.ToArray();
        if (_css.Contains((byte)0)) throw new ArgumentException("Stylesheet contains a NUL byte", nameof(css));
    }

    public string Name { get; }
    public ReadOnlyMemory<byte> Css => _css;
    private readonly byte[] _css;

    internal static void ValidateName(string value, string parameter)
    {
        if (value.Length == 0 || Encoding.UTF8.GetByteCount(value) > 4096 ||
            value.StartsWith('/') || value.StartsWith("//") ||
            value.IndexOfAny(['\0', ':', '\\', '?', '#']) >= 0)
            throw new ArgumentException("Name is not a canonical relative URL path", parameter);
        if (value.Split('/').Any(part => part.Length == 0 || part is "." or ".."))
            throw new ArgumentException("Name is not a canonical relative URL path", parameter);
    }
}

public sealed class Resource
{
    public Resource(string name, string mediaType, ReadOnlySpan<byte> data)
    {
        ArgumentNullException.ThrowIfNull(name);
        ArgumentNullException.ThrowIfNull(mediaType);
        Stylesheet.ValidateName(name, nameof(name));
        if (!ValidMediaType(mediaType))
            throw new ArgumentException("Invalid resource media type", nameof(mediaType));
        Name = name;
        MediaType = mediaType;
        _data = data.ToArray();
    }

    public string Name { get; }
    public string MediaType { get; }
    public ReadOnlyMemory<byte> Data => _data;
    private readonly byte[] _data;

    private static bool ValidMediaType(string value)
    {
        if (value.Length == 0 || Encoding.UTF8.GetByteCount(value) > 1024 || value.Contains('\0'))
            return false;
        int slash = value.IndexOf('/');
        return slash > 0 && slash < value.Length - 1 && value.IndexOf('/', slash + 1) < 0 &&
            ValidMimeToken(value[..slash]) && ValidMimeToken(value[(slash + 1)..]);
    }
    private static bool ValidMimeToken(string value) =>
        value.Length != 0 && value.All(c => char.IsAsciiLetterOrDigit(c) || "!#$%&'*+-.^_`|~".Contains(c));
}

public sealed class RenderRequest
{
    public RenderRequest(byte[] html, IEnumerable<Stylesheet>? stylesheets = null,
        IEnumerable<Resource>? resources = null)
    {
        Html = (html ?? throw new ArgumentNullException(nameof(html))).ToArray();
        Stylesheets = (stylesheets ?? []).ToArray();
        Resources = (resources ?? []).ToArray();
        ValidateSnapshots();
    }
    public byte[] Html { get; }
    public IReadOnlyList<Stylesheet> Stylesheets { get; }
    public IReadOnlyList<Resource> Resources { get; }
    public PdfOptions? Options { get; set; }
    public PdfFeatures? Features { get; set; }
    public RenderPolicy? Policy { get; set; }

    private void ValidateSnapshots()
    {
        if (Stylesheets.Count > 256 || Resources.Count > 256)
            throw new ArgumentException("At most 256 stylesheets and resources are supported");
        if (Stylesheets.Select(value => value.Name).Distinct().Count() != Stylesheets.Count ||
            Resources.Select(value => value.Name).Distinct().Count() != Resources.Count)
            throw new ArgumentException("Snapshot names must be unique");
        long stylesheetBytes = Stylesheets.Sum(value => (long)value.Css.Length);
        if (stylesheetBytes > 16L * 1024 * 1024)
            throw new ArgumentException("Stylesheet data exceeds 16 MiB");
        long resourceBytes = 0, fontBytes = 0;
        int fontCount = 0;
        foreach (var resource in Resources)
        {
            resourceBytes += resource.Data.Length;
            string type = resource.MediaType.ToLowerInvariant();
            if (resourceBytes > 96L * 1024 * 1024 || type.StartsWith("image/") && resource.Data.IsEmpty)
                throw new ArgumentException("Resource data exceeds limits");
            if (type.StartsWith("font/") || type.StartsWith("application/font-") ||
                type == "application/vnd.ms-fontobject")
            {
                fontBytes += resource.Data.Length;
                fontCount++;
                if (resource.Data.IsEmpty || resource.Data.Length > 16L * 1024 * 1024 ||
                    fontBytes > 64L * 1024 * 1024 || fontCount > 32)
                    throw new ArgumentException("Font resource exceeds limits");
            }
        }
    }
}

public interface IBackend
{
    byte[] Render(byte[] html);
    byte[] Render(RenderRequest request) => Render(request.Html);
    string Preflight(RenderRequest request) => throw new NotSupportedException("backend does not support preflight");
    void Close();
    void Cancel();
    void SetTimeout(uint milliseconds);
}

public sealed class RenderException(int status, string message)
    : InvalidOperationException($"HTML to PDF conversion failed (status {status}): {message}")
{
    public int Status { get; } = status;
}

public sealed class Converter : IDisposable
{
    public static string DefaultLibraryPath =>
        OperatingSystem.IsWindows() ? "zhtml2pdf.dll" :
        OperatingSystem.IsMacOS() ? "libzhtml2pdf.dylib" : "libzhtml2pdf.so";
    public static string DefaultWorkerPath =>
        OperatingSystem.IsWindows() ? "zhtml2pdf.exe" : "zhtml2pdf";

    private readonly IBackend backend;
    private readonly object renderLock = new();
    private readonly object taskLock = new();
    private bool closed;

    public Converter(string? libraryPath = null, string? workerPath = null)
        : this(new NativeBackend(libraryPath, workerPath)) { }

    public Converter(IBackend backend) => this.backend = backend;

    public byte[] Convert(string html)
    {
        ArgumentNullException.ThrowIfNull(html);
        return Convert(new RenderRequest(Encoding.UTF8.GetBytes(html)));
    }

    public byte[] Convert(string html, IEnumerable<Stylesheet> stylesheets) =>
        Convert(html, stylesheets, null, null, null);

    public byte[] Convert(string html, PdfOptions? options, PdfFeatures? features = null, RenderPolicy? policy = null) =>
        Convert(html, [], options, features, policy);

    public byte[] Convert(string html, IEnumerable<Stylesheet> stylesheets, PdfOptions? options,
        PdfFeatures? features = null, RenderPolicy? policy = null)
    {
        ArgumentNullException.ThrowIfNull(html);
        ArgumentNullException.ThrowIfNull(stylesheets);
        return Convert(new RenderRequest(Encoding.UTF8.GetBytes(html), stylesheets)
        {
            Options = options,
            Features = features,
            Policy = policy
        });
    }

    public byte[] Convert(string html, IEnumerable<Stylesheet> stylesheets, IEnumerable<Resource> resources,
        PdfOptions? options, PdfFeatures? features = null, RenderPolicy? policy = null)
    {
        ArgumentNullException.ThrowIfNull(html);
        ArgumentNullException.ThrowIfNull(stylesheets);
        ArgumentNullException.ThrowIfNull(resources);
        return Convert(new RenderRequest(Encoding.UTF8.GetBytes(html), stylesheets, resources)
        {
            Options = options,
            Features = features,
            Policy = policy
        });
    }

    public byte[] Convert(RenderRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        ValidateImageBudgets(request);
        lock (renderLock)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            return backend.Render(request);
        }
    }

    public string Preflight(RenderRequest request)
    {
        ArgumentNullException.ThrowIfNull(request);
        lock (renderLock) return backend.Preflight(request);
    }

    private static void ValidateImageBudgets(RenderRequest request)
    {
        nuint maxImage = request.Options?.MaxImageBytes ?? (nuint)(8 * 1024 * 1024);
        nuint maxTotal = request.Options?.MaxTotalImageBytes ?? (nuint)(32 * 1024 * 1024);
        nuint total = 0;
        foreach (var resource in request.Resources.Where(value =>
                     value.MediaType.StartsWith("image/", StringComparison.OrdinalIgnoreCase)))
        {
            nuint length = (nuint)resource.Data.Length;
            total += length;
            if (length == 0 || length >= maxImage || total > maxTotal)
                throw new ArgumentException("Image resource exceeds image limits or is empty");
        }
    }

    public void Dispose()
    {
        lock (renderLock)
        lock (taskLock)
        {
            if (closed) return;
            backend.Close();
            closed = true;
        }
    }

    public void Cancel()
    {
        lock (taskLock)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            backend.Cancel();
        }
    }

    public void SetTimeout(uint milliseconds)
    {
        if (milliseconds == 0 || milliseconds > 3600000)
            throw new ArgumentOutOfRangeException(nameof(milliseconds), "Timeout must be in 1..3600000");
        lock (renderLock)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            backend.SetTimeout(milliseconds);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeOptions
    {
        public nuint StructSize;
        public uint AbiVersion;
        public Paper Paper;
        public Orientation Orientation;
        public double PageWidthMm, PageHeightMm;
        public double MarginTopMm, MarginRightMm, MarginBottomMm, MarginLeftMm;
        public nint FontFamily;
        public double FontSizePt, LineHeight;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 4)] public double[] TextColor;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 4)] public double[] PageBackground;
        public uint PrintBackgrounds, PrintFixedElements;
        public nint CssOverride, Title, Author, Subject, Keywords, Creator, CreationDate, ModificationDate;
        public uint IncludeDates;
        public PdfVersion PdfVersion;
        public Compression Compression;
        public uint Linearize;
        public nuint MaxInputBytes, MaxImageBytes, MaxTotalImageBytes, MaxImagePixels, MaxTotalImagePixels;
        public uint MaxImageDimension, AllowLocalImages, AllowDataImages;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeFeatures
    {
        public nuint StructSize;
        public uint AbiVersion;
        public ObjectStreams ObjectStreams;
        public Encryption Encryption;
        public nint UserPassword, OwnerPassword;
        public uint AllowCopy, AllowModify;
        public Printing Printing;
        public uint EncryptMetadata;
        public Conformance Conformance;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Policy
    {
        public nuint StructSize;
        public uint AbiVersion, TimeoutMs;
        public nuint MaxMemoryBytes, MaxOutputBytes, MaxNodes, MaxDepth, MaxPages;
        public uint StrictCss, StrictFonts, RequireSandbox;
        public nint WorkerPath;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeStylesheet
    {
        public nint Name, Css;
        public nuint CssSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeResource
    {
        public nint Name, MediaType, Bytes;
        public nuint ByteSize;
    }

    private sealed class NativeMemory : IDisposable
    {
        private readonly List<nint> allocations = [];
        public nint String(string value, string field)
        {
            if (value.Contains('\0')) throw new ArgumentException($"{field} contains a NUL byte", field);
            byte[] bytes = Encoding.UTF8.GetBytes(value);
            var result = Marshal.AllocHGlobal(bytes.Length + 1);
            allocations.Add(result);
            Marshal.Copy(bytes, 0, result, bytes.Length);
            Marshal.WriteByte(result, bytes.Length, 0);
            return result;
        }
        public nint Structure<T>(T value) where T : struct
        {
            var result = Marshal.AllocHGlobal(Marshal.SizeOf<T>());
            allocations.Add(result);
            Marshal.StructureToPtr(value, result, false);
            return result;
        }
        public nint Bytes(ReadOnlySpan<byte> value)
        {
            var result = Marshal.AllocHGlobal(Math.Max(1, value.Length));
            allocations.Add(result);
            if (!value.IsEmpty) Marshal.Copy(value.ToArray(), 0, result, value.Length);
            return result;
        }
        public nint Array(int bytes)
        {
            var result = Marshal.AllocHGlobal(Math.Max(1, bytes));
            allocations.Add(result);
            return result;
        }
        public void Dispose()
        {
            foreach (var allocation in allocations)
                Marshal.FreeHGlobal(allocation);
        }
    }

    private sealed class NativeBackend : IBackend
    {
        private readonly nint handle, task;
        private readonly TaskDelegate cancel;
        private readonly TaskDelegate freeTask;
        private readonly RenderDelegate render;
        private readonly RenderStylesheetsDelegate renderStylesheets;
        private readonly RenderResourcesDelegate? renderResources;
        private readonly RenderDelegate preflight;
        private readonly RenderResourcesDelegate preflightResources;
        private readonly OptionsInitDelegate optionsInit;
        private readonly FeaturesInitDelegate featuresInit;
        private readonly PointerDelegate pdf, message;
        private readonly SizeDelegate size;
        private readonly FreeDelegate free;
        private Policy policy;

        public NativeBackend(string? libraryPath, string? workerPath)
        {
            handle = NativeLibrary.Load(libraryPath ?? DefaultLibraryPath);
            try
            {
                var init = Load<PolicyDelegate>("zhtml2pdf_render_policy_init");
                optionsInit = Load<OptionsInitDelegate>("zhtml2pdf_pdf_options_init");
                featuresInit = Load<FeaturesInitDelegate>("zhtml2pdf_pdf_features_init");
                cancel = Load<TaskDelegate>("zhtml2pdf_task_cancel");
                freeTask = Load<TaskDelegate>("zhtml2pdf_task_free");
                var create = Load<CreateDelegate>("zhtml2pdf_task_create");
                render = Load<RenderDelegate>("zhtml2pdf_render");
                preflight = Load<RenderDelegate>("zhtml2pdf_preflight");
                renderStylesheets = Load<RenderStylesheetsDelegate>("zhtml2pdf_render_with_stylesheets");
                renderResources = NativeLibrary.TryGetExport(handle, "zhtml2pdf_render_with_resources", out nint resourceExport)
                    ? Marshal.GetDelegateForFunctionPointer<RenderResourcesDelegate>(resourceExport)
                    : null;
                preflightResources = Load<RenderResourcesDelegate>("zhtml2pdf_preflight_with_resources");
                pdf = Load<PointerDelegate>("zhtml2pdf_result_pdf");
                size = Load<SizeDelegate>("zhtml2pdf_result_pdf_size");
                message = Load<PointerDelegate>("zhtml2pdf_result_message");
                free = Load<FreeDelegate>("zhtml2pdf_result_free");
                Check(init(ref policy, (nuint)Marshal.SizeOf<Policy>()), "incompatible render policy ABI");
                if (workerPath != null)
                {
                    if (workerPath.Contains('\0')) throw new ArgumentException("Worker path contains a NUL byte", nameof(workerPath));
                    policy.WorkerPath = Marshal.StringToCoTaskMemUTF8(workerPath);
                }
                task = create();
                if (task == nint.Zero) throw new InvalidOperationException("Could not allocate render task");
            }
            catch
            {
                if (policy.WorkerPath != nint.Zero) Marshal.FreeCoTaskMem(policy.WorkerPath);
                NativeLibrary.Free(handle);
                throw;
            }
        }

        public byte[] Render(byte[] html) => Render(new RenderRequest(html));
        public byte[] Render(RenderRequest request)
        {
            using var memory = new NativeMemory();
            nint options = request.Options is null ? nint.Zero : MarshalOptions(request.Options, memory);
            nint features = request.Features is null ? nint.Zero : MarshalFeatures(request.Features, memory);
            Policy callPolicy = MarshalPolicy(request.Policy, memory);
            nint sheets = MarshalStylesheets(request.Stylesheets, memory);
            nint resources = MarshalResources(request.Resources, memory);
            nint result = nint.Zero;
            try
            {
                int status;
                if (request.Resources.Count != 0)
                    status = (renderResources ?? throw new EntryPointNotFoundException(
                        "Native library does not support resources"))(
                            task, request.Html, (nuint)request.Html.Length, sheets,
                        (nuint)request.Stylesheets.Count, resources, (nuint)request.Resources.Count,
                        options, features, ref callPolicy, out result);
                else
                    status = request.Stylesheets.Count == 0
                        ? render(task, request.Html, (nuint)request.Html.Length, options, features, ref callPolicy, out result)
                        : renderStylesheets(task, request.Html, (nuint)request.Html.Length, sheets,
                            (nuint)request.Stylesheets.Count, options, features, ref callPolicy, out result);
                return ReadResult(status, result);
            }

            finally
            {
                if (result != nint.Zero) free(result);
            }
        }

        public string Preflight(RenderRequest request)
        {
            using var memory = new NativeMemory();
            nint options = request.Options is null ? nint.Zero : MarshalOptions(request.Options, memory);
            nint features = request.Features is null ? nint.Zero : MarshalFeatures(request.Features, memory);
            Policy callPolicy = MarshalPolicy(request.Policy, memory);
            nint sheets = MarshalStylesheets(request.Stylesheets, memory);
            nint resources = MarshalResources(request.Resources, memory);
            nint result = nint.Zero;
            try
            {
                int status = request.Stylesheets.Count != 0 || request.Resources.Count != 0
                    ? preflightResources(task, request.Html, (nuint)request.Html.Length, sheets,
                        (nuint)request.Stylesheets.Count, resources, (nuint)request.Resources.Count,
                        options, features, ref callPolicy, out result)
                    : preflight(task, request.Html, (nuint)request.Html.Length, options, features, ref callPolicy, out result);
                if (result == nint.Zero) throw new InvalidOperationException("preflight returned no result");
                nint json = Load<PointerDelegate>("zhtml2pdf_preflight_json")(result);
                if (json == nint.Zero) throw new InvalidOperationException("preflight returned no JSON report");
                return Marshal.PtrToStringUTF8(json) ?? throw new InvalidOperationException("preflight report is empty");
            }
            finally
            {
                if (result != nint.Zero) free(result);
            }
        }

        private nint MarshalOptions(PdfOptions value, NativeMemory memory)
        {
            NativeOptions result = new()
            {
                TextColor = new double[4],
                PageBackground = new double[4]
            };
            optionsInit(ref result);
            CheckAbi(result.StructSize, result.AbiVersion, Marshal.SizeOf<NativeOptions>(), "PDF options");
            if (value.Paper is not null) result.Paper = value.Paper.Value;
            if (value.Orientation is not null) result.Orientation = value.Orientation.Value;
            if (value.PageWidthMm is not null) result.PageWidthMm = value.PageWidthMm.Value;
            if (value.PageHeightMm is not null) result.PageHeightMm = value.PageHeightMm.Value;
            if (value.MarginTopMm is not null) result.MarginTopMm = value.MarginTopMm.Value;
            if (value.MarginRightMm is not null) result.MarginRightMm = value.MarginRightMm.Value;
            if (value.MarginBottomMm is not null) result.MarginBottomMm = value.MarginBottomMm.Value;
            if (value.MarginLeftMm is not null) result.MarginLeftMm = value.MarginLeftMm.Value;
            result.FontFamily = OptionalString(value.FontFamily, "FontFamily", memory);
            if (value.FontSizePt is not null) result.FontSizePt = value.FontSizePt.Value;
            if (value.LineHeight is not null) result.LineHeight = value.LineHeight.Value;
            result.TextColor = Color(value.TextColor, result.TextColor, "TextColor");
            result.PageBackground = Color(value.PageBackground, result.PageBackground, "PageBackground");
            if (value.PrintBackgrounds is not null) result.PrintBackgrounds = Flag(value.PrintBackgrounds.Value);
            if (value.PrintFixedElements is not null) result.PrintFixedElements = Flag(value.PrintFixedElements.Value);
            result.CssOverride = OptionalString(value.CssOverride, "CssOverride", memory);
            result.Title = OptionalString(value.Title, "Title", memory);
            result.Author = OptionalString(value.Author, "Author", memory);
            result.Subject = OptionalString(value.Subject, "Subject", memory);
            result.Keywords = OptionalString(value.Keywords, "Keywords", memory);
            result.Creator = OptionalString(value.Creator, "Creator", memory);
            result.CreationDate = OptionalString(value.CreationDate, "CreationDate", memory);
            result.ModificationDate = OptionalString(value.ModificationDate, "ModificationDate", memory);
            if (value.IncludeDates is not null) result.IncludeDates = Flag(value.IncludeDates.Value);
            if (value.PdfVersion is not null) result.PdfVersion = value.PdfVersion.Value;
            if (value.Compression is not null) result.Compression = value.Compression.Value;
            if (value.Linearize is not null) result.Linearize = Flag(value.Linearize.Value);
            if (value.MaxInputBytes is not null) result.MaxInputBytes = value.MaxInputBytes.Value;
            if (value.MaxImageBytes is not null) result.MaxImageBytes = value.MaxImageBytes.Value;
            if (value.MaxTotalImageBytes is not null) result.MaxTotalImageBytes = value.MaxTotalImageBytes.Value;
            if (value.MaxImagePixels is not null) result.MaxImagePixels = value.MaxImagePixels.Value;
            if (value.MaxTotalImagePixels is not null) result.MaxTotalImagePixels = value.MaxTotalImagePixels.Value;
            if (value.MaxImageDimension is not null) result.MaxImageDimension = value.MaxImageDimension.Value;
            if (value.AllowLocalImages is not null) result.AllowLocalImages = Flag(value.AllowLocalImages.Value);
            if (value.AllowDataImages is not null) result.AllowDataImages = Flag(value.AllowDataImages.Value);
            return memory.Structure(result);
        }

        private nint MarshalFeatures(PdfFeatures value, NativeMemory memory)
        {
            NativeFeatures result = default;
            featuresInit(ref result, (nuint)Marshal.SizeOf<NativeFeatures>());
            CheckAbi(result.StructSize, result.AbiVersion, Marshal.SizeOf<NativeFeatures>(), "PDF features");
            if (value.ObjectStreams is not null) result.ObjectStreams = value.ObjectStreams.Value;
            if (value.Encryption is not null) result.Encryption = value.Encryption.Value;
            result.UserPassword = OptionalString(value.UserPassword, "UserPassword", memory);
            result.OwnerPassword = OptionalString(value.OwnerPassword, "OwnerPassword", memory);
            if (value.AllowCopy is not null) result.AllowCopy = Flag(value.AllowCopy.Value);
            if (value.AllowModify is not null) result.AllowModify = Flag(value.AllowModify.Value);
            if (value.Printing is not null) result.Printing = value.Printing.Value;
            if (value.EncryptMetadata is not null) result.EncryptMetadata = Flag(value.EncryptMetadata.Value);
            if (value.Conformance is not null) result.Conformance = value.Conformance.Value;
            return memory.Structure(result);
        }

        private Policy MarshalPolicy(RenderPolicy? value, NativeMemory memory)
        {
            Policy result = policy;
            if (value is null) return result;
            if (value.TimeoutMs is not null) result.TimeoutMs = value.TimeoutMs.Value;
            if (value.MaxMemoryBytes is not null) result.MaxMemoryBytes = value.MaxMemoryBytes.Value;
            if (value.MaxOutputBytes is not null) result.MaxOutputBytes = value.MaxOutputBytes.Value;
            if (value.MaxNodes is not null) result.MaxNodes = value.MaxNodes.Value;
            if (value.MaxDepth is not null) result.MaxDepth = value.MaxDepth.Value;
            if (value.MaxPages is not null) result.MaxPages = value.MaxPages.Value;
            if (value.StrictCss is not null) result.StrictCss = Flag(value.StrictCss.Value);
            if (value.StrictFonts is not null) result.StrictFonts = Flag(value.StrictFonts.Value);
            if (value.RequireSandbox is not null) result.RequireSandbox = Flag(value.RequireSandbox.Value);
            if (value.WorkerPath is not null) result.WorkerPath = memory.String(value.WorkerPath, "WorkerPath");
            return result;
        }

        private static nint MarshalStylesheets(IReadOnlyList<Stylesheet> values, NativeMemory memory)
        {
            if (values.Count == 0) return nint.Zero;
            if (values.Count > 256) throw new ArgumentOutOfRangeException(nameof(values), "At most 256 stylesheets are supported");
            int itemSize = Marshal.SizeOf<NativeStylesheet>();
            nint array = memory.Array(itemSize * values.Count);
            for (int index = 0; index < values.Count; index++)
            {
                var item = values[index];
                var native = new NativeStylesheet
                {
                    Name = memory.String(item.Name, "Name"),
                    Css = memory.Bytes(item.Css.Span),
                    CssSize = (nuint)item.Css.Length
                };
                Marshal.StructureToPtr(native, array + index * itemSize, false);
            }
            return array;
        }

        private static nint MarshalResources(IReadOnlyList<Resource> values, NativeMemory memory)
        {
            if (values.Count == 0) return nint.Zero;
            int itemSize = Marshal.SizeOf<NativeResource>();
            nint array = memory.Array(itemSize * values.Count);
            for (int index = 0; index < values.Count; index++)
            {
                var item = values[index];
                var native = new NativeResource
                {
                    Name = memory.String(item.Name, "Name"),
                    MediaType = memory.String(item.MediaType, "MediaType"),
                    Bytes = memory.Bytes(item.Data.Span),
                    ByteSize = (nuint)item.Data.Length
                };
                Marshal.StructureToPtr(native, array + index * itemSize, false);
            }
            return array;
        }

        private byte[] ReadResult(int status, nint result)
        {
            if (status != 0)
            {
                var diagnostic = result == nint.Zero ? null : Marshal.PtrToStringUTF8(message(result));
                throw new RenderException(status, diagnostic ?? "no diagnostic result");
            }
            if (result == nint.Zero) throw new InvalidOperationException("HTML to PDF conversion returned no result");
            var length = size(result);
            var pointer = pdf(result);
            if (pointer == nint.Zero || length == 0 || length > int.MaxValue)
                throw new InvalidOperationException("HTML to PDF conversion returned invalid PDF data");
            var data = new byte[(int)length];
            Marshal.Copy(pointer, data, 0, data.Length);
            return data;
        }

        public void Close()
        {
            Check(freeTask(task), "could not free render task");
            if (policy.WorkerPath != nint.Zero) Marshal.FreeCoTaskMem(policy.WorkerPath);
            NativeLibrary.Free(handle);
        }
        public void Cancel() => Check(cancel(task), "could not cancel render task");
        public void SetTimeout(uint milliseconds) => policy.TimeoutMs = milliseconds;

        private T Load<T>(string name) where T : Delegate =>
            Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(handle, name));
        private static uint Flag(bool value) => value ? 1u : 0u;
        private static nint OptionalString(string? value, string field, NativeMemory memory) =>
            value is null ? nint.Zero : memory.String(value, field);
        private static double[] Color(double[]? value, double[] defaults, string field)
        {
            if (value is null) return defaults;
            if (value.Length != 4) throw new ArgumentException("Color must contain four RGBA values", field);
            return value.ToArray();
        }
        private static void CheckAbi(nuint size, uint version, int expected, string kind)
        {
            if (size != (nuint)expected || version != 1)
                throw new RenderException(1, $"incompatible {kind} ABI");
        }
        private static void Check(int status, string error)
        {
            if (status != 0) throw new RenderException(status, error);
        }

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int PolicyDelegate(ref Policy policy, nuint size);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate void OptionsInitDelegate(ref NativeOptions options);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate void FeaturesInitDelegate(ref NativeFeatures features, nuint size);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nint CreateDelegate();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int TaskDelegate(nint task);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int RenderDelegate(nint task, [In] byte[] html, nuint size, nint options,
            nint features, ref Policy policy, out nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int RenderStylesheetsDelegate(nint task, [In] byte[] html, nuint htmlSize,
            nint stylesheets, nuint stylesheetCount, nint options, nint features, ref Policy policy, out nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int RenderResourcesDelegate(nint task, [In] byte[] html, nuint htmlSize,
            nint stylesheets, nuint stylesheetCount, nint resources, nuint resourceCount,
            nint options, nint features, ref Policy policy, out nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nint PointerDelegate(nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nuint SizeDelegate(nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate void FreeDelegate(nint result);
    }
}
