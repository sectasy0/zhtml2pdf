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
  public function zhtml2pdf_task_create() { return FFI::cast('void*', FFI::addr($this->output[0])); }
  public function zhtml2pdf_task_free($task) { $this->closeCalls++; return 0; }
  public function zhtml2pdf_task_cancel($task) { $this->status = 4; return 0; }
  public function zhtml2pdf_render($task, $data, $size, $options, $features, $policy, $result) {
    $this->html = FFI::string($data, $size);
    $this->policy = $policy[0];
    $result[0] = $this->nullResult ? null : FFI::cast('void*', FFI::addr($this->output[0]));
    return $this->status;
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

if (getenv('ZHTML2PDF_LIBRARY')) {
  $converter = new Converter(default_zhtml2pdf_library(getenv('ZHTML2PDF_LIBRARY')), getenv('ZHTML2PDF_WORKER'));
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
