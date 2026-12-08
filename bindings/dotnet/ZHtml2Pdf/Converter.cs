using System.Runtime.InteropServices;
using System.Text;

namespace ZHtml2Pdf;

public interface IBackend
{
    byte[] Render(byte[] html);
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
    private readonly IBackend backend;
    private readonly object renderLock = new();
    private readonly object taskLock = new();
    private bool closed;

    public Converter(string? libraryPath = null, string? workerPath = null)
        : this(new NativeBackend(libraryPath, workerPath)) { }

    public Converter(IBackend backend) { this.backend = backend; }

    public byte[] Convert(string html)
    {
        ArgumentNullException.ThrowIfNull(html);
        lock (renderLock)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            return backend.Render(Encoding.UTF8.GetBytes(html));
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
    private struct Policy
    {
        public nuint StructSize;
        public uint AbiVersion;
        public uint TimeoutMs;
        public nuint MaxMemoryBytes;
        public nuint MaxOutputBytes;
        public nuint MaxNodes;
        public nuint MaxDepth;
        public nuint MaxPages;
        public uint StrictCss;
        public uint StrictFonts;
        public uint RequireSandbox;
        public nint WorkerPath;
    }

    private sealed class NativeBackend : IBackend
    {
        private readonly nint handle;
        private readonly nint task;
        private readonly nint worker;
        private readonly TaskDelegate cancel;
        private readonly TaskDelegate freeTask;
        private readonly RenderDelegate render;
        private readonly PointerDelegate pdf;
        private readonly SizeDelegate size;
        private readonly PointerDelegate message;
        private readonly FreeDelegate free;
        private Policy policy;

        public NativeBackend(string? libraryPath, string? workerPath)
        {
            if (workerPath?.Contains('\0') == true)
                throw new ArgumentException("Worker path contains a NUL byte", nameof(workerPath));
            handle = NativeLibrary.Load(libraryPath ?? "libzhtml2pdf.so");
            try
            {
                var init = Load<PolicyDelegate>("zhtml2pdf_render_policy_init");
                var create = Load<CreateDelegate>("zhtml2pdf_task_create");
                cancel = Load<TaskDelegate>("zhtml2pdf_task_cancel");
                freeTask = Load<TaskDelegate>("zhtml2pdf_task_free");
                render = Load<RenderDelegate>("zhtml2pdf_render");
                pdf = Load<PointerDelegate>("zhtml2pdf_result_pdf");
                size = Load<SizeDelegate>("zhtml2pdf_result_pdf_size");
                message = Load<PointerDelegate>("zhtml2pdf_result_message");
                free = Load<FreeDelegate>("zhtml2pdf_result_free");
                Check(init(ref policy, (nuint)Marshal.SizeOf<Policy>()), "incompatible render policy ABI");
                worker = workerPath == null ? nint.Zero : Marshal.StringToCoTaskMemUTF8(workerPath);
                policy.WorkerPath = worker;
                task = create();
                if (task == nint.Zero) throw new InvalidOperationException("Could not allocate render task");
            }
            catch
            {
                if (worker != nint.Zero) Marshal.FreeCoTaskMem(worker);
                NativeLibrary.Free(handle);
                throw;
            }
        }

        private T Load<T>(string name) where T : Delegate =>
            Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(handle, name));

        private static void Check(int status, string message)
        {
            if (status != 0) throw new RenderException(status, message);
        }

        public byte[] Render(byte[] html)
        {
            nint result = nint.Zero;
            try
            {
                var status = render(task, html, (nuint)html.Length, nint.Zero, nint.Zero, ref policy, out result);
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
            finally
            {
                if (result != nint.Zero) free(result);
            }
        }

        public void Close()
        {
            Check(freeTask(task), "could not free render task");
            if (worker != nint.Zero) Marshal.FreeCoTaskMem(worker);
            NativeLibrary.Free(handle);
        }

        public void Cancel() => Check(cancel(task), "could not cancel render task");
        public void SetTimeout(uint milliseconds) => policy.TimeoutMs = milliseconds;

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int PolicyDelegate(ref Policy policy, nuint size);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nint CreateDelegate();
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int TaskDelegate(nint task);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int RenderDelegate(nint task, [In] byte[] html, nuint size, nint options,
            nint features, ref Policy policy, out nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nint PointerDelegate(nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate nuint SizeDelegate(nint result);
        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate void FreeDelegate(nint result);
    }
}
