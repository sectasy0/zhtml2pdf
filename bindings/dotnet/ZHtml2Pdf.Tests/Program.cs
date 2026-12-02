using ZHtml2Pdf;

var backend = new FakeBackend();
using (var converter = new Converter(backend))
{
    if (converter.Convert("file:///input.html") != "UERG")
        throw new Exception("unexpected conversion output");
    if (backend.FreeCalls != 1)
        throw new Exception("output was not freed");
}
if (backend.DeinitCalls != 1)
    throw new Exception("converter was not deinitialized");

sealed class FakeBackend : IBackend
{
    public int FreeCalls { get; private set; }
    public int DeinitCalls { get; private set; }
    public void Init() { }
    public void Deinit() => DeinitCalls++;
    public int Convert(string input, string? settings, string? css) => 4;
    public byte[] Content(int size) => "UERG"u8.ToArray();
    public void Free() => FreeCalls++;
    public void Cancel() { }
    public void SetTimeout(uint milliseconds) { }
}
