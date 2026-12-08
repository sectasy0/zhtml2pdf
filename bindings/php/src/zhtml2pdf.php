<?php

const ZHTML2PDF_TYPES = '
typedef struct {
  size_t struct_size; unsigned int abi_version; unsigned int timeout_ms;
  size_t max_memory_bytes; size_t max_output_bytes; size_t max_nodes;
  size_t max_depth; size_t max_pages; unsigned int strict_css;
  unsigned int strict_fonts; unsigned int require_sandbox; const char* worker_path;
} zhtml2pdf_render_policy;
';
const ZHTML2PDF_CDEF = ZHTML2PDF_TYPES . '
int zhtml2pdf_render_policy_init(zhtml2pdf_render_policy*, size_t);
void* zhtml2pdf_task_create(void);
int zhtml2pdf_task_cancel(void*);
int zhtml2pdf_task_free(void*);
int zhtml2pdf_render(void*, const unsigned char*, size_t, const void*, const void*,
  const zhtml2pdf_render_policy*, void**);
const unsigned char* zhtml2pdf_result_pdf(const void*);
size_t zhtml2pdf_result_pdf_size(const void*);
const char* zhtml2pdf_result_message(const void*);
void zhtml2pdf_result_free(void*);
';

function default_zhtml2pdf_library(string $path = 'libzhtml2pdf.so') {
  return FFI::cdef(ZHTML2PDF_CDEF, $path);
}

class RenderException extends RuntimeException {
  public function __construct(public readonly int $status, string $message) {
    parent::__construct("HTML to PDF conversion failed (status $status): $message", $status);
  }
}

class Converter {
  private bool $closed = true;
  private $library;
  private $policy;
  private $task;
  private $workerPath = null;

  public function __construct($library = null, ?string $workerPath = null) {
    $this->library = $library ?? default_zhtml2pdf_library();
    $this->policy = $this->library->new('zhtml2pdf_render_policy');
    $status = $this->library->zhtml2pdf_render_policy_init(FFI::addr($this->policy), FFI::sizeof($this->policy));
    if ($status !== 0) throw new RenderException($status, 'incompatible render policy ABI');
    if ($workerPath !== null) {
      if (str_contains($workerPath, "\0")) throw new InvalidArgumentException('workerPath contains a NUL byte');
      $this->workerPath = FFI::new('char[' . (strlen($workerPath) + 1) . ']');
      FFI::memcpy($this->workerPath, $workerPath, strlen($workerPath));
      $this->policy->worker_path = FFI::addr($this->workerPath[0]);
    }
    $this->task = $this->library->zhtml2pdf_task_create();
    if ($this->task === null || FFI::isNull($this->task)) throw new RuntimeException('Could not allocate render task');
    $this->closed = false;
  }

  public function convert(string $html): string {
    $this->ensureOpen();
    $data = FFI::new('unsigned char[' . max(1, strlen($html)) . ']');
    if ($html !== '') FFI::memcpy($data, $html, strlen($html));
    $result = FFI::new('void*');
    try {
      $status = $this->library->zhtml2pdf_render(
        $this->task, $data, strlen($html), null, null, FFI::addr($this->policy), FFI::addr($result)
      );
      if ($status !== 0) {
        $message = FFI::isNull($result) ? null : $this->library->zhtml2pdf_result_message($result);
        if ($message instanceof FFI\CData) $message = FFI::isNull($message) ? null : FFI::string($message);
        throw new RenderException($status, $message ?? 'no diagnostic result');
      }
      if (FFI::isNull($result)) throw new RuntimeException('HTML to PDF conversion returned no result');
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

  private function ensureOpen(): void {
    if ($this->closed) throw new RuntimeException('Converter is closed');
  }

  public function cancel(): void {
    $this->ensureOpen();
    $status = $this->library->zhtml2pdf_task_cancel($this->task);
    if ($status !== 0) throw new RenderException($status, 'could not cancel render task');
  }

  public function setTimeoutMs(int $timeoutMs): void {
    $this->ensureOpen();
    if ($timeoutMs <= 0 || $timeoutMs > 3600000) throw new InvalidArgumentException('timeoutMs must be in 1..3600000');
    $this->policy->timeout_ms = $timeoutMs;
  }
}
