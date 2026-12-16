<?php

require_once __DIR__ . '/../src/zhtml2pdf.php';

const TEST_PDF = "%PDF-\0\xff";

class FakeLibrary {
  public int $freeCalls = 0;
  public int $closeCalls = 0;
  public int $status = 0;
  public bool $nullResult = false;
  public int $size = 7;
  public string $html = '';
  public $policy;
  public $options;
  public $features;
  public ?string $optionTitle = null;
  public int $optionPaper = 0;
  public int $featureEncryption = 0;
  public array $stylesheets = [];
  public array $resources = [];
  public bool $withResources = false;
  public int $optionsInitCalls = 0;
  public int $featuresInitCalls = 0;
  private $types;
  private $output;

  public function __construct() {
    $this->types = FFI::cdef(ZHTML2PDF_TYPES);
    $this->output = FFI::new('unsigned char[7]');
    FFI::memcpy($this->output, TEST_PDF, 7);
  }
  public function new(string $type) { return $this->types->new($type); }
  public function zhtml2pdf_render_policy_init($policy, $size) {
    $policy[0]->struct_size = $size;
    $policy[0]->abi_version = 1;
    $policy[0]->require_sandbox = 1;
    return 0;
  }
  public function zhtml2pdf_pdf_options_init($options) {
    $this->optionsInitCalls++;
    $options = $options[0];
    $options->struct_size = FFI::sizeof($options);
    $options->abi_version = 1;
    $options->page_width_mm = 210;
    $options->page_height_mm = 297;
    $options->margin_top_mm = -1;
    $options->margin_right_mm = -1;
    $options->margin_bottom_mm = -1;
    $options->margin_left_mm = -1;
    $options->font_size_pt = 10;
    $options->line_height = 0;
    foreach ([0, 0, 0, 1] as $index => $value) $options->text_color[$index] = $value;
    foreach ([1, 1, 1, 0] as $index => $value) $options->page_background[$index] = $value;
    $options->print_backgrounds = 1;
    $options->print_fixed_elements = 1;
    $options->include_dates = 1;
    $options->max_input_bytes = 33554432;
    $options->max_image_bytes = 8388608;
    $options->max_total_image_bytes = 33554432;
    $options->max_image_pixels = 16777216;
    $options->max_total_image_pixels = 33554432;
    $options->max_image_dimension = 32768;
    $options->allow_data_images = 1;
  }
  public function zhtml2pdf_pdf_features_init($features, $size) {
    $this->featuresInitCalls++;
    $features = $features[0];
    $features->struct_size = $size;
    $features->abi_version = 1;
    $features->allow_copy = 1;
    $features->allow_modify = 1;
    $features->encrypt_metadata = 1;
  }
  public function zhtml2pdf_task_create() { return FFI::cast('void*', FFI::addr($this->output[0])); }
  public function zhtml2pdf_task_free($task) { $this->closeCalls++; return 0; }
  public function zhtml2pdf_task_cancel($task) { $this->status = 4; return 0; }
  public function zhtml2pdf_render($task, $data, $size, $options, $features, $policy, $result) {
    $this->html = FFI::string($data, $size);
    $this->options = $options[0];
    $this->features = $features[0];
    $this->optionPaper = (int) $this->options->paper;
    $this->optionTitle = FFI::isNull($this->options->title)
      ? null : FFI::string($this->options->title);
    $this->featureEncryption = (int) $this->features->encryption;
    $this->policy = $policy[0];
    $result[0] = $this->nullResult ? null : FFI::cast('void*', FFI::addr($this->output[0]));
    return $this->status;
  }
  public function zhtml2pdf_render_with_stylesheets(
    $task, $data, $size, $sheets, $count, $options, $features, $policy, $result
  ) {
    $this->stylesheets = [];
    for ($index = 0; $index < $count; $index++) {
      $name = FFI::string($sheets[$index]->name);
      $this->stylesheets[$name] = FFI::string($sheets[$index]->css, $sheets[$index]->css_size);
    }
    return $this->zhtml2pdf_render($task, $data, $size, $options, $features, $policy, $result);
  }
  public function zhtml2pdf_render_with_resources(
    $task, $data, $size, $sheets, $sheetCount, $resources, $resourceCount,
    $options, $features, $policy, $result
  ) {
    $this->withResources = true;
    $this->stylesheets = [];
    for ($index = 0; $index < $sheetCount; $index++) {
      $this->stylesheets[FFI::string($sheets[$index]->name)] =
        FFI::string($sheets[$index]->css, $sheets[$index]->css_size);
    }
    $this->resources = [];
    for ($index = 0; $index < $resourceCount; $index++) {
      $this->resources[FFI::string($resources[$index]->name)] = [
        FFI::string($resources[$index]->media_type),
        FFI::string($resources[$index]->bytes, $resources[$index]->byte_size),
      ];
    }
    return $this->zhtml2pdf_render(
      $task, $data, $size, $options, $features, $policy, $result
    );
  }
  public function zhtml2pdf_result_pdf($result) { return FFI::addr($this->output[0]); }
  public function zhtml2pdf_result_pdf_size($result) { return $this->size; }
  public function zhtml2pdf_result_message($result) { return 'worker diagnostic'; }
  public function zhtml2pdf_result_free($result) {
    $this->freeCalls++;
    FFI::memset($this->output, 0, 7);
  }
}

function check(bool $condition, string $message): void {
  if (!$condition) throw new RuntimeException($message);
}

$library = new FakeLibrary();
$converter = new Converter($library, '/tmp/worker');
try {
  $converter->setTimeoutMs(250);
  $html = "<p>Żółć\0after NUL</p>";
  check($converter->convert($html) === TEST_PDF, 'binary PDF was not copied before free');
  check($library->html === $html, 'HTML byte span differs');
  check($library->freeCalls === 1, 'output was not freed');
  check($library->policy->require_sandbox === 1, 'sandbox must remain required');
  check($library->policy->timeout_ms === 250, 'timeout differs');
  check(FFI::string($library->policy->worker_path) === '/tmp/worker', 'worker path differs');
  check($library->optionsInitCalls === 1 && $library->featuresInitCalls === 1,
        'native option initializers were not called');
  check(!$library->withResources, 'no-resource conversion must use the legacy C API');
  $library->status = 5;
  try {
    $converter->convert('<p>Error</p>');
    throw new RuntimeException('native error was not reported');
  } catch (RenderException $error) {
    check($error->status === 5 && str_contains($error->getMessage(), 'worker diagnostic'), 'missing native diagnostic');
  }
  check($library->freeCalls === 2, 'failed result was not freed');
  $library->nullResult = true;
  try {
    $converter->convert('<p>Null</p>');
    throw new RuntimeException('null failure was not reported');
  } catch (RenderException $error) {
    check(str_contains($error->getMessage(), 'no diagnostic result'), 'missing null-result diagnostic');
  }
  $library->status = 0;
  try { $converter->convert('<p>Null</p>'); throw new LogicException('null success accepted'); }
  catch (RuntimeException $error) { check(str_contains($error->getMessage(), 'no result'), 'null result error differs'); }
  $library->nullResult = false;
  $library->size = 0;
  try { $converter->convert('<p>Empty</p>'); throw new LogicException('empty success accepted'); }
  catch (RuntimeException $error) { check(str_contains($error->getMessage(), 'no PDF data'), 'empty PDF error differs'); }
  foreach ([0, -1, 3600001] as $timeout) {
    try { $converter->setTimeoutMs($timeout); throw new LogicException('invalid timeout accepted'); }
    catch (InvalidArgumentException $error) {}
  }
} finally { $converter->close(); }
$converter->close();
check($library->closeCalls === 1, 'close is not idempotent');
try { $converter->convert('<p>Closed</p>'); throw new LogicException('closed converter accepted input'); }
catch (RuntimeException $error) { check(str_contains($error->getMessage(), 'closed'), 'closed error differs'); }

$library = new FakeLibrary();
$converter = new Converter($library, '/opt/worker');
try {
  $options = new PdfOptions([
    'paper' => ZHTML2PDF_PAPER_A4,
    'page_width_mm' => 200.0,
    'page_height_mm' => 280.0,
    'margin_left_mm' => 12.5,
    'font_family' => 'sans-serif',
    'text_color' => [0.1, 0.2, 0.3, 1],
    'print_backgrounds' => false,
    'title' => 'Report',
    'pdf_version' => ZHTML2PDF_PDF_2_0,
    'compression' => ZHTML2PDF_COMPRESSION_COMPRESS,
    'linearize' => true,
    'max_input_bytes' => 1024,
    'max_image_bytes' => 2048,
    'max_total_image_bytes' => 4096,
    'max_image_pixels' => 8192,
    'max_total_image_pixels' => 16384,
    'max_image_dimension' => 1024,
    'allow_local_images' => false,
    'allow_data_images' => true,
  ]);
  $features = new PdfFeatures([
    'object_streams' => ZHTML2PDF_OBJECT_STREAMS_GENERATE,
    'encryption' => ZHTML2PDF_ENCRYPTION_AES_256,
    'user_password' => 'reader',
    'owner_password' => 'owner',
    'allow_copy' => false,
    'allow_modify' => false,
    'printing' => ZHTML2PDF_PRINT_LOW_RESOLUTION,
    'encrypt_metadata' => false,
  ]);
  $policy = new RenderPolicy([
    'timeout_ms' => 1500,
    'max_memory_bytes' => 128 * 1024 * 1024,
    'max_output_bytes' => 4096,
    'max_nodes' => 1000,
    'max_depth' => 32,
    'max_pages' => 4,
    'strict_css' => true,
    'strict_fonts' => false,
    'require_sandbox' => true,
  ]);
  check($converter->convert(
    '<p>settings</p>', $options, $features, $policy,
    ['css/report.css' => "p { color: red }\0" /* invalid below */]
  ) === TEST_PDF, 'configured conversion differs');
} catch (InvalidArgumentException $error) {
  check(str_contains($error->getMessage(), 'NUL'), 'stylesheet NUL validation differs');
}
try {
  $converter->convert(
    '<p>settings</p>', $options, $features, $policy,
    ['css/report.css' => 'p { color: red }']
  );
  check($library->stylesheets === ['css/report.css' => 'p { color: red }'], 'stylesheets differ');
  check($library->optionPaper === ZHTML2PDF_PAPER_A4, 'paper setting differs');
  check($library->optionTitle === 'Report', 'title setting differs');
  check($library->featureEncryption === ZHTML2PDF_ENCRYPTION_AES_256, 'feature differs');
  check((int) $library->policy->timeout_ms === 1500, 'per-render policy differs');
} catch (Throwable $error) {
  throw new RuntimeException('typed conversion unexpectedly failed: ' . $error->getMessage(), 0, $error);
}
try { $converter->convert('<p>x</p>', ['max_input_bytes' => 0]); throw new LogicException('limit accepted'); }
catch (InvalidArgumentException $error) {}
try { $converter->convert('<p>x</p>', ['title' => "bad\0title"]); throw new LogicException('NUL accepted'); }
catch (InvalidArgumentException $error) {}
$converter->close();

if (class_exists('Resource')) {
  $library = new FakeLibrary();
  $converter = new Converter($library);
  try {
    $resource = new Resource('assets/logo.bin', 'application/octet-stream', "\0\xffdata");
    check($converter->convert(
      '<p>resource</p>',
      stylesheets: ['site.css' => 'p{}'],
      resources: [$resource]
    ) === TEST_PDF, 'resource conversion differs');
    check($library->withResources, 'resource C API was not selected');
    check(
      $library->resources['assets/logo.bin'] === ['application/octet-stream', "\0\xffdata"],
      'binary resource or MIME type differs'
    );
  } finally { $converter->close(); }

  foreach ([
    [['../escape.png', 'image/png', 'x']],
    [['a//b.png', 'image/png', 'x']],
    [['logo.png', 'image', 'x']],
    [['empty.png', 'image/png', '']],
  ] as $resources) {
    $library = new FakeLibrary();
    $converter = new Converter($library);
    try {
      try {
        $converter->convert('<p>x</p>', resources: $resources);
        throw new LogicException('invalid resource accepted');
      } catch (InvalidArgumentException $error) {}
    } finally { $converter->close(); }
  }
}

if (getenv('ZHTML2PDF_LIBRARY')) {
  $worker = getenv('ZHTML2PDF_WORKER');
  $converter = new Converter(default_zhtml2pdf_library(getenv('ZHTML2PDF_LIBRARY')), $worker === false ? null : $worker);
  try {
    $html = file_get_contents(getenv('ZHTML2PDF_FIXTURE'));
    check($html !== false, 'could not read native fixture');
    $pdf = $converter->convert($html);
    check(str_starts_with($pdf, '%PDF-'), 'native result is not a raw PDF');
    check(file_put_contents(getenv('ZHTML2PDF_OUTPUT') . '/php.pdf', $pdf) === strlen($pdf), 'could not save native PDF');
    $converter->cancel();
    try { $converter->convert($html); throw new LogicException('sticky cancellation ignored'); }
    catch (RenderException $error) { check($error->status === 4, 'cancellation status differs'); }
  } finally { $converter->close(); }
}
echo "PHP binding tests passed\n";
