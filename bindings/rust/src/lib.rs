use libloading::Library;
use std::ffi::CString;
use std::os::raw::{c_char, c_int};
use std::path::Path;
use std::slice;
use std::sync::Mutex;

pub trait Backend: Send {
    fn init(&self);
    fn deinit(&self);
    fn convert(
        &self,
        input: &str,
        settings: Option<&str>,
        css: Option<&str>,
    ) -> Result<usize, String>;
    fn content(&self, size: usize) -> Result<Vec<u8>, String>;
    fn free(&self);
    fn cancel(&self);
    fn set_timeout(&self, timeout_ms: u32);
}

pub struct Converter {
    backend: Mutex<Option<Box<dyn Backend>>>,
}

impl Converter {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, String> {
        let native = NativeBackend::open(path)?;
        Ok(Self::from_backend(Box::new(native)))
    }

    fn from_backend(backend: Box<dyn Backend>) -> Self {
        backend.init();
        Self {
            backend: Mutex::new(Some(backend)),
        }
    }

    pub fn convert(
        &self,
        input: &str,
        settings: Option<&str>,
        css: Option<&str>,
    ) -> Result<String, String> {
        let backend = self.backend.lock().map_err(|_| "converter lock poisoned")?;
        let backend = backend.as_ref().ok_or("converter is closed")?;
        let size = backend.convert(input, settings, css)?;
        if size == 0 {
            return Err("HTML to PDF conversion failed".into());
        }
        let result = backend.content(size);
        backend.free();
        String::from_utf8(result?).map_err(|_| "conversion returned non-UTF-8 Base64".into())
    }

    pub fn close(&self) -> Result<(), String> {
        let mut backend = self.backend.lock().map_err(|_| "converter lock poisoned")?;
        if let Some(backend) = backend.take() {
            backend.deinit();
        }
        Ok(())
    }

    pub fn cancel(&self) -> Result<(), String> {
        let backend = self.backend.lock().map_err(|_| "converter lock poisoned")?;
        backend.as_ref().ok_or("converter is closed")?.cancel();
        Ok(())
    }

    pub fn set_timeout(&self, timeout_ms: u32) -> Result<(), String> {
        if timeout_ms == 0 {
            return Err("timeout must be positive".into());
        }
        let backend = self.backend.lock().map_err(|_| "converter lock poisoned")?;
        backend
            .as_ref()
            .ok_or("converter is closed")?
            .set_timeout(timeout_ms);
        Ok(())
    }
}

struct NativeBackend {
    _library: Library,
    init: unsafe extern "C" fn(),
    deinit: unsafe extern "C" fn(),
    convert: unsafe extern "C" fn(*const c_char, *const c_char, *const c_char),
    content: unsafe extern "C" fn() -> *const u8,
    size: unsafe extern "C" fn() -> c_int,
    free: unsafe extern "C" fn(),
    cancel: unsafe extern "C" fn(),
    set_timeout: unsafe extern "C" fn(u32),
}

impl NativeBackend {
    fn open(path: impl AsRef<Path>) -> Result<Self, String> {
        unsafe {
            let library = Library::new(path.as_ref()).map_err(|e| e.to_string())?;
            let value = Self {
                init: *library
                    .get(b"init_zhtml2pdf\0")
                    .map_err(|e| e.to_string())?,
                deinit: *library
                    .get(b"deinit_zhtml2pdf\0")
                    .map_err(|e| e.to_string())?,
                convert: *library.get(b"zhtml2pdf\0").map_err(|e| e.to_string())?,
                content: *library
                    .get(b"zhtml2pdf_base64_content\0")
                    .map_err(|e| e.to_string())?,
                size: *library
                    .get(b"zhtml2pdf_base64_content_size\0")
                    .map_err(|e| e.to_string())?,
                free: *library
                    .get(b"zhtml2pdf_base64_content_free\0")
                    .map_err(|e| e.to_string())?,
                cancel: *library
                    .get(b"zhtml2pdf_cancel\0")
                    .map_err(|e| e.to_string())?,
                set_timeout: *library
                    .get(b"zhtml2pdf_set_timeout_ms\0")
                    .map_err(|e| e.to_string())?,
                _library: library,
            };
            Ok(value)
        }
    }
}

impl Backend for NativeBackend {
    fn init(&self) {
        unsafe { (self.init)() }
    }
    fn deinit(&self) {
        unsafe { (self.deinit)() }
    }
    fn convert(
        &self,
        input: &str,
        settings: Option<&str>,
        css: Option<&str>,
    ) -> Result<usize, String> {
        let input = CString::new(input).map_err(|_| "input contains a NUL byte")?;
        let settings = settings
            .map(CString::new)
            .transpose()
            .map_err(|_| "settings contain a NUL byte")?;
        let css = css
            .map(CString::new)
            .transpose()
            .map_err(|_| "CSS contains a NUL byte")?;
        unsafe {
            (self.convert)(
                input.as_ptr(),
                settings.as_ref().map_or(std::ptr::null(), |v| v.as_ptr()),
                css.as_ref().map_or(std::ptr::null(), |v| v.as_ptr()),
            );
            Ok((self.size)().max(0) as usize)
        }
    }
    fn content(&self, size: usize) -> Result<Vec<u8>, String> {
        let pointer = unsafe { (self.content)() };
        if pointer.is_null() {
            return Err("HTML to PDF conversion returned no data".into());
        }
        Ok(unsafe { slice::from_raw_parts(pointer, size) }.to_vec())
    }
    fn free(&self) {
        unsafe { (self.free)() }
    }
    fn cancel(&self) {
        unsafe { (self.cancel)() }
    }
    fn set_timeout(&self, timeout_ms: u32) {
        unsafe { (self.set_timeout)(timeout_ms) }
    }
}

impl Drop for Converter {
    fn drop(&mut self) {
        let _ = self.close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    struct FakeBackend {
        frees: Arc<AtomicUsize>,
        deinits: Arc<AtomicUsize>,
    }
    impl Backend for FakeBackend {
        fn init(&self) {}
        fn deinit(&self) {
            self.deinits.fetch_add(1, Ordering::SeqCst);
        }
        fn convert(&self, _: &str, _: Option<&str>, _: Option<&str>) -> Result<usize, String> {
            Ok(4)
        }
        fn content(&self, _: usize) -> Result<Vec<u8>, String> {
            Ok(b"UERG".to_vec())
        }
        fn free(&self) {
            self.frees.fetch_add(1, Ordering::SeqCst);
        }
        fn cancel(&self) {}
        fn set_timeout(&self, _: u32) {}
    }

    #[test]
    fn copies_and_frees_result() {
        let frees = Arc::new(AtomicUsize::new(0));
        let converter = Converter::from_backend(Box::new(FakeBackend {
            frees: frees.clone(),
            deinits: Arc::new(AtomicUsize::new(0)),
        }));
        assert_eq!(
            converter.convert("file:///input.html", None, None).unwrap(),
            "UERG"
        );
        assert_eq!(frees.load(Ordering::SeqCst), 1);
    }
}
