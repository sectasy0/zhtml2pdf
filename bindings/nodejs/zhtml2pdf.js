const ffi = require('ffi-napi');

const libzhtml2pdf = ffi.Library('libzhtml2pdf', {
  'init_zhtml2pdf': ['void', []],
  'deinit_zhtml2pdf': ['void', []],
  'zhtml2pdf': ['void', ['string', 'string', 'string']],
  'zhtml2pdf_base64_content': ['pointer', []],
  'zhtml2pdf_base64_content_size': ['int', []],
  'zhtml2pdf_base64_content_free': ['void', []],
  'zhtml2pdf_cancel': ['void', []],
  'zhtml2pdf_set_timeout_ms': ['void', ['uint32']]
});

class Converter {
  constructor(library = libzhtml2pdf) {
    this.library = library;
    this.library.init_zhtml2pdf();
    this.closed = false;
  }

  convert(inputFile, settingsIni = null, cssOverride = null) {
    if (this.closed) throw new Error('Converter is closed');
    this.library.zhtml2pdf(inputFile, settingsIni, cssOverride);
    const contentSize = this.library.zhtml2pdf_base64_content_size();
    if (contentSize <= 0) {
      throw new Error('HTML to PDF conversion failed');
    }
    try {
      const contentPtr = this.library.zhtml2pdf_base64_content();
      if (contentPtr.isNull()) {
        throw new Error('HTML to PDF conversion returned no data');
      }
      return Buffer.from(contentPtr.reinterpret(contentSize, 0)).toString('utf-8');
    } finally {
      this.library.zhtml2pdf_base64_content_free();
    }
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    this.library.deinit_zhtml2pdf();
  }

  cancel() {
    this.library.zhtml2pdf_cancel();
  }

  setTimeoutMs(timeoutMs) {
    if (!Number.isInteger(timeoutMs) || timeoutMs <= 0) {
      throw new RangeError('timeoutMs must be a positive integer');
    }
    this.library.zhtml2pdf_set_timeout_ms(timeoutMs);
  }
}

module.exports = { Converter };
  