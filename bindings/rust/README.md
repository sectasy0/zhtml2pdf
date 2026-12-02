# Rust binding

```rust
let converter = zhtml2pdf::Converter::open("libzhtml2pdf.so")?;
let pdf = converter.convert("file:///tmp/input.html", None, None)?;
converter.close()?;
```
