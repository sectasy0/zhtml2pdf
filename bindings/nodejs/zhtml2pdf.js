const koffi = require('koffi');

const Policy = koffi.struct({
  struct_size: 'size_t', abi_version: 'uint', timeout_ms: 'uint',
  max_memory_bytes: 'size_t', max_output_bytes: 'size_t',
  max_nodes: 'size_t', max_depth: 'size_t', max_pages: 'size_t',
  strict_css: 'uint', strict_fonts: 'uint', require_sandbox: 'uint', worker_path: 'str',
});

function loadLibrary(path) {
  const library = koffi.load(path);
  const functions = {
    zhtml2pdf_render_policy_init: library.func('zhtml2pdf_render_policy_init', 'int',
      [koffi.out(koffi.pointer(Policy)), 'size_t']),
    zhtml2pdf_task_create: library.func('void* zhtml2pdf_task_create(void)'),
    zhtml2pdf_task_cancel: library.func('int zhtml2pdf_task_cancel(void*)'),
    zhtml2pdf_task_free: library.func('int zhtml2pdf_task_free(void*)'),
    zhtml2pdf_render: library.func('zhtml2pdf_render', 'int',
      ['void*', 'void*', 'size_t', 'void*', 'void*', koffi.pointer(Policy), koffi.out('void**')]),
    zhtml2pdf_result_pdf: library.func('void* zhtml2pdf_result_pdf(void*)'),
    zhtml2pdf_result_pdf_size: library.func('size_t zhtml2pdf_result_pdf_size(void*)'),
    zhtml2pdf_result_message: library.func('str zhtml2pdf_result_message(void*)'),
    zhtml2pdf_result_free: library.func('void zhtml2pdf_result_free(void*)'),
  };
  // Keep the loaded module alive for the converter's entire task lifetime.
  functions.library = library;
  return functions;
}

class RenderError extends Error {
  constructor(status, message) {
    super(`HTML to PDF conversion failed (status ${status}): ${message}`);
    this.status = status;
  }
}

class Converter {
  constructor({ libraryPath = 'libzhtml2pdf.so', workerPath = null, library = null } = {}) {
    this.library = library || loadLibrary(libraryPath);
    this.policy = {};
    const status = this.library.zhtml2pdf_render_policy_init(this.policy, koffi.sizeof(Policy));
    if (status !== 0) throw new RenderError(status, 'incompatible render policy ABI');
    if (workerPath !== null && workerPath.includes('\0')) throw new TypeError('workerPath contains a NUL byte');
    this.policy.worker_path = workerPath;
    this.task = this.library.zhtml2pdf_task_create();
    if (this.task === null) throw new Error('Could not allocate render task');
    this.closed = false;
    this.active = false;
  }

  prepare(html) {
    if (this.closed) throw new Error('Converter is closed');
    if (this.active) throw new RenderError(2, 'converter is already rendering');
    if (typeof html !== 'string' && !Buffer.isBuffer(html)) throw new TypeError('html must be a string or Buffer');
    const data = Buffer.from(html);
    const result = [null];
    return { data, result, args: [this.task, data, data.length, null, null, this.policy, result] };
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

  convert(html) {
    const request = this.prepare(html);
    this.active = true;
    try {
      return this.readResult(this.library.zhtml2pdf_render(...request.args), request.result);
    } finally {
      this.active = false;
    }
  }

  convertAsync(html) {
    const request = this.prepare(html);
    this.active = true;
    return new Promise((resolve, reject) => {
      try {
        this.library.zhtml2pdf_render.async(...request.args, (error, status) => {
          this.active = false;
          try {
            if (error) {
              const result = request.result[0];
              if (result !== null) this.library.zhtml2pdf_result_free(result);
              reject(error);
            } else {
              resolve(this.readResult(status, request.result));
            }
          } catch (failure) {
            reject(failure);
          }
        });
      } catch (error) {
        this.active = false;
        if (request.result[0] !== null) this.library.zhtml2pdf_result_free(request.result[0]);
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
    if (!Number.isInteger(timeoutMs) || timeoutMs <= 0 || timeoutMs > 3600000) {
      throw new RangeError('timeoutMs must be an integer in 1..3600000');
    }
    this.policy.timeout_ms = timeoutMs;
  }
}

module.exports = { Converter, RenderError };
