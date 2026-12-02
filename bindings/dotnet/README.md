# C# binding

```csharp
using var converter = new ZHtml2Pdf.Converter("libzhtml2pdf.so");
string pdf = converter.Convert("file:///tmp/input.html");
```
