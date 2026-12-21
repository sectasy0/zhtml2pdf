<?php

const ZHTML2PDF_PAPER_AUTO = 0;
const ZHTML2PDF_PAPER_A4 = 1;
const ZHTML2PDF_PAPER_A5 = 2;
const ZHTML2PDF_PAPER_LETTER = 3;
const ZHTML2PDF_PAPER_LEGAL = 4;
const ZHTML2PDF_PAPER_CUSTOM = 5;
const ZHTML2PDF_ORIENTATION_AUTO = 0;
const ZHTML2PDF_ORIENTATION_PORTRAIT = 1;
const ZHTML2PDF_ORIENTATION_LANDSCAPE = 2;
const ZHTML2PDF_PDF_AUTO = 0;
const ZHTML2PDF_PDF_1_4 = 1;
const ZHTML2PDF_PDF_1_5 = 2;
const ZHTML2PDF_PDF_1_6 = 3;
const ZHTML2PDF_PDF_1_7 = 4;
const ZHTML2PDF_PDF_2_0 = 5;
const ZHTML2PDF_COMPRESSION_PRESERVE = 0;
const ZHTML2PDF_COMPRESSION_COMPRESS = 1;
const ZHTML2PDF_COMPRESSION_UNCOMPRESSED = 2;
const ZHTML2PDF_OBJECT_STREAMS_PRESERVE = 0;
const ZHTML2PDF_OBJECT_STREAMS_DISABLE = 1;
const ZHTML2PDF_OBJECT_STREAMS_GENERATE = 2;
const ZHTML2PDF_ENCRYPTION_NONE = 0;
const ZHTML2PDF_ENCRYPTION_AES_256 = 1;
const ZHTML2PDF_PRINT_FULL = 0;
const ZHTML2PDF_PRINT_LOW_RESOLUTION = 1;
const ZHTML2PDF_PRINT_NONE = 2;
const ZHTML2PDF_CONFORMANCE_NONE = 0;
const ZHTML2PDF_CONFORMANCE_PDFA_2B = 1;
const ZHTML2PDF_CONFORMANCE_PDFUA_1 = 2;
const ZHTML2PDF_CONFORMANCE_PDFA_2B_PDFUA_1 = 3;
const ZHTML2PDF_CONFORMANCE_PDFX_4 = 4;

const ZHTML2PDF_TYPES = '
typedef struct {
  size_t struct_size; unsigned int abi_version;
  int paper; int orientation; double page_width_mm; double page_height_mm;
  double margin_top_mm; double margin_right_mm; double margin_bottom_mm; double margin_left_mm;
  const char* font_family; double font_size_pt; double line_height;
  double text_color[4]; double page_background[4];
  unsigned int print_backgrounds; unsigned int print_fixed_elements;
  const char* css_override; const char* title; const char* author;
  const char* subject; const char* keywords; const char* creator;
  const char* creation_date; const char* modification_date;
  unsigned int include_dates; int pdf_version; int compression; unsigned int linearize;
  size_t max_input_bytes; size_t max_image_bytes; size_t max_total_image_bytes;
  size_t max_image_pixels; size_t max_total_image_pixels;
  unsigned int max_image_dimension; unsigned int allow_local_images;
  unsigned int allow_data_images;
} zhtml2pdf_pdf_options;
typedef struct {
  size_t struct_size; unsigned int abi_version; int object_streams; int encryption;
  const char* user_password; const char* owner_password;
  unsigned int allow_copy; unsigned int allow_modify; int printing;
  unsigned int encrypt_metadata; int conformance;
} zhtml2pdf_pdf_features;
typedef struct {
  size_t struct_size; unsigned int abi_version; unsigned int timeout_ms;
  size_t max_memory_bytes; size_t max_output_bytes; size_t max_nodes;
  size_t max_depth; size_t max_pages; unsigned int strict_css;
  unsigned int strict_fonts; unsigned int require_sandbox; const char* worker_path;
} zhtml2pdf_render_policy;
typedef struct {
  const char* name; const unsigned char* css; size_t css_size;
} zhtml2pdf_local_stylesheet;
typedef struct {
  const char* name; const char* media_type;
  const unsigned char* bytes; size_t byte_size;
} zhtml2pdf_resource;
';
const ZHTML2PDF_CDEF = ZHTML2PDF_TYPES . '
void zhtml2pdf_pdf_options_init(zhtml2pdf_pdf_options*);
void zhtml2pdf_pdf_features_init(zhtml2pdf_pdf_features*, size_t);
int zhtml2pdf_render_policy_init(zhtml2pdf_render_policy*, size_t);
void* zhtml2pdf_task_create(void);
int zhtml2pdf_task_cancel(void*);
int zhtml2pdf_task_free(void*);
int zhtml2pdf_render(void*, const unsigned char*, size_t,
  const zhtml2pdf_pdf_options*, const zhtml2pdf_pdf_features*,
  const zhtml2pdf_render_policy*, void**);
int zhtml2pdf_render_with_stylesheets(void*, const unsigned char*, size_t,
  const zhtml2pdf_local_stylesheet*, size_t,
  const zhtml2pdf_pdf_options*, const zhtml2pdf_pdf_features*,
  const zhtml2pdf_render_policy*, void**);
int zhtml2pdf_render_with_resources(void*, const unsigned char*, size_t,
  const zhtml2pdf_local_stylesheet*, size_t, const zhtml2pdf_resource*, size_t,
  const zhtml2pdf_pdf_options*, const zhtml2pdf_pdf_features*,
  const zhtml2pdf_render_policy*, void**);
int zhtml2pdf_preflight(void*, const unsigned char*, size_t,
  const zhtml2pdf_pdf_options*, const zhtml2pdf_pdf_features*,
  const zhtml2pdf_render_policy*, void**);
int zhtml2pdf_preflight_with_resources(void*, const unsigned char*, size_t,
  const zhtml2pdf_local_stylesheet*, size_t, const zhtml2pdf_resource*, size_t,
  const zhtml2pdf_pdf_options*, const zhtml2pdf_pdf_features*,
  const zhtml2pdf_render_policy*, void**);
const unsigned char* zhtml2pdf_result_pdf(const void*);
size_t zhtml2pdf_result_pdf_size(const void*);
const char* zhtml2pdf_result_message(const void*);
const char* zhtml2pdf_preflight_json(const void*);
void zhtml2pdf_result_free(void*);
';

abstract class NativeConfiguration {
  public function __construct(array $values = []) {
    foreach ($values as $field => $value) {
      if (!property_exists($this, (string) $field)) {
        throw new InvalidArgumentException("Unknown configuration field '$field'");
      }
      $this->$field = $value;
    }
  }

  public function values(): array {
    $values = [];
    foreach (get_object_vars($this) as $field => $value) {
      if ($value !== null) $values[$field] = $value;
    }
    return $values;
  }
}

class PdfOptions extends NativeConfiguration {
  public ?int $paper = null;
  public ?int $orientation = null;
  public ?float $page_width_mm = null;
  public ?float $page_height_mm = null;
  public ?float $margin_top_mm = null;
  public ?float $margin_right_mm = null;
  public ?float $margin_bottom_mm = null;
  public ?float $margin_left_mm = null;
  public ?string $font_family = null;
  public ?float $font_size_pt = null;
  public ?float $line_height = null;
  public ?array $text_color = null;
  public ?array $page_background = null;
  public ?bool $print_backgrounds = null;
  public ?bool $print_fixed_elements = null;
  public ?string $css_override = null;
  public ?string $title = null;
  public ?string $author = null;
  public ?string $subject = null;
  public ?string $keywords = null;
  public ?string $creator = null;
  public ?string $creation_date = null;
  public ?string $modification_date = null;
  public ?bool $include_dates = null;
  public ?int $pdf_version = null;
  public ?int $compression = null;
  public ?bool $linearize = null;
  public ?int $max_input_bytes = null;
  public ?int $max_image_bytes = null;
  public ?int $max_total_image_bytes = null;
  public ?int $max_image_pixels = null;
  public ?int $max_total_image_pixels = null;
  public ?int $max_image_dimension = null;
  public ?bool $allow_local_images = null;
  public ?bool $allow_data_images = null;
}

class PdfFeatures extends NativeConfiguration {
  public ?int $object_streams = null;
  public ?int $encryption = null;
  public ?string $user_password = null;
  public ?string $owner_password = null;
  public ?bool $allow_copy = null;
  public ?bool $allow_modify = null;
  public ?int $printing = null;
  public ?bool $encrypt_metadata = null;
  public ?int $conformance = null;
}

class RenderPolicy extends NativeConfiguration {
  public ?int $timeout_ms = null;
  public ?int $max_memory_bytes = null;
  public ?int $max_output_bytes = null;
  public ?int $max_nodes = null;
  public ?int $max_depth = null;
  public ?int $max_pages = null;
  public ?bool $strict_css = null;
  public ?bool $strict_fonts = null;
  public ?bool $require_sandbox = null;
  public ?string $worker_path = null;
}

class LocalResource {
  public string $bytes;

  public function __construct(
    public string $name,
    public string $media_type,
    public string $data
  ) {
    $this->bytes = $data;
  }
}

class_alias(LocalResource::class, 'Resource');

function default_zhtml2pdf_library_path(): string {
  return match (PHP_OS_FAMILY) {
    'Windows' => 'zhtml2pdf.dll',
    'Darwin' => 'libzhtml2pdf.dylib',
    default => 'libzhtml2pdf.so',
  };
}

function default_zhtml2pdf_worker_path(): string {
  return PHP_OS_FAMILY === 'Windows' ? 'zhtml2pdf.exe' : 'zhtml2pdf';
}

function default_zhtml2pdf_library(?string $path = null) {
  return FFI::cdef(ZHTML2PDF_CDEF, $path ?? default_zhtml2pdf_library_path());
}

class RenderException extends RuntimeException {
  public function __construct(public readonly int $status, string $message) {
    parent::__construct("HTML to PDF conversion failed (status $status): $message", $status);
  }
}

class Converter {
  private const ENUM_RANGES = [
    'paper' => [0, 5], 'orientation' => [0, 2], 'pdf_version' => [0, 5],
    'compression' => [0, 2], 'object_streams' => [0, 2],
    'encryption' => [0, 1], 'printing' => [0, 2], 'conformance' => [0, 4],
  ];
  private const LIMIT_RANGES = [
    'max_input_bytes' => [1, 33554432],
    'max_image_bytes' => [1, 8388608],
    'max_total_image_bytes' => [1, 33554432],
    'max_image_pixels' => [1, 16777216],
    'max_total_image_pixels' => [1, 33554432],
    'max_image_dimension' => [1, 32768],
    'timeout_ms' => [1, 3600000],
    'max_memory_bytes' => [67108864, 8589934592],
    'max_output_bytes' => [1024, 268435456],
    'max_nodes' => [1, 1000000], 'max_depth' => [1, 256],
    'max_pages' => [1, 10000],
  ];
  private const BOOL_FIELDS = [
    'print_backgrounds', 'print_fixed_elements', 'include_dates', 'linearize',
    'allow_local_images', 'allow_data_images', 'allow_copy', 'allow_modify',
    'encrypt_metadata', 'strict_css', 'strict_fonts', 'require_sandbox',
  ];
  private const STRING_FIELDS = [
    'font_family', 'css_override', 'title', 'author', 'subject', 'keywords',
    'creator', 'creation_date', 'modification_date', 'user_password',
    'owner_password', 'worker_path',
  ];

  private bool $closed = true;
  private $library;
  private $policy;
  private $task;
  private $workerPathBuffer = null;
  private array $policyBuffers = [];
  private $defaultOptions = null;
  private $defaultFeatures = null;
  private $defaultPolicy = null;

  public function __construct(
    $library = null,
    ?string $workerPath = null,
    $options = null,
    $features = null,
    $policy = null
  ) {
    $this->library = $library ?? default_zhtml2pdf_library();
    $this->defaultOptions = $this->configurationValues($options, PdfOptions::class);
    $this->defaultFeatures = $this->configurationValues($features, PdfFeatures::class);
    $this->defaultPolicy = $this->configurationValues($policy, RenderPolicy::class);
    $this->policy = $this->library->new('zhtml2pdf_render_policy');
    $status = $this->library->zhtml2pdf_render_policy_init(
      FFI::addr($this->policy), FFI::sizeof($this->policy)
    );
    if ($status !== 0) throw new RenderException($status, 'incompatible render policy ABI');
    $this->applyConfiguration($this->policy, $this->defaultPolicy, $this->policyBuffers);
    if ($workerPath !== null) {
      $this->workerPathBuffer = $this->cstring($workerPath, 'workerPath', $this->policyBuffers);
      $this->policy->worker_path = FFI::addr($this->workerPathBuffer[0]);
    } elseif (isset($this->defaultPolicy['worker_path'])) {
      $this->workerPathBuffer = end($this->policyBuffers);
    }
    $this->validatePolicy($this->policy);
    $this->task = $this->library->zhtml2pdf_task_create();
    if ($this->task === null || FFI::isNull($this->task)) {
      throw new RuntimeException('Could not allocate render task');
    }
    $this->closed = false;
  }

  public function convert(
    string $html,
    $options = null,
    $features = null,
    $policy = null,
    array $stylesheets = [],
    array $resources = []
  ): string {
    return $this->execute(false, $html, $options, $features, $policy, $stylesheets, $resources);
  }

  public function preflight(
    string $html,
    $options = null,
    $features = null,
    $policy = null,
    array $stylesheets = [],
    array $resources = []
  ): array {
    $value = json_decode(
      $this->execute(true, $html, $options, $features, $policy, $stylesheets, $resources),
      true,
      flags: JSON_THROW_ON_ERROR
    );
    return $value;
  }

  private function execute(
    bool $preflight,
    string $html,
    $options,
    $features,
    $policy,
    array $stylesheets,
    array $resources
  ): string {
    $this->ensureOpen();
    $optionsValues = array_merge(
      $this->defaultOptions ?? [],
      $this->configurationValues($options, PdfOptions::class) ?? []
    );
    $featuresValues = array_merge(
      $this->defaultFeatures ?? [],
      $this->configurationValues($features, PdfFeatures::class) ?? []
    );
    $policyValues = $this->configurationValues($policy, RenderPolicy::class);

    $optionBuffers = [];
    $nativeOptions = $this->library->new('zhtml2pdf_pdf_options');
    $this->library->zhtml2pdf_pdf_options_init(FFI::addr($nativeOptions));
    $this->applyConfiguration($nativeOptions, $optionsValues, $optionBuffers);
    $this->validateOptions($nativeOptions);

    $featureBuffers = [];
    $nativeFeatures = $this->library->new('zhtml2pdf_pdf_features');
    $this->library->zhtml2pdf_pdf_features_init(
      FFI::addr($nativeFeatures), FFI::sizeof($nativeFeatures)
    );
    $this->applyConfiguration($nativeFeatures, $featuresValues, $featureBuffers);
    $this->validateFeatures($nativeFeatures);

    $policyBuffers = [];
    $nativePolicy = $this->policy;
    if ($policyValues !== null) {
      $nativePolicy = $this->library->new('zhtml2pdf_render_policy');
      $status = $this->library->zhtml2pdf_render_policy_init(
        FFI::addr($nativePolicy), FFI::sizeof($nativePolicy)
      );
      if ($status !== 0) throw new RenderException($status, 'incompatible render policy ABI');
      $this->copyPolicy($this->policy, $nativePolicy);
      $this->applyConfiguration($nativePolicy, $policyValues, $policyBuffers);
      $this->validatePolicy($nativePolicy);
    }

    $maxInput = (int) $nativeOptions->max_input_bytes;
    if ($html === '' || strlen($html) >= $maxInput) {
      throw new InvalidArgumentException('html must be nonempty and smaller than max_input_bytes');
    }
    $data = FFI::new('unsigned char[' . max(1, strlen($html)) . ']');
    FFI::memcpy($data, $html, strlen($html));
    $stylesheetBuffers = [];
    $sheetCount = count($stylesheets);
    $sheetData = $this->nativeStylesheets($stylesheets, $stylesheetBuffers);
    $resourceBuffers = [];
    $resourceCount = count($resources);
    $resourceData = $this->nativeResources(
      $resources, $resourceBuffers, (int) $nativeOptions->max_image_bytes,
      (int) $nativeOptions->max_total_image_bytes
    );
    $result = FFI::new('void*');
    try {
      if ($preflight && ($resourceCount !== 0 || $sheetCount !== 0)) {
        $status = $this->library->zhtml2pdf_preflight_with_resources(
          $this->task, $data, strlen($html),
          $sheetCount ? FFI::addr($sheetData[0]) : null, $sheetCount,
          $resourceCount ? FFI::addr($resourceData[0]) : null, $resourceCount,
          FFI::addr($nativeOptions),
          FFI::addr($nativeFeatures), FFI::addr($nativePolicy), FFI::addr($result)
        );
      } elseif ($resourceCount !== 0) {
        $status = $this->library->zhtml2pdf_render_with_resources(
          $this->task, $data, strlen($html), FFI::addr($sheetData[0]), $sheetCount,
          FFI::addr($resourceData[0]), $resourceCount, FFI::addr($nativeOptions),
          FFI::addr($nativeFeatures), FFI::addr($nativePolicy), FFI::addr($result)
        );
      } elseif ($preflight) {
        $status = $this->library->zhtml2pdf_preflight(
          $this->task, $data, strlen($html), FFI::addr($nativeOptions),
          FFI::addr($nativeFeatures), FFI::addr($nativePolicy), FFI::addr($result)
        );
      } elseif ($sheetCount === 0) {
        $status = $this->library->zhtml2pdf_render(
          $this->task, $data, strlen($html), FFI::addr($nativeOptions),
          FFI::addr($nativeFeatures), FFI::addr($nativePolicy), FFI::addr($result)
        );
      } else {
        $status = $this->library->zhtml2pdf_render_with_stylesheets(
          $this->task, $data, strlen($html), FFI::addr($sheetData[0]), $sheetCount,
          FFI::addr($nativeOptions), FFI::addr($nativeFeatures),
          FFI::addr($nativePolicy), FFI::addr($result)
        );
      }
      if ($status !== 0 && !$preflight) {
        $message = FFI::isNull($result) ? null : $this->library->zhtml2pdf_result_message($result);
        if ($message instanceof FFI\CData) {
          $message = FFI::isNull($message) ? null : FFI::string($message);
        }
        throw new RenderException($status, $message ?? 'no diagnostic result');
      }
      if (FFI::isNull($result)) {
        throw new RuntimeException('HTML to PDF conversion returned no result');
      }
      if ($preflight) {
        $report = $this->library->zhtml2pdf_preflight_json($result);
        if ($report === null || FFI::isNull($report)) {
          throw new RuntimeException('preflight returned no JSON report');
        }
        return FFI::string($report);
      }
      $size = $this->library->zhtml2pdf_result_pdf_size($result);
      $pdf = $this->library->zhtml2pdf_result_pdf($result);
      if ($size <= 0 || $pdf === null || FFI::isNull($pdf)) {
        throw new RuntimeException('HTML to PDF conversion returned no PDF data');
      }
      return FFI::string($pdf, $size);
    } finally {
      if (!FFI::isNull($result)) $this->library->zhtml2pdf_result_free($result);
    }
  }

  public function close(): void {
    if ($this->closed) return;
    $status = $this->library->zhtml2pdf_task_free($this->task);
    if ($status !== 0) throw new RenderException($status, 'could not free render task');
    $this->closed = true;
  }

  public function __destruct() {
    if (isset($this->task) && !$this->closed) $this->close();
  }

  public function cancel(): void {
    $this->ensureOpen();
    $status = $this->library->zhtml2pdf_task_cancel($this->task);
    if ($status !== 0) throw new RenderException($status, 'could not cancel render task');
  }

  public function setTimeoutMs(int $timeoutMs): void {
    $this->ensureOpen();
    $this->validateIntegerRange('timeout_ms', $timeoutMs);
    $this->policy->timeout_ms = $timeoutMs;
  }

  private function configurationValues($configuration, string $expected): ?array {
    if ($configuration === null) return null;
    if ($configuration instanceof $expected) return $configuration->values();
    if (is_array($configuration)) {
      $probe = new $expected();
      foreach ($configuration as $field => $_) {
        if (!property_exists($probe, (string) $field)) {
          throw new InvalidArgumentException("Unknown configuration field '$field'");
        }
      }
      return $configuration;
    }
    throw new InvalidArgumentException("Configuration must be an array or $expected");
  }

  private function applyConfiguration($native, ?array $values, array &$buffers): void {
    if ($values === null) return;
    foreach ($values as $field => $value) {
      $this->validateScalar($field, $value);
      if (in_array($field, self::STRING_FIELDS, true)) {
        $native->$field = $value === null ? null
          : FFI::addr($this->cstring($value, $field, $buffers)[0]);
      } elseif ($field === 'text_color' || $field === 'page_background') {
        if (!is_array($value) || count($value) !== 4) {
          throw new InvalidArgumentException("$field must contain four components");
        }
        foreach (array_values($value) as $index => $component) {
          if (!is_numeric($component) || !is_finite((float) $component) ||
              $component < 0 || $component > 1) {
            throw new InvalidArgumentException("$field components must be in 0..1");
          }
          $native->$field[$index] = (float) $component;
        }
      } elseif (in_array($field, self::BOOL_FIELDS, true)) {
        $native->$field = (int) $value;
      } else {
        $native->$field = $value;
      }
    }
  }

  private function validateScalar(string $field, $value): void {
    if (in_array($field, self::STRING_FIELDS, true)) {
      if (!is_string($value) && $value !== null) {
        throw new InvalidArgumentException("$field must be a string or null");
      }
      return;
    }
    if ($field === 'text_color' || $field === 'page_background') return;
    if (in_array($field, self::BOOL_FIELDS, true)) {
      if (!is_bool($value) && $value !== 0 && $value !== 1) {
        throw new InvalidArgumentException("$field must be boolean, 0, or 1");
      }
      return;
    }
    if (isset(self::ENUM_RANGES[$field])) {
      $this->validateIntegerRange($field, $value, self::ENUM_RANGES[$field]);
    } elseif (isset(self::LIMIT_RANGES[$field])) {
      $this->validateIntegerRange($field, $value, self::LIMIT_RANGES[$field]);
    } elseif (str_contains($field, '_mm') || in_array($field, ['font_size_pt', 'line_height'], true)) {
      if (!is_numeric($value) || !is_finite((float) $value)) {
        throw new InvalidArgumentException("$field must be finite numeric");
      }
    }
  }

  private function validateIntegerRange(string $field, $value, ?array $range = null): void {
    $range ??= self::LIMIT_RANGES[$field] ?? null;
    if (!is_int($value) || ($range !== null && ($value < $range[0] || $value > $range[1]))) {
      $bounds = $range === null ? '' : " in {$range[0]}..{$range[1]}";
      throw new InvalidArgumentException("$field must be an integer$bounds");
    }
  }

  private function cstring(string $value, string $field, ?array &$buffers = null) {
    if (str_contains($value, "\0")) {
      throw new InvalidArgumentException("$field contains a NUL byte");
    }
    $buffer = FFI::new('char[' . (strlen($value) + 1) . ']');
    if ($value !== '') FFI::memcpy($buffer, $value, strlen($value));
    if ($buffers !== null) $buffers[] = $buffer;
    return $buffer;
  }

  private function validateOptions($options): void {
    foreach (['page_width_mm', 'page_height_mm', 'font_size_pt'] as $field) {
      if (!is_finite((float) $options->$field) || $options->$field <= 0) {
        throw new InvalidArgumentException("$field must be positive and finite");
      }
    }
    if ($options->font_size_pt < 0.1) {
      throw new InvalidArgumentException('font_size_pt must be at least 0.1');
    }
    if (!is_finite((float) $options->line_height) || $options->line_height < 0) {
      throw new InvalidArgumentException('line_height must be non-negative and finite');
    }
    foreach (['margin_top_mm', 'margin_right_mm', 'margin_bottom_mm', 'margin_left_mm'] as $field) {
      $value = (float) $options->$field;
      if (!is_finite($value) || ($value < 0 && $value != -1.0)) {
        throw new InvalidArgumentException("$field must be -1 or non-negative");
      }
    }
    if (!$options->include_dates &&
        (!FFI::isNull($options->creation_date) || !FFI::isNull($options->modification_date))) {
      throw new InvalidArgumentException('creation_date and modification_date require include_dates');
    }
    foreach (['font_family', 'css_override', 'title', 'author', 'subject', 'keywords',
              'creator', 'creation_date', 'modification_date'] as $field) {
      if (!FFI::isNull($options->$field) &&
          strlen(FFI::string($options->$field)) > $options->max_input_bytes) {
        throw new InvalidArgumentException("$field exceeds max_input_bytes");
      }
    }
  }

  private function validateFeatures($features): void {
    if (in_array($features->conformance, [
      ZHTML2PDF_CONFORMANCE_PDFA_2B,
      ZHTML2PDF_CONFORMANCE_PDFA_2B_PDFUA_1,
      ZHTML2PDF_CONFORMANCE_PDFX_4,
    ], true) && $features->encryption !== ZHTML2PDF_ENCRYPTION_NONE) {
      throw new InvalidArgumentException('PDF/A and PDF/X do not allow encryption');
    }
    if ($features->encryption === 0) {
      if (!FFI::isNull($features->user_password) || !FFI::isNull($features->owner_password) ||
          !$features->allow_copy || !$features->allow_modify ||
          $features->printing !== ZHTML2PDF_PRINT_FULL || !$features->encrypt_metadata) {
        throw new InvalidArgumentException('passwords and permission settings require encryption');
      }
      return;
    }
    if (FFI::isNull($features->user_password) || FFI::isNull($features->owner_password)) {
      throw new InvalidArgumentException('AES-256 requires both passwords');
    }
    $user = FFI::string($features->user_password);
    $owner = FFI::string($features->owner_password);
    foreach ([$user, $owner] as $password) {
      if (strlen($password) < 1 || strlen($password) > 127 || !preg_match('/^[\x20-\x7e]+$/', $password)) {
        throw new InvalidArgumentException('passwords must be 1..127 printable ASCII bytes');
      }
    }
    if ($user === $owner) throw new InvalidArgumentException('user and owner passwords must differ');
  }

  private function validatePolicy($policy): void {
    if ((int) $policy->require_sandbox !== 1) {
      throw new InvalidArgumentException('require_sandbox must be 1');
    }
  }

  private function copyPolicy($from, $to): void {
    foreach (['timeout_ms', 'max_memory_bytes', 'max_output_bytes', 'max_nodes',
              'max_depth', 'max_pages', 'strict_css', 'strict_fonts',
              'require_sandbox'] as $field) {
      $to->$field = $from->$field;
    }
    $to->worker_path = $this->workerPathBuffer === null
      ? null
      : FFI::addr($this->workerPathBuffer[0]);
  }

  private function nativeStylesheets(array $stylesheets, array &$buffers) {
    if (count($stylesheets) > 256) {
      throw new InvalidArgumentException('too many stylesheets (maximum 256)');
    }
    $sheets = $this->library->new(
      'zhtml2pdf_local_stylesheet[' . max(1, count($stylesheets)) . ']'
    );
    $total = 0;
    $seen = [];
    $index = 0;
    foreach ($stylesheets as $name => $css) {
      if (!is_string($name) || !is_string($css)) {
        throw new InvalidArgumentException('stylesheet names and contents must be strings');
      }
      if ($name === '' || strlen($name) > 4096 ||
          str_contains($name, "\0") || str_contains($css, "\0")) {
        throw new InvalidArgumentException('invalid stylesheet name or NUL-containing content');
      }
      if (isset($seen[$name])) throw new InvalidArgumentException('duplicate stylesheet name');
      $seen[$name] = true;
      $total += strlen($css);
      if ($total > 16777216) throw new InvalidArgumentException('stylesheets exceed 16 MiB total');
      $nameBuffer = $this->cstring($name, 'stylesheet name', $buffers);
      $cssBuffer = FFI::new('unsigned char[' . max(1, strlen($css)) . ']');
      if ($css !== '') FFI::memcpy($cssBuffer, $css, strlen($css));
      $buffers[] = $cssBuffer;
      $sheets[$index]->name = FFI::addr($nameBuffer[0]);
      $sheets[$index]->css = FFI::addr($cssBuffer[0]);
      $sheets[$index]->css_size = strlen($css);
      $index++;
    }
    return $sheets;
  }

  private function nativeResources(
    array $resources, array &$buffers, int $maxImageBytes, int $maxTotalImageBytes
  ) {
    if (count($resources) > 256) {
      throw new InvalidArgumentException('too many resources (maximum 256)');
    }
    $native = $this->library->new(
      'zhtml2pdf_resource[' . max(1, count($resources)) . ']'
    );
    $total = $imageTotal = $fontTotal = $fontCount = 0;
    $seen = [];
    $entries = [];
    foreach ($resources as $name => $resource) {
      if ($resource instanceof LocalResource) {
        $entries[] = [$resource->name, $resource->media_type, $resource->data];
      } elseif (is_int($name) && is_array($resource)) {
        if (array_keys($resource) === [0, 1, 2]) {
          $entries[] = [$resource[0], $resource[1], $resource[2]];
        } elseif (isset($resource['name'], $resource['media_type']) &&
                  (array_key_exists('data', $resource) || array_key_exists('bytes', $resource))) {
          $entries[] = [$resource['name'], $resource['media_type'],
                        $resource['data'] ?? $resource['bytes']];
        } else {
          throw new InvalidArgumentException('each resource must identify name, media_type, and data');
        }
      } elseif (is_string($name) && is_array($resource) &&
                array_keys($resource) === [0, 1]) {
        $entries[] = [$name, $resource[0], $resource[1]];
      } else {
        throw new InvalidArgumentException('each resource must be a Resource or resource array');
      }
    }
    foreach ($entries as $index => [$name, $mediaType, $data]) {
      if (!is_string($name) || !is_string($mediaType) || !is_string($data)) {
        throw new InvalidArgumentException('resource name, media_type, and data must be strings');
      }
      if ($name === '' || strlen($name) > 4096 || str_contains($name, "\0") ||
          !preg_match('//u', $name) ||
          str_starts_with($name, '/') || preg_match('/[:\\\\?#]/', $name)) {
        throw new InvalidArgumentException('resource name must be a canonical UTF-8 relative path');
      }
      foreach (explode('/', $name) as $part) {
        if ($part === '' || $part === '.' || $part === '..') {
          throw new InvalidArgumentException('resource name must be a canonical relative path');
        }
      }
      if (isset($seen[$name])) throw new InvalidArgumentException('duplicate resource name');
      $seen[$name] = true;
      if (strlen($mediaType) > 1024 ||
          !preg_match('/^[A-Za-z0-9!#$%&\'*+\-.^_`|~]+\/[A-Za-z0-9!#$%&\'*+\-.^_`|~]+$/D', $mediaType)) {
        throw new InvalidArgumentException('resource media_type must be token/token MIME text');
      }
      $size = strlen($data);
      $total += $size;
      if ($total > 100663296) throw new InvalidArgumentException('resources exceed 96 MiB total');
      $lowerType = strtolower($mediaType);
      if (str_starts_with($lowerType, 'image/')) {
        $imageTotal += $size;
        if ($size === 0 || $size >= $maxImageBytes || $imageTotal > $maxTotalImageBytes) {
          throw new InvalidArgumentException('image resource exceeds image budgets or is empty');
        }
      } elseif (str_starts_with($lowerType, 'font/') ||
                str_starts_with($lowerType, 'application/font-') ||
                $lowerType === 'application/vnd.ms-fontobject') {
        $fontTotal += $size;
        $fontCount++;
        if ($size === 0 || $size > 16777216 || $fontTotal > 67108864 || $fontCount > 32) {
          throw new InvalidArgumentException('font resource exceeds font budgets or is empty');
        }
      }
      $nameBuffer = $this->cstring($name, 'resource name', $buffers);
      $typeBuffer = $this->cstring($mediaType, 'resource media_type', $buffers);
      $dataBuffer = FFI::new('unsigned char[' . max(1, $size) . ']');
      if ($size !== 0) FFI::memcpy($dataBuffer, $data, $size);
      $buffers[] = $dataBuffer;
      $native[$index]->name = FFI::addr($nameBuffer[0]);
      $native[$index]->media_type = FFI::addr($typeBuffer[0]);
      $native[$index]->bytes = FFI::addr($dataBuffer[0]);
      $native[$index]->byte_size = $size;
    }
    return $native;
  }

  private function ensureOpen(): void {
    if ($this->closed) throw new RuntimeException('Converter is closed');
  }
}
