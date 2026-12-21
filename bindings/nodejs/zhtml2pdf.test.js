const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const {
  Converter, RenderError, PdfOptions, PdfFeatures, RenderPolicy, LocalStylesheet, Resource,
  Paper, PdfVersion, Compression, ObjectStreams, Encryption, Printing,
  Orientation,
} = require('./zhtml2pdf');
const PDF = Buffer.from([37, 80, 68, 70, 45, 0, 255]);

function fakeLibrary() {
  const library = {
    freeCalls: 0, closeCalls: 0, renderCalls: 0, optionsInitCalls: 0,
    featuresInitCalls: 0, policyInitCalls: 0, status: 0, nullResult: false,
    size: PDF.length, output: Buffer.from(PDF),
    zhtml2pdf_pdf_options_init(options) {
      this.optionsInitCalls++;
      Object.assign(options, {
        struct_size: 1, abi_version: 1, paper: 0, orientation: 0,
        page_width_mm: 210, page_height_mm: 297, margin_top_mm: -1,
        margin_right_mm: -1, margin_bottom_mm: -1, margin_left_mm: -1,
        font_family: null, font_size_pt: 10, line_height: 0,
        text_color: [0, 0, 0, 1], page_background: [1, 1, 1, 0],
        print_backgrounds: 1, print_fixed_elements: 1, css_override: null,
        title: null, author: null, subject: null, keywords: null, creator: null,
        creation_date: null, modification_date: null, include_dates: 1,
        pdf_version: 0, compression: 0, linearize: 0,
        max_input_bytes: 32 * 1024 * 1024, max_image_bytes: 8 * 1024 * 1024,
        max_total_image_bytes: 32 * 1024 * 1024,
        max_image_pixels: 16 * 1024 * 1024,
        max_total_image_pixels: 32 * 1024 * 1024, max_image_dimension: 32768,
        allow_local_images: 1, allow_data_images: 1,
      });
    },
    zhtml2pdf_pdf_features_init(features, size) {
      this.featuresInitCalls++;
      Object.assign(features, {
        struct_size: size, abi_version: 1, object_streams: 0, encryption: 0,
        user_password: null, owner_password: null, allow_copy: 1,
        allow_modify: 1, printing: 0, encrypt_metadata: 1, conformance: 0,
      });
    },
    zhtml2pdf_render_policy_init(policy, size) {
      this.policyInitCalls++;
      Object.assign(policy, {
        struct_size: size, abi_version: 1, timeout_ms: 60000,
        max_memory_bytes: 2 * 1024 * 1024 * 1024, max_output_bytes: 64 * 1024 * 1024,
        max_nodes: 100000, max_depth: 128, max_pages: 1000,
        strict_css: 0, strict_fonts: 0, require_sandbox: 1, worker_path: null,
      });
      return 0;
    },
    zhtml2pdf_task_create: () => 77,
    zhtml2pdf_task_free() { this.closeCalls++; return 0; },
    zhtml2pdf_task_cancel() { this.status = 4; return 0; },
    record(args, mode) {
      this.renderCalls++;
      this.withStylesheets = mode !== 'plain';
      this.withResources = mode === 'resources';
      const offsets = mode === 'resources' ? { result: 10, options: 7, features: 8, policy: 9 }
        : mode === 'stylesheets' ? { result: 8, options: 5, features: 6, policy: 7 }
          : { result: 6, options: 3, features: 4, policy: 5 };
      const result = args[offsets.result];
      this.options = args[offsets.options];
      this.features = args[offsets.features];
      this.policy = args[offsets.policy];
      result[0] = this.nullResult ? null : 1234;
      return this.status;
    },
    zhtml2pdf_render(...args) {
      this.args = args;
      return this.record(args, 'plain');
    },
    zhtml2pdf_render_with_stylesheets(...args) {
      this.args = args;
      this.stylesheets = Object.fromEntries(args[3].map(sheet =>
        [sheet.name.toString('utf8').replace(/\0$/, ''), Buffer.from(sheet.css)]));
      return this.record(args, 'stylesheets');
    },
    zhtml2pdf_render_with_resources(...args) {
      this.args = args;
      this.stylesheets = Object.fromEntries(args[3].map(sheet =>
        [sheet.name.toString('utf8').replace(/\0$/, ''), Buffer.from(sheet.css)]));
      this.resources = Object.fromEntries(args[5].map(resource =>
        [resource.name.toString('utf8').replace(/\0$/, ''), [
          resource.media_type.toString('utf8').replace(/\0$/, ''),
          Buffer.from(resource.bytes),
        ]]));
      return this.record(args, 'resources');
    },
    zhtml2pdf_preflight(...args) { return this.record(args, 'plain'); },
    zhtml2pdf_preflight_with_resources(...args) { return this.record(args, 'resources'); },
    zhtml2pdf_result_pdf() { return this.output; },
    zhtml2pdf_result_pdf_size() { return this.size; },
    zhtml2pdf_result_message: () => 'worker diagnostic',
    zhtml2pdf_preflight_json: () => '{"schema_version":1,"ok":true,"status":"ok","pages":1,"unsupported_css":0,"missing_glyphs":0,"form_fields":0,"issues":[]}',
    zhtml2pdf_result_free() { this.freeCalls++; this.output.fill(0); },
  };
  for (const name of [
    'zhtml2pdf_render', 'zhtml2pdf_render_with_stylesheets', 'zhtml2pdf_render_with_resources',
  ]) {
    library[name].async = (...args) => {
      const callback = args.pop();
      setImmediate(() => callback(null, library[name](...args)));
    };
  }
  return library;
}

test('basic render passes UTF-8 span and persistent policy', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library, workerPath: '/tmp/worker' });
  try {
    const html = '<p>Żółć\0after NUL</p>';
    converter.setTimeoutMs(250);
    assert.deepEqual(converter.convert(html), PDF);
    assert.deepEqual(library.args[1], Buffer.from(html));
    assert.equal(library.args[2], Buffer.byteLength(html));
    assert.equal(library.policy.require_sandbox, 1);
    assert.equal(library.policy.worker_path.toString().replace(/\0$/, ''), '/tmp/worker');
    assert.equal(library.policy.timeout_ms, 250);
    assert.equal(library.options, null);
    assert.equal(library.freeCalls, 1);
  } finally { converter.close(); }
});

test('preflight returns a versioned report', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library, workerPath: '/tmp/worker' });
  try {
    const report = converter.preflight('<p>Document</p>');
    assert.equal(report.schema_version, 1);
    assert.equal(report.ok, true);
    assert.equal(report.status, 'ok');
  } finally {
    converter.close();
  }
});

test('transfers every options, features, and policy field with native defaults', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  try {
    const options = new PdfOptions({
      paper: Paper.CUSTOM, orientation: Orientation.LANDSCAPE,
      page_width_mm: 200, page_height_mm: 100, margin_top_mm: 3,
      margin_right_mm: 4, margin_bottom_mm: 5, margin_left_mm: 6,
      font_family: 'Sans', font_size_pt: 11, line_height: 1.3,
      text_color: [0.1, 0.2, 0.3, 1], page_background: [1, 1, 1, 0],
      print_backgrounds: 0, print_fixed_elements: 0, css_override: 'p{color:red}',
      title: 'T', author: 'A', subject: 'S', keywords: 'K', creator: 'C',
      creation_date: 'D1', modification_date: 'D2', include_dates: 1,
      pdf_version: PdfVersion.V2_0, compression: Compression.COMPRESS,
      linearize: 1, max_input_bytes: 1000, max_image_bytes: 1001,
      max_total_image_bytes: 1002, max_image_pixels: 1003,
      max_total_image_pixels: 1004, max_image_dimension: 1005,
      allow_local_images: 0, allow_data_images: 0,
    });
    const features = new PdfFeatures({
      object_streams: ObjectStreams.GENERATE, encryption: Encryption.AES_256,
      user_password: 'user', owner_password: 'owner', allow_copy: 0,
      allow_modify: 0, printing: Printing.NONE, encrypt_metadata: 0,
    });
    const policy = new RenderPolicy({
      timeout_ms: 321, max_memory_bytes: 64 * 1024 * 1024,
      max_output_bytes: 1024, max_nodes: 2, max_depth: 3, max_pages: 4,
      strict_css: 1, strict_fonts: 1, require_sandbox: 1,
      worker_path: '/other/worker',
    });
    converter.convert('<p/>', { options, features, policy });
    assert.equal(library.options.page_width_mm, 200);
    assert.deepEqual(library.options.text_color, [0.1, 0.2, 0.3, 1]);
    assert.equal(library.options.font_family.toString('utf8').replace(/\0$/, ''), 'Sans');
    assert.equal(library.options.pdf_version, PdfVersion.V2_0);
    assert.equal(library.features.user_password.toString('utf8').replace(/\0$/, ''), 'user');
    assert.equal(library.features.printing, Printing.NONE);
    assert.equal(library.policy.timeout_ms, 321);
    assert.equal(library.policy.worker_path.toString('utf8').replace(/\0$/, ''), '/other/worker');
    assert.equal(library.optionsInitCalls, 1);
    assert.equal(library.featuresInitCalls, 1);
    assert.equal(library.policyInitCalls, 2);
  } finally { converter.close(); }
});

test('empty typed configurations preserve native defaults', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  try {
    converter.convert('<p/>', {
      options: new PdfOptions(), features: new PdfFeatures(), policy: new RenderPolicy(),
    });
    assert.equal(library.options.font_size_pt, 10);
    assert.equal(library.features.allow_copy, 1);
    assert.equal(library.policy.timeout_ms, 60000);
  } finally { converter.close(); }
});

test('passes named stylesheet snapshots to sync and async renders', async () => {
  for (const asynchronous of [false, true]) {
    const library = fakeLibrary();
    const converter = new Converter({ library });
    try {
      const config = {
        stylesheets: [
          new LocalStylesheet('css/site.css', 'p {color:red} /* Ż */'),
          ['empty.css', Buffer.alloc(0)],
        ],
      };
      const result = asynchronous
        ? await converter.convertAsync('<p/>', config)
        : converter.convert('<p/>', config);
      assert.deepEqual(result, PDF);
      assert.equal(library.withStylesheets, true);
      assert.deepEqual(library.stylesheets, {
        'css/site.css': Buffer.from('p {color:red} /* Ż */'),
        'empty.css': Buffer.alloc(0),
      });
    } finally { converter.close(); }
  }
});

test('passes binary resources to sync and async renders and retains buffers', async () => {
  for (const asynchronous of [false, true]) {
    const library = fakeLibrary();
    const converter = new Converter({ library });
    try {
      const resource = new Resource('assets/logo.bin', 'application/octet-stream',
        Buffer.from([0, 255, 17]));
      const config = { resources: [resource], stylesheets: { 'site.css': 'p{}' } };
      const result = asynchronous
        ? await converter.convertAsync('<p/>', config)
        : converter.convert('<p/>', config);
      assert.deepEqual(result, PDF);
      assert.equal(library.withResources, true);
      assert.deepEqual(library.resources, {
        'assets/logo.bin': ['application/octet-stream', Buffer.from([0, 255, 17])],
      });
      assert.equal(library.stylesheets['site.css'].toString(), 'p{}');
    } finally { converter.close(); }
  }
});

test('uses legacy render calls when no resources are supplied', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  try {
    converter.convert('<p/>', { resources: [] });
    assert.equal(library.withResources, false);
    assert.equal(library.withStylesheets, false);
  } finally { converter.close(); }
});

test('rejects invalid resources before native rendering', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  for (const resources of [
    [['../escape.png', 'image/png', Buffer.from('x')]],
    [['a//b.png', 'image/png', Buffer.from('x')]],
    [['logo.png', 'image', Buffer.from('x')]],
    [['logo.png', 'image/png', Buffer.alloc(0)]],
    Array.from({ length: 33 }, (_, index) =>
      [`font-${index}.ttf`, 'font/ttf', Buffer.from('x')]),
  ]) {
    assert.throws(() => converter.convert('<p/>', { resources }),
      error => error instanceof TypeError || error instanceof RangeError);
  }
  assert.equal(library.renderCalls, 0);
  converter.close();
});

test('failing render reports status and frees its result', () => {
  const library = fakeLibrary();
  library.status = 5;
  const converter = new Converter({ library });
  try {
    assert.throws(() => converter.convert('<p>Error</p>'),
      error => error instanceof RenderError && error.status === 5 &&
        /worker diagnostic/.test(error.message));
    assert.equal(library.freeCalls, 1);
  } finally { converter.close(); }
});

test('validates values and shapes before native rendering', () => {
  const library = fakeLibrary();
  const converter = new Converter({ library });
  for (const config of [
    { options: { paper: 99 } }, { features: { allow_copy: 2 } },
    { policy: { require_sandbox: 0 } }, { options: { title: 'bad\0title' } },
    { options: { max_input_bytes: 0 } }, { stylesheets: { '../bad.css': 'p{}' } },
    { resources: { 'bad?name': ['image/png', Buffer.from('x')] } },
  ]) assert.throws(() => converter.convert('<p/>', config), error =>
    error instanceof TypeError || error instanceof RangeError);
  assert.equal(library.renderCalls, 0);
  converter.close();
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

test('a synchronous async dispatch failure releases active state and result', async () => {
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
