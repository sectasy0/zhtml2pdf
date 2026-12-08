use libloading::Library;
use std::ffi::{c_char, c_int, c_void, CString};
use std::mem::{size_of, MaybeUninit};
use std::path::Path;
use std::ptr;
use std::slice;
use std::sync::{Mutex, RwLock};

pub trait Backend: Send + Sync {
    fn render(&self, html: &[u8]) -> Result<Vec<u8>, String>;
    fn close(&mut self) -> Result<(), String>;
    fn cancel(&self) -> Result<(), String>;
    fn set_timeout(&self, timeout_ms: u32) -> Result<(), String>;
}

pub struct Converter {
    backend: RwLock<Option<Box<dyn Backend>>>,
    rendering: Mutex<()>,
}

impl Converter {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, String> {
        Self::open_with_worker(path, None)
    }

    pub fn open_with_worker(
        path: impl AsRef<Path>,
        worker_path: Option<&str>,
    ) -> Result<Self, String> {
        Ok(Self::from_backend(Box::new(NativeBackend::open(
            path,
            worker_path,
        )?)))
    }

    fn from_backend(backend: Box<dyn Backend>) -> Self {
        Self {
            backend: RwLock::new(Some(backend)),
            rendering: Mutex::new(()),
        }
    }

    pub fn convert(&self, html: &str) -> Result<Vec<u8>, String> {
        let _rendering = self
            .rendering
            .lock()
            .map_err(|_| "converter lock poisoned")?;
        let backend = self.backend.read().map_err(|_| "converter lock poisoned")?;
        backend
            .as_ref()
            .ok_or("converter is closed")?
            .render(html.as_bytes())
    }

    pub fn close(&self) -> Result<(), String> {
        let _rendering = self
            .rendering
            .lock()
            .map_err(|_| "converter lock poisoned")?;
        let mut backend = self
            .backend
            .write()
            .map_err(|_| "converter lock poisoned")?;
        if let Some(value) = backend.as_mut() {
            value.close()?;
            backend.take();
        }
        Ok(())
    }

    pub fn cancel(&self) -> Result<(), String> {
        let backend = self.backend.read().map_err(|_| "converter lock poisoned")?;
        backend.as_ref().ok_or("converter is closed")?.cancel()
    }

    pub fn set_timeout(&self, timeout_ms: u32) -> Result<(), String> {
        if timeout_ms == 0 || timeout_ms > 3_600_000 {
            return Err("timeout must be in 1..3600000".into());
        }
        let _rendering = self
            .rendering
            .lock()
            .map_err(|_| "converter lock poisoned")?;
        let backend = self.backend.read().map_err(|_| "converter lock poisoned")?;
        backend
            .as_ref()
            .ok_or("converter is closed")?
            .set_timeout(timeout_ms)
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct Policy {
    struct_size: usize,
    abi_version: u32,
    timeout_ms: u32,
    max_memory_bytes: usize,
    max_output_bytes: usize,
    max_nodes: usize,
    max_depth: usize,
    max_pages: usize,
    strict_css: u32,
    strict_fonts: u32,
    require_sandbox: u32,
    worker_path: *const c_char,
}

struct NativeBackend {
    _library: Library,
    _worker_path: Option<CString>,
    policy: Mutex<Policy>,
    task: *mut c_void,
    render: unsafe extern "C" fn(
        *mut c_void,
        *const u8,
        usize,
        *const c_void,
        *const c_void,
        *const Policy,
        *mut *mut c_void,
    ) -> c_int,
    pdf: unsafe extern "C" fn(*const c_void) -> *const u8,
    size: unsafe extern "C" fn(*const c_void) -> usize,
    message: unsafe extern "C" fn(*const c_void) -> *const c_char,
    free: unsafe extern "C" fn(*mut c_void),
    cancel: unsafe extern "C" fn(*mut c_void) -> c_int,
    free_task: unsafe extern "C" fn(*mut c_void) -> c_int,
}

// Converter serializes renders and excludes close while render/cancel use the task.
unsafe impl Send for NativeBackend {}
unsafe impl Sync for NativeBackend {}

impl NativeBackend {
    fn open(path: impl AsRef<Path>, worker_path: Option<&str>) -> Result<Self, String> {
        let worker_path = worker_path
            .map(CString::new)
            .transpose()
            .map_err(|_| "worker path contains a NUL byte")?;
        unsafe {
            let library = Library::new(path.as_ref()).map_err(|e| e.to_string())?;
            let init: unsafe extern "C" fn(*mut Policy, usize) -> c_int = *library
                .get(b"zhtml2pdf_render_policy_init\0")
                .map_err(|e| e.to_string())?;
            let create: unsafe extern "C" fn() -> *mut c_void = *library
                .get(b"zhtml2pdf_task_create\0")
                .map_err(|e| e.to_string())?;
            let mut policy = MaybeUninit::<Policy>::uninit();
            let status = init(policy.as_mut_ptr(), size_of::<Policy>());
            if status != 0 {
                return Err(format!(
                    "render policy initialization failed (status {status})"
                ));
            }
            let mut policy = policy.assume_init();
            policy.worker_path = worker_path
                .as_ref()
                .map_or(ptr::null(), |path| path.as_ptr());
            let mut value = Self {
                render: *library
                    .get(b"zhtml2pdf_render\0")
                    .map_err(|e| e.to_string())?,
                pdf: *library
                    .get(b"zhtml2pdf_result_pdf\0")
                    .map_err(|e| e.to_string())?,
                size: *library
                    .get(b"zhtml2pdf_result_pdf_size\0")
                    .map_err(|e| e.to_string())?,
                message: *library
                    .get(b"zhtml2pdf_result_message\0")
                    .map_err(|e| e.to_string())?,
                free: *library
                    .get(b"zhtml2pdf_result_free\0")
                    .map_err(|e| e.to_string())?,
                cancel: *library
                    .get(b"zhtml2pdf_task_cancel\0")
                    .map_err(|e| e.to_string())?,
                free_task: *library
                    .get(b"zhtml2pdf_task_free\0")
                    .map_err(|e| e.to_string())?,
                _library: library,
                _worker_path: worker_path,
                policy: Mutex::new(policy),
                task: ptr::null_mut(),
            };
            value.task = create();
            if value.task.is_null() {
                return Err("could not allocate render task".into());
            }
            Ok(value)
        }
    }
}

struct ResultGuard {
    pointer: *mut c_void,
    free: unsafe extern "C" fn(*mut c_void),
}

impl Drop for ResultGuard {
    fn drop(&mut self) {
        if !self.pointer.is_null() {
            unsafe { (self.free)(self.pointer) }
        }
    }
}

impl Backend for NativeBackend {
    fn render(&self, html: &[u8]) -> Result<Vec<u8>, String> {
        let policy = *self.policy.lock().map_err(|_| "policy lock poisoned")?;
        let mut result = ResultGuard {
            pointer: ptr::null_mut(),
            free: self.free,
        };
        let status = unsafe {
            (self.render)(
                self.task,
                html.as_ptr(),
                html.len(),
                ptr::null(),
                ptr::null(),
                &policy,
                &mut result.pointer,
            )
        };
        if status != 0 {
            let message = if result.pointer.is_null() {
                ptr::null()
            } else {
                unsafe { (self.message)(result.pointer) }
            };
            let message = if message.is_null() {
                "no diagnostic result".into()
            } else {
                unsafe { std::ffi::CStr::from_ptr(message) }.to_string_lossy()
            };
            return Err(format!(
                "HTML to PDF conversion failed (status {status}): {message}"
            ));
        }
        if result.pointer.is_null() {
            return Err("HTML to PDF conversion returned no result".into());
        }
        let size = unsafe { (self.size)(result.pointer) };
        let pdf = unsafe { (self.pdf)(result.pointer) };
        if pdf.is_null() || size == 0 || size > isize::MAX as usize {
            return Err("HTML to PDF conversion returned invalid PDF data".into());
        }
        Ok(unsafe { slice::from_raw_parts(pdf, size) }.to_vec())
    }

    fn close(&mut self) -> Result<(), String> {
        if !self.task.is_null() {
            let status = unsafe { (self.free_task)(self.task) };
            if status != 0 {
                return Err(format!("could not free render task (status {status})"));
            }
            self.task = ptr::null_mut();
        }
        Ok(())
    }

    fn cancel(&self) -> Result<(), String> {
        let status = unsafe { (self.cancel)(self.task) };
        if status != 0 {
            return Err(format!("could not cancel render task (status {status})"));
        }
        Ok(())
    }

    fn set_timeout(&self, timeout_ms: u32) -> Result<(), String> {
        self.policy
            .lock()
            .map_err(|_| "policy lock poisoned")?
            .timeout_ms = timeout_ms;
        Ok(())
    }
}

impl Drop for NativeBackend {
    fn drop(&mut self) {
        if let Err(error) = self.close() {
            eprintln!("zhtml2pdf cleanup failed: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;
    use std::sync::Arc;
    use std::time::Duration;

    struct FakeBackend {
        closes: Arc<AtomicUsize>,
    }
    impl Backend for FakeBackend {
        fn render(&self, html: &[u8]) -> Result<Vec<u8>, String> {
            assert_eq!(html, "<p>Żółć</p>".as_bytes());
            Ok(b"%PDF-\0\xff".to_vec())
        }
        fn close(&mut self) -> Result<(), String> {
            self.closes.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
        fn cancel(&self) -> Result<(), String> {
            Ok(())
        }
        fn set_timeout(&self, _: u32) -> Result<(), String> {
            Ok(())
        }
    }

    #[test]
    fn converts_html_to_binary_pdf_and_closes_once() {
        let closes = Arc::new(AtomicUsize::new(0));
        let converter = Converter::from_backend(Box::new(FakeBackend {
            closes: closes.clone(),
        }));
        assert_eq!(converter.convert("<p>Żółć</p>").unwrap(), b"%PDF-\0\xff");
        converter.close().unwrap();
        converter.close().unwrap();
        assert_eq!(closes.load(Ordering::SeqCst), 1);
        assert!(converter.convert("<p>Closed</p>").is_err());
    }

    struct BlockingBackend {
        entered: mpsc::Sender<()>,
        cancelled: Mutex<mpsc::Receiver<()>>,
        cancel: mpsc::Sender<()>,
    }

    impl Backend for BlockingBackend {
        fn render(&self, _: &[u8]) -> Result<Vec<u8>, String> {
            self.entered.send(()).unwrap();
            self.cancelled
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(2))
                .map_err(|_| "cancellation blocked behind render")?;
            Err("cancelled (status 4)".into())
        }
        fn cancel(&self) -> Result<(), String> {
            self.cancel.send(()).map_err(|error| error.to_string())
        }
        fn close(&mut self) -> Result<(), String> {
            Ok(())
        }
        fn set_timeout(&self, _: u32) -> Result<(), String> {
            Ok(())
        }
    }

    #[test]
    fn cancellation_does_not_wait_for_the_render_lock() {
        let (entered_tx, entered_rx) = mpsc::channel();
        let (cancel_tx, cancel_rx) = mpsc::channel();
        let converter = Arc::new(Converter::from_backend(Box::new(BlockingBackend {
            entered: entered_tx,
            cancelled: Mutex::new(cancel_rx),
            cancel: cancel_tx,
        })));
        let rendering = converter.clone();
        let thread = std::thread::spawn(move || rendering.convert("<p>Cancel</p>"));
        entered_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        converter.cancel().unwrap();
        assert!(thread.join().unwrap().unwrap_err().contains("status 4"));
        converter.close().unwrap();
    }

    #[test]
    fn native_renderer_returns_raw_pdf_and_cancellation_status() {
        let Ok(library) = std::env::var("ZHTML2PDF_LIBRARY") else {
            return;
        };
        let worker = std::env::var("ZHTML2PDF_WORKER").unwrap();
        let converter = Converter::open_with_worker(library, Some(&worker)).unwrap();
        let html = std::fs::read_to_string(std::env::var("ZHTML2PDF_FIXTURE").unwrap()).unwrap();
        let pdf = converter.convert(&html).unwrap();
        assert!(pdf.starts_with(b"%PDF-"));
        std::fs::write(
            std::path::Path::new(&std::env::var("ZHTML2PDF_OUTPUT").unwrap()).join("rust.pdf"),
            pdf,
        )
        .unwrap();
        converter.cancel().unwrap();
        assert!(converter.convert(&html).unwrap_err().contains("status 4"));
        converter.close().unwrap();
    }
}
