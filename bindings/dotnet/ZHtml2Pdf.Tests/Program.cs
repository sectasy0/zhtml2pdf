using System.Text;
using ZHtml2Pdf;

static void Check(bool condition, string message)
{
    if (!condition) throw new Exception(message);
}

var backend = new FakeBackend();
var converter = new Converter(backend);
var html = "<p>Żółć\0after NUL</p>";
Check(converter.Convert(html).SequenceEqual(FakeBackend.Pdf), "unexpected binary PDF output");
Check(backend.Html.SequenceEqual(Encoding.UTF8.GetBytes(html)), "HTML byte span differs");
converter.SetTimeout(250);
Check(backend.Timeout == 250, "timeout was not forwarded");
foreach (var timeout in new uint[] { 0, 3600001 })
{
    try { converter.SetTimeout(timeout); throw new Exception("invalid timeout accepted"); }
    catch (ArgumentOutOfRangeException) { }
}
converter.Dispose();
converter.Dispose();
Check(backend.CloseCalls == 1, "close is not idempotent");
try { converter.Convert("<p>Closed</p>"); throw new Exception("closed converter accepted input"); }
catch (ObjectDisposedException) { }

var blocking = new FakeBackend { Blocking = true };
using (var active = new Converter(blocking))
{
    var pending = Task.Run(() => active.Convert("<p>Cancel</p>"));
    Check(blocking.Entered.Wait(TimeSpan.FromSeconds(2)), "render did not start");
    active.Cancel();
    try { await pending; throw new Exception("cancellation ignored"); }
    catch (RenderException error) { Check(error.Status == 4, "cancellation status differs"); }
}

if (Environment.GetEnvironmentVariable("ZHTML2PDF_LIBRARY") is string library)
{
    using var native = new Converter(library, Environment.GetEnvironmentVariable("ZHTML2PDF_WORKER"));
    var source = File.ReadAllText(Environment.GetEnvironmentVariable("ZHTML2PDF_FIXTURE")!);
    var pdf = native.Convert(source);
    Check(pdf.AsSpan(0, 5).SequenceEqual("%PDF-"u8), "native output is not raw PDF");
    File.WriteAllBytes(Path.Combine(Environment.GetEnvironmentVariable("ZHTML2PDF_OUTPUT")!, "dotnet.pdf"), pdf);
    native.Cancel();
    try { native.Convert(source); throw new Exception("sticky cancellation ignored"); }
    catch (RenderException error) { Check(error.Status == 4, "native cancellation status differs"); }
}
Console.WriteLine(".NET binding tests passed");

sealed class FakeBackend : IBackend
{
    public static readonly byte[] Pdf = [37, 80, 68, 70, 45, 0, 255];
    public byte[] Html { get; private set; } = [];
    public int CloseCalls { get; private set; }
    public uint Timeout { get; private set; }
    public bool Blocking { get; init; }
    public ManualResetEventSlim Entered { get; } = new();
    private readonly ManualResetEventSlim cancelled = new();

    public byte[] Render(byte[] html)
    {
        Html = html.ToArray();
        if (Blocking)
        {
            Entered.Set();
            if (!cancelled.Wait(TimeSpan.FromSeconds(2)))
                throw new Exception("cancellation blocked behind render");
            throw new RenderException(4, "cancelled");
        }
        return Pdf.ToArray();
    }
    public void Close() => CloseCalls++;
    public void Cancel() => cancelled.Set();
    public void SetTimeout(uint milliseconds) => Timeout = milliseconds;
}
