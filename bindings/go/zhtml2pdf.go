package zhtml2pdf

/*
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>
#include <stdint.h>

typedef struct {
	size_t struct_size; unsigned int abi_version; unsigned int timeout_ms;
	size_t max_memory_bytes; size_t max_output_bytes; size_t max_nodes;
	size_t max_depth; size_t max_pages; unsigned int strict_css;
	unsigned int strict_fonts; unsigned int require_sandbox; const char *worker_path;
} render_policy;
static int init_policy(void *fn, render_policy *policy) {
	return ((int (*)(render_policy *, size_t))fn)(policy, sizeof(*policy));
}
static void *create_task(void *fn) { return ((void *(*)(void))fn)(); }
static int task_call(void *fn, void *task) { return ((int (*)(void *))fn)(task); }
static int render(void *fn, void *task, const unsigned char *html, size_t size,
	render_policy *policy, void **result) {
	return ((int (*)(void *, const unsigned char *, size_t, const void *, const void *,
		const render_policy *, void **))fn)(task, html, size, NULL, NULL, policy, result);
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
	"errors"
	"fmt"
	"math"
	"strings"
	"sync"
	"unsafe"
)

type RenderError struct {
	Status  int
	Message string
}

func (e *RenderError) Error() string {
	return fmt.Sprintf("HTML to PDF conversion failed (status %d): %s", e.Status, e.Message)
}

type backend interface {
	Render(html []byte) ([]byte, error)
	Close() error
	Cancel() error
	SetTimeout(uint32)
}

type Converter struct {
	mu      sync.Mutex
	taskMu  sync.Mutex
	backend backend
	closed  bool
}

func New(libraryPath string) (*Converter, error) {
	return NewWithWorker(libraryPath, "")
}

func NewWithWorker(libraryPath, workerPath string) (*Converter, error) {
	native, err := openNative(libraryPath, workerPath)
	if err != nil {
		return nil, err
	}
	return &Converter{backend: native}, nil
}

func (c *Converter) Convert(html string) ([]byte, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed {
		return nil, errors.New("converter is closed")
	}
	return c.backend.Render([]byte(html))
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
	handle, task, workerPath                                               unsafe.Pointer
	policy                                                                 C.render_policy
	initPolicy, create, cancel, freeTask, render, pdf, size, message, free unsafe.Pointer
}

func openNative(path, workerPath string) (*nativeBackend, error) {
	if strings.ContainsRune(path, 0) || strings.ContainsRune(workerPath, 0) {
		return nil, errors.New("library or worker path contains a NUL byte")
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))
	handle := C.dlopen(cPath, C.RTLD_NOW|C.RTLD_LOCAL)
	if handle == nil {
		return nil, fmt.Errorf("open %s: %s", path, C.GoString(C.dlerror()))
	}
	native := &nativeBackend{handle: handle}
	symbols := []struct {
		name string
		dst  *unsafe.Pointer
	}{
		{"zhtml2pdf_render_policy_init", &native.initPolicy},
		{"zhtml2pdf_task_create", &native.create},
		{"zhtml2pdf_task_cancel", &native.cancel},
		{"zhtml2pdf_task_free", &native.freeTask},
		{"zhtml2pdf_render", &native.render},
		{"zhtml2pdf_result_pdf", &native.pdf},
		{"zhtml2pdf_result_pdf_size", &native.size},
		{"zhtml2pdf_result_message", &native.message},
		{"zhtml2pdf_result_free", &native.free},
	}
	for _, symbol := range symbols {
		name := C.CString(symbol.name)
		*symbol.dst = C.dlsym(handle, name)
		C.free(unsafe.Pointer(name))
		if *symbol.dst == nil {
			message := C.GoString(C.dlerror())
			C.dlclose(handle)
			return nil, fmt.Errorf("resolve %s: %s", symbol.name, message)
		}
	}
	status := int(C.init_policy(native.initPolicy, &native.policy))
	if status != 0 {
		C.dlclose(handle)
		return nil, &RenderError{status, "incompatible render policy ABI"}
	}
	if workerPath != "" {
		native.workerPath = unsafe.Pointer(C.CString(workerPath))
		native.policy.worker_path = (*C.char)(native.workerPath)
	}
	native.task = C.create_task(native.create)
	if native.task == nil {
		C.free(native.workerPath)
		C.dlclose(handle)
		return nil, errors.New("could not allocate render task")
	}
	return native, nil
}

func (n *nativeBackend) Render(html []byte) ([]byte, error) {
	if n.task == nil {
		return nil, errors.New("native backend is closed")
	}
	data := C.CBytes(html)
	defer C.free(data)
	var result unsafe.Pointer
	status := int(C.render(n.render, n.task, (*C.uchar)(data), C.size_t(len(html)), &n.policy, &result))
	if result != nil {
		defer C.free_result(n.free, result)
	}
	if status != 0 {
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
	size := uint64(C.pdf_size(n.size, result))
	pointer := C.pdf(n.pdf, result)
	if pointer == nil || size == 0 || size > math.MaxInt32 {
		return nil, errors.New("HTML to PDF conversion returned invalid PDF data")
	}
	return C.GoBytes(unsafe.Pointer(pointer), C.int(size)), nil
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
	if C.dlclose(n.handle) != 0 {
		return fmt.Errorf("close library: %s", C.GoString(C.dlerror()))
	}
	return nil
}
