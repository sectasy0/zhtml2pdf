const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { Converter, RenderError } = require('./zhtml2pdf');
const PDF = Buffer.from([37, 80, 68, 70, 45, 0, 255]);

function fakeLibrary() {
  const library = {
    freeCalls: 0, closeCalls: 0, status: 0, nullResult: false, size: PDF.length,
    output: Buffer.from(PDF),
    zhtml2pdf_render_policy_init(policy, size) {
      Object.assign(policy, { struct_size: size, abi_version: 1, require_sandbox: 1 });
      return 0;
    },
    zhtml2pdf_task_create: () => 77,
    zhtml2pdf_task_free() { this.closeCalls++; return 0; },
    zhtml2pdf_task_cancel() { this.status = 4; return 0; },
    zhtml2pdf_render(...args) {
      this.args = args;
      args[6][0] = this.nullResult ? null : 1234;
      return this.status;
    },
    zhtml2pdf_result_pdf() { return this.output; },
    zhtml2pdf_result_pdf_size() { return this.size; },
    zhtml2pdf_result_message: () => 'worker diagnostic',
    zhtml2pdf_result_free() { this.freeCalls++; this.output.fill(0); },
  };
  library.zhtml2pdf_render.async = (...args) => {
    const callback = args.pop();
    setImmediate(() => callback(null, library.zhtml2pdf_render(...args)));
  };
  return library;
}

test('passes UTF-8 HTML span and native policy, copies binary PDF before freeing', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library, workerPath: '/tmp/worker' });
  try {
    const html = '<p>Żółć\0after NUL</p>';
    converter.setTimeoutMs(250);
    assert.deepEqual(converter.convert(html), PDF);
    assert.deepEqual(library.args[1], Buffer.from(html));
    assert.equal(library.args[2], Buffer.byteLength(html));
    assert.equal(library.args[5].require_sandbox, 1);
    assert.equal(library.args[5].worker_path, '/tmp/worker');
    assert.equal(library.args[5].timeout_ms, 250);
    assert.equal(library.freeCalls, 1);
  } finally { converter.close(); }
});

test('reports status/diagnostic and frees failed results', () => {
  const library = fakeLibrary();
  library.status = 5;
  const converter = new Converter({ library });
  try {
    assert.throws(() => converter.convert('<p>Error</p>'),
      error => error instanceof RenderError && error.status === 5 && /worker diagnostic/.test(error.message));
    assert.equal(library.freeCalls, 1);
    library.nullResult = true;
    assert.throws(() => converter.convert('<p>Null</p>'), /no diagnostic result/);
    assert.equal(library.freeCalls, 1);
    library.status = 0;
    assert.throws(() => converter.convert('<p>Null</p>'), /no result/);
    library.nullResult = false;
    library.size = 0;
    assert.throws(() => converter.convert('<p>Empty</p>'), /no PDF data/);
    assert.equal(library.freeCalls, 2);
  } finally { converter.close(); }
});

test('async cancellation works without freeing an active task', async () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  const pending = converter.convertAsync('<p>Cancel</p>');
  assert.throws(() => converter.close(), error => error.status === 2);
  assert.throws(() => converter.convert('<p>Busy</p>'), error => error.status === 2);
  converter.cancel();
  await assert.rejects(pending, error => error.status === 4);
  converter.close();
  assert.equal(library.freeCalls, 1);
});

test('a synchronous async dispatch failure releases the active state', async () => {
  const library = fakeLibrary();
  library.zhtml2pdf_render.async = (...args) => {
    args[6][0] = 1234;
    throw new Error('dispatch failed');
  };
  const converter = new Converter({ library });
  await assert.rejects(converter.convertAsync('<p>Dispatch</p>'), /dispatch failed/);
  converter.close();
  assert.equal(library.closeCalls, 1);
  assert.equal(library.freeCalls, 1);
});

test('validates timeout and input; close is idempotent', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  for (const timeout of [0, -1, 3600001, 1.5, true]) {
    assert.throws(() => converter.setTimeoutMs(timeout), RangeError);
  }
  assert.throws(() => converter.convert(3), TypeError);
  converter.close();
  converter.close();
  assert.equal(library.closeCalls, 1);
  assert.throws(() => converter.convert('<p>Closed</p>'), /closed/);
});

test('native Linux page counter PDF and sticky cancellation',
  { skip: !process.env.ZHTML2PDF_LIBRARY }, async () => {
    const converter = new Converter({
      libraryPath: process.env.ZHTML2PDF_LIBRARY, workerPath: process.env.ZHTML2PDF_WORKER,
    });
    try {
      const html = fs.readFileSync(process.env.ZHTML2PDF_FIXTURE, 'utf8');
      const pdf = await converter.convertAsync(html);
      assert.equal(pdf.subarray(0, 5).toString(), '%PDF-');
      fs.writeFileSync(path.join(process.env.ZHTML2PDF_OUTPUT, 'node.pdf'), pdf);
      converter.cancel();
      assert.throws(() => converter.convert(html), error => error.status === 4);
    } finally { converter.close(); }
  });
