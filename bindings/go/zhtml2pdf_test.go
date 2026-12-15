package zhtml2pdf

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
	"time"
)

type fakeBackend struct {
	html     []byte
	settings *ConversionSettings
	closes   int
	timeout  uint32
	entered  chan struct{}
	cancel   chan struct{}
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
func (f *fakeBackend) RenderWithSettings(html []byte, settings ConversionSettings) ([]byte, error) {
	f.html = append([]byte(nil), html...)
	copy := settings
	copy.Stylesheets = append([]Stylesheet(nil), settings.Stylesheets...)
	copy.Resources = append([]Resource(nil), settings.Resources...)
	f.settings = &copy
	return []byte("%PDF-\x00\xff"), nil
}
func (f *fakeBackend) DefaultPDFOptions() (PDFOptions, error) {
	return PDFOptions{StructSize: 1, ABIVersion: 1, Paper: PaperA4}, nil
}
func (f *fakeBackend) DefaultPDFFeatures() (PDFFeatures, error) {
	return PDFFeatures{StructSize: 2, ABIVersion: 1, Encryption: EncryptionAES256}, nil
}
func (f *fakeBackend) DefaultRenderPolicy() (RenderPolicy, error) {
	return RenderPolicy{StructSize: 3, ABIVersion: 1, TimeoutMS: 42}, nil
}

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

func TestConversionSettingsDefaultsAndStylesheetsReachBackend(t *testing.T) {
	fake := &fakeBackend{}
	converter := &Converter{backend: fake}
	t.Cleanup(func() { _ = converter.Close() })

	options, err := converter.DefaultPDFOptions()
	if err != nil || options.Paper != PaperA4 || options.ABIVersion != 1 {
		t.Fatalf("options defaults = %+v, err = %v", options, err)
	}

	features, err := converter.DefaultPDFFeatures()
	if err != nil || features.Encryption != EncryptionAES256 {
		t.Fatalf("features defaults = %+v, err = %v", features, err)
	}
	policy, err := converter.DefaultRenderPolicy()
	if err != nil || policy.TimeoutMS != 42 {
		t.Fatalf("policy defaults = %+v, err = %v", policy, err)
	}

	options.PageWidthMM, options.TextColor = 120, [4]float64{1, .2, .3, .4}
	features.OwnerPassword, features.AllowCopy = "owner", true
	policy.MaxPages, policy.RequireSandbox = 9, true
	sheets := []Stylesheet{{Name: "css/report.css", CSS: []byte("p { color: red }")}}
	output, err := converter.ConvertWithSettings("<p>custom</p>", ConversionSettings{
		Options: &options, Features: &features, Policy: &policy, Stylesheets: sheets,
	})
	if err != nil || !bytes.Equal(output, []byte("%PDF-\x00\xff")) {
		t.Fatalf("output = %q, err = %v", output, err)
	}
	if fake.settings == nil || fake.settings.Options.PageWidthMM != 120 ||
		fake.settings.Features.OwnerPassword != "owner" || fake.settings.Policy.MaxPages != 9 ||
		fake.settings.Stylesheets[0].Name != sheets[0].Name {
		t.Fatalf("settings not forwarded: %+v", fake.settings)
	}
	if _, err := converter.ConvertWithStylesheets("<p/>", []Stylesheet{{Name: "bad\x00name"}}); err == nil {
		t.Fatal("stylesheet name with NUL accepted")
	}
}

func TestConversionSettingsResourcesReachBackendAndAreValidated(t *testing.T) {
	fake := &fakeBackend{}
	converter := &Converter{backend: fake}
	t.Cleanup(func() { _ = converter.Close() })
	resources := []Resource{{Name: "assets/logo.png", MediaType: "image/png", Data: []byte{0, 1, 255}}}
	_, err := converter.ConvertWithResources("<img src='assets/logo.png'>", nil, resources)
	if err != nil {
		t.Fatal(err)
	}
	if fake.settings == nil || len(fake.settings.Resources) != 1 ||
		!bytes.Equal(fake.settings.Resources[0].Data, []byte{0, 1, 255}) {
		t.Fatalf("resources not forwarded: %+v", fake.settings)
	}
	invalid := []Resource{
		{Name: "../escape.png", MediaType: "image/png", Data: []byte{1}},
		{Name: "a.png", MediaType: "image", Data: []byte{1}},
		{Name: "bad\x00name", MediaType: "image/png", Data: []byte{1}},
		{Name: "a.png", MediaType: "image/png\x00text", Data: []byte{1}},
		{Name: "empty.png", MediaType: "image/png"},
	}
	for _, resource := range invalid {
		if _, err := converter.ConvertWithResources("<p/>", nil, []Resource{resource}); err == nil {
			t.Fatalf("invalid resource accepted: %+v", resource)
		}
	}
	duplicates := []Resource{resources[0], resources[0]}
	if _, err := converter.ConvertWithResources("<p/>", nil, duplicates); err == nil {
		t.Fatal("duplicate resource accepted")
	}
	tooMany := make([]Resource, 257)
	if _, err := converter.ConvertWithResources("<p/>", nil, tooMany); err == nil {
		t.Fatal("257 resources accepted")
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
	options, err := converter.DefaultPDFOptions()
	if err != nil || options.StructSize == 0 || options.ABIVersion == 0 {
		t.Fatalf("native PDF option defaults: %+v, %v", options, err)
	}
	options.Title = "Go settings"
	features, err := converter.DefaultPDFFeatures()
	if err != nil || features.StructSize == 0 {
		t.Fatalf("native PDF feature defaults: %+v, %v", features, err)
	}
	policy, err := converter.DefaultRenderPolicy()
	if err != nil || policy.WorkerPath == "" {
		t.Fatalf("native policy defaults: %+v, %v", policy, err)
	}
	styled, err := converter.ConvertWithSettings(
		`<link rel="stylesheet" href="css/report.css"><p>Styled</p>`,
		ConversionSettings{
			Options: &options, Features: &features, Policy: &policy,
			Stylesheets: []Stylesheet{{Name: "css/report.css", CSS: []byte("p { color: red }")}},
			Resources:   []Resource{{Name: "assets/logo.png", MediaType: "image/png", Data: []byte{0, 1, 2}}},
		},
	)
	if err != nil || !bytes.HasPrefix(styled, []byte("%PDF-")) {
		t.Fatalf("native settings PDF error: %v", err)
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
