package zhtml2pdf

/*
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>
#include <stdint.h>

typedef void (*init_fn)(void);
typedef void (*convert_fn)(const char *, const char *, const char *);
typedef unsigned char *(*content_fn)(void);
typedef int (*size_fn)(void);

static void *open_library(const char *path) {
	return dlopen(path, RTLD_NOW | RTLD_LOCAL);
}
static void call_void(void *symbol) { ((init_fn)symbol)(); }
static void call_convert(void *symbol, const char *input, const char *settings, const char *css) {
	((convert_fn)symbol)(input, settings, css);
}
static unsigned char *call_content(void *symbol) { return ((content_fn)symbol)(); }
static int call_size(void *symbol) { return ((size_fn)symbol)(); }
static void call_timeout(void *symbol, uint32_t timeout) {
	((void (*)(uint32_t))symbol)(timeout);
}
*/
import "C"

import (
	"errors"
	"fmt"
	"runtime"
	"sync"
	"unsafe"
)

type backend interface {
	Init()
	Deinit()
	Convert(input, settings, css string) int
	Content(size int) ([]byte, error)
	Free()
	Cancel()
	SetTimeout(time uint32)
}

type Converter struct {
	mu      sync.Mutex
	backend backend
	closed  bool
}

func New(libraryPath string) (*Converter, error) {
	native, err := openNative(libraryPath)
	if err != nil {
		return nil, err
	}
	return newConverter(native)
}

func newConverter(native backend) (*Converter, error) {
	native.Init()
	return &Converter{backend: native}, nil
}

func (c *Converter) Convert(input, settings, css string) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return "", errors.New("converter is closed")
	}

	size := c.backend.Convert(input, settings, css)
	if size <= 0 {
		return "", errors.New("HTML to PDF conversion failed")
	}
	data, err := c.backend.Content(size)
	if err != nil {
		c.backend.Free()
		return "", err
	}
	c.backend.Free()
	return string(data), nil
}

func (c *Converter) Close() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return nil
	}

	c.closed = true
	c.backend.Deinit()
	return nil
}

func (c *Converter) Cancel() {
	c.backend.Cancel()
}

func (c *Converter) SetTimeout(ms uint32) error {
	if ms == 0 {
		return errors.New("timeout must be positive")
	}
	c.backend.SetTimeout(ms)
	return nil
}

type nativeBackend struct {
	handle                                                         unsafe.Pointer
	init, deinit, convert, content, size, free, cancel, setTimeout unsafe.Pointer
}

func openNative(path string) (*nativeBackend, error) {
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	handle := C.open_library(cPath)
	if handle == nil {
		return nil, fmt.Errorf("open %s: %s", path, C.GoString(C.dlerror()))
	}
	native := &nativeBackend{handle: handle}
	symbols := []struct {
		name string
		dst  *unsafe.Pointer
	}{
		{"init_zhtml2pdf", &native.init},
		{"deinit_zhtml2pdf", &native.deinit},
		{"zhtml2pdf", &native.convert},
		{"zhtml2pdf_base64_content", &native.content},
		{"zhtml2pdf_base64_content_size", &native.size},
		{"zhtml2pdf_base64_content_free", &native.free},
		{"zhtml2pdf_cancel", &native.cancel},
		{"zhtml2pdf_set_timeout_ms", &native.setTimeout},
	}
	for _, symbol := range symbols {
		cName := C.CString(symbol.name)
		*symbol.dst = C.dlsym(handle, cName)
		C.free(unsafe.Pointer(cName))
		if *symbol.dst == nil {
			native.close()
			return nil, fmt.Errorf("resolve %s: %s", symbol.name, C.GoString(C.dlerror()))
		}
	}
	runtime.SetFinalizer(native, (*nativeBackend).close)
	return native, nil
}

func (n *nativeBackend) Init()   { C.call_void(n.init) }
func (n *nativeBackend) Deinit() { C.call_void(n.deinit) }
func (n *nativeBackend) Convert(input, settings, css string) int {
	cInput := C.CString(input)
	defer C.free(unsafe.Pointer(cInput))
	var cSettings, cCSS *C.char
	if settings != "" {
		cSettings = C.CString(settings)
		defer C.free(unsafe.Pointer(cSettings))
	}
	if css != "" {
		cCSS = C.CString(css)
		defer C.free(unsafe.Pointer(cCSS))
	}
	C.call_convert(n.convert, cInput, cSettings, cCSS)
	return int(C.call_size(n.size))
}
func (n *nativeBackend) Content(size int) ([]byte, error) {
	content := C.call_content(n.content)
	if content == nil {
		return nil, errors.New("HTML to PDF conversion returned no data")
	}
	return C.GoBytes(unsafe.Pointer(content), C.int(size)), nil
}
func (n *nativeBackend) Free()   { C.call_void(n.free) }
func (n *nativeBackend) Cancel() { C.call_void(n.cancel) }
func (n *nativeBackend) SetTimeout(ms uint32) {
	C.call_timeout(n.setTimeout, C.uint32_t(ms))
}
func (n *nativeBackend) close() {
	if n.handle != nil {
		C.dlclose(n.handle)
		n.handle = nil
	}
}
