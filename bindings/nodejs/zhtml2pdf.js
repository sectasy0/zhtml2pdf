const koffi = require('koffi');
const { TextDecoder } = require('node:util');

const Paper = Object.freeze({
  AUTO: 0, A4: 1, A5: 2, LETTER: 3, LEGAL: 4, CUSTOM: 5,
});
const Orientation = Object.freeze({ AUTO: 0, PORTRAIT: 1, LANDSCAPE: 2 });
const PdfVersion = Object.freeze({
  AUTO: 0, V1_4: 1, V1_5: 2, V1_6: 3, V1_7: 4, V2_0: 5,
  PDF_1_4: 1, PDF_1_5: 2, PDF_1_6: 3, PDF_1_7: 4, PDF_2_0: 5,
});
const Compression = Object.freeze({ PRESERVE: 0, COMPRESS: 1, UNCOMPRESSED: 2 });
const ObjectStreams = Object.freeze({ PRESERVE: 0, DISABLE: 1, GENERATE: 2 });
const Encryption = Object.freeze({ NONE: 0, AES_256: 1 });
const Printing = Object.freeze({ FULL: 0, LOW_RESOLUTION: 1, NONE: 2 });
const Conformance = Object.freeze({ NONE: 0, PDFA_2B: 1, PDFUA_1: 2, PDFA_2B_PDFUA_1: 3, PDFX_4: 4 });

const OPTION_FIELDS = [
  'paper', 'orientation', 'page_width_mm', 'page_height_mm', 'margin_top_mm',
  'margin_right_mm', 'margin_bottom_mm', 'margin_left_mm', 'font_family',
  'font_size_pt', 'line_height', 'text_color', 'page_background',
  'print_backgrounds', 'print_fixed_elements', 'css_override', 'title', 'author',
  'subject', 'keywords', 'creator', 'creation_date', 'modification_date',
  'include_dates', 'pdf_version', 'compression', 'linearize', 'max_input_bytes',
  'max_image_bytes', 'max_total_image_bytes', 'max_image_pixels',
  'max_total_image_pixels', 'max_image_dimension', 'allow_local_images',
  'allow_data_images',
];
const FEATURE_FIELDS = [
  'object_streams', 'encryption', 'user_password', 'owner_password',
  'allow_copy', 'allow_modify', 'printing', 'encrypt_metadata', 'conformance',
];
const POLICY_FIELDS = [
  'timeout_ms', 'max_memory_bytes', 'max_output_bytes', 'max_nodes', 'max_depth',
  'max_pages', 'strict_css', 'strict_fonts', 'require_sandbox', 'worker_path',
];

function configuration(fields, values) {
  if (values === undefined) values = {};
  if (values === null || typeof values !== 'object' || Array.isArray(values)) {
    throw new TypeError('configuration must be an object');
  }
  for (const key of Object.keys(values)) {
    if (!fields.includes(key)) throw new TypeError(`unknown configuration field: ${key}`);
  }
  return values;
}

class PdfOptions {
  constructor(values = {}) { Object.assign(this, configuration(OPTION_FIELDS, values)); }
}
class PdfFeatures {
  constructor(values = {}) { Object.assign(this, configuration(FEATURE_FIELDS, values)); }
}
class RenderPolicy {
  constructor(values = {}) { Object.assign(this, configuration(POLICY_FIELDS, values)); }
}
class LocalStylesheet {
  constructor(name, css) { this.name = name; this.css = css; }
}
class Resource {
  constructor(name, mediaType, data) {
    this.name = name;
    this.media_type = mediaType;
    this.data = data;
  }
  get bytes() { return this.data; }
}
const LocalResource = Resource;

function defaultLibraryPath() {
  if (process.platform === 'win32') return 'zhtml2pdf.dll';
  if (process.platform === 'darwin') return 'libzhtml2pdf.dylib';
  return 'libzhtml2pdf.so';
}

function defaultWorkerPath() {
  return process.platform === 'win32' ? 'zhtml2pdf.exe' : 'zhtml2pdf';
}

const PdfOptionsNative = koffi.struct({
  struct_size: 'size_t', abi_version: 'uint', paper: 'int', orientation: 'int',
  page_width_mm: 'double', page_height_mm: 'double',
  margin_top_mm: 'double', margin_right_mm: 'double',
  margin_bottom_mm: 'double', margin_left_mm: 'double', font_family: 'char*',
  font_size_pt: 'double', line_height: 'double',
  text_color: koffi.array('double', 4), page_background: koffi.array('double', 4),
  print_backgrounds: 'uint', print_fixed_elements: 'uint', css_override: 'char*',
  title: 'char*', author: 'char*', subject: 'char*', keywords: 'char*',
  creator: 'char*', creation_date: 'char*', modification_date: 'char*',
  include_dates: 'uint', pdf_version: 'int', compression: 'int', linearize: 'uint',
  max_input_bytes: 'size_t', max_image_bytes: 'size_t',
  max_total_image_bytes: 'size_t', max_image_pixels: 'size_t',
  max_total_image_pixels: 'size_t', max_image_dimension: 'uint',
  allow_local_images: 'uint', allow_data_images: 'uint',
});
const PdfFeaturesNative = koffi.struct({
  struct_size: 'size_t', abi_version: 'uint', object_streams: 'int',
  encryption: 'int', user_password: 'char*', owner_password: 'char*',
  allow_copy: 'uint', allow_modify: 'uint', printing: 'int', encrypt_metadata: 'uint',
  conformance: 'int',
});
const PolicyNative = koffi.struct({
  struct_size: 'size_t', abi_version: 'uint', timeout_ms: 'uint',
  max_memory_bytes: 'size_t', max_output_bytes: 'size_t',
  max_nodes: 'size_t', max_depth: 'size_t', max_pages: 'size_t',
  strict_css: 'uint', strict_fonts: 'uint', require_sandbox: 'uint', worker_path: 'char*',
});
const LocalStylesheetNative = koffi.struct({
  name: 'char*', css: 'uint8_t*', css_size: 'size_t',
});
const ResourceNative = koffi.struct({
  name: 'char*', media_type: 'char*', bytes: 'uint8_t*', byte_size: 'size_t',
});

function loadLibrary(path) {
  const library = koffi.load(path);
  const functions = {
    zhtml2pdf_pdf_options_init: library.func('zhtml2pdf_pdf_options_init', 'void',
      [koffi.out(koffi.pointer(PdfOptionsNative))]),
    zhtml2pdf_pdf_features_init: library.func('zhtml2pdf_pdf_features_init', 'void',
      [koffi.out(koffi.pointer(PdfFeaturesNative)), 'size_t']),
    zhtml2pdf_render_policy_init: library.func('zhtml2pdf_render_policy_init', 'int',
      [koffi.out(koffi.pointer(PolicyNative)), 'size_t']),
    zhtml2pdf_task_create: library.func('void* zhtml2pdf_task_create(void)'),
    zhtml2pdf_task_cancel: library.func('int zhtml2pdf_task_cancel(void*)'),
    zhtml2pdf_task_free: library.func('int zhtml2pdf_task_free(void*)'),
    zhtml2pdf_render: library.func('zhtml2pdf_render', 'int',
      ['void*', 'void*', 'size_t', koffi.pointer(PdfOptionsNative),
        koffi.pointer(PdfFeaturesNative), koffi.pointer(PolicyNative), koffi.out('void**')]),
    zhtml2pdf_render_with_stylesheets: library.func('zhtml2pdf_render_with_stylesheets', 'int',
      ['void*', 'void*', 'size_t', koffi.pointer(LocalStylesheetNative), 'size_t',
        koffi.pointer(PdfOptionsNative), koffi.pointer(PdfFeaturesNative),
        koffi.pointer(PolicyNative), koffi.out('void**')]),
    zhtml2pdf_render_with_resources: library.func('zhtml2pdf_render_with_resources', 'int',
      ['void*', 'void*', 'size_t', koffi.pointer(LocalStylesheetNative), 'size_t',
        koffi.pointer(ResourceNative), 'size_t', koffi.pointer(PdfOptionsNative),
        koffi.pointer(PdfFeaturesNative), koffi.pointer(PolicyNative), koffi.out('void**')]),
    zhtml2pdf_preflight: library.func('zhtml2pdf_preflight', 'int',
      ['void*', 'void*', 'size_t', koffi.pointer(PdfOptionsNative),
        koffi.pointer(PdfFeaturesNative), koffi.pointer(PolicyNative), koffi.out('void**')]),
    zhtml2pdf_preflight_with_resources: library.func('zhtml2pdf_preflight_with_resources', 'int',
      ['void*', 'void*', 'size_t', koffi.pointer(LocalStylesheetNative), 'size_t',
        koffi.pointer(ResourceNative), 'size_t', koffi.pointer(PdfOptionsNative),
        koffi.pointer(PdfFeaturesNative), koffi.pointer(PolicyNative), koffi.out('void**')]),
    zhtml2pdf_result_pdf: library.func('void* zhtml2pdf_result_pdf(void*)'),
    zhtml2pdf_result_pdf_size: library.func('size_t zhtml2pdf_result_pdf_size(void*)'),
    zhtml2pdf_result_message: library.func('str zhtml2pdf_result_message(void*)'),
    zhtml2pdf_preflight_json: library.func('str zhtml2pdf_preflight_json(void*)'),
    zhtml2pdf_result_free: library.func('void zhtml2pdf_result_free(void*)'),
  };
  functions.library = library;
  return functions;
}

class RenderError extends Error {
  constructor(status, message) {
    super(`HTML to PDF conversion failed (status ${status}): ${message}`);
    this.status = status;
  }
}

function integer(value, field, min, max) {
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    throw new RangeError(`${field} must be an integer in ${min}..${max}`);
  }
  return value;
}
function number(value, field, min, max, disallowed) {
  if (typeof value !== 'number' || !Number.isFinite(value) ||
      (min !== undefined && value < min) || (max !== undefined && value > max) ||
      value === disallowed) throw new RangeError(`${field} is out of range`);
  return value;
}
function enumValue(value, values, field) {
  if (!Number.isInteger(value) || !Object.values(values).includes(value)) {
    throw new RangeError(`${field} has an invalid value`);
  }
  return value;
}
const utf8Decoder = new TextDecoder('utf-8', { fatal: true });
function utf8(value, field, buffers) {
  if (value === null) return null;
  if (typeof value !== 'string') throw new TypeError(`${field} must be a string or null`);
  const encoded = Buffer.from(value);
  utf8Decoder.decode(encoded);
  if (encoded.toString('utf8') !== value) throw new TypeError(`${field} must be valid UTF-8`);
  if (value.includes('\0')) throw new TypeError(`${field} contains a NUL byte`);
  const buffer = Buffer.from(`${value}\0`, 'utf8');
  buffers.push(buffer);
  return buffer;
}

class Converter {
  constructor({
    libraryPath = defaultLibraryPath(), workerPath = null, library = null,
  } = {}) {
    this.library = library || loadLibrary(libraryPath);
    this.policy = {};
    const status = this.library.zhtml2pdf_render_policy_init(this.policy, koffi.sizeof(PolicyNative));
    if (status !== 0) throw new RenderError(status, 'incompatible render policy ABI');
    this.workerBuffer = workerPath === null ? null : utf8(workerPath, 'workerPath', []);
    this.policy.worker_path = this.workerBuffer;
    this.task = this.library.zhtml2pdf_task_create();
    if (this.task === null) throw new Error('Could not allocate render task');
    this.closed = false;
    this.active = false;
  }

  values(value, fields, Type, label) {
    if (value === undefined || value === null) return {};
    if (!(value instanceof Type) && (typeof value !== 'object' || Array.isArray(value))) {
      throw new TypeError(`${label} must be ${Type.name} or an object`);
    }
    return configuration(fields, value);
  }

  nativeOptions(value, buffers) {
    if (value === undefined || value === null) return null;
    const values = this.values(value, OPTION_FIELDS, PdfOptions, 'options');
    const native = {};
    this.library.zhtml2pdf_pdf_options_init(native);
    const enums = {
      paper: Paper, orientation: Orientation, pdf_version: PdfVersion, compression: Compression,
    };
    const strings = new Set([
      'font_family', 'css_override', 'title', 'author', 'subject', 'keywords',
      'creator', 'creation_date', 'modification_date',
    ]);
    const flags = new Set([
      'print_backgrounds', 'print_fixed_elements', 'include_dates', 'linearize',
      'allow_local_images', 'allow_data_images',
    ]);
    const limits = {
      max_input_bytes: 32 * 1024 * 1024, max_image_bytes: 8 * 1024 * 1024,
      max_total_image_bytes: 32 * 1024 * 1024, max_image_pixels: 16 * 1024 * 1024,
      max_total_image_pixels: 32 * 1024 * 1024, max_image_dimension: 32768,
    };
    for (const [field, supplied] of Object.entries(values)) {
      let result = supplied;
      if (field in enums) result = enumValue(result, enums[field], field);
      else if (strings.has(field)) result = utf8(result, field, buffers);
      else if (flags.has(field)) result = integer(result, field, 0, 1);
      else if (field === 'text_color' || field === 'page_background') {
        if (!Array.isArray(result) || result.length !== 4) {
          throw new TypeError(`${field} must contain four components`);
        }
        result = result.map(component => number(component, field, 0, 1));
      } else if (field === 'page_width_mm' || field === 'page_height_mm') {
        result = number(result, field, 0);
        if (result === 0) throw new RangeError(`${field} must be positive`);
      } else if (field === 'font_size_pt') result = number(result, field, 0.1);
      else if (field === 'line_height') result = number(result, field, 0);
      else if (field.startsWith('margin_')) {
        result = number(result, field, -1);
        if (result < 0 && result !== -1) throw new RangeError(`${field} must be -1 or nonnegative`);
      } else result = integer(result, field, 1, limits[field]);
      native[field] = result;
    }
    if (native.font_family !== null && native.font_family !== undefined &&
        native.font_family.toString('utf8').slice(0, -1).trim() === '') {
      throw new TypeError('font_family must not be blank');
    }
    if (native.include_dates === 0 &&
        (native.creation_date != null || native.modification_date != null)) {
      throw new RangeError('dates cannot be specified when include_dates is disabled');
    }
    return native;
  }

  nativeFeatures(value, options, buffers) {
    if (value === undefined || value === null) return null;
    const values = this.values(value, FEATURE_FIELDS, PdfFeatures, 'features');
    const native = {};
    this.library.zhtml2pdf_pdf_features_init(native, koffi.sizeof(PdfFeaturesNative));
    const enums = { object_streams: ObjectStreams, encryption: Encryption, printing: Printing,
      conformance: Conformance };
    const flags = new Set(['allow_copy', 'allow_modify', 'encrypt_metadata']);
    for (const [field, supplied] of Object.entries(values)) {
      let result = supplied;
      if (field in enums) result = enumValue(result, enums[field], field);
      else if (flags.has(field)) result = integer(result, field, 0, 1);
      else {
        result = utf8(result, field, buffers);
        if (result !== null) {
          const bytes = result.subarray(0, -1);
          if (bytes.length < 1 || bytes.length > 127 ||
              Array.from(bytes).some(byte => byte < 0x20 || byte > 0x7e)) {
            throw new RangeError(`${field} must be 1..127 printable ASCII bytes`);
          }
        }
      }
      native[field] = result;
    }
    const version = options === null ? PdfVersion.AUTO : options.pdf_version;
    if (native.object_streams === ObjectStreams.GENERATE && version === PdfVersion.V1_4) {
      throw new RangeError('generated object streams require PDF 1.5 or newer');
    }
    if (native.encryption === Encryption.NONE) {
      if (native.user_password !== null || native.owner_password !== null ||
          native.allow_copy !== 1 || native.allow_modify !== 1 ||
          native.printing !== Printing.FULL || native.encrypt_metadata !== 1) {
        throw new RangeError('encryption settings require AES-256 encryption');
      }
    } else {
      if (![PdfVersion.AUTO, PdfVersion.V1_7, PdfVersion.V2_0].includes(version)) {
        throw new RangeError('AES-256 encryption requires PDF 1.7 or 2.0');
      }
      if (native.user_password === null || native.owner_password === null) {
        throw new RangeError('AES-256 encryption requires both passwords');
      }
      if (native.user_password.equals(native.owner_password)) {
        throw new RangeError('user and owner passwords must differ');
      }
    }
    if (native.conformance !== Conformance.NONE) {
      const versions = native.conformance === Conformance.PDFX_4
        ? [PdfVersion.AUTO, PdfVersion.V1_6] : [PdfVersion.AUTO, PdfVersion.V1_7];
      if (!versions.includes(version)) {
        throw new RangeError('conformance profile requires a compatible PDF version');
      }
      if ([Conformance.PDFA_2B, Conformance.PDFA_2B_PDFUA_1, Conformance.PDFX_4].includes(native.conformance) &&
          native.encryption !== Encryption.NONE) {
        throw new RangeError('PDF/A and PDF/X do not allow encryption');
      }
    }
    return native;
  }

  nativePolicy(value, buffers) {
    if (value === undefined || value === null) return this.policy;
    const values = this.values(value, POLICY_FIELDS, RenderPolicy, 'policy');
    const native = {};
    const status = this.library.zhtml2pdf_render_policy_init(native, koffi.sizeof(PolicyNative));
    if (status !== 0) throw new RenderError(status, 'incompatible render policy ABI');
    for (const field of POLICY_FIELDS) native[field] = this.policy[field];
    const ranges = {
      timeout_ms: [1, 3600000], max_memory_bytes: [64 * 1024 * 1024, 8 * 1024 * 1024 * 1024],
      max_output_bytes: [1024, 256 * 1024 * 1024], max_nodes: [1, 1000000],
      max_depth: [1, 256], max_pages: [1, 10000], strict_css: [0, 1],
      strict_fonts: [0, 1], require_sandbox: [1, 1],
    };
    for (const [field, supplied] of Object.entries(values)) {
      native[field] = field === 'worker_path'
        ? utf8(supplied, field, buffers)
        : integer(supplied, field, ...ranges[field]);
    }
    return native;
  }

  nativeStylesheets(value, buffers) {
    if (value === undefined || value === null) return [];
    let entries;
    if (Array.isArray(value)) {
      entries = value.map(item => item instanceof LocalStylesheet ? [item.name, item.css] : item);
    } else if (value instanceof Map) entries = [...value.entries()];
    else if (typeof value === 'object') entries = Object.entries(value);
    else throw new TypeError('stylesheets must be an object, Map, or array');
    if (entries.length > 256) throw new RangeError('at most 256 stylesheets are allowed');
    const names = new Set();
    let total = 0;
    const native = entries.map(entry => {
      if (!Array.isArray(entry) || entry.length !== 2) {
        throw new TypeError('each stylesheet must be a [name, css] pair');
      }
      const [name, css] = entry;
      if (typeof name !== 'string') throw new TypeError('stylesheet name must be a string');
      const encodedName = Buffer.from(name);
      utf8Decoder.decode(encodedName);
      if (encodedName.toString('utf8') !== name) {
        throw new TypeError('stylesheet name must be valid UTF-8');
      }
      if (name.length === 0 || name.startsWith('/') || name.includes('\0') ||
          name.includes('?') || name.includes('#') || name.includes('\\') ||
          name.split('/').some(part => part === '' || part === '.' || part === '..')) {
        throw new RangeError('stylesheet name must be a canonical relative path');
      }
      if (names.has(name)) throw new RangeError('stylesheet names must be unique');
      names.add(name);
      if (typeof css !== 'string' && !Buffer.isBuffer(css)) {
        throw new TypeError('stylesheet css must be a string or Buffer');
      }
      const cssBuffer = Buffer.from(css);
      utf8Decoder.decode(cssBuffer);
      if (typeof css === 'string' && cssBuffer.toString('utf8') !== css) {
        throw new TypeError('stylesheet css must be valid UTF-8');
      }
      total += cssBuffer.length;
      const nameBuffer = Buffer.from(`${name}\0`, 'utf8');
      buffers.push(nameBuffer, cssBuffer);
      return { name: nameBuffer, css: cssBuffer, css_size: cssBuffer.length };
    });
    if (total > 16 * 1024 * 1024) throw new RangeError('stylesheet snapshots exceed 16 MiB');
    return native;
  }

  nativeResources(value, options, buffers) {
    if (value === undefined || value === null) return [];
    let entries;
    if (Array.isArray(value)) {
      entries = value.map(item => item instanceof Resource
        ? [item.name, item.media_type, item.data] : item);
    } else if (value instanceof Map) {
      entries = [...value].map(([name, item]) =>
        item instanceof Resource ? [item.name, item.media_type, item.data]
          : Array.isArray(item) && item.length === 2 ? [name, item[0], item[1]] : item);
    } else if (typeof value === 'object') {
      entries = Object.entries(value).map(([name, item]) =>
        item instanceof Resource ? [item.name, item.media_type, item.data]
          : Array.isArray(item) && item.length === 2 ? [name, item[0], item[1]] : item);
    } else throw new TypeError('resources must be an object, Map, or array');
    if (entries.length > 256) throw new RangeError('at most 256 resources are allowed');
    const names = new Set();
    let total = 0;
    let imageTotal = 0;
    let fontTotal = 0;
    let fontCount = 0;
    const maxImage = options === null ? 8 * 1024 * 1024 : options.max_image_bytes;
    const maxTotalImage = options === null ? 32 * 1024 * 1024 : options.max_total_image_bytes;
    return entries.map(entry => {
      if (!Array.isArray(entry) || entry.length !== 3) {
        throw new TypeError('each resource must be a [name, media_type, data] tuple');
      }
      const [name, mediaType, data] = entry;
      if (typeof name !== 'string') throw new TypeError('resource name must be a string');
      const encodedName = Buffer.from(name);
      utf8Decoder.decode(encodedName);
      if (encodedName.toString('utf8') !== name ||
          encodedName.length === 0 || encodedName.length > 4096 || name.startsWith('/') ||
          /[:\\?#\0]/.test(name) ||
          name.split('/').some(part => part === '' || part === '.' || part === '..')) {
        throw new RangeError('resource name must be a canonical relative path');
      }
      if (names.has(name)) throw new RangeError('resource names must be unique');
      names.add(name);
      if (typeof mediaType !== 'string') {
        throw new TypeError('resource media_type must be a string');
      }
      if (Buffer.byteLength(mediaType) > 1024 ||
          !/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+\/[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/.test(mediaType)) {
        throw new RangeError('resource media_type must be a token/token MIME type');
      }
      if (!Buffer.isBuffer(data) && !(data instanceof Uint8Array) &&
          !(data instanceof ArrayBuffer)) {
        throw new TypeError('resource data must be a Buffer or binary array');
      }
      const bytes = Buffer.from(data);
      total += bytes.length;
      if (total > 96 * 1024 * 1024) throw new RangeError('resource snapshots exceed 96 MiB');
      const lowerType = mediaType.toLowerCase();
      if (lowerType.startsWith('image/')) {
        if (bytes.length === 0 || bytes.length >= maxImage) {
          throw new RangeError('image resource exceeds image limits or is empty');
        }
        imageTotal += bytes.length;
        if (imageTotal > maxTotalImage) {
          throw new RangeError('image resources exceed max_total_image_bytes');
        }
      } else if (lowerType.startsWith('font/') ||
                 lowerType.startsWith('application/font-') ||
                 lowerType === 'application/vnd.ms-fontobject') {
        if (bytes.length === 0 || bytes.length > 16 * 1024 * 1024) {
          throw new RangeError('font resource exceeds 16 MiB or is empty');
        }
        fontTotal += bytes.length;
        if (++fontCount > 32 || fontTotal > 64 * 1024 * 1024) {
          throw new RangeError('font resources exceed font budgets');
        }
      }
      const nameBuffer = Buffer.from(`${name}\0`, 'utf8');
      const typeBuffer = Buffer.from(`${mediaType}\0`, 'utf8');
      buffers.push(nameBuffer, typeBuffer, bytes);
      return {
        name: nameBuffer, media_type: typeBuffer, bytes, byte_size: bytes.length,
      };
    });
  }

  request(html, options = {}, features = undefined, policy = undefined,
    stylesheets = undefined, resources = undefined) {
    if (this.closed) throw new Error('Converter is closed');
    if (this.active) throw new RenderError(2, 'converter is already rendering');
    if (typeof html !== 'string' && !Buffer.isBuffer(html)) {
      throw new TypeError('html must be a string or Buffer');
    }
    let config = options;
    if (features !== undefined || policy !== undefined || stylesheets !== undefined ||
        resources !== undefined ||
        config instanceof PdfOptions) {
      config = { options, features, policy, stylesheets, resources };
    } else if (config instanceof PdfFeatures) {
      config = { features: config };
    } else if (config instanceof RenderPolicy) {
      config = { policy: config };
    } else if (OPTION_FIELDS.some(field =>
      Object.prototype.hasOwnProperty.call(config || {}, field))) {
      config = { options: config };
    } else if (config === undefined || config === null) {
      config = {};
    }
    if (typeof config !== 'object' || Array.isArray(config)) {
      throw new TypeError('conversion configuration must be an object');
    }
    const unknown = Object.keys(config).filter(key =>
      !['options', 'features', 'policy', 'stylesheets', 'resources'].includes(key));
    if (unknown.length) throw new TypeError(`unknown conversion field: ${unknown[0]}`);
    const data = Buffer.from(html);
    utf8Decoder.decode(data);
    if (typeof html === 'string' && data.toString('utf8') !== html) {
      throw new TypeError('html must be valid UTF-8');
    }
    if (data.length === 0) throw new RangeError('html must not be empty');
    const buffers = [];
    const nativeOptions = this.nativeOptions(config.options, buffers);
    const nativeFeatures = this.nativeFeatures(config.features, nativeOptions, buffers);
    const nativePolicy = this.nativePolicy(config.policy, buffers);
    const sheets = this.nativeStylesheets(config.stylesheets, buffers);
    const localResources = this.nativeResources(config.resources, nativeOptions, buffers);
    const maxInput = nativeOptions === null ? 32 * 1024 * 1024 : nativeOptions.max_input_bytes;
    if (data.length >= maxInput) throw new RangeError('html is too large for max_input_bytes');
    const result = [null];
    const withResources = localResources.length !== 0;
    const withStylesheets = sheets.length !== 0;
    const args = [this.task, data, data.length];
    const render = withResources ? this.library.zhtml2pdf_render_with_resources
      : withStylesheets ? this.library.zhtml2pdf_render_with_stylesheets
        : this.library.zhtml2pdf_render;
    if (withResources || withStylesheets) args.push(sheets, sheets.length);
    if (withResources) args.push(localResources, localResources.length);
    args.push(nativeOptions, nativeFeatures, nativePolicy, result);
    return {
      data, result, render, args, buffers, nativeOptions, nativeFeatures,
      nativePolicy, sheets, localResources,
    };
  }

  readResult(status, result) {
    const pointer = result[0];
    try {
      if (status !== 0) {
        const message = pointer === null ? null : this.library.zhtml2pdf_result_message(pointer);
        throw new RenderError(status, message || 'no diagnostic result');
      }
      if (pointer === null) throw new Error('HTML to PDF conversion returned no result');
      const size = Number(this.library.zhtml2pdf_result_pdf_size(pointer));
      const pdf = this.library.zhtml2pdf_result_pdf(pointer);
      if (!Number.isSafeInteger(size) || size <= 0 || pdf === null) {
        throw new Error('HTML to PDF conversion returned no PDF data');
      }
      return Buffer.from(koffi.decode(pdf, 'uint8_t', size));
    } finally {
      if (pointer !== null) this.library.zhtml2pdf_result_free(pointer);
    }
  }

  convert(html, options, features, policy, stylesheets, resources) {
    const prepared = this.request(html, options, features, policy, stylesheets, resources);
    this.active = true;
    try {
      return this.readResult(prepared.render.apply(this.library, prepared.args), prepared.result);
    } finally {
      this.active = false;
    }
  }

  preflight(html, options, features, policy, stylesheets, resources) {
      const prepared = this.request(html, options, features, policy, stylesheets, resources);
      prepared.render = prepared.sheets.length || prepared.localResources.length
        ? this.library.zhtml2pdf_preflight_with_resources
        : this.library.zhtml2pdf_preflight;
      if (prepared.sheets.length && !prepared.localResources.length)
        prepared.args.splice(5, 0, prepared.localResources, 0);
      this.active = true;
      try {
        const status = prepared.render.apply(this.library, prepared.args);
        const pointer = prepared.result[0];
        try {
          if (pointer === null) throw new Error('preflight returned no result');
          const report = this.library.zhtml2pdf_preflight_json(pointer);
          if (!report) throw new Error('preflight returned no JSON report');
          return JSON.parse(report);
        } finally {
          if (pointer !== null) this.library.zhtml2pdf_result_free(pointer);
          void status;
        }
      } finally {
        this.active = false;
    }
  }

  convertAsync(html, options, features, policy, stylesheets, resources) {
    const prepared = this.request(html, options, features, policy, stylesheets, resources);
    this.active = true;
    return new Promise((resolve, reject) => {
      try {
        prepared.render.async(...prepared.args, (error, status) => {
          this.active = false;
          try {
            if (error) {
              const result = prepared.result[0];
              if (result !== null) this.library.zhtml2pdf_result_free(result);
              reject(error);
            } else {
              resolve(this.readResult(status, prepared.result));
            }
          } catch (failure) {
            reject(failure);
          }
        });
      } catch (error) {
        this.active = false;
        if (prepared.result[0] !== null) this.library.zhtml2pdf_result_free(prepared.result[0]);
        reject(error);
      }
    });
  }

  close() {
    if (this.closed) return;
    if (this.active) throw new RenderError(2, 'wait for rendering before closing');
    const status = this.library.zhtml2pdf_task_free(this.task);
    if (status !== 0) throw new RenderError(status, 'could not free render task');
    this.closed = true;
  }

  cancel() {
    if (this.closed) throw new Error('Converter is closed');
    const status = this.library.zhtml2pdf_task_cancel(this.task);
    if (status !== 0) throw new RenderError(status, 'could not cancel render task');
  }

  setTimeoutMs(timeoutMs) {
    if (this.closed) throw new Error('Converter is closed');
    if (this.active) throw new RenderError(2, 'converter is already rendering');
    this.policy.timeout_ms = integer(timeoutMs, 'timeoutMs', 1, 3600000);
  }
}

module.exports = {
  Converter, RenderError, PdfOptions, PdfFeatures, RenderPolicy, LocalStylesheet,
  Resource, LocalResource,
  Paper, Orientation, PdfVersion, Compression, ObjectStreams, Encryption, Printing, Conformance,
  defaultLibraryPath, defaultWorkerPath,
};
