require 'minitest/autorun'
require 'ffi'
require_relative '../lib/zhtml2pdf'

class FakeRubyLibrary
  attr_reader :args, :free_calls, :close_calls

  def initialize
    @free_calls = 0
    @close_calls = 0
  end

  def init_zhtml2pdf; end
  def deinit_zhtml2pdf
    @close_calls += 1
  end
  def zhtml2pdf(*args)
    @args = args
  end
  def zhtml2pdf_base64_content_size
    4
  end
  def zhtml2pdf_base64_content
    FFI::MemoryPointer.from_string('UERG')
  end
  def zhtml2pdf_base64_content_free
    @free_calls += 1
  end
end

class ConverterTest < Minitest::Test
  def test_conversion_and_cleanup
    library = FakeRubyLibrary.new
    converter = ZHtml2Pdf::Converter.new(library)
    assert_equal 'UERG', converter.convert('file:///input.html')
    assert_equal ['file:///input.html', nil, nil], library.args
    assert_equal 1, library.free_calls
  end

  def test_close_is_idempotent
    library = FakeRubyLibrary.new
    converter = ZHtml2Pdf::Converter.new(library)
    2.times { converter.close }
    assert_equal 1, library.close_calls
    assert_raises(RuntimeError) { converter.convert('file:///input.html') }
  end
end
