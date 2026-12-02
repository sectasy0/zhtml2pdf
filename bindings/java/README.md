# Java binding

```java
try (var converter = new ZHtml2Pdf("zhtml2pdf")) {
    String pdf = converter.convert("file:///tmp/input.html", null, null);
}
```

JNA resolves the library name with the platform-specific conventions.
