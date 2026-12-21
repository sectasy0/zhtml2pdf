use libloading::Library;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::mem::{size_of, MaybeUninit};
use std::path::Path;
use std::ptr;
use std::slice;
use std::sync::{Mutex, RwLock};

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Paper {
    Auto = 0,
    A4 = 1,
    A5 = 2,
    Letter = 3,
    Legal = 4,
    Custom = 5,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Orientation {
    Auto = 0,
    Portrait = 1,
    Landscape = 2,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PdfVersion {
    Auto = 0,
    V1_4 = 1,
    V1_5 = 2,
    V1_6 = 3,
    V1_7 = 4,
    V2_0 = 5,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Compression {
    Preserve = 0,
    Compress = 1,
    Uncompressed = 2,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ObjectStreams {
    Preserve = 0,
    Disable = 1,
    Generate = 2,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Encryption {
    None = 0,
    Aes256 = 1,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Printing {
    Full = 0,
    LowResolution = 1,
    None = 2,
}

#[repr(i32)]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Conformance {
    None = 0,
    PdfA2B = 1,
    PdfUa1 = 2,
    PdfA2BPdfUa1 = 3,
    PdfX4 = 4,
}

pub type PDFVersion = PdfVersion;

#[derive(Clone, Debug, PartialEq)]
pub struct PdfOptions {
    pub struct_size: usize,
    pub abi_version: u32,
    pub paper: Paper,
    pub orientation: Orientation,
    pub page_width_mm: f64,
    pub page_height_mm: f64,
    pub margin_top_mm: f64,
    pub margin_right_mm: f64,
    pub margin_bottom_mm: f64,
    pub margin_left_mm: f64,
    pub font_family: String,
    pub font_size_pt: f64,
    pub line_height: f64,
    pub text_color: [f64; 4],
    pub page_background: [f64; 4],
    pub print_backgrounds: bool,
    pub print_fixed_elements: bool,
    pub css_override: String,
    pub title: String,
    pub author: String,
    pub subject: String,
    pub keywords: String,
    pub creator: String,
    pub creation_date: String,
    pub modification_date: String,
    pub include_dates: bool,
    pub pdf_version: PdfVersion,
    pub compression: Compression,
    pub linearize: bool,
    pub max_input_bytes: usize,
    pub max_image_bytes: usize,
    pub max_total_image_bytes: usize,
    pub max_image_pixels: usize,
    pub max_total_image_pixels: usize,
    pub max_image_dimension: u32,
    pub allow_local_images: bool,
    pub allow_data_images: bool,
}

pub type PDFOptions = PdfOptions;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PdfFeatures {
    pub struct_size: usize,
    pub abi_version: u32,
    pub object_streams: ObjectStreams,
    pub encryption: Encryption,
    pub user_password: String,
    pub owner_password: String,
    pub allow_copy: bool,
    pub allow_modify: bool,
    pub printing: Printing,
    pub encrypt_metadata: bool,
    pub conformance: Conformance,
}

pub type PDFFeatures = PdfFeatures;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderPolicy {
    pub struct_size: usize,
    pub abi_version: u32,
    pub timeout_ms: u32,
    pub max_memory_bytes: usize,
    pub max_output_bytes: usize,
    pub max_nodes: usize,
    pub max_depth: usize,
    pub max_pages: usize,
    pub strict_css: bool,
    pub strict_fonts: bool,
    pub require_sandbox: bool,
    pub worker_path: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Stylesheet {
    pub name: String,
    pub css: Vec<u8>,
}

pub type StylesheetSnapshot = Stylesheet;
pub type LocalStylesheet = Stylesheet;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Resource {
    pub name: String,
    pub media_type: String,
    pub data: Vec<u8>,
}

#[derive(Clone, Debug, Default)]
pub struct ConversionSettings {
    pub options: Option<PdfOptions>,
    pub features: Option<PdfFeatures>,
    pub policy: Option<RenderPolicy>,
    pub stylesheets: Vec<Stylesheet>,
    pub resources: Vec<Resource>,
}

pub type RenderSettings = ConversionSettings;

pub trait Backend: Send + Sync {
    fn render(&self, html: &[u8]) -> Result<Vec<u8>, String>;
    fn render_with_settings(
        &self,
        html: &[u8],
        _settings: &ConversionSettings,
    ) -> Result<Vec<u8>, String> {
        self.render(html)
    }
    fn preflight_with_settings(&self, _html: &[u8], _settings: &ConversionSettings) -> Result<String, String> {
        Err("backend does not support preflight".into())
    }
    fn default_pdf_options(&self) -> Result<PdfOptions, String> {
        Err("backend does not support PDF options".into())
    }
    fn default_pdf_features(&self) -> Result<PdfFeatures, String> {
        Err("backend does not support PDF features".into())
    }
    fn default_render_policy(&self) -> Result<RenderPolicy, String> {
        Err("backend does not support render policies".into())
    }
    fn close(&mut self) -> Result<(), String>;
    fn cancel(&self) -> Result<(), String>;
    fn set_timeout(&self, timeout_ms: u32) -> Result<(), String>;
}

pub struct Converter {
    backend: RwLock<Option<Box<dyn Backend>>>,
    rendering: Mutex<()>,
}

impl Converter {
    pub fn default_library_path() -> &'static str {
        if cfg!(target_os = "windows") {
            "zhtml2pdf.dll"
        } else if cfg!(target_os = "macos") {
            "libzhtml2pdf.dylib"
        } else {
            "libzhtml2pdf.so"
        }
    }

    pub fn default_worker_path() -> &'static str {
        if cfg!(target_os = "windows") {
            "zhtml2pdf.exe"
        } else {
            "zhtml2pdf"
        }
    }

    pub fn new() -> Result<Self, String> {
        Self::open(Self::default_library_path())
    }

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

    /// Compatibility entry point using native defaults and SetTimeout's policy.
    pub fn convert(&self, html: &str) -> Result<Vec<u8>, String> {
        self.with_rendering(|backend| backend.render(html.as_bytes()))
    }

    pub fn convert_with_settings(
        &self,
        html: &str,
        settings: &ConversionSettings,
    ) -> Result<Vec<u8>, String> {
        Self::validate_settings(settings)?;
        self.with_rendering(|backend| backend.render_with_settings(html.as_bytes(), settings))
    }

    pub fn convert_with_options(
        &self,
        html: &str,
        options: Option<&PdfOptions>,
        features: Option<&PdfFeatures>,
        policy: Option<&RenderPolicy>,
        stylesheets: &[Stylesheet],
    ) -> Result<Vec<u8>, String> {
        let settings = ConversionSettings {
            options: options.cloned(),
            features: features.cloned(),
            policy: policy.cloned(),
            stylesheets: stylesheets.to_vec(),
            resources: Vec::new(),
        };
        self.convert_with_settings(html, &settings)
    }

    pub fn preflight(&self, html: &str, settings: ConversionSettings) -> Result<String, String> {
        self.with_rendering(|backend| backend.preflight_with_settings(html.as_bytes(), &settings))
    }

    fn validate_settings(settings: &ConversionSettings) -> Result<(), String> {
        if settings.stylesheets.len() > 256 {
            return Err("too many stylesheets".into());
        }
        let mut stylesheet_names = std::collections::HashSet::new();
        let mut stylesheet_bytes = 0usize;
        for stylesheet in &settings.stylesheets {
            validate_name(&stylesheet.name)?;
            if stylesheet.css.contains(&0) {
                return Err("stylesheet contains a NUL byte".into());
            }
            let new_total = stylesheet_bytes.checked_add(stylesheet.css.len());
            if !stylesheet_names.insert(&stylesheet.name)
                || stylesheet.css.len() > 16 * 1024 * 1024
                || !matches!(new_total, Some(value) if value <= 16 * 1024 * 1024)
            {
                return Err("duplicate stylesheet name or stylesheet byte budget exceeded".into());
            }
            stylesheet_bytes = new_total.unwrap();
        }
        if settings.resources.len() > 256 {
            return Err("too many resources".into());
        }
        let mut resource_names = std::collections::HashSet::new();
        let mut resource_bytes = 0usize;
        let mut image_bytes = 0usize;
        let mut font_bytes = 0usize;
        let mut font_count = 0usize;
        let (max_image_bytes, max_total_image_bytes) = settings
            .options
            .as_ref()
            .map_or((8 * 1024 * 1024, 32 * 1024 * 1024), |options| {
                (options.max_image_bytes, options.max_total_image_bytes)
            });
        for resource in &settings.resources {
            validate_name(&resource.name)?;
            if !valid_media_type(&resource.media_type) {
                return Err("invalid resource media type".into());
            }
            if !resource_names.insert(&resource.name) {
                return Err("duplicate resource name".into());
            }
            resource_bytes = resource_bytes
                .checked_add(resource.data.len())
                .ok_or("resource byte budget exceeded")?;
            if resource_bytes > 96 * 1024 * 1024 {
                return Err("resource byte budget exceeds 96 MiB".into());
            }
            let media_type = resource.media_type.to_ascii_lowercase();
            if media_type.starts_with("image/") {
                image_bytes = image_bytes
                    .checked_add(resource.data.len())
                    .ok_or("image byte budget exceeded")?;
                if resource.data.is_empty()
                    || resource.data.len() >= max_image_bytes
                    || image_bytes > max_total_image_bytes
                {
                    return Err("image resource exceeds image limits or is empty".into());
                }
            }
            if is_font_media_type(&media_type) {
                font_count += 1;
                font_bytes = font_bytes
                    .checked_add(resource.data.len())
                    .ok_or("font byte budget exceeded")?;
                if resource.data.is_empty()
                    || resource.data.len() > 16 * 1024 * 1024
                    || font_bytes > 64 * 1024 * 1024
                    || font_count > 32
                {
                    return Err("font resource exceeds limits".into());
                }
            }
        }
        if let Some(options) = &settings.options {
            if [
                &options.font_family,
                &options.css_override,
                &options.title,
                &options.author,
                &options.subject,
                &options.keywords,
                &options.creator,
                &options.creation_date,
                &options.modification_date,
            ]
            .iter()
            .any(|value| value.contains('\0'))
            {
                return Err("PDF option string contains a NUL byte".into());
            }
        }
        if settings.features.as_ref().is_some_and(|features| {
            features.user_password.contains('\0') || features.owner_password.contains('\0')
        }) {
            return Err("PDF password contains a NUL byte".into());
        }
        if settings
            .policy
            .as_ref()
            .is_some_and(|policy| policy.worker_path.contains('\0'))
        {
            return Err("worker path contains a NUL byte".into());
        }
        Ok(())
    }

    pub fn convert_with_stylesheets(
        &self,
        html: &str,
        stylesheets: &[Stylesheet],
    ) -> Result<Vec<u8>, String> {
        self.convert_with_options(html, None, None, None, stylesheets)
    }

    pub fn convert_with_resources(
        &self,
        html: &str,
        stylesheets: &[Stylesheet],
        resources: &[Resource],
    ) -> Result<Vec<u8>, String> {
        self.convert_with_settings(
            html,
            &ConversionSettings {
                stylesheets: stylesheets.to_vec(),
                resources: resources.to_vec(),
                ..Default::default()
            },
        )
    }

    pub fn default_pdf_options(&self) -> Result<PdfOptions, String> {
        self.with_rendering(|backend| backend.default_pdf_options())
    }

    pub fn default_pdf_features(&self) -> Result<PdfFeatures, String> {
        self.with_rendering(|backend| backend.default_pdf_features())
    }

    pub fn default_render_policy(&self) -> Result<RenderPolicy, String> {
        self.with_rendering(|backend| backend.default_render_policy())
    }

    fn with_rendering<T>(
        &self,
        operation: impl FnOnce(&dyn Backend) -> Result<T, String>,
    ) -> Result<T, String> {
        let _rendering = self
            .rendering
            .lock()
            .map_err(|_| "converter lock poisoned")?;
        let backend = self.backend.read().map_err(|_| "converter lock poisoned")?;
        operation(backend.as_deref().ok_or("converter is closed")?)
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
        self.with_rendering(|backend| backend.set_timeout(timeout_ms))
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct RawPdfOptions {
    struct_size: usize,
    abi_version: u32,
    paper: c_int,
    orientation: c_int,
    page_width_mm: f64,
    page_height_mm: f64,
    margin_top_mm: f64,
    margin_right_mm: f64,
    margin_bottom_mm: f64,
    margin_left_mm: f64,
    font_family: *const c_char,
    font_size_pt: f64,
    line_height: f64,
    text_color: [f64; 4],
    page_background: [f64; 4],
    print_backgrounds: u32,
    print_fixed_elements: u32,
    css_override: *const c_char,
    title: *const c_char,
    author: *const c_char,
    subject: *const c_char,
    keywords: *const c_char,
    creator: *const c_char,
    creation_date: *const c_char,
    modification_date: *const c_char,
    include_dates: u32,
    pdf_version: c_int,
    compression: c_int,
    linearize: u32,
    max_input_bytes: usize,
    max_image_bytes: usize,
    max_total_image_bytes: usize,
    max_image_pixels: usize,
    max_total_image_pixels: usize,
    max_image_dimension: u32,
    allow_local_images: u32,
    allow_data_images: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct RawPdfFeatures {
    struct_size: usize,
    abi_version: u32,
    object_streams: c_int,
    encryption: c_int,
    user_password: *const c_char,
    owner_password: *const c_char,
    allow_copy: u32,
    allow_modify: u32,
    printing: c_int,
    encrypt_metadata: u32,
    conformance: c_int,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct RawPolicy {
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

#[repr(C)]
struct RawStylesheet {
    name: *const c_char,
    css: *const u8,
    css_size: usize,
}

#[repr(C)]
struct RawResource {
    name: *const c_char,
    media_type: *const c_char,
    bytes: *const u8,
    byte_size: usize,
}

type RenderFn = unsafe extern "C" fn(
    *mut c_void,
    *const u8,
    usize,
    *const RawPdfOptions,
    *const RawPdfFeatures,
    *const RawPolicy,
    *mut *mut c_void,
) -> c_int;
type RenderStylesheetsFn = unsafe extern "C" fn(
    *mut c_void,
    *const u8,
    usize,
    *const RawStylesheet,
    usize,
    *const RawPdfOptions,
    *const RawPdfFeatures,
    *const RawPolicy,
    *mut *mut c_void,
) -> c_int;
type RenderResourcesFn = unsafe extern "C" fn(
    *mut c_void,
    *const u8,
    usize,
    *const RawStylesheet,
    usize,
    *const RawResource,
    usize,
    *const RawPdfOptions,
    *const RawPdfFeatures,
    *const RawPolicy,
    *mut *mut c_void,
) -> c_int;

struct NativeBackend {
    _library: Library,
    _worker_path: Option<CString>,
    policy: Mutex<RawPolicy>,
    task: *mut c_void,
    init_options: unsafe extern "C" fn(*mut RawPdfOptions),
    init_features: unsafe extern "C" fn(*mut RawPdfFeatures, usize),
    init_policy: unsafe extern "C" fn(*mut RawPolicy, usize) -> c_int,
    render: RenderFn,
    render_stylesheets: RenderStylesheetsFn,
    render_resources: Option<RenderResourcesFn>,
    preflight: RenderFn,
    preflight_resources: Option<RenderResourcesFn>,
    pdf: unsafe extern "C" fn(*const c_void) -> *const u8,
    size: unsafe extern "C" fn(*const c_void) -> usize,
    message: unsafe extern "C" fn(*const c_void) -> *const c_char,
    preflight_json: unsafe extern "C" fn(*const c_void) -> *const c_char,
    free: unsafe extern "C" fn(*mut c_void),
    cancel: unsafe extern "C" fn(*mut c_void) -> c_int,
    free_task: unsafe extern "C" fn(*mut c_void) -> c_int,
}

// The task API permits cancel concurrently; Converter serializes all other task use.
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
            let init_policy: unsafe extern "C" fn(*mut RawPolicy, usize) -> c_int = *library
                .get(b"zhtml2pdf_render_policy_init\0")
                .map_err(|e| e.to_string())?;
            let init_options: unsafe extern "C" fn(*mut RawPdfOptions) = *library
                .get(b"zhtml2pdf_pdf_options_init\0")
                .map_err(|e| e.to_string())?;
            let init_features: unsafe extern "C" fn(*mut RawPdfFeatures, usize) = *library
                .get(b"zhtml2pdf_pdf_features_init\0")
                .map_err(|e| e.to_string())?;
            let create: unsafe extern "C" fn() -> *mut c_void = *library
                .get(b"zhtml2pdf_task_create\0")
                .map_err(|e| e.to_string())?;
            let mut policy = MaybeUninit::<RawPolicy>::uninit();
            let status = init_policy(policy.as_mut_ptr(), size_of::<RawPolicy>());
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
                render_stylesheets: *library
                    .get(b"zhtml2pdf_render_with_stylesheets\0")
                    .map_err(|e| e.to_string())?,
                render_resources: library
                    .get::<RenderResourcesFn>(b"zhtml2pdf_render_with_resources\0")
                    .ok()
                    .map(|symbol| *symbol),
                preflight: *library
                    .get(b"zhtml2pdf_preflight\0")
                    .map_err(|e| e.to_string())?,
                preflight_resources: library
                    .get::<RenderResourcesFn>(b"zhtml2pdf_preflight_with_resources\0")
                    .ok()
                    .map(|symbol| *symbol),
                pdf: *library
                    .get(b"zhtml2pdf_result_pdf\0")
                    .map_err(|e| e.to_string())?,
                size: *library
                    .get(b"zhtml2pdf_result_pdf_size\0")
                    .map_err(|e| e.to_string())?,
                message: *library
                    .get(b"zhtml2pdf_result_message\0")
                    .map_err(|e| e.to_string())?,
                preflight_json: *library
                    .get(b"zhtml2pdf_preflight_json\0")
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
                init_options,
                init_features,
                init_policy,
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

    fn initialized_options(&self, value: &PdfOptions) -> Result<PreparedOptions, String> {
        let mut raw = MaybeUninit::<RawPdfOptions>::uninit();
        unsafe { (self.init_options)(raw.as_mut_ptr()) };
        let mut raw = unsafe { raw.assume_init() };
        let strings = apply_options(&mut raw, value)?;
        Ok(PreparedOptions {
            raw,
            _strings: strings,
        })
    }

    fn initialized_features(&self, value: &PdfFeatures) -> Result<PreparedFeatures, String> {
        let mut raw = MaybeUninit::<RawPdfFeatures>::uninit();
        unsafe { (self.init_features)(raw.as_mut_ptr(), size_of::<RawPdfFeatures>()) };
        let mut raw = unsafe { raw.assume_init() };
        let strings = apply_features(&mut raw, value)?;
        Ok(PreparedFeatures {
            raw,
            _strings: strings,
        })
    }

    fn initialized_policy(&self, value: &RenderPolicy) -> Result<PreparedPolicy, String> {
        let mut raw = MaybeUninit::<RawPolicy>::uninit();
        let status = unsafe { (self.init_policy)(raw.as_mut_ptr(), size_of::<RawPolicy>()) };
        if status != 0 {
            return Err(format!(
                "render policy initialization failed (status {status})"
            ));
        }
        let mut raw = unsafe { raw.assume_init() };
        let worker = optional_c_string(&value.worker_path)?;
        raw.struct_size = value.struct_size;
        raw.abi_version = value.abi_version;
        raw.timeout_ms = value.timeout_ms;
        raw.max_memory_bytes = value.max_memory_bytes;
        raw.max_output_bytes = value.max_output_bytes;
        raw.max_nodes = value.max_nodes;
        raw.max_depth = value.max_depth;
        raw.max_pages = value.max_pages;
        raw.strict_css = bool_u32(value.strict_css);
        raw.strict_fonts = bool_u32(value.strict_fonts);
        raw.require_sandbox = bool_u32(value.require_sandbox);
        raw.worker_path = worker.as_ref().map_or(ptr::null(), |value| value.as_ptr());
        Ok(PreparedPolicy {
            raw,
            _worker: worker,
        })
    }

    fn invoke(
        &self,
        html: &[u8],
        options: *const RawPdfOptions,
        features: *const RawPdfFeatures,
        policy: *const RawPolicy,
        stylesheets: &[Stylesheet],
        resources: &[Resource],
        preflight_only: bool,
    ) -> Result<Vec<u8>, String> {
        if stylesheets.len() > 256 {
            return Err("too many stylesheets".into());
        }
        let mut names = Vec::with_capacity(stylesheets.len());
        for stylesheet in stylesheets {
            names.push(
                CString::new(stylesheet.name.as_str())
                    .map_err(|_| "stylesheet name contains a NUL byte")?,
            );
        }
        let raw_stylesheets: Vec<_> = stylesheets
            .iter()
            .zip(&names)
            .map(|(stylesheet, name)| RawStylesheet {
                name: name.as_ptr(),
                css: stylesheet.css.as_ptr(),
                css_size: stylesheet.css.len(),
            })
            .collect();
        let mut resource_names = Vec::with_capacity(resources.len());
        let mut resource_media_types = Vec::with_capacity(resources.len());
        for resource in resources {
            resource_names.push(
                CString::new(resource.name.as_str())
                    .map_err(|_| "resource name contains a NUL byte")?,
            );
            resource_media_types.push(
                CString::new(resource.media_type.as_str())
                    .map_err(|_| "resource media type contains a NUL byte")?,
            );
        }
        let raw_resources: Vec<_> = resources
            .iter()
            .zip(resource_names.iter().zip(&resource_media_types))
            .map(|(resource, (name, media_type))| RawResource {
                name: name.as_ptr(),
                media_type: media_type.as_ptr(),
                bytes: resource.data.as_ptr(),
                byte_size: resource.data.len(),
            })
            .collect();
        let mut result = ResultGuard {
            pointer: ptr::null_mut(),
            free: self.free,
        };
        let status = unsafe {
            if preflight_only && (!resources.is_empty() || !stylesheets.is_empty()) {
                let Some(preflight_resources) = self.preflight_resources else {
                    return Err("native library does not support preflight resources".into());
                };
                preflight_resources(
                    self.task, html.as_ptr(), html.len(), raw_stylesheets.as_ptr(), raw_stylesheets.len(),
                    raw_resources.as_ptr(), raw_resources.len(), options, features, policy, &mut result.pointer,
                )
            } else if preflight_only {
                (self.preflight)(self.task, html.as_ptr(), html.len(), options, features, policy, &mut result.pointer)
            } else if !resources.is_empty() {
                let Some(render_resources) = self.render_resources else {
                    return Err("native library does not support resources".into());
                };
                render_resources(
                    self.task,
                    html.as_ptr(),
                    html.len(),
                    raw_stylesheets.as_ptr(),
                    raw_stylesheets.len(),
                    raw_resources.as_ptr(),
                    raw_resources.len(),
                    options,
                    features,
                    policy,
                    &mut result.pointer,
                )
            } else if stylesheets.is_empty() {
                (self.render)(
                    self.task,
                    html.as_ptr(),
                    html.len(),
                    options,
                    features,
                    policy,
                    &mut result.pointer,
                )
            } else {
                (self.render_stylesheets)(
                    self.task,
                    html.as_ptr(),
                    html.len(),
                    raw_stylesheets.as_ptr(),
                    raw_stylesheets.len(),
                    options,
                    features,
                    policy,
                    &mut result.pointer,
                )
            }
        };
        if status != 0 && !preflight_only {
            let message = if result.pointer.is_null() {
                "no diagnostic result".into()
            } else {
                let pointer = unsafe { (self.message)(result.pointer) };
                if pointer.is_null() {
                    "no diagnostic result".into()
                } else {
                    unsafe { CStr::from_ptr(pointer) }.to_string_lossy()
                }
            };
            return Err(format!(
                "HTML to PDF conversion failed (status {status}): {message}"
            ));
        }
        if result.pointer.is_null() {
            return Err("HTML to PDF conversion returned no result".into());
        }
        if preflight_only {
            let pointer = unsafe { (self.preflight_json)(result.pointer) };
            if pointer.is_null() { return Err("preflight returned no JSON report".into()); }
            return Ok(unsafe { CStr::from_ptr(pointer) }.to_bytes().to_vec());
        }
        let size = unsafe { (self.size)(result.pointer) };
        let pdf = unsafe { (self.pdf)(result.pointer) };
        if pdf.is_null() || size == 0 || size > isize::MAX as usize {
            return Err("HTML to PDF conversion returned invalid PDF data".into());
        }
        Ok(unsafe { slice::from_raw_parts(pdf, size) }.to_vec())
    }
}

struct PreparedOptions {
    raw: RawPdfOptions,
    _strings: Vec<CString>,
}
struct PreparedFeatures {
    raw: RawPdfFeatures,
    _strings: Vec<CString>,
}
struct PreparedPolicy {
    raw: RawPolicy,
    _worker: Option<CString>,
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

fn optional_c_string(value: &str) -> Result<Option<CString>, String> {
    if value.is_empty() {
        Ok(None)
    } else {
        CString::new(value)
            .map(Some)
            .map_err(|_| "a configuration string contains a NUL byte".into())
    }
}

fn validate_name(name: &str) -> Result<(), String> {
    if name.is_empty()
        || name.len() > 4096
        || name
            .chars()
            .any(|value| matches!(value, '\0' | ':' | '\\' | '?' | '#'))
    {
        return Err("name is not a canonical relative URL path".into());
    }
    if name.starts_with("//") || name.starts_with('/') {
        return Err("name is not a canonical relative URL path".into());
    }
    if name
        .split('/')
        .any(|part| part.is_empty() || part == "." || part == "..")
    {
        return Err("name is not a canonical relative URL path".into());
    }
    Ok(())
}

fn valid_media_type(value: &str) -> bool {
    let Some((kind, subtype)) = value.split_once('/') else {
        return false;
    };
    !value.is_empty()
        && value.len() <= 1024
        && !subtype.contains('/')
        && valid_mime_token(kind)
        && valid_mime_token(subtype)
        && !value.contains('\0')
}

fn valid_mime_token(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"!#$%&'*+-.^_`|~".contains(&byte))
}

fn is_font_media_type(media_type: &str) -> bool {
    media_type.starts_with("font/")
        || media_type.starts_with("application/font-")
        || media_type == "application/vnd.ms-fontobject"
}

fn apply_options(raw: &mut RawPdfOptions, value: &PdfOptions) -> Result<Vec<CString>, String> {
    let mut strings = Vec::new();
    raw.font_family = retain_string(&mut strings, &value.font_family)?;
    raw.css_override = retain_string(&mut strings, &value.css_override)?;
    raw.title = retain_string(&mut strings, &value.title)?;
    raw.author = retain_string(&mut strings, &value.author)?;
    raw.subject = retain_string(&mut strings, &value.subject)?;
    raw.keywords = retain_string(&mut strings, &value.keywords)?;
    raw.creator = retain_string(&mut strings, &value.creator)?;
    raw.creation_date = retain_string(&mut strings, &value.creation_date)?;
    raw.modification_date = retain_string(&mut strings, &value.modification_date)?;
    raw.paper = value.paper as c_int;
    raw.struct_size = value.struct_size;
    raw.abi_version = value.abi_version;
    raw.orientation = value.orientation as c_int;
    raw.page_width_mm = value.page_width_mm;
    raw.page_height_mm = value.page_height_mm;
    raw.margin_top_mm = value.margin_top_mm;
    raw.margin_right_mm = value.margin_right_mm;
    raw.margin_bottom_mm = value.margin_bottom_mm;
    raw.margin_left_mm = value.margin_left_mm;
    raw.font_size_pt = value.font_size_pt;
    raw.line_height = value.line_height;
    raw.text_color = value.text_color;
    raw.page_background = value.page_background;
    raw.print_backgrounds = bool_u32(value.print_backgrounds);
    raw.print_fixed_elements = bool_u32(value.print_fixed_elements);
    raw.include_dates = bool_u32(value.include_dates);
    raw.pdf_version = value.pdf_version as c_int;
    raw.compression = value.compression as c_int;
    raw.linearize = bool_u32(value.linearize);
    raw.max_input_bytes = value.max_input_bytes;
    raw.max_image_bytes = value.max_image_bytes;
    raw.max_total_image_bytes = value.max_total_image_bytes;
    raw.max_image_pixels = value.max_image_pixels;
    raw.max_total_image_pixels = value.max_total_image_pixels;
    raw.max_image_dimension = value.max_image_dimension;
    raw.allow_local_images = bool_u32(value.allow_local_images);
    raw.allow_data_images = bool_u32(value.allow_data_images);
    Ok(strings)
}

fn retain_string(strings: &mut Vec<CString>, value: &str) -> Result<*const c_char, String> {
    match optional_c_string(value)? {
        None => Ok(ptr::null()),
        Some(value) => {
            let pointer = value.as_ptr();
            strings.push(value);
            Ok(pointer)
        }
    }
}

fn apply_features(raw: &mut RawPdfFeatures, value: &PdfFeatures) -> Result<Vec<CString>, String> {
    let mut strings = Vec::new();
    raw.object_streams = value.object_streams as c_int;
    raw.struct_size = value.struct_size;
    raw.abi_version = value.abi_version;
    raw.encryption = value.encryption as c_int;
    raw.user_password = retain_string(&mut strings, &value.user_password)?;
    raw.owner_password = retain_string(&mut strings, &value.owner_password)?;
    raw.allow_copy = bool_u32(value.allow_copy);
    raw.allow_modify = bool_u32(value.allow_modify);
    raw.printing = value.printing as c_int;
    raw.encrypt_metadata = bool_u32(value.encrypt_metadata);
    raw.conformance = value.conformance as c_int;
    Ok(strings)
}

fn bool_u32(value: bool) -> u32 {
    u32::from(value)
}

fn read_options(raw: &RawPdfOptions) -> PdfOptions {
    PdfOptions {
        struct_size: raw.struct_size,
        abi_version: raw.abi_version,
        paper: match raw.paper {
            1 => Paper::A4,
            2 => Paper::A5,
            3 => Paper::Letter,
            4 => Paper::Legal,
            5 => Paper::Custom,
            _ => Paper::Auto,
        },
        orientation: match raw.orientation {
            1 => Orientation::Portrait,
            2 => Orientation::Landscape,
            _ => Orientation::Auto,
        },
        page_width_mm: raw.page_width_mm,
        page_height_mm: raw.page_height_mm,
        margin_top_mm: raw.margin_top_mm,
        margin_right_mm: raw.margin_right_mm,
        margin_bottom_mm: raw.margin_bottom_mm,
        margin_left_mm: raw.margin_left_mm,
        font_family: owned_c_string(raw.font_family),
        font_size_pt: raw.font_size_pt,
        line_height: raw.line_height,
        text_color: raw.text_color,
        page_background: raw.page_background,
        print_backgrounds: raw.print_backgrounds != 0,
        print_fixed_elements: raw.print_fixed_elements != 0,
        css_override: owned_c_string(raw.css_override),
        title: owned_c_string(raw.title),
        author: owned_c_string(raw.author),
        subject: owned_c_string(raw.subject),
        keywords: owned_c_string(raw.keywords),
        creator: owned_c_string(raw.creator),
        creation_date: owned_c_string(raw.creation_date),
        modification_date: owned_c_string(raw.modification_date),
        include_dates: raw.include_dates != 0,
        pdf_version: match raw.pdf_version {
            1 => PdfVersion::V1_4,
            2 => PdfVersion::V1_5,
            3 => PdfVersion::V1_6,
            4 => PdfVersion::V1_7,
            5 => PdfVersion::V2_0,
            _ => PdfVersion::Auto,
        },
        compression: match raw.compression {
            1 => Compression::Compress,
            2 => Compression::Uncompressed,
            _ => Compression::Preserve,
        },
        linearize: raw.linearize != 0,
        max_input_bytes: raw.max_input_bytes,
        max_image_bytes: raw.max_image_bytes,
        max_total_image_bytes: raw.max_total_image_bytes,
        max_image_pixels: raw.max_image_pixels,
        max_total_image_pixels: raw.max_total_image_pixels,
        max_image_dimension: raw.max_image_dimension,
        allow_local_images: raw.allow_local_images != 0,
        allow_data_images: raw.allow_data_images != 0,
    }
}

fn read_features(raw: &RawPdfFeatures) -> PdfFeatures {
    PdfFeatures {
        struct_size: raw.struct_size,
        abi_version: raw.abi_version,
        object_streams: match raw.object_streams {
            1 => ObjectStreams::Disable,
            2 => ObjectStreams::Generate,
            _ => ObjectStreams::Preserve,
        },
        encryption: match raw.encryption {
            1 => Encryption::Aes256,
            _ => Encryption::None,
        },
        user_password: owned_c_string(raw.user_password),
        owner_password: owned_c_string(raw.owner_password),
        allow_copy: raw.allow_copy != 0,
        allow_modify: raw.allow_modify != 0,
        printing: match raw.printing {
            1 => Printing::LowResolution,
            2 => Printing::None,
            _ => Printing::Full,
        },
        encrypt_metadata: raw.encrypt_metadata != 0,
        conformance: match raw.conformance {
            1 => Conformance::PdfA2B,
            2 => Conformance::PdfUa1,
            3 => Conformance::PdfA2BPdfUa1,
            4 => Conformance::PdfX4,
            _ => Conformance::None,
        },
    }
}

fn read_policy(raw: &RawPolicy) -> RenderPolicy {
    RenderPolicy {
        struct_size: raw.struct_size,
        abi_version: raw.abi_version,
        timeout_ms: raw.timeout_ms,
        max_memory_bytes: raw.max_memory_bytes,
        max_output_bytes: raw.max_output_bytes,
        max_nodes: raw.max_nodes,
        max_depth: raw.max_depth,
        max_pages: raw.max_pages,
        strict_css: raw.strict_css != 0,
        strict_fonts: raw.strict_fonts != 0,
        require_sandbox: raw.require_sandbox != 0,
        worker_path: owned_c_string(raw.worker_path),
    }
}

fn owned_c_string(pointer: *const c_char) -> String {
    if pointer.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned()
    }
}

impl Backend for NativeBackend {
    fn render(&self, html: &[u8]) -> Result<Vec<u8>, String> {
        let policy = *self.policy.lock().map_err(|_| "policy lock poisoned")?;
        self.invoke(html, ptr::null(), ptr::null(), &policy, &[], &[], false)
    }

    fn render_with_settings(
        &self,
        html: &[u8],
        settings: &ConversionSettings,
    ) -> Result<Vec<u8>, String> {
        let options = settings
            .options
            .as_ref()
            .map(|value| self.initialized_options(value))
            .transpose()?;
        let features = settings
            .features
            .as_ref()
            .map(|value| self.initialized_features(value))
            .transpose()?;
        let explicit_policy = settings
            .policy
            .as_ref()
            .map(|value| self.initialized_policy(value))
            .transpose()?;
        let current_policy = self.policy.lock().map_err(|_| "policy lock poisoned")?;
        let policy = explicit_policy
            .as_ref()
            .map_or(*current_policy, |value| value.raw);
        drop(current_policy);
        self.invoke(
            html,
            options.as_ref().map_or(ptr::null(), |value| &value.raw),
            features.as_ref().map_or(ptr::null(), |value| &value.raw),
            &policy,
            &settings.stylesheets,
            &settings.resources,
            false,
        )
    }

    fn preflight_with_settings(&self, html: &[u8], settings: &ConversionSettings) -> Result<String, String> {
        let options = settings.options.as_ref().map(|value| self.initialized_options(value)).transpose()?;
        let features = settings.features.as_ref().map(|value| self.initialized_features(value)).transpose()?;
        let explicit_policy = settings.policy.as_ref().map(|value| self.initialized_policy(value)).transpose()?;
        let current_policy = self.policy.lock().map_err(|_| "policy lock poisoned")?;
        let policy = explicit_policy.as_ref().map_or(*current_policy, |value| value.raw);
        drop(current_policy);
        let json = self.invoke(
            html,
            options.as_ref().map_or(ptr::null(), |value| &value.raw),
            features.as_ref().map_or(ptr::null(), |value| &value.raw),
            &policy,
            &settings.stylesheets,
            &settings.resources,
            true,
        )?;
        String::from_utf8(json).map_err(|_| "preflight report is not UTF-8".into())
    }

    fn default_pdf_options(&self) -> Result<PdfOptions, String> {
        let mut raw = MaybeUninit::<RawPdfOptions>::uninit();
        unsafe { (self.init_options)(raw.as_mut_ptr()) };
        Ok(read_options(&unsafe { raw.assume_init() }))
    }

    fn default_pdf_features(&self) -> Result<PdfFeatures, String> {
        let mut raw = MaybeUninit::<RawPdfFeatures>::uninit();
        unsafe { (self.init_features)(raw.as_mut_ptr(), size_of::<RawPdfFeatures>()) };
        Ok(read_features(&unsafe { raw.assume_init() }))
    }

    fn default_render_policy(&self) -> Result<RenderPolicy, String> {
        Ok(read_policy(
            &*self.policy.lock().map_err(|_| "policy lock poisoned")?,
        ))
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

    struct SettingsBackend {
        recorded: Arc<Mutex<Option<ConversionSettings>>>,
    }

    impl Backend for SettingsBackend {
        fn render(&self, _: &[u8]) -> Result<Vec<u8>, String> {
            Ok(b"%PDF-settings".to_vec())
        }
        fn render_with_settings(
            &self,
            _: &[u8],
            settings: &ConversionSettings,
        ) -> Result<Vec<u8>, String> {
            *self.recorded.lock().unwrap() = Some(settings.clone());
            self.render(&[])
        }
        fn default_pdf_options(&self) -> Result<PdfOptions, String> {
            Err("not needed".into())
        }
        fn default_pdf_features(&self) -> Result<PdfFeatures, String> {
            Err("not needed".into())
        }
        fn default_render_policy(&self) -> Result<RenderPolicy, String> {
            Err("not needed".into())
        }
        fn close(&mut self) -> Result<(), String> {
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
    fn forwards_complete_settings_and_named_stylesheets() {
        let recorded = Arc::new(Mutex::new(None));
        let converter = Converter::from_backend(Box::new(SettingsBackend {
            recorded: recorded.clone(),
        }));
        let options = PdfOptions {
            struct_size: 184,
            abi_version: 1,
            paper: Paper::Custom,
            orientation: Orientation::Landscape,
            page_width_mm: 120.0,
            page_height_mm: 180.0,
            margin_top_mm: 1.0,
            margin_right_mm: 2.0,
            margin_bottom_mm: 3.0,
            margin_left_mm: 4.0,
            font_family: "Sans".into(),
            font_size_pt: 11.0,
            line_height: 1.2,
            text_color: [0.1, 0.2, 0.3, 1.0],
            page_background: [1.0, 1.0, 1.0, 1.0],
            print_backgrounds: true,
            print_fixed_elements: true,
            css_override: "p{}".into(),
            title: "title".into(),
            author: "author".into(),
            subject: "subject".into(),
            keywords: "keywords".into(),
            creator: "creator".into(),
            creation_date: "created".into(),
            modification_date: "modified".into(),
            include_dates: true,
            pdf_version: PdfVersion::V2_0,
            compression: Compression::Compress,
            linearize: true,
            max_input_bytes: 10,
            max_image_bytes: 20,
            max_total_image_bytes: 30,
            max_image_pixels: 40,
            max_total_image_pixels: 50,
            max_image_dimension: 60,
            allow_local_images: false,
            allow_data_images: true,
        };
        let features = PdfFeatures {
            struct_size: 64,
            abi_version: 1,
            object_streams: ObjectStreams::Generate,
            encryption: Encryption::Aes256,
            user_password: "user".into(),
            owner_password: "owner".into(),
            allow_copy: true,
            allow_modify: true,
            printing: Printing::LowResolution,
            encrypt_metadata: true,
            conformance: Conformance::PdfUa1,
        };
        let policy = RenderPolicy {
            struct_size: 88,
            abi_version: 1,
            timeout_ms: 5000,
            max_memory_bytes: 1,
            max_output_bytes: 2,
            max_nodes: 3,
            max_depth: 4,
            max_pages: 5,
            strict_css: true,
            strict_fonts: true,
            require_sandbox: true,
            worker_path: "/worker".into(),
        };
        let stylesheet = Stylesheet {
            name: "css/report.css".into(),
            css: b"p{color:red}".to_vec(),
        };
        let settings = ConversionSettings {
            options: Some(options.clone()),
            features: Some(features.clone()),
            policy: Some(policy.clone()),
            stylesheets: vec![stylesheet.clone()],
            resources: vec![Resource {
                name: "assets/logo.png".into(),
                media_type: "image/png".into(),
                data: vec![0, 1, 255],
            }],
        };
        assert_eq!(
            converter
                .convert_with_settings("<p>custom</p>", &settings)
                .unwrap(),
            b"%PDF-settings"
        );
        {
            let actual = recorded.lock().unwrap();
            let actual = actual.as_ref().unwrap();
            assert_eq!(actual.options.as_ref(), Some(&options));
            assert_eq!(actual.features.as_ref(), Some(&features));
            assert_eq!(actual.policy.as_ref(), Some(&policy));
            assert_eq!(actual.stylesheets, vec![stylesheet]);
            assert_eq!(actual.resources[0].data, vec![0, 1, 255]);
        }
        assert!(converter
            .convert_with_stylesheets(
                "<p/>",
                &[Stylesheet {
                    name: "bad\0name".into(),
                    css: Vec::new()
                }],
            )
            .is_err());
    }

    #[test]
    fn resource_snapshots_are_forwarded_and_validated() {
        let recorded = Arc::new(Mutex::new(None));
        let converter = Converter::from_backend(Box::new(SettingsBackend {
            recorded: recorded.clone(),
        }));
        let resource = Resource {
            name: "assets/logo.png".into(),
            media_type: "image/png".into(),
            data: vec![0, 1, 255],
        };
        converter
            .convert_with_resources("<img src='assets/logo.png'>", &[], &[resource.clone()])
            .unwrap();
        assert_eq!(
            recorded.lock().unwrap().as_ref().unwrap().resources,
            vec![resource.clone()]
        );

        for invalid in [
            Resource {
                name: "../escape.png".into(),
                media_type: "image/png".into(),
                data: vec![1],
            },
            Resource {
                name: "asset.png".into(),
                media_type: "image".into(),
                data: vec![1],
            },
            Resource {
                name: "bad\0name".into(),
                media_type: "image/png".into(),
                data: vec![1],
            },
            Resource {
                name: "asset.png".into(),
                media_type: "image/png\0x".into(),
                data: vec![1],
            },
            Resource {
                name: "empty.png".into(),
                media_type: "image/png".into(),
                data: vec![],
            },
        ] {
            assert!(converter
                .convert_with_resources("<p/>", &[], &[invalid])
                .is_err());
        }
        assert!(converter
            .convert_with_resources("<p/>", &[], &[resource.clone(), resource])
            .is_err());
        assert!(converter
            .convert_with_resources(
                "<p/>",
                &[],
                &vec![
                    Resource {
                        name: "x".into(),
                        media_type: "x/y".into(),
                        data: vec![]
                    };
                    257
                ]
            )
            .is_err());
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
        let worker = std::env::var("ZHTML2PDF_WORKER").ok();
        let converter = Converter::open_with_worker(library, worker.as_deref()).unwrap();
        let html = std::fs::read_to_string(std::env::var("ZHTML2PDF_FIXTURE").unwrap()).unwrap();
        let pdf = converter.convert(&html).unwrap();
        assert!(pdf.starts_with(b"%PDF-"));
        let mut options = converter.default_pdf_options().unwrap();
        assert_ne!(options.struct_size, 0);
        assert_ne!(options.abi_version, 0);
        options.title = "Rust settings".into();
        let features = converter.default_pdf_features().unwrap();
        assert_ne!(features.struct_size, 0);
        let policy = converter.default_render_policy().unwrap();
        assert!(policy.worker_path.is_empty());
        let settings = ConversionSettings {
            options: Some(options),
            features: Some(features),
            policy: Some(policy),
            stylesheets: vec![Stylesheet {
                name: "css/report.css".into(),
                css: b"p { color: red }".to_vec(),
            }],
            resources: vec![Resource {
                name: "assets/logo.png".into(),
                media_type: "image/png".into(),
                data: vec![0, 1, 2],
            }],
        };
        let styled = converter
            .convert_with_settings(
                "<link rel=\"stylesheet\" href=\"css/report.css\"><p>Styled</p>",
                &settings,
            )
            .unwrap();
        assert!(styled.starts_with(b"%PDF-"));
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
