<?php

function default_zhtml2pdf_library() {
  static $library = null;
  if ($library === null) {
    $library = FFI::cdef(
      "void init_zhtml2pdf();
      void deinit_zhtml2pdf();
      void zhtml2pdf(const char* inputFile, const char* settingsIni, const char* cssOverride);
      void* zhtml2pdf_base64_content();
      int zhtml2pdf_base64_content_size();
      void zhtml2pdf_base64_content_free();
      void zhtml2pdf_cancel();
      void zhtml2pdf_set_timeout_ms(unsigned int timeout_ms);",
      "libzhtml2pdf.so"
    );
  }
  return $library;
}

class Converter {
  private bool $closed = false;

  private $library;

  public function __construct($library = null) {
    $this->library = $library ?? default_zhtml2pdf_library();
    $this->library->init_zhtml2pdf();
  }

  public function convert($inputFile, $settingsIni = null, $cssOverride = null) {
    if ($this->closed) {
      throw new RuntimeException('Converter is closed');
    }

    $this->library->zhtml2pdf($inputFile, $settingsIni, $cssOverride);

    $contentSize = $this->library->zhtml2pdf_base64_content_size();
    if ($contentSize <= 0) {
      throw new RuntimeException('HTML to PDF conversion failed');
    }
    try {
      $contentPtr = $this->library->zhtml2pdf_base64_content();
      if (($contentPtr instanceof FFI\CData && FFI::isNull($contentPtr))) {
        throw new RuntimeException('HTML to PDF conversion returned no data');
      }
      return is_string($contentPtr) ? substr($contentPtr, 0, $contentSize)
        : FFI::string($contentPtr, $contentSize);
    } finally {
      $this->library->zhtml2pdf_base64_content_free();
    }
  }

  public function close() {
    if ($this->closed) {
      return;
    }
    $this->closed = true;
    $this->library->deinit_zhtml2pdf();
  }

  public function __destruct() {
    $this->close();
  }

  public function cancel(): void {
    $this->library->zhtml2pdf_cancel();
  }

  public function setTimeoutMs(int $timeoutMs): void {
    if ($timeoutMs <= 0) {
      throw new InvalidArgumentException('timeoutMs must be positive');
    }
    $this->library->zhtml2pdf_set_timeout_ms($timeoutMs);
  }
}
