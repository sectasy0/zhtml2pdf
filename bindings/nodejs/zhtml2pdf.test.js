const assert = require('node:assert/strict');
const test = require('node:test');
const Module = require('node:module');

const originalLoad = Module._load;
Module._load = function load(request, parent, isMain) {
  if (request === 'ffi-napi') {
    return {
      Library() {
        return {};
      },
    };
  }
  return originalLoad.call(this, request, parent, isMain);
};
const { Converter } = require('./zhtml2pdf');
Module._load = originalLoad;

function fakeLibrary() {
  return {
    freeCalls: 0,
    closeCalls: 0,
    args: null,
    init_zhtml2pdf() {},
    deinit_zhtml2pdf() {
      this.closeCalls += 1;
    },
    zhtml2pdf(...args) {
      this.args = args;
    },
    zhtml2pdf_base64_content_size() {
      return 4;
    },
    zhtml2pdf_base64_content() {
      return {
        isNull: () => false,
        reinterpret: () => Buffer.from('UERG'),
      };
    },
    zhtml2pdf_base64_content_free() {
      this.freeCalls += 1;
    },
  };
}

test('passes optional values and always releases output', () => {
  const library = fakeLibrary();
  const converter = new Converter(library);
  assert.equal(converter.convert('file:///input.html'), 'UERG');
  assert.deepEqual(library.args, ['file:///input.html', null, null]);
  assert.equal(library.freeCalls, 1);
});

test('reports a failed conversion', () => {
  const library = fakeLibrary();
  library.zhtml2pdf_base64_content_size = () => 0;
  assert.throws(
    () => new Converter(library).convert('file:///input.html'),
    /conversion failed/,
  );
});

test('close is idempotent', () => {
  const library = fakeLibrary();
  const converter = new Converter(library);
  converter.close();
  converter.close();
  assert.equal(library.closeCalls, 1);
  assert.throws(() => converter.convert('file:///input.html'), /closed/);
});
