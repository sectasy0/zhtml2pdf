<?php

require_once __DIR__ . '/../src/zhtml2pdf.php';

class FakeLibrary {
  public array $args = [];
  public int $freeCalls = 0;
  public int $closeCalls = 0;

  public function init_zhtml2pdf() {}
  public function deinit_zhtml2pdf() { $this->closeCalls++; }
  public function zhtml2pdf(...$args) { $this->args = $args; }
  public function zhtml2pdf_base64_content_size() { return 4; }
  public function zhtml2pdf_base64_content() { return 'UERG'; }
  public function zhtml2pdf_base64_content_free() { $this->freeCalls++; }
}

function check(bool $condition, string $message): void {
  if (!$condition) {
    throw new RuntimeException($message);
  }
}

$library = new FakeLibrary();
$converter = new Converter($library);
check($converter->convert('file:///input.html') === 'UERG', 'conversion result differs');
check($library->args === ['file:///input.html', null, null], 'optional arguments differ');
check($library->freeCalls === 1, 'output was not freed');
$converter->close();
$converter->close();
check($library->closeCalls === 1, 'close is not idempotent');