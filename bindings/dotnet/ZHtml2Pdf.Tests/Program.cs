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
var options = new PdfOptions
{
    Paper = Paper.A5,
    FontSizePt = 15,
    TextColor = [.1, .2, .3, .4],
    MaxImageDimension = 1024
};
var features = new PdfFeatures { Encryption = Encryption.Aes256, OwnerPassword = "owner" };
var policy = new RenderPolicy { StrictCss = true, MaxNodes = 1234 };
var stylesheet = new Stylesheet("print.css", "body{}"u8.ToArray());
converter.Convert(html, [stylesheet], options, features, policy);
Check(backend.Request!.Options == options && backend.Request.Features == features, "render options were not forwarded");
Check(backend.Request.Policy == policy && backend.Request.Stylesheets[0] == stylesheet, "render policy/stylesheets were not forwarded");
var resource = new Resource("assets/logo.png", "image/png", [0, 1, 255]);
converter.Convert(html, [stylesheet], [resource], options, features, policy);
Check(backend.Request!.Resources[0] == resource &&
      backend.Request.Resources[0].Data.Span.SequenceEqual(new byte[] { 0, 1, 255 }), "resources were not forwarded");
foreach (var makeInvalid in new Action[]
{
    () => new Resource("../escape.png", "image/png", [1]),
    () => new Resource("asset.png", "image", [1]),
    () => new Resource("bad\0name", "image/png", [1]),
    () => new RenderRequest([1], resources: [resource, resource]),
    () => new RenderRequest([1], resources: [new Resource("empty.png", "image/png", [])])
})
{
    try { makeInvalid(); throw new Exception("invalid resource accepted"); }
    catch (ArgumentException) { }
}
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
    public RenderRequest? Request { get; private set; }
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
    public byte[] Render(RenderRequest request)
    {
        Request = request;
        return Render(request.Html);
    }
    public void Close() => CloseCalls++;
    public void Cancel() => cancelled.Set();
    public void SetTimeout(uint milliseconds) => Timeout = milliseconds;
}
