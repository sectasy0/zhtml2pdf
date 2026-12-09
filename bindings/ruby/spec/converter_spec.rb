require 'minitest/autorun'
require 'ffi'
require_relative '../lib/zhtml2pdf'
require_relative '../lib/zhtml2pdf/rails'

module Rails
  class << self
    attr_accessor :application
  end
end

class FakeRubyLibrary
  PDF = "%PDF-\0\xff".b
  attr_reader :html, :policy, :free_calls, :close_calls
  attr_accessor :status, :null_result, :size

  def initialize
    @free_calls = @close_calls = @status = 0
    @size = PDF.bytesize
    @output = FFI::MemoryPointer.new(:char, @size)
    @output.put_bytes(0, PDF)
  end

  def zhtml2pdf_render_policy_init(pointer, size)
    policy = ZHtml2Pdf::RenderPolicy.new(pointer)
    policy[:struct_size] = size
    policy[:abi_version] = 1
    policy[:require_sandbox] = 1
    0
  end
  def zhtml2pdf_task_create; @output; end
  def zhtml2pdf_task_free(_)
    @close_calls += 1
    0
  end
  def zhtml2pdf_task_cancel(_)
    @status = 4
    0
  end
  def zhtml2pdf_render(_task, data, size, _options, _features, policy, result)
    @html = data.read_bytes(size)
    @policy = ZHtml2Pdf::RenderPolicy.new(policy)
    result.write_pointer(@null_result ? FFI::Pointer::NULL : @output)
    @status
  end
  def zhtml2pdf_result_pdf(_); @output; end
  def zhtml2pdf_result_pdf_size(_); @size; end
  def zhtml2pdf_result_message(_); 'worker diagnostic'; end
  def zhtml2pdf_result_free(_)
    @free_calls += 1
    @output.clear
  end
end

class ConverterTest < Minitest::Test
  def setup
    @library = FakeRubyLibrary.new
    @converter = ZHtml2Pdf::Converter.new(@library, worker_path: '/tmp/worker')
  end

  def teardown
    @converter.close
  end

  def test_html_byte_span_policy_and_binary_copy
    html = "<p>Żółć\0after NUL</p>"
    @converter.timeout_ms = 250
    assert_equal FakeRubyLibrary::PDF, @converter.convert(html)
    assert_equal html.b, @library.html
    assert_equal 1, @library.free_calls
    assert_equal 1, @library.policy[:require_sandbox]
    assert_equal 250, @library.policy[:timeout_ms]
    assert_equal '/tmp/worker', @library.policy[:worker_path].read_string
  end

  def test_native_failure_and_invalid_results
    @library.status = 5
    error = assert_raises(ZHtml2Pdf::RenderError) { @converter.convert('<p>Error</p>') }
    assert_equal 5, error.status
    assert_match(/worker diagnostic/, error.message)
    assert_equal 1, @library.free_calls
    @library.null_result = true
    error = assert_raises(ZHtml2Pdf::RenderError) { @converter.convert('<p>Null</p>') }
    assert_match(/no diagnostic result/, error.message)
    @library.status = 0
    error = assert_raises(RuntimeError) { @converter.convert('<p>Null</p>') }
    assert_match(/no result/, error.message)
    @library.null_result = false
    @library.size = 0
    error = assert_raises(RuntimeError) { @converter.convert('<p>Empty</p>') }
    assert_match(/no PDF data/, error.message)
    assert_equal 2, @library.free_calls
  end

  def test_close_and_invalid_arguments
    [0, -1, 3_600_001, true, 1.5].each do |timeout|
      assert_raises(ArgumentError) { @converter.timeout_ms = timeout }
    end
    assert_raises(ArgumentError) { @converter.convert(3) }
    2.times { @converter.close }
    assert_equal 1, @library.close_calls
    assert_raises(RuntimeError) { @converter.convert('<p>Closed</p>') }
    assert_raises(RuntimeError) { @converter.cancel }
  end

  def test_native_page_counter_pdf_and_sticky_cancellation
    skip 'native Linux library not configured' unless ENV['ZHTML2PDF_LIBRARY']
    converter = ZHtml2Pdf::Converter.new(
      ZHtml2Pdf.native(ENV.fetch('ZHTML2PDF_LIBRARY')), worker_path: ENV.fetch('ZHTML2PDF_WORKER')
    )
    begin
      html = File.read(ENV.fetch('ZHTML2PDF_FIXTURE'), encoding: 'UTF-8')
      pdf = converter.convert(html)
      assert pdf.start_with?('%PDF-')
      File.binwrite(File.join(ENV.fetch('ZHTML2PDF_OUTPUT'), 'ruby.pdf'), pdf)
      converter.cancel
      error = assert_raises(ZHtml2Pdf::RenderError) { converter.convert(html) }
      assert_equal 4, error.status
    ensure
      converter.close
    end
  end
end

class RailsIntegrationTest < Minitest::Test
  def setup
    @library = FakeRubyLibrary.new
    options = Struct.new(:library_path, :worker_path, :timeout_ms).new(
      '/opt/zhtml2pdf/lib/libzhtml2pdf.so',
      '/opt/zhtml2pdf/bin/zhtml2pdf',
      1200
    )
    Rails.application = Struct.new(:config).new(
      Struct.new(:x).new(Struct.new(:zhtml2pdf).new(options))
    )
  end

  def test_render_pdf_renders_template_and_sends_pdf_response
    controller = Class.new do
      include ZHtml2Pdf::Rails::Controller

      attr_reader :render_options

      def render_to_string(**options)
        @render_options = options
        '<h1>Report</h1>'
      end

      def send_data(data, **options)
        [data, options]
      end
    end.new

    response = ZHtml2Pdf.stub(:native, lambda { |path|
      assert_equal '/opt/zhtml2pdf/lib/libzhtml2pdf.so', path
      @library
    }) do
      controller.render_pdf(
        template: 'reports/show',
        filename: 'report.pdf',
        disposition: 'attachment',
        status: :created,
        locals: { report: 'annual' },
        layout: false
      )
    end

    assert_equal(
      {
        template: 'reports/show',
        formats: [:html],
        locals: { report: 'annual' },
        layout: false
      },
      controller.render_options
    )
    assert_equal FakeRubyLibrary::PDF, response[0]
    assert_equal 'application/pdf', response[1][:type]
    assert_equal 'report.pdf', response[1][:filename]
    assert_equal 'attachment', response[1][:disposition]
    assert_equal :created, response[1][:status]
    assert_equal 1200, @library.policy[:timeout_ms]
    assert_equal '/opt/zhtml2pdf/bin/zhtml2pdf',
                 @library.policy[:worker_path].read_string
    assert_equal 1, @library.close_calls
  end
end
