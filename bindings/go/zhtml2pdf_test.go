package zhtml2pdf

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

type fakeBackend struct {
	html    []byte
	closes  int
	timeout uint32
	entered chan struct{}
	cancel  chan struct{}
}

func (f *fakeBackend) Render(html []byte) ([]byte, error) {
	f.html = append([]byte(nil), html...)
	if f.entered != nil {
		close(f.entered)
		select {
		case <-f.cancel:
			return nil, &RenderError{4, "cancelled"}
		case <-time.After(2 * time.Second):
			return nil, &RenderError{3, "cancellation blocked behind render"}
		}
	}
	return []byte("%PDF-\x00\xff"), nil
}
func (f *fakeBackend) Close() error { f.closes++; return nil }
func (f *fakeBackend) Cancel() error {
	if f.cancel != nil {
		close(f.cancel)
	}
	return nil
}
func (f *fakeBackend) SetTimeout(ms uint32) { f.timeout = ms }

func TestHTMLAndRawBinaryPDF(t *testing.T) {
	fake := &fakeBackend{}
	converter := &Converter{backend: fake}
	t.Cleanup(func() {
		if err := converter.Close(); err != nil {
			t.Error(err)
		}
	})
	html := "<p>Żółć\x00after NUL</p>"
	output, err := converter.Convert(html)
	if err != nil || !bytes.Equal(output, []byte("%PDF-\x00\xff")) || string(fake.html) != html {
		t.Fatalf("output = %q, HTML = %q, err = %v", output, fake.html, err)
	}
	if err := converter.SetTimeout(250); err != nil || fake.timeout != 250 {
		t.Fatalf("timeout = %d, err = %v", fake.timeout, err)
	}
	for _, timeout := range []uint32{0, 3600001} {
		if err := converter.SetTimeout(timeout); err == nil {
			t.Fatal("invalid timeout accepted")
		}
	}
}

func TestCancelCanInterruptAnActiveRender(t *testing.T) {
	fake := &fakeBackend{entered: make(chan struct{}), cancel: make(chan struct{})}
	converter := &Converter{backend: fake}
	done := make(chan error, 1)
	go func() { _, err := converter.Convert("<p>Cancel</p>"); done <- err }()
	<-fake.entered
	if err := converter.Cancel(); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err == nil || err.(*RenderError).Status != 4 {
		t.Fatalf("cancel error = %v", err)
	}
	if err := converter.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestCloseIsIdempotent(t *testing.T) {
	fake := &fakeBackend{}
	converter := &Converter{backend: fake}
	for i := 0; i < 2; i++ {
		if err := converter.Close(); err != nil {
			t.Fatal(err)
		}
	}
	if fake.closes != 1 {
		t.Fatalf("close calls = %d", fake.closes)
	}
	if _, err := converter.Convert("<p>Closed</p>"); err == nil {
		t.Fatal("conversion after close succeeded")
	}
	if err := converter.Cancel(); err == nil {
		t.Fatal("cancellation after close succeeded")
	}
}

func TestNativePageCounterPDFAndStickyCancellation(t *testing.T) {
	library := os.Getenv("ZHTML2PDF_LIBRARY")
	if library == "" {
		t.Skip("native Linux library not configured")
	}
	converter, err := NewWithWorker(library, os.Getenv("ZHTML2PDF_WORKER"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := converter.Close(); err != nil {
			t.Error(err)
		}
	})
	html, err := os.ReadFile(os.Getenv("ZHTML2PDF_FIXTURE"))
	if err != nil {
		t.Fatal(err)
	}
	pdf, err := converter.Convert(string(html))
	if err != nil || !bytes.HasPrefix(pdf, []byte("%PDF-")) {
		t.Fatalf("native PDF error: %v", err)
	}
	if err := os.WriteFile(filepath.Join(os.Getenv("ZHTML2PDF_OUTPUT"), "go.pdf"), pdf, 0600); err != nil {
		t.Fatal(err)
	}
	if err := converter.Cancel(); err != nil {
		t.Fatal(err)
	}
	if _, err := converter.Convert(string(html)); err == nil || err.(*RenderError).Status != 4 {
		t.Fatalf("cancellation error: %v", err)
	}
}
