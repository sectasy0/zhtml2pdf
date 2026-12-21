package zhtml2pdf

/*
#cgo !windows LDFLAGS: -ldl
#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif
#include <stdlib.h>
#include <stdint.h>
#include <stdio.h>

static void *library_open(const char *path) {
#ifdef _WIN32
	return (void *)LoadLibraryA(path);
#else
	return dlopen(path, RTLD_NOW | RTLD_LOCAL);
#endif
}

static void *library_symbol(void *handle, const char *name) {
#ifdef _WIN32
	return (void *)GetProcAddress((HMODULE)handle, name);
#else
	return dlsym(handle, name);
#endif
}

static int library_close(void *handle) {
#ifdef _WIN32
	return FreeLibrary((HMODULE)handle) ? 0 : -1;
#else
	return dlclose(handle);
#endif
}

static const char *library_error(void) {
#ifdef _WIN32
	static char buffer[32];
	snprintf(buffer, sizeof(buffer), "system error %lu", (unsigned long)GetLastError());
	return buffer;
#else
	return dlerror();
#endif
}

typedef struct {
	size_t struct_size; unsigned int abi_version; int paper; int orientation;
	double page_width_mm; double page_height_mm; double margin_top_mm;
	double margin_right_mm; double margin_bottom_mm; double margin_left_mm;
	const char *font_family; double font_size_pt; double line_height;
	double text_color[4]; double page_background[4];
	unsigned int print_backgrounds; unsigned int print_fixed_elements;
	const char *css_override; const char *title; const char *author;
	const char *subject; const char *keywords; const char *creator;
	const char *creation_date; const char *modification_date;
	unsigned int include_dates; int pdf_version; int compression;
	unsigned int linearize; size_t max_input_bytes; size_t max_image_bytes;
	size_t max_total_image_bytes; size_t max_image_pixels;
	size_t max_total_image_pixels; unsigned int max_image_dimension;
	unsigned int allow_local_images; unsigned int allow_data_images;
} pdf_options;

typedef struct {
	size_t struct_size; unsigned int abi_version; int object_streams;
	int encryption; const char *user_password; const char *owner_password;
	unsigned int allow_copy; unsigned int allow_modify; int printing;
	unsigned int encrypt_metadata; int conformance;
} pdf_features;

typedef struct {
	size_t struct_size; unsigned int abi_version; unsigned int timeout_ms;
	size_t max_memory_bytes; size_t max_output_bytes; size_t max_nodes;
	size_t max_depth; size_t max_pages; unsigned int strict_css;
	unsigned int strict_fonts; unsigned int require_sandbox; const char *worker_path;
} render_policy;

typedef struct {
	const char *name; const unsigned char *css; size_t css_size;
} local_stylesheet;

typedef struct {
	const char *name; const char *media_type; const unsigned char *bytes; size_t byte_size;
} resource;

static void init_options(void *fn, pdf_options *options) {
	((void (*)(pdf_options *))fn)(options);
}
static void init_features(void *fn, pdf_features *features) {
	((void (*)(pdf_features *, size_t))fn)(features, sizeof(*features));
}
static int init_policy(void *fn, render_policy *policy) {
	return ((int (*)(render_policy *, size_t))fn)(policy, sizeof(*policy));
}
static void *create_task(void *fn) { return ((void *(*)(void))fn)(); }
static int task_call(void *fn, void *task) { return ((int (*)(void *))fn)(task); }
static int render(void *fn, void *task, const unsigned char *html, size_t size,
	pdf_options *options, pdf_features *features, render_policy *policy, void **result) {
	return ((int (*)(void *, const unsigned char *, size_t, const pdf_options *,
		const pdf_features *, const render_policy *, void **))fn)(
			task, html, size, options, features, policy, result);
}
static int render_stylesheets(void *fn, void *task, const unsigned char *html,
	size_t size, local_stylesheet *stylesheets, size_t stylesheet_count,
	pdf_options *options, pdf_features *features, render_policy *policy, void **result) {
	return ((int (*)(void *, const unsigned char *, size_t, const local_stylesheet *,
		size_t, const pdf_options *, const pdf_features *, const render_policy *,
		void **))fn)(task, html, size, stylesheets, stylesheet_count, options,
			features, policy, result);
}
static int render_resources(void *fn, void *task, const unsigned char *html,
	size_t size, local_stylesheet *stylesheets, size_t stylesheet_count,
	resource *resources, size_t resource_count, pdf_options *options,
	pdf_features *features, render_policy *policy, void **result) {
	return ((int (*)(void *, const unsigned char *, size_t, const local_stylesheet *,
		size_t, const resource *, size_t, const pdf_options *, const pdf_features *,
		const render_policy *, void **))fn)(task, html, size, stylesheets,
			stylesheet_count, resources, resource_count, options, features, policy, result);
}
static const unsigned char *pdf(void *fn, void *result) {
	return ((const unsigned char *(*)(const void *))fn)(result);
}
static size_t pdf_size(void *fn, void *result) { return ((size_t (*)(const void *))fn)(result); }
static const char *message(void *fn, void *result) { return ((const char *(*)(const void *))fn)(result); }
static void free_result(void *fn, void *result) { ((void (*)(void *))fn)(result); }
*/
import "C"

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"runtime"
	"strings"
	"sync"
	"unsafe"
)

const maxSnapshotBytes = 16 * 1024 * 1024
const maxResourceBundleBytes = 96 * 1024 * 1024

type RenderError struct {
	Status  int
	Message string
}

func (e *RenderError) Error() string {
	return fmt.Sprintf("HTML to PDF conversion failed (status %d): %s", e.Status, e.Message)
}

type Paper int
type Orientation int
type PDFVersion int
type Compression int
type ObjectStreams int
type Encryption int
type Printing int
type Conformance int

const (
	PaperAuto Paper = iota
	PaperA4
	PaperA5
	PaperLetter
	PaperLegal
	PaperCustom
)

const (
	OrientationAuto Orientation = iota
	OrientationPortrait
	OrientationLandscape
)

const (
	PDFAuto PDFVersion = iota
	PDF14
	PDF15
	PDF16
	PDF17
	PDF20
)

const (
	CompressionPreserve Compression = iota
	CompressionCompress
	CompressionUncompressed
)

const (
	ObjectStreamsPreserve ObjectStreams = iota
	ObjectStreamsDisable
	ObjectStreamsGenerate
)

const (
	EncryptionNone Encryption = iota
	EncryptionAES256
)

const (
	PrintFull Printing = iota
	PrintLowResolution
	PrintNone
)

const (
	ConformanceNone Conformance = iota
	ConformancePDFA2B
	ConformancePDFUA1
	ConformancePDFA2BPDFUA1
	ConformancePDFX4
)

// PDFOptions mirrors all caller-configurable zhtml2pdf_pdf_options fields.
type PDFOptions struct {
	StructSize                           uint64
	ABIVersion                           uint32
	Paper                                Paper
	Orientation                          Orientation
	PageWidthMM, PageHeightMM            float64
	MarginTopMM, MarginRightMM           float64
	MarginBottomMM, MarginLeftMM         float64
	FontFamily                           string
	FontSizePT, LineHeight               float64
	TextColor, PageBackground            [4]float64
	PrintBackgrounds, PrintFixedElements bool
	CSSOverride, Title, Author           string
	Subject, Keywords, Creator           string
	CreationDate, ModificationDate       string
	IncludeDates                         bool
	PDFVersion                           PDFVersion
	Compression                          Compression
	Linearize                            bool
	MaxInputBytes, MaxImageBytes         uint64
	MaxTotalImageBytes                   uint64
	MaxImagePixels, MaxTotalImagePixels  uint64
	MaxImageDimension                    uint32
	AllowLocalImages, AllowDataImages    bool
}

// PdfOptions is an alternate spelling for PDFOptions.
type PdfOptions = PDFOptions

type PDFFeatures struct {
	StructSize                  uint64
	ABIVersion                  uint32
	ObjectStreams               ObjectStreams
	Encryption                  Encryption
	UserPassword, OwnerPassword string
	AllowCopy, AllowModify      bool
	Printing                    Printing
	EncryptMetadata             bool
	Conformance                 Conformance
}

type PdfFeatures = PDFFeatures

type RenderPolicy struct {
	StructSize                             uint64
	ABIVersion                             uint32
	TimeoutMS                              uint32
	MaxMemoryBytes, MaxOutputBytes         uint64
	MaxNodes, MaxDepth, MaxPages           uint64
	StrictCSS, StrictFonts, RequireSandbox bool
	WorkerPath                             string
}

type Stylesheet struct {
	Name string
	CSS  []byte
}

type LocalStylesheet = Stylesheet
type StylesheetSnapshot = Stylesheet

type Resource struct {
	Name      string
	MediaType string
	Data      []byte
}

// ConversionSettings uses native defaults for nil options, features and policy.
type ConversionSettings struct {
	Options     *PDFOptions
	Features    *PDFFeatures
	Policy      *RenderPolicy
	Stylesheets []Stylesheet
	Resources   []Resource
}

type Settings = ConversionSettings

type backend interface {
	Render(html []byte) ([]byte, error)
	Close() error
	Cancel() error
	SetTimeout(uint32)
}

type settingsBackend interface {
	RenderWithSettings(html []byte, settings ConversionSettings) ([]byte, error)
	DefaultPDFOptions() (PDFOptions, error)
	DefaultPDFFeatures() (PDFFeatures, error)
	DefaultRenderPolicy() (RenderPolicy, error)
}

type PreflightReport map[string]any

type preflightBackend interface {
	PreflightWithSettings(html []byte, settings ConversionSettings) (PreflightReport, error)
}

type Converter struct {
	mu      sync.Mutex
	taskMu  sync.Mutex
	backend backend
	closed  bool
}

func New(libraryPath string) (*Converter, error) { return NewWithWorker(libraryPath, "") }

func DefaultLibraryPath() string {
	switch runtime.GOOS {
	case "windows":
		return "zhtml2pdf.dll"
	case "darwin":
		return "libzhtml2pdf.dylib"
	default:
		return "libzhtml2pdf.so"
	}
}

func DefaultWorkerPath() string {
	if runtime.GOOS == "windows" {
		return "zhtml2pdf.exe"
	}
	return "zhtml2pdf"
}

func NewWithWorker(libraryPath, workerPath string) (*Converter, error) {
	if libraryPath == "" {
		libraryPath = DefaultLibraryPath()
	}
	native, err := openNative(libraryPath, workerPath)
	if err != nil {
		return nil, err
	}

	return &Converter{backend: native}, nil
}

// Convert preserves the original default-options entry point.
func (c *Converter) Convert(html string) ([]byte, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return nil, errors.New("converter is closed")
	}
	return c.backend.Render([]byte(html))
}

func (c *Converter) ConvertWithSettings(html string, settings ConversionSettings) ([]byte, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return nil, errors.New("converter is closed")
	}

	if err := validateResources(settings.Stylesheets, settings.Resources, settings.Options); err != nil {
		return nil, err
	}
	if settings.Options != nil {
		values := []string{settings.Options.FontFamily, settings.Options.CSSOverride, settings.Options.Title,
			settings.Options.Author, settings.Options.Subject, settings.Options.Keywords, settings.Options.Creator,
			settings.Options.CreationDate, settings.Options.ModificationDate}
		for _, value := range values {
			if strings.ContainsRune(value, 0) {
				return nil, errors.New("PDF option string contains a NUL byte")
			}
		}
	}
	if settings.Features != nil && (strings.ContainsRune(settings.Features.UserPassword, 0) ||
		strings.ContainsRune(settings.Features.OwnerPassword, 0)) {
		return nil, errors.New("PDF password contains a NUL byte")
	}
	if settings.Policy != nil && strings.ContainsRune(settings.Policy.WorkerPath, 0) {
		return nil, errors.New("worker path contains a NUL byte")
	}
	value, ok := c.backend.(settingsBackend)
	if !ok {
		return nil, errors.New("backend does not support conversion settings")
	}
	return value.RenderWithSettings([]byte(html), settings)
}

func (c *Converter) Preflight(html string, settings ConversionSettings) (PreflightReport, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return nil, errors.New("converter is closed")
	}
	backend, ok := c.backend.(preflightBackend)
	if !ok {
		return nil, errors.New("backend does not support preflight")
	}
	return backend.PreflightWithSettings([]byte(html), settings)
}

func (c *Converter) ConvertWithOptions(html string, options *PDFOptions, features *PDFFeatures, policy *RenderPolicy, stylesheets []Stylesheet) ([]byte, error) {
	return c.ConvertWithSettings(html, ConversionSettings{
		Options: options, Features: features, Policy: policy, Stylesheets: stylesheets,
	})
}

func (c *Converter) ConvertWithStylesheets(html string, stylesheets []Stylesheet) ([]byte, error) {
	return c.ConvertWithSettings(html, ConversionSettings{Stylesheets: stylesheets})
}

func (c *Converter) ConvertWithResources(html string, stylesheets []Stylesheet, resources []Resource) ([]byte, error) {
	return c.ConvertWithSettings(html, ConversionSettings{Stylesheets: stylesheets, Resources: resources})
}

func (c *Converter) DefaultPDFOptions() (PDFOptions, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return PDFOptions{}, errors.New("converter is closed")
	}
	value, ok := c.backend.(settingsBackend)
	if !ok {
		return PDFOptions{}, errors.New("backend does not support conversion settings")
	}
	return value.DefaultPDFOptions()
}

func (c *Converter) DefaultPDFFeatures() (PDFFeatures, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return PDFFeatures{}, errors.New("converter is closed")
	}
	value, ok := c.backend.(settingsBackend)
	if !ok {
		return PDFFeatures{}, errors.New("backend does not support conversion settings")
	}
	return value.DefaultPDFFeatures()
}

func (c *Converter) DefaultRenderPolicy() (RenderPolicy, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return RenderPolicy{}, errors.New("converter is closed")
	}
	value, ok := c.backend.(settingsBackend)
	if !ok {
		return RenderPolicy{}, errors.New("backend does not support conversion settings")
	}
	return value.DefaultRenderPolicy()
}

func (c *Converter) Close() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.taskMu.Lock()
	defer c.taskMu.Unlock()
	if c.closed {
		return nil
	}
	if err := c.backend.Close(); err != nil {
		return err
	}
	c.closed = true
	return nil
}

func (c *Converter) Cancel() error {
	c.taskMu.Lock()
	defer c.taskMu.Unlock()
	if c.closed {
		return errors.New("converter is closed")
	}
	return c.backend.Cancel()
}

func (c *Converter) SetTimeout(ms uint32) error {
	if ms == 0 || ms > 3600000 {
		return errors.New("timeout must be in 1..3600000")
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return errors.New("converter is closed")
	}
	c.backend.SetTimeout(ms)
	return nil
}

type nativeBackend struct {
	handle, task, workerPath unsafe.Pointer
	policy                   C.render_policy
	initPolicy, initOptions, initFeatures, create, cancel, freeTask,
	render, renderStylesheets, renderResources, preflight, preflightResources,
	pdf, size, message, preflightJSON, free unsafe.Pointer
	preflightMode bool
}

func openNative(path, workerPath string) (*nativeBackend, error) {
	if strings.ContainsRune(path, 0) || strings.ContainsRune(workerPath, 0) {
		return nil, errors.New("library or worker path contains a NUL byte")
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	handle := C.library_open(cPath)
	if handle == nil {
		return nil, fmt.Errorf("open %s: %s", path, C.GoString(C.library_error()))
	}
	native := &nativeBackend{handle: handle}
	symbols := []struct {
		name string
		dst  *unsafe.Pointer
	}{
		{"zhtml2pdf_render_policy_init", &native.initPolicy},
		{"zhtml2pdf_pdf_options_init", &native.initOptions},
		{"zhtml2pdf_pdf_features_init", &native.initFeatures},
		{"zhtml2pdf_task_create", &native.create},
		{"zhtml2pdf_task_cancel", &native.cancel},
		{"zhtml2pdf_task_free", &native.freeTask},
		{"zhtml2pdf_render", &native.render},
		{"zhtml2pdf_render_with_stylesheets", &native.renderStylesheets},
		{"zhtml2pdf_preflight", &native.preflight},
		{"zhtml2pdf_preflight_with_resources", &native.preflightResources},
		{"zhtml2pdf_result_pdf", &native.pdf},
		{"zhtml2pdf_result_pdf_size", &native.size},
		{"zhtml2pdf_result_message", &native.message},
		{"zhtml2pdf_preflight_json", &native.preflightJSON},
		{"zhtml2pdf_result_free", &native.free},
	}
	for _, symbol := range symbols {
		name := C.CString(symbol.name)
		*symbol.dst = C.library_symbol(handle, name)
		C.free(unsafe.Pointer(name))
		if *symbol.dst == nil {
			message := C.GoString(C.library_error())
			C.library_close(handle)
			return nil, fmt.Errorf("resolve %s: %s", symbol.name, message)
		}
	}
	symbol := C.CString("zhtml2pdf_render_with_resources")
	native.renderResources = C.library_symbol(handle, symbol)
	C.free(unsafe.Pointer(symbol))
	status := int(C.init_policy(native.initPolicy, &native.policy))
	if status != 0 {
		C.library_close(handle)
		return nil, &RenderError{status, "incompatible render policy ABI"}
	}
	if workerPath != "" {
		native.workerPath = unsafe.Pointer(C.CString(workerPath))
		native.policy.worker_path = (*C.char)(native.workerPath)
	}
	native.task = C.create_task(native.create)
	if native.task == nil {
		C.free(native.workerPath)
		C.library_close(handle)
		return nil, errors.New("could not allocate render task")
	}
	return native, nil
}

func (n *nativeBackend) Render(html []byte) ([]byte, error) {
	policy := n.policy
	return n.renderHTML(html, nil, nil, &policy, nil, nil)
}

func (n *nativeBackend) RenderWithSettings(html []byte, settings ConversionSettings) ([]byte, error) {
	if err := validateResources(settings.Stylesheets, settings.Resources, settings.Options); err != nil {
		return nil, err
	}
	if settings.Options != nil {
		values := []string{settings.Options.FontFamily, settings.Options.CSSOverride, settings.Options.Title,
			settings.Options.Author, settings.Options.Subject, settings.Options.Keywords, settings.Options.Creator,
			settings.Options.CreationDate, settings.Options.ModificationDate}
		for _, value := range values {
			if strings.ContainsRune(value, 0) {
				return nil, errors.New("PDF option string contains a NUL byte")
			}
		}
	}
	if settings.Features != nil && (strings.ContainsRune(settings.Features.UserPassword, 0) ||
		strings.ContainsRune(settings.Features.OwnerPassword, 0)) {
		return nil, errors.New("PDF password contains a NUL byte")
	}
	if settings.Policy != nil && strings.ContainsRune(settings.Policy.WorkerPath, 0) {
		return nil, errors.New("worker path contains a NUL byte")
	}
	var options *C.pdf_options
	var optionStrings cStrings
	if settings.Options != nil {
		raw := C.pdf_options{}
		C.init_options(n.initOptions, &raw)
		applyPDFOptions(&raw, *settings.Options, &optionStrings)
		options = &raw
	}
	var features *C.pdf_features
	var featureStrings cStrings
	if settings.Features != nil {
		raw := C.pdf_features{}
		C.init_features(n.initFeatures, &raw)
		applyPDFFeatures(&raw, *settings.Features, &featureStrings)
		features = &raw
	}
	policy := n.policy
	var policyStrings cStrings
	if settings.Policy != nil {
		var raw C.render_policy
		if status := int(C.init_policy(n.initPolicy, &raw)); status != 0 {
			return nil, &RenderError{status, "incompatible render policy ABI"}
		}
		applyPolicy(&raw, *settings.Policy, &policyStrings)
		policy = raw
	}
	defer optionStrings.free()
	defer featureStrings.free()
	defer policyStrings.free()
	return n.renderHTML(html, options, features, &policy, settings.Stylesheets, settings.Resources)
}

func (n *nativeBackend) PreflightWithSettings(html []byte, settings ConversionSettings) (PreflightReport, error) {
	data, err := n.renderWithPreparedSettings(html, settings)
	if err != nil {
		return nil, err
	}
	var report PreflightReport
	if err := json.Unmarshal(data, &report); err != nil {
		return nil, fmt.Errorf("decode preflight report: %w", err)
	}
	return report, nil
}

func (n *nativeBackend) renderWithPreparedSettings(html []byte, settings ConversionSettings) ([]byte, error) {
	n.preflightMode = true
	defer func() { n.preflightMode = false }()
	return n.RenderWithSettings(html, settings)
}

func (n *nativeBackend) renderHTML(html []byte, options *C.pdf_options, features *C.pdf_features, policy *C.render_policy, stylesheets []Stylesheet, resources []Resource) ([]byte, error) {
	if n.task == nil {
		return nil, errors.New("native backend is closed")
	}
	data := C.CBytes(html)
	defer C.free(data)
	stylesheetMemory, names, css := makeStylesheets(stylesheets)
	resourceMemory, resourceNames, mediaTypes, resourceData := makeResources(resources)
	defer func() {
		for _, pointer := range names {
			C.free(pointer)
		}
		for _, pointer := range css {
			C.free(pointer)
		}
		for _, pointer := range append(resourceNames, mediaTypes...) {
			C.free(pointer)
		}
		for _, pointer := range resourceData {
			C.free(pointer)
		}
	}()
	var result unsafe.Pointer
	var status int
	if n.preflightMode && (len(stylesheets) != 0 || len(resources) != 0) {
		if n.preflightResources == nil {
			return nil, errors.New("native library does not support preflight resources")
		}
		var stylesheetPointer *C.local_stylesheet
		if len(stylesheetMemory) != 0 {
			stylesheetPointer = &stylesheetMemory[0]
		}
		var resourcePointer *C.resource
		if len(resourceMemory) != 0 {
			resourcePointer = &resourceMemory[0]
		}
		status = int(C.render_resources(n.preflightResources, n.task, (*C.uchar)(data), C.size_t(len(html)),
			stylesheetPointer, C.size_t(len(stylesheetMemory)), resourcePointer,
			C.size_t(len(resourceMemory)), options, features, policy, &result))
	} else if len(resources) != 0 {
		if n.renderResources == nil {
			return nil, errors.New("native library does not support resources")
		}
		var stylesheetPointer *C.local_stylesheet
		if len(stylesheetMemory) != 0 {
			stylesheetPointer = &stylesheetMemory[0]
		}
		status = int(C.render_resources(n.renderResources, n.task, (*C.uchar)(data), C.size_t(len(html)),
			stylesheetPointer, C.size_t(len(stylesheetMemory)), &resourceMemory[0],
			C.size_t(len(resourceMemory)), options, features, policy, &result))
	} else if len(stylesheets) == 0 {
		renderFn := n.render
		if n.preflightMode {
			renderFn = n.preflight
		}
		status = int(C.render(renderFn, n.task, (*C.uchar)(data), C.size_t(len(html)), options, features, policy, &result))
	} else {
		status = int(C.render_stylesheets(n.renderStylesheets, n.task, (*C.uchar)(data), C.size_t(len(html)),
			&stylesheetMemory[0], C.size_t(len(stylesheetMemory)), options, features, policy, &result))
	}

	if result != nil {
		defer C.free_result(n.free, result)
	}
	if status != 0 && !n.preflightMode {
		message := "no diagnostic result"
		if result != nil {
			if diagnostic := C.message(n.message, result); diagnostic != nil {
				message = C.GoString(diagnostic)
			}
		}
		return nil, &RenderError{status, message}
	}
	if result == nil {
		return nil, errors.New("HTML to PDF conversion returned no result")
	}
	if n.preflightMode {
		pointer := C.message(n.preflightJSON, result)
		if pointer == nil {
			return nil, errors.New("preflight returned no JSON report")
		}
		return []byte(C.GoString(pointer)), nil
	}
	size := uint64(C.pdf_size(n.size, result))
	pointer := C.pdf(n.pdf, result)
	if pointer == nil || size == 0 || size > math.MaxInt32 {
		return nil, errors.New("HTML to PDF conversion returned invalid PDF data")
	}
	return C.GoBytes(unsafe.Pointer(pointer), C.int(size)), nil
}

func makeResources(resources []Resource) ([]C.resource, []unsafe.Pointer, []unsafe.Pointer, []unsafe.Pointer) {
	raw := make([]C.resource, len(resources))
	names := make([]unsafe.Pointer, 0, len(resources))
	mediaTypes := make([]unsafe.Pointer, 0, len(resources))
	data := make([]unsafe.Pointer, 0, len(resources))
	for i, resource := range resources {
		name := C.CString(resource.Name)
		mediaType := C.CString(resource.MediaType)
		bytes := C.CBytes(resource.Data)
		names = append(names, unsafe.Pointer(name))
		mediaTypes = append(mediaTypes, unsafe.Pointer(mediaType))
		data = append(data, bytes)
		raw[i].name = name
		raw[i].media_type = mediaType
		raw[i].bytes = (*C.uchar)(bytes)
		raw[i].byte_size = C.size_t(len(resource.Data))
	}
	return raw, names, mediaTypes, data
}

func validateResources(stylesheets []Stylesheet, resources []Resource, options *PDFOptions) error {
	if len(stylesheets) > 256 {
		return errors.New("too many stylesheets")
	}
	stylesheetNames := make(map[string]struct{}, len(stylesheets))
	totalCSS := 0
	for _, stylesheet := range stylesheets {
		if err := validateResourceName(stylesheet.Name); err != nil {
			return fmt.Errorf("invalid stylesheet name %q: %w", stylesheet.Name, err)
		}
		if strings.IndexByte(string(stylesheet.CSS), 0) >= 0 {
			return errors.New("stylesheet contains a NUL byte")
		}
		if len(stylesheet.CSS) > maxSnapshotBytes || totalCSS > maxSnapshotBytes-len(stylesheet.CSS) {
			return errors.New("stylesheet data exceeds 16 MiB budget")
		}
		totalCSS += len(stylesheet.CSS)
		if _, exists := stylesheetNames[stylesheet.Name]; exists {
			return errors.New("duplicate stylesheet name")
		}
		stylesheetNames[stylesheet.Name] = struct{}{}
	}
	if len(resources) > 256 {
		return errors.New("too many resources")
	}
	resourceNames := make(map[string]struct{}, len(resources))
	total, imageTotal, fontTotal, fontCount := 0, 0, 0, 0
	maxImage, maxTotalImage := uint64(8*1024*1024), uint64(32*1024*1024)
	if options != nil {
		maxImage, maxTotalImage = options.MaxImageBytes, options.MaxTotalImageBytes
	}
	for _, resource := range resources {
		if err := validateResourceName(resource.Name); err != nil {
			return fmt.Errorf("invalid resource name %q: %w", resource.Name, err)
		}
		if !validMediaType(resource.MediaType) {
			return fmt.Errorf("invalid resource media type %q", resource.MediaType)
		}
		if _, exists := resourceNames[resource.Name]; exists {
			return errors.New("duplicate resource name")
		}
		resourceNames[resource.Name] = struct{}{}
		if len(resource.Data) > maxResourceBundleBytes || total > maxResourceBundleBytes-len(resource.Data) {
			return errors.New("resource data exceeds 96 MiB budget")
		}
		total += len(resource.Data)
		media := strings.ToLower(resource.MediaType)
		if strings.HasPrefix(media, "image/") {
			if len(resource.Data) == 0 || uint64(len(resource.Data)) >= maxImage ||
				uint64(imageTotal)+uint64(len(resource.Data)) > maxTotalImage {
				return errors.New("image resource exceeds image limits or is empty")
			}
			imageTotal += len(resource.Data)
		}
		if strings.HasPrefix(media, "font/") || strings.HasPrefix(media, "application/font-") || media == "application/vnd.ms-fontobject" {
			fontCount++
			if len(resource.Data) == 0 || len(resource.Data) > maxSnapshotBytes || fontTotal > 64*1024*1024-len(resource.Data) || fontCount > 32 {
				return errors.New("font resource exceeds limits")
			}
			fontTotal += len(resource.Data)
		}
	}
	return nil
}

func validateResourceName(name string) error {
	if name == "" || len(name) > 4096 {
		return errors.New("name must contain 1..4096 bytes")
	}
	if name[0] == '/' || strings.HasPrefix(name, "//") || strings.ContainsAny(name, ":\\?#\x00") {
		return errors.New("name is not a canonical relative URL path")
	}
	for _, component := range strings.Split(name, "/") {
		if component == "" || component == "." || component == ".." {
			return errors.New("name is not canonical")
		}
	}
	return nil
}

func validMediaType(value string) bool {
	if value == "" || len(value) > 1024 || strings.IndexByte(value, 0) >= 0 {
		return false
	}
	pieces := strings.Split(value, "/")
	if len(pieces) != 2 {
		return false
	}
	for _, piece := range pieces {
		if piece == "" {
			return false
		}
		for _, char := range []byte(piece) {
			if !(char >= 'A' && char <= 'Z' || char >= 'a' && char <= 'z' || char >= '0' && char <= '9' || strings.ContainsRune("!#$%&'*+-.^_`|~", rune(char))) {
				return false
			}
		}
	}
	return true
}

func makeStylesheets(stylesheets []Stylesheet) ([]C.local_stylesheet, []unsafe.Pointer, []unsafe.Pointer) {
	raw := make([]C.local_stylesheet, len(stylesheets))
	names := make([]unsafe.Pointer, 0, len(stylesheets))
	css := make([]unsafe.Pointer, 0, len(stylesheets))
	for i, stylesheet := range stylesheets {
		name := C.CString(stylesheet.Name)
		data := C.CBytes(stylesheet.CSS)
		names = append(names, unsafe.Pointer(name))
		css = append(css, data)
		raw[i].name = name
		raw[i].css = (*C.uchar)(data)
		raw[i].css_size = C.size_t(len(stylesheet.CSS))
	}
	return raw, names, css
}

type cStrings []unsafe.Pointer

func (c *cStrings) add(value string) *C.char {
	if value == "" {
		return nil
	}
	pointer := C.CString(value)
	*c = append(*c, unsafe.Pointer(pointer))
	return pointer
}
func (c cStrings) free() {
	for _, pointer := range c {
		C.free(pointer)
	}
}

func applyPDFOptions(raw *C.pdf_options, value PDFOptions, strings *cStrings) {
	raw.struct_size = C.size_t(value.StructSize)
	raw.abi_version = C.uint(value.ABIVersion)
	raw.paper = C.int(value.Paper)
	raw.orientation = C.int(value.Orientation)
	raw.page_width_mm = C.double(value.PageWidthMM)
	raw.page_height_mm = C.double(value.PageHeightMM)
	raw.margin_top_mm = C.double(value.MarginTopMM)
	raw.margin_right_mm = C.double(value.MarginRightMM)
	raw.margin_bottom_mm = C.double(value.MarginBottomMM)
	raw.margin_left_mm = C.double(value.MarginLeftMM)
	raw.font_family = strings.add(value.FontFamily)
	raw.font_size_pt = C.double(value.FontSizePT)
	raw.line_height = C.double(value.LineHeight)
	for i := range value.TextColor {
		raw.text_color[i] = C.double(value.TextColor[i])
	}
	for i := range value.PageBackground {
		raw.page_background[i] = C.double(value.PageBackground[i])
	}
	raw.print_backgrounds = boolC(value.PrintBackgrounds)
	raw.print_fixed_elements = boolC(value.PrintFixedElements)
	raw.css_override = strings.add(value.CSSOverride)
	raw.title = strings.add(value.Title)
	raw.author = strings.add(value.Author)
	raw.subject = strings.add(value.Subject)
	raw.keywords = strings.add(value.Keywords)
	raw.creator = strings.add(value.Creator)
	raw.creation_date = strings.add(value.CreationDate)
	raw.modification_date = strings.add(value.ModificationDate)
	raw.include_dates = boolC(value.IncludeDates)
	raw.pdf_version = C.int(value.PDFVersion)
	raw.compression = C.int(value.Compression)
	raw.linearize = boolC(value.Linearize)
	raw.max_input_bytes = C.size_t(value.MaxInputBytes)
	raw.max_image_bytes = C.size_t(value.MaxImageBytes)
	raw.max_total_image_bytes = C.size_t(value.MaxTotalImageBytes)
	raw.max_image_pixels = C.size_t(value.MaxImagePixels)
	raw.max_total_image_pixels = C.size_t(value.MaxTotalImagePixels)
	raw.max_image_dimension = C.uint(value.MaxImageDimension)
	raw.allow_local_images = boolC(value.AllowLocalImages)
	raw.allow_data_images = boolC(value.AllowDataImages)
}

func applyPDFFeatures(raw *C.pdf_features, value PDFFeatures, strings *cStrings) {
	raw.struct_size = C.size_t(value.StructSize)
	raw.abi_version = C.uint(value.ABIVersion)
	raw.object_streams = C.int(value.ObjectStreams)
	raw.encryption = C.int(value.Encryption)
	raw.user_password = strings.add(value.UserPassword)
	raw.owner_password = strings.add(value.OwnerPassword)
	raw.allow_copy = boolC(value.AllowCopy)
	raw.allow_modify = boolC(value.AllowModify)
	raw.printing = C.int(value.Printing)
	raw.encrypt_metadata = boolC(value.EncryptMetadata)
	raw.conformance = C.int(value.Conformance)
}

func applyPolicy(raw *C.render_policy, value RenderPolicy, strings *cStrings) {
	raw.struct_size = C.size_t(value.StructSize)
	raw.abi_version = C.uint(value.ABIVersion)
	raw.timeout_ms = C.uint(value.TimeoutMS)
	raw.max_memory_bytes = C.size_t(value.MaxMemoryBytes)
	raw.max_output_bytes = C.size_t(value.MaxOutputBytes)
	raw.max_nodes = C.size_t(value.MaxNodes)
	raw.max_depth = C.size_t(value.MaxDepth)
	raw.max_pages = C.size_t(value.MaxPages)
	raw.strict_css = boolC(value.StrictCSS)
	raw.strict_fonts = boolC(value.StrictFonts)
	raw.require_sandbox = boolC(value.RequireSandbox)
	raw.worker_path = strings.add(value.WorkerPath)
}

func boolC(value bool) C.uint {
	if value {
		return 1
	}
	return 0
}

func (n *nativeBackend) DefaultPDFOptions() (PDFOptions, error) {
	var raw C.pdf_options
	C.init_options(n.initOptions, &raw)
	return readPDFOptions(&raw), nil
}

func (n *nativeBackend) DefaultPDFFeatures() (PDFFeatures, error) {
	var raw C.pdf_features
	C.init_features(n.initFeatures, &raw)
	return readPDFFeatures(&raw), nil
}

func (n *nativeBackend) DefaultRenderPolicy() (RenderPolicy, error) {
	return readPolicy(&n.policy), nil
}

func readPDFOptions(v *C.pdf_options) PDFOptions {
	return PDFOptions{
		StructSize: uint64(v.struct_size), ABIVersion: uint32(v.abi_version),
		Paper: Paper(v.paper), Orientation: Orientation(v.orientation),
		PageWidthMM: float64(v.page_width_mm), PageHeightMM: float64(v.page_height_mm),
		MarginTopMM: float64(v.margin_top_mm), MarginRightMM: float64(v.margin_right_mm),
		MarginBottomMM: float64(v.margin_bottom_mm), MarginLeftMM: float64(v.margin_left_mm),
		FontFamily: goString(v.font_family), FontSizePT: float64(v.font_size_pt), LineHeight: float64(v.line_height),
		TextColor:        [4]float64{float64(v.text_color[0]), float64(v.text_color[1]), float64(v.text_color[2]), float64(v.text_color[3])},
		PageBackground:   [4]float64{float64(v.page_background[0]), float64(v.page_background[1]), float64(v.page_background[2]), float64(v.page_background[3])},
		PrintBackgrounds: v.print_backgrounds != 0, PrintFixedElements: v.print_fixed_elements != 0,
		CSSOverride: goString(v.css_override), Title: goString(v.title), Author: goString(v.author),
		Subject: goString(v.subject), Keywords: goString(v.keywords), Creator: goString(v.creator),
		CreationDate: goString(v.creation_date), ModificationDate: goString(v.modification_date),
		IncludeDates: v.include_dates != 0, PDFVersion: PDFVersion(v.pdf_version), Compression: Compression(v.compression),
		Linearize: v.linearize != 0, MaxInputBytes: uint64(v.max_input_bytes), MaxImageBytes: uint64(v.max_image_bytes),
		MaxTotalImageBytes: uint64(v.max_total_image_bytes), MaxImagePixels: uint64(v.max_image_pixels),
		MaxTotalImagePixels: uint64(v.max_total_image_pixels), MaxImageDimension: uint32(v.max_image_dimension),
		AllowLocalImages: v.allow_local_images != 0, AllowDataImages: v.allow_data_images != 0,
	}
}

func readPDFFeatures(v *C.pdf_features) PDFFeatures {
	return PDFFeatures{
		StructSize: uint64(v.struct_size), ABIVersion: uint32(v.abi_version),
		ObjectStreams: ObjectStreams(v.object_streams), Encryption: Encryption(v.encryption),
		UserPassword: goString(v.user_password), OwnerPassword: goString(v.owner_password),
		AllowCopy: v.allow_copy != 0, AllowModify: v.allow_modify != 0,
		Printing: Printing(v.printing), EncryptMetadata: v.encrypt_metadata != 0,
		Conformance: Conformance(v.conformance),
	}
}

func readPolicy(v *C.render_policy) RenderPolicy {
	return RenderPolicy{
		StructSize: uint64(v.struct_size), ABIVersion: uint32(v.abi_version),
		TimeoutMS: uint32(v.timeout_ms), MaxMemoryBytes: uint64(v.max_memory_bytes),
		MaxOutputBytes: uint64(v.max_output_bytes), MaxNodes: uint64(v.max_nodes),
		MaxDepth: uint64(v.max_depth), MaxPages: uint64(v.max_pages),
		StrictCSS: v.strict_css != 0, StrictFonts: v.strict_fonts != 0,
		RequireSandbox: v.require_sandbox != 0, WorkerPath: goString(v.worker_path),
	}
}

func goString(value *C.char) string {
	if value == nil {
		return ""
	}
	return C.GoString(value)
}

func (n *nativeBackend) Cancel() error {
	if n.task == nil {
		return errors.New("native backend is closed")
	}
	status := int(C.task_call(n.cancel, n.task))
	if status != 0 {
		return &RenderError{status, "could not cancel render task"}
	}
	return nil
}

func (n *nativeBackend) SetTimeout(ms uint32) { n.policy.timeout_ms = C.uint(ms) }

func (n *nativeBackend) Close() error {
	if n.task != nil {
		status := int(C.task_call(n.freeTask, n.task))
		if status != 0 {
			return &RenderError{status, "could not free render task"}
		}
		n.task = nil
	}
	C.free(n.workerPath)
	n.workerPath = nil
	if C.library_close(n.handle) != 0 {
		return fmt.Errorf("close library: %s", C.GoString(C.library_error()))
	}
	return nil
}
