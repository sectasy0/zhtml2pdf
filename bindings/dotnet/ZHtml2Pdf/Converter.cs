using System.Runtime.InteropServices;

namespace ZHtml2Pdf;

public interface IBackend
{
    void Init();
    void Deinit();
    int Convert(string input, string? settings, string? css);
    byte[] Content(int size);
    void Free();
    void Cancel();
    void SetTimeout(uint milliseconds);
}

public sealed class Converter : IDisposable
{
    private readonly IBackend backend;
    private bool closed;

    public Converter(string? libraryPath = null)
        : this(new NativeBackend(libraryPath)) { }

    public Converter(IBackend backend)
    {
        this.backend = backend;
        backend.Init();
    }

    public string Convert(string input, string? settings = null, string? css = null)
    {
        lock (this)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            var size = backend.Convert(input, settings, css);
            if (size <= 0)
                throw new InvalidOperationException("HTML to PDF conversion failed");

            try
            {
                return System.Text.Encoding.UTF8.GetString(backend.Content(size));
            }
            finally
            {
                backend.Free();
            }
        }
    }

    public void Dispose()
    {
        lock (this)
        {
            if (closed) return;
            closed = true;
            backend.Deinit();
        }

        public void Cancel()
        {
            backend.Cancel();
        }

        public void SetTimeout(uint milliseconds)
        {
            ArgumentOutOfRangeException.ThrowIfZero(milliseconds);
            backend.SetTimeout(milliseconds);
        }
    }

    private sealed class NativeBackend(string? libraryPath) : IBackend
    {
        private readonly nint handle = NativeLibrary.Load(
            libraryPath ?? "libzhtml2pdf.so");

        private T Load<T>(string name) where T : Delegate =>
            Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(handle, name));

        public void Init() => Load<Action>("init_zhtml2pdf")();
        public void Deinit()
        {
            Load<Action>("deinit_zhtml2pdf")();
            NativeLibrary.Free(handle);
        }
        public int Convert(string input, string? settings, string? css)
        {
            Load<ConvertDelegate>("zhtml2pdf")(input, settings, css);
            return Load<SizeDelegate>("zhtml2pdf_base64_content_size")();
        }
        public unsafe byte[] Content(int size)
        {
            var pointer = Load<ContentDelegate>("zhtml2pdf_base64_content")();
            if (pointer == nint.Zero)
                throw new InvalidOperationException("HTML to PDF conversion returned no data");
            return new ReadOnlySpan<byte>(pointer.ToPointer(), size).ToArray();
        }
        public void Free() => Load<Action>("zhtml2pdf_base64_content_free")();
        public void Cancel() => Load<Action>("zhtml2pdf_cancel")();
        public void SetTimeout(uint milliseconds) =>
            Load<TimeoutDelegate>("zhtml2pdf_set_timeout_ms")(milliseconds);

        private delegate void ConvertDelegate(
            [MarshalAs(UnmanagedType.LPUTF8Str)] string input,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string? settings,
            [MarshalAs(UnmanagedType.LPUTF8Str)] string? css);
        private delegate int SizeDelegate();
        private delegate nint ContentDelegate();
        private delegate void TimeoutDelegate(uint milliseconds);
    }
}
