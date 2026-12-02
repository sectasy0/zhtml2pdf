# Go binding

```go
converter, err := zhtml2pdf.New("libzhtml2pdf.so")
defer converter.Close()

pdf, err := converter.Convert("file:///tmp/input.html", "", "")
```
