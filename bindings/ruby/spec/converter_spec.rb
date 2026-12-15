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
  attr_reader :html, :policy, :options, :features, :free_calls, :close_calls, :stylesheets,
              :options_init_calls, :features_init_calls, :resources, :with_resources
  attr_accessor :status, :null_result, :size

  def initialize
    @free_calls = @close_calls = @status = 0
    @options_init_calls = @features_init_calls = 0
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
  def zhtml2pdf_pdf_options_init(pointer)
    @options_init_calls += 1
    options = ZHtml2Pdf::PdfOptions.new(pointer)
    options[:struct_size] = ZHtml2Pdf::PdfOptions.size
    options[:abi_version] = 1
    options[:paper] = 0
    options[:orientation] = 0
    options[:page_width_mm] = 210
    options[:page_height_mm] = 297
    %i[margin_top_mm margin_right_mm margin_bottom_mm margin_left_mm].each { |field| options[field] = -1 }
    options[:font_size_pt] = 10
    options[:line_height] = 0
    options[:text_color] = [0, 0, 0, 1]
    options[:page_background] = [1, 1, 1, 0]
    %i[print_backgrounds print_fixed_elements include_dates allow_data_images].each { |field| options[field] = 1 }
    options[:max_input_bytes] = 32 * 1024 * 1024
    options[:max_image_bytes] = 8 * 1024 * 1024
    options[:max_total_image_bytes] = 32 * 1024 * 1024
    options[:max_image_pixels] = 16 * 1024 * 1024
    options[:max_total_image_pixels] = 32 * 1024 * 1024
    options[:max_image_dimension] = 32_768
  end
  def zhtml2pdf_pdf_features_init(pointer, size)
    @features_init_calls += 1
    features = ZHtml2Pdf::PdfFeatures.new(pointer)
    features[:struct_size] = size
    features[:abi_version] = 1
    %i[allow_copy allow_modify encrypt_metadata].each { |field| features[field] = 1 }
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
  def zhtml2pdf_render(_task, data, size, options, features, policy, result)
    @html = data.read_bytes(size)
    @options = ZHtml2Pdf::PdfOptions.new(options)
    @features = ZHtml2Pdf::PdfFeatures.new(features)
    @policy = ZHtml2Pdf::RenderPolicy.new(policy)
    result.write_pointer(@null_result ? FFI::Pointer::NULL : @output)
    @status
  end
  def zhtml2pdf_render_with_stylesheets(task, data, size, sheets, count, options, features, policy, result)
    @stylesheets = count.times.to_h do |index|
      sheet = ZHtml2Pdf::LocalStylesheet.new(sheets + index * ZHtml2Pdf::LocalStylesheet.size)
      [sheet[:name].read_string, sheet[:css].read_bytes(sheet[:css_size])]
    end
    zhtml2pdf_render(task, data, size, options, features, policy, result)
  end
  def zhtml2pdf_render_with_resources(
    task, data, size, sheets, sheet_count, resources, resource_count,
    options, features, policy, result
  )
    @with_resources = true
    @stylesheets = sheet_count.times.to_h do |index|
      sheet = ZHtml2Pdf::LocalStylesheet.new(sheets + index * ZHtml2Pdf::LocalStylesheet.size)
      [sheet[:name].read_string, sheet[:css].read_bytes(sheet[:css_size])]
    end
    @resources = resource_count.times.to_h do |index|
      resource = ZHtml2Pdf::NativeResource.new(
        resources + index * ZHtml2Pdf::NativeResource.size
      )
      [resource[:name].read_string,
       [resource[:media_type].read_string, resource[:bytes].read_bytes(resource[:byte_size])]]
    end
    zhtml2pdf_render(task, data, size, options, features, policy, result)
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

  def test_explicit_local_stylesheet_snapshots
    css = "p { color: red } /* Ż */"
    assert_equal FakeRubyLibrary::PDF, @converter.convert('<p>Text</p>', stylesheets: { 'css/site.css' => css })
    assert_equal({ 'css/site.css' => css.b }, @library.stylesheets)
    assert_raises(ArgumentError) { @converter.convert('<p>Text</p>', stylesheets: { "bad\0name" => css }) }
    assert_raises(ArgumentError) { @converter.convert('<p>Text</p>', stylesheets: { 'site.css' => 3 }) }
  end

  def test_binary_resource_snapshots_and_legacy_compatibility
    resource = ZHtml2Pdf::LocalResource.new(
      'assets/logo.bin', 'application/octet-stream', "\0\xffresource".b
    )
    assert_equal FakeRubyLibrary::PDF, @converter.convert(
      '<p>Text</p>', stylesheets: { 'site.css' => 'p{}' }, resources: [resource]
    )
    assert_equal(
      { 'assets/logo.bin' => ['application/octet-stream', "\0\xffresource".b] },
      @library.resources
    )
    assert_equal({ 'site.css' => 'p{}'.b }, @library.stylesheets)
    assert @library.with_resources
    second_library = FakeRubyLibrary.new
    converter = ZHtml2Pdf::Converter.new(second_library, worker_path: '/tmp/worker')
    begin
      assert_equal FakeRubyLibrary::PDF, converter.convert('<p>Legacy</p>')
      refute second_library.with_resources
    ensure
      converter.close
    end
  end

  def test_invalid_resources_fail_before_rendering
    [
      [['../escape.png', 'image/png', 'x']],
      [['a//b.png', 'image/png', 'x']],
      [['logo.png', 'image', 'x']],
      [['empty.png', 'image/png', '']],
      Array.new(33) { |index| ["font-#{index}.ttf", 'font/ttf', 'x'] }
    ].each do |resources|
      assert_raises(ArgumentError) do
        @converter.convert('<p>Text</p>', resources: resources)
      end
    end
    assert_equal 0, @library.html.to_s.bytesize
  end

  def test_all_typed_render_settings_and_native_defaults
    options = ZHtml2Pdf::PdfOptions.new(
      paper: ZHtml2Pdf::Paper::A4,
      page_width_mm: 200.0,
      page_height_mm: 280.0,
      margin_left_mm: 12.5,
      font_family: "sans\303\251",
      text_color: [0.1, 0.2, 0.3, 1],
      print_backgrounds: false,
      title: 'Report',
      include_dates: true,
      pdf_version: ZHtml2Pdf::PdfVersion::V2_0,
      compression: ZHtml2Pdf::Compression::COMPRESS,
      linearize: true,
      max_input_bytes: 1024,
      max_image_bytes: 2048,
      max_total_image_bytes: 4096,
      max_image_pixels: 8192,
      max_total_image_pixels: 16_384,
      max_image_dimension: 1024,
      allow_local_images: false,
      allow_data_images: true
    )
    features = ZHtml2Pdf::PdfFeatures.new(
      object_streams: ZHtml2Pdf::ObjectStreams::GENERATE,
      encryption: ZHtml2Pdf::Encryption::AES_256,
      user_password: 'reader', owner_password: 'owner',
      allow_copy: false, allow_modify: false,
      printing: ZHtml2Pdf::Printing::LOW_RESOLUTION,
      encrypt_metadata: false
    )
    policy = ZHtml2Pdf::RenderPolicy.new(
      timeout_ms: 1500, max_memory_bytes: 128 * 1024 * 1024,
      max_output_bytes: 4096, max_nodes: 1000, max_depth: 32, max_pages: 4,
      strict_css: true, strict_fonts: false, require_sandbox: true
    )
    @converter.convert('<p>settings</p>', options: options, features: features, policy: policy)
    assert_equal 1, @library.options_init_calls
    assert_equal 1, @library.features_init_calls
    assert_equal ZHtml2Pdf::Paper::A4, @library.options[:paper]
    assert_equal 200.0, @library.options[:page_width_mm]
    assert_equal 'Report', @library.options[:title].read_string
    assert_equal 0, @library.options[:print_backgrounds]
    assert_equal ZHtml2Pdf::Encryption::AES_256, @library.features[:encryption]
    assert_equal 0, @library.features[:allow_copy]
    assert_equal 1500, @library.policy[:timeout_ms]
    assert_equal 1, @library.policy[:strict_css]
  end

  def test_hash_settings_and_limits_are_validated
    assert_raises(ArgumentError) { @converter.convert('', options: {}) }
    assert_raises(ArgumentError) do
      @converter.convert('<p>x</p>', options: { max_input_bytes: 0 })
    end
    assert_raises(ArgumentError) do
      @converter.convert('<p>x</p>', options: { title: "bad\0title" })
    end
    assert_raises(ArgumentError) do
      @converter.convert('<p>x</p>', features: {
        encryption: ZHtml2Pdf::Encryption::AES_256,
        user_password: 'same', owner_password: 'same'
      })
    end
    assert_raises(ArgumentError) { @converter.convert('<p>x</p>', policy: { max_pages: 10_001 }) }
    assert_raises(ArgumentError) { @converter.convert('<p>x</p>', stylesheets: { 'x.css' => "a\0b" }) }
    assert_raises(ArgumentError) do
      @converter.convert('<p>x</p>', resources: { 'bad?name.png' => ['image/png', 'x'] })
    end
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

  def test_native_local_stylesheet_snapshots
    skip 'native Linux library not configured' unless ENV['ZHTML2PDF_LIBRARY']
    converter = ZHtml2Pdf::Converter.new(
      ZHtml2Pdf.native(ENV.fetch('ZHTML2PDF_LIBRARY')), worker_path: ENV.fetch('ZHTML2PDF_WORKER')
    )
    begin
      html = '<link rel="stylesheet" href="css/report.css"><p class="hidden">HiddenLocal</p><p>VisibleLocal</p>'
      pdf = converter.convert(html, stylesheets: { 'css/report.css' => '.hidden {display:none}' })
      assert pdf.start_with?('%PDF-')
      File.binwrite(File.join(ENV.fetch('ZHTML2PDF_OUTPUT'), 'ruby-local.pdf'), pdf)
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
        stylesheets: { 'report.css' => 'h1 {color:red}' },
        resources: {
          'images/logo.bin' => ['application/octet-stream', "\0logo".b]
        },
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
    assert_equal({ 'report.css' => 'h1 {color:red}' }, @library.stylesheets)
    assert_equal(
      { 'images/logo.bin' => ['application/octet-stream', "\0logo".b] },
      @library.resources
    )
    assert_equal '/opt/zhtml2pdf/bin/zhtml2pdf',
                 @library.policy[:worker_path].read_string
    assert_equal 1, @library.close_calls
  end
end
