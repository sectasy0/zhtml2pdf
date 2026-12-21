require 'ffi'
require 'rbconfig'
require 'thread'
require 'json'

module ZHtml2Pdf
  def self.default_library_name
    host = RbConfig::CONFIG['host_os']
    return 'zhtml2pdf.dll' if host =~ /(mswin|mingw|cygwin)/
    return 'libzhtml2pdf.dylib' if host.include?('darwin')

    'libzhtml2pdf.so'
  end

  def self.default_worker_name
    RbConfig::CONFIG['host_os'] =~ /(mswin|mingw|cygwin)/ ? 'zhtml2pdf.exe' : 'zhtml2pdf'
  end

  module Paper
    AUTO = 0
    A4 = 1
    A5 = 2
    LETTER = 3
    LEGAL = 4
    CUSTOM = 5
  end

  module Orientation
    AUTO = 0
    PORTRAIT = 1
    LANDSCAPE = 2
  end

  module PdfVersion
    AUTO = 0
    V1_4 = 1
    V1_5 = 2
    V1_6 = 3
    V1_7 = 4
    V2_0 = 5
  end

  module Compression
    PRESERVE = 0
    COMPRESS = 1
    UNCOMPRESSED = 2
  end

  module ObjectStreams
    PRESERVE = 0
    DISABLE = 1
    GENERATE = 2
  end

  module Encryption
    NONE = 0
    AES_256 = 1
  end

  module Printing
    FULL = 0
    LOW_RESOLUTION = 1
    NONE = 2
  end

  module Conformance
    NONE = 0
    PDFA_2B = 1
    PDFUA_1 = 2
    PDFA_2B_PDFUA_1 = 3
    PDFX_4 = 4
  end

  class ConfigurationStruct < FFI::Struct
    def initialize(pointer = nil, native: false, **values)
      if pointer.is_a?(Hash)
        values = pointer.merge(values)
        pointer = nil
      end
      super(*[pointer].compact)
      @configuration = pointer.nil? && !native
      @configured_values = {}
      @configured_fields = []
      values.each { |field, value| self[field.to_sym] = value }
    end

    def [](field)
      field = field.to_sym
      return @configured_values[field] if @configuration && @configured_values.key?(field)
      super
    end

    def []=(field, value)
      field = field.to_sym
      @configured_fields ||= []
      @configured_fields << field unless @configured_fields.include?(field)
      if @configuration
        @configured_values[field] = value
      elsif value.is_a?(Array)
        value.each_with_index { |component, index| self[field][index] = component }
      else
        super
      end
    end

    def configured_fields
      (@configured_fields || []).dup
    end
  end

  class RenderPolicy < ConfigurationStruct
    layout :struct_size, :size_t, :abi_version, :uint, :timeout_ms, :uint,
           :max_memory_bytes, :size_t, :max_output_bytes, :size_t,
           :max_nodes, :size_t, :max_depth, :size_t, :max_pages, :size_t,
           :strict_css, :uint, :strict_fonts, :uint, :require_sandbox, :uint,
           :worker_path, :pointer
  end

  class PdfOptions < ConfigurationStruct
    layout :struct_size, :size_t, :abi_version, :uint,
           :paper, :int, :orientation, :int,
           :page_width_mm, :double, :page_height_mm, :double,
           :margin_top_mm, :double, :margin_right_mm, :double,
           :margin_bottom_mm, :double, :margin_left_mm, :double,
           :font_family, :pointer, :font_size_pt, :double, :line_height, :double,
           :text_color, [:double, 4], :page_background, [:double, 4],
           :print_backgrounds, :uint, :print_fixed_elements, :uint,
           :css_override, :pointer, :title, :pointer, :author, :pointer,
           :subject, :pointer, :keywords, :pointer, :creator, :pointer,
           :creation_date, :pointer, :modification_date, :pointer,
           :include_dates, :uint, :pdf_version, :int, :compression, :int,
           :linearize, :uint, :max_input_bytes, :size_t,
           :max_image_bytes, :size_t, :max_total_image_bytes, :size_t,
           :max_image_pixels, :size_t, :max_total_image_pixels, :size_t,
           :max_image_dimension, :uint, :allow_local_images, :uint,
           :allow_data_images, :uint
  end

  class PdfFeatures < ConfigurationStruct
    layout :struct_size, :size_t, :abi_version, :uint,
           :object_streams, :int, :encryption, :int,
           :user_password, :pointer, :owner_password, :pointer,
           :allow_copy, :uint, :allow_modify, :uint, :printing, :int,
           :encrypt_metadata, :uint, :conformance, :int
  end

  class LocalStylesheet < FFI::Struct
    layout :name, :pointer, :css, :pointer, :css_size, :size_t
  end

  class LocalResource
    attr_accessor :name, :media_type, :data

    def initialize(name = nil, media_type = nil, data = nil, bytes: nil, **values)
      @name = values.key?(:name) ? values[:name] : name
      @media_type = values.key?(:media_type) ? values[:media_type] : media_type
      @data = bytes.nil? ? (values.key?(:data) ? values[:data] : data) : bytes
    end

    alias bytes data
  end
  Resource = LocalResource

  class NativeResource < FFI::Struct
    layout :name, :pointer, :media_type, :pointer, :bytes, :pointer, :byte_size, :size_t
  end

  class RenderError < RuntimeError
    attr_reader :status

    def initialize(status, message)
      @status = status
      super("HTML to PDF conversion failed (status #{status}): #{message}")
    end
  end

  def self.native_library_path
    library_name = default_library_name
    spec = Gem.loaded_specs['zhtml2pdf'] if defined?(Gem)
    if spec && !spec.extensions.empty?
      return File.join(spec.extension_dir, 'zhtml2pdf', 'native', library_name)
    end

    File.expand_path("../../../zig-out/lib/#{library_name}", __dir__)
  end

  def self.native_worker_path
    worker_name = default_worker_name
    spec = Gem.loaded_specs['zhtml2pdf'] if defined?(Gem)
    if spec && !spec.extensions.empty?
      return File.join(spec.extension_dir, 'zhtml2pdf', 'native', worker_name)
    end

    File.expand_path("../../../zig-out/bin/#{worker_name}", __dir__)
  end

  def self.native(path = native_library_path)
    Class.new do
      extend FFI::Library
      ffi_lib path
      attach_function :zhtml2pdf_pdf_options_init, [:pointer], :void
      attach_function :zhtml2pdf_pdf_features_init, [:pointer, :size_t], :void
      attach_function :zhtml2pdf_render_policy_init, [:pointer, :size_t], :int
      attach_function :zhtml2pdf_task_create, [], :pointer
      attach_function :zhtml2pdf_task_cancel, [:pointer], :int
      attach_function :zhtml2pdf_task_free, [:pointer], :int
      attach_function :zhtml2pdf_render,
                      [:pointer, :pointer, :size_t, :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_render_with_stylesheets,
                      [:pointer, :pointer, :size_t, :pointer, :size_t, :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_render_with_resources,
                      [:pointer, :pointer, :size_t, :pointer, :size_t, :pointer, :size_t,
                       :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_preflight,
                      [:pointer, :pointer, :size_t, :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_preflight_with_resources,
                      [:pointer, :pointer, :size_t, :pointer, :size_t, :pointer, :size_t,
                       :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_result_pdf, [:pointer], :pointer
      attach_function :zhtml2pdf_result_pdf_size, [:pointer], :size_t
      attach_function :zhtml2pdf_result_message, [:pointer], :string
      attach_function :zhtml2pdf_preflight_json, [:pointer], :string
      attach_function :zhtml2pdf_result_free, [:pointer], :void
    end
  end

  class Converter
    INTEGER_RANGES = {
      paper: [0, 5], orientation: [0, 2], pdf_version: [0, 5],
      compression: [0, 2], object_streams: [0, 2], encryption: [0, 1],
      printing: [0, 2], conformance: [0, 4]
    }.freeze
    FLAG_FIELDS = %i[
      print_backgrounds print_fixed_elements include_dates linearize
      allow_local_images allow_data_images allow_copy allow_modify
      encrypt_metadata strict_css strict_fonts require_sandbox
    ].freeze
    LIMIT_RANGES = {
      max_input_bytes: [1, 32 * 1024 * 1024],
      max_image_bytes: [1, 8 * 1024 * 1024],
      max_total_image_bytes: [1, 32 * 1024 * 1024],
      max_image_pixels: [1, 16 * 1024 * 1024],
      max_total_image_pixels: [1, 32 * 1024 * 1024],
      max_image_dimension: [1, 32_768],
      timeout_ms: [1, 3_600_000],
      max_memory_bytes: [64 * 1024 * 1024, 8 * 1024 * 1024 * 1024],
      max_output_bytes: [1024, 256 * 1024 * 1024],
      max_nodes: [1, 1_000_000], max_depth: [1, 256], max_pages: [1, 10_000]
    }.freeze
    STRING_FIELDS = %i[
      font_family css_override title author subject keywords creator
      creation_date modification_date user_password owner_password worker_path
    ].freeze

    def initialize(library = ZHtml2Pdf.native, worker_path: nil,
                   options: nil, features: nil, policy: nil)
      @library = library
      @lock = Mutex.new
      @task_lock = Mutex.new
      @options_config = options
      @features_config = features
      @policy_config = policy
      @policy_buffers = []
      @policy = initialize_policy(worker_path: worker_path)
      @task = @library.zhtml2pdf_task_create
      raise 'Could not allocate render task' if @task.null?

      @closed = false
      ObjectSpace.define_finalizer(self, self.class.finalizer(@library, @task))
    end

    def self.finalizer(library, task)
      proc do
        status = library.zhtml2pdf_task_free(task)
        raise RenderError.new(status, 'could not free render task') unless status.zero?
      end
    end

    def convert(html, stylesheets: {}, resources: {}, options: nil, features: nil, policy: nil,
                pdf_options: nil, pdf_features: nil, render_policy: nil)
      execute(false, html, stylesheets: stylesheets, resources: resources, options: options,
              features: features, policy: policy, pdf_options: pdf_options,
              pdf_features: pdf_features, render_policy: render_policy)
    end

    def preflight(html, stylesheets: {}, resources: {}, options: nil, features: nil, policy: nil,
                  pdf_options: nil, pdf_features: nil, render_policy: nil)
      JSON.parse(execute(true, html, stylesheets: stylesheets, resources: resources,
                         options: options, features: features, policy: policy,
                         pdf_options: pdf_options, pdf_features: pdf_features,
                         render_policy: render_policy))
    end

    def execute(preflight, html, stylesheets: {}, resources: {}, options: nil, features: nil, policy: nil,
                pdf_options: nil, pdf_features: nil, render_policy: nil)
      raise ArgumentError, 'html must be a String' unless html.is_a?(String)
      raise ArgumentError, 'settings must use either options or pdf_options' if options && pdf_options
      raise ArgumentError, 'settings must use either features or pdf_features' if features && pdf_features
      raise ArgumentError, 'settings must use either policy or render_policy' if policy && render_policy

      html = validate_html(html)
      option_config = merge_configs(@options_config, options || pdf_options)
      feature_config = merge_configs(@features_config, features || pdf_features)
      policy_config = merge_configs(@policy_config, policy || render_policy)
      native_options, option_buffers = native_options(option_config)
      native_features, feature_buffers = native_features(feature_config)
      native_policy, policy_buffers = native_policy(policy_config)
      validate_html_limit(html, native_options[:max_input_bytes])
      sheets, stylesheet_buffers = native_stylesheets(stylesheets)
      resources_native, resource_buffers = native_resources(
        resources, native_options[:max_image_bytes], native_options[:max_total_image_bytes]
      )
      buffers = option_buffers + feature_buffers + policy_buffers + stylesheet_buffers + resource_buffers
      data = FFI::MemoryPointer.new(:char, [html.bytesize, 1].max)
      data.put_bytes(0, html)

      @lock.synchronize do
        ensure_open
        result = FFI::MemoryPointer.new(:pointer)
        begin
          status = if preflight && (!resources.empty? || !stylesheets.empty?)
                     @library.zhtml2pdf_preflight_with_resources(
                       @task, data, html.bytesize, sheets, stylesheets.size,
                       resources_native, resources.size,
                       native_options.pointer, native_features.pointer, native_policy.pointer, result
                     )
                   elsif !resources.empty?
                     @library.zhtml2pdf_render_with_resources(
                       @task, data, html.bytesize, sheets, stylesheets.size,
                       resources_native, resources.size,
                       native_options.pointer, native_features.pointer, native_policy.pointer, result
                     )
                   elsif preflight
                     @library.zhtml2pdf_preflight(@task, data, html.bytesize, native_options.pointer,
                                                  native_features.pointer, native_policy.pointer, result)
                   elsif stylesheets.empty?
                     @library.zhtml2pdf_render(@task, data, html.bytesize, native_options.pointer,
                                               native_features.pointer, native_policy.pointer, result)
                   else
                     @library.zhtml2pdf_render_with_stylesheets(
                       @task, data, html.bytesize, sheets, stylesheets.size,
                       native_options.pointer, native_features.pointer, native_policy.pointer, result
                     )
                   end
          pointer = result.read_pointer
          unless status.zero? || preflight
            message = pointer.null? ? nil : @library.zhtml2pdf_result_message(pointer)
            raise RenderError.new(status, message || 'no diagnostic result')
          end
          raise 'HTML to PDF conversion returned no result' if pointer.null?
          return @library.zhtml2pdf_preflight_json(pointer) if preflight

          size = @library.zhtml2pdf_result_pdf_size(pointer)
          pdf = @library.zhtml2pdf_result_pdf(pointer)
          raise 'HTML to PDF conversion returned no PDF data' if size.zero? || pdf.null?

          pdf.read_bytes(size)
        ensure
          pointer = result.read_pointer
          @library.zhtml2pdf_result_free(pointer) unless pointer.null?
          buffers.clear
        end
      end
    end

    def close
      @lock.synchronize do
        @task_lock.synchronize do
          return if @closed
          status = @library.zhtml2pdf_task_free(@task)
          raise RenderError.new(status, 'could not free render task') unless status.zero?

          @closed = true
          ObjectSpace.undefine_finalizer(self)
        end
      end
    end

    def cancel
      @task_lock.synchronize do
        ensure_open
        status = @library.zhtml2pdf_task_cancel(@task)
        raise RenderError.new(status, 'could not cancel render task') unless status.zero?
      end
    end

    def timeout_ms=(timeout_ms)
      validate_range!(:timeout_ms, timeout_ms, LIMIT_RANGES[:timeout_ms])
      @lock.synchronize do
        ensure_open
        @policy[:timeout_ms] = timeout_ms
      end
    end

    private

    def initialize_policy(worker_path:)
      policy = RenderPolicy.new(native: true)
      status = @library.zhtml2pdf_render_policy_init(policy.pointer, RenderPolicy.size)
      raise RenderError.new(status, 'incompatible render policy ABI') unless status.zero?
      apply_configuration(policy, @policy_config, @policy_buffers, RenderPolicy)
      @worker_buffer = @policy_buffers.last if configured_field?(@policy_config, :worker_path)
      if worker_path
        @worker_buffer = borrow_string(worker_path, 'worker_path', @policy_buffers)
        policy[:worker_path] = @worker_buffer
      elsif !@worker_buffer
        policy[:worker_path] = FFI::Pointer::NULL
      end
      policy
    end

    def native_options(config)
      native = PdfOptions.new(native: true)
      @library.zhtml2pdf_pdf_options_init(native.pointer)
      buffers = []
      apply_configuration(native, config, buffers, PdfOptions)
      validate_pdf_options!(native)
      [native, buffers]
    end

    def native_features(config)
      native = PdfFeatures.new(native: true)
      @library.zhtml2pdf_pdf_features_init(native.pointer, PdfFeatures.size)
      buffers = []
      apply_configuration(native, config, buffers, PdfFeatures)
      validate_pdf_features!(native)
      [native, buffers]
    end

    def native_policy(config)
      return [@policy, []] unless config

      native = RenderPolicy.new(native: true)
      status = @library.zhtml2pdf_render_policy_init(native.pointer, RenderPolicy.size)
      raise RenderError.new(status, 'incompatible render policy ABI') unless status.zero?
      buffers = []
      copy_policy(@policy, native, buffers)
      apply_configuration(native, config, buffers, RenderPolicy)
      validate_policy!(native)
      [native, buffers]
    end

    def copy_policy(from, to, buffers)
      (RenderPolicy.members - %i[struct_size abi_version worker_path]).each { |field| to[field] = from[field] }
      if @worker_buffer
        to[:worker_path] = @worker_buffer
        buffers << @worker_buffer
      else
        to[:worker_path] = FFI::Pointer::NULL
      end
    end

    def apply_configuration(native, config, buffers, expected_class)
      return unless config
      unless config.is_a?(Hash) || config.is_a?(expected_class)
        raise ArgumentError, "settings must be a Hash or #{expected_class.name.split('::').last}"
      end
      fields = if config.is_a?(Hash)
                 config.each_key.to_a
               else
                 config.configured_fields
               end
      fields.each do |raw_field|
        field = raw_field.to_sym
        unless native.class.members.include?(field)
          raise ArgumentError, "unknown #{expected_class.name.split('::').last} field #{raw_field.inspect}"
        end
        value = config.is_a?(Hash) ? config[raw_field] : config[field]
        if STRING_FIELDS.include?(field) || field == :worker_path
          native[field] = value.nil? ? FFI::Pointer::NULL : borrow_string(value, field.to_s, buffers)
        elsif %i[text_color page_background].include?(field)
          color = value.to_a
          raise ArgumentError, "#{field} must contain four numbers" unless color.length == 4
          raise ArgumentError, "#{field} values must be in 0..1" unless color.all? { |component| component.is_a?(Numeric) && component.finite? && component.between?(0, 1) }
          native[field] = color
        else
          validate_scalar!(field, value)
          native[field] = if FLAG_FIELDS.include?(field)
                           value ? 1 : 0
                         else
                           value
                         end
        end
      end
    end

    def validate_scalar!(field, value)
      if FLAG_FIELDS.include?(field)
        value = 1 if value == true
        value = 0 if value == false
        raise ArgumentError, "#{field} must be 0, 1, true, or false" unless value.is_a?(Integer) && [0, 1].include?(value)
      elsif INTEGER_RANGES.key?(field)
        validate_range!(field, value, INTEGER_RANGES[field])
      elsif LIMIT_RANGES.key?(field)
        validate_range!(field, value, LIMIT_RANGES[field])
      elsif %i[struct_size abi_version].include?(field)
        raise ArgumentError, "#{field} is managed by the native initializer"
      end
    end

    def validate_range!(field, value, range)
      unless value.is_a?(Integer) && value.between?(*range)
        raise ArgumentError, "#{field} must be an integer in #{range[0]}..#{range[1]}"
      end
    end

    def borrow_string(value, field, buffers = nil)
      raise ArgumentError, "#{field} must be a String or nil" unless value.is_a?(String)
      raise ArgumentError, "#{field} contains a NUL byte" if value.include?("\0")
      pointer = FFI::MemoryPointer.from_string(value)
      buffers << pointer if buffers
      pointer
    end

    def validate_pdf_options!(options)
      validate_positive_float!(options[:page_width_mm], :page_width_mm)
      validate_positive_float!(options[:page_height_mm], :page_height_mm)
      size = options[:font_size_pt]
      validate_positive_float!(size, :font_size_pt)
      raise ArgumentError, 'font_size_pt must be at least 0.1' if size < 0.1
      height = options[:line_height]
      validate_nonnegative_float!(height, :line_height)
      %i[margin_top_mm margin_right_mm margin_bottom_mm margin_left_mm].each do |field|
        value = options[field]
        unless value.finite? && (value == -1 || value >= 0)
          raise ArgumentError, "#{field} must be -1 or a non-negative finite number"
        end
      end
      if options[:include_dates].zero? && (!options[:creation_date].null? || !options[:modification_date].null?)
        raise ArgumentError, 'creation_date and modification_date require include_dates'
      end
      STRING_FIELDS.select { |field| PdfOptions.members.include?(field) }.each do |field|
        next if options[field].null?
        string = options[field].read_string
        raise ArgumentError, 'font_family must not be blank' if field == :font_family && string.strip.empty?
        if string.bytesize > options[:max_input_bytes]
          raise ArgumentError, "#{field} exceeds max_input_bytes"
        end
      end
    end

    def validate_positive_float!(value, field)
      raise ArgumentError, "#{field} must be positive and finite" unless value.is_a?(Numeric) && value.finite? && value > 0
    end

    def validate_nonnegative_float!(value, field)
      raise ArgumentError, "#{field} must be non-negative and finite" unless value.is_a?(Numeric) && value.finite? && value >= 0
    end

    def validate_pdf_features!(features)
      if [Conformance::PDFA_2B, Conformance::PDFA_2B_PDFUA_1, Conformance::PDFX_4].include?(features[:conformance]) &&
         features[:encryption] != Encryption::NONE
        raise ArgumentError, 'PDF/A and PDF/X do not allow encryption'
      end
      return validate_no_encryption!(features) if features[:encryption].zero?
      %i[user_password owner_password].each do |field|
        value = features[field]
        password = value.null? ? '' : value.read_string
        unless password.bytesize.between?(1, 127) && password.bytes.all? { |byte| byte.between?(0x20, 0x7e) }
          raise ArgumentError, "#{field} must be 1..127 printable ASCII bytes"
        end
      end
      if features[:user_password].read_string == features[:owner_password].read_string
        raise ArgumentError, 'user_password and owner_password must differ'
      end
    end

    def validate_no_encryption!(features)
      if !features[:user_password].null? || !features[:owner_password].null? ||
         features[:allow_copy] != 1 || features[:allow_modify] != 1 ||
         features[:printing] != Printing::FULL || features[:encrypt_metadata] != 1
        raise ArgumentError, 'passwords and permission settings require encryption'
      end
    end

    def validate_policy!(policy)
      raise ArgumentError, 'require_sandbox must be 1' unless policy[:require_sandbox] == 1
    end

    def validate_html(html)
      copy = html.encode(Encoding::UTF_8) if html.encoding == Encoding::US_ASCII
      copy ||= html
      raise ArgumentError, 'html must be valid UTF-8' unless copy.encoding == Encoding::UTF_8 && copy.valid_encoding?
      copy
    end

    def validate_html_limit(html, limit)
      raise ArgumentError, 'html must be nonempty and smaller than max_input_bytes' if html.empty? || html.bytesize >= limit
    end

    def native_stylesheets(stylesheets)
      raise ArgumentError, 'stylesheets must be a Hash' unless stylesheets.is_a?(Hash)
      raise ArgumentError, 'too many stylesheets' if stylesheets.size > 256
      buffers = []
      sheets = FFI::MemoryPointer.new(LocalStylesheet, [stylesheets.size, 1].max)
      total = 0
      seen = {}
      stylesheets.each_with_index do |(name, css), index|
        raise ArgumentError, 'stylesheet names and contents must be Strings' unless name.is_a?(String) && css.is_a?(String)
        raise ArgumentError, 'stylesheet name must be valid nonempty UTF-8' unless name.valid_encoding? && !name.empty?
        raise ArgumentError, 'stylesheet CSS must be valid UTF-8' unless css.valid_encoding?
        raise ArgumentError, 'stylesheet names and contents must not contain NUL' if name.include?("\0") || css.include?("\0")
        raise ArgumentError, 'stylesheet name exceeds 4096 bytes' if name.bytesize > 4096
        raise ArgumentError, 'duplicate stylesheet name' if seen[name]
        seen[name] = true
        total += css.bytesize
        raise ArgumentError, 'stylesheets exceed 16 MiB total' if total > 16 * 1024 * 1024
        name_buffer = FFI::MemoryPointer.from_string(name)
        css_buffer = FFI::MemoryPointer.new(:char, [css.bytesize, 1].max)
        css_buffer.put_bytes(0, css)
        buffers << name_buffer << css_buffer
        sheet = LocalStylesheet.new(sheets + index * LocalStylesheet.size)
        sheet[:name] = name_buffer
        sheet[:css] = css_buffer
        sheet[:css_size] = css.bytesize
      end
      [sheets, buffers]
    end

    def native_resources(resources, max_image_bytes, max_total_image_bytes)
      unless resources.is_a?(Hash) || resources.is_a?(Array)
        raise ArgumentError, 'resources must be a Hash or Array'
      end
      raise ArgumentError, 'too many resources' if resources.size > 256
      entries = if resources.is_a?(Array)
                  resources.map do |resource|
                    if resource.is_a?(Resource)
                      [resource.name, resource.media_type, resource.data]
                    elsif resource.is_a?(Array) && resource.length == 3
                      resource
                    else
                      raise ArgumentError, 'each resource must be a Resource or [name, media_type, data]'
                    end
                  end
                else
                  resources.map do |name, resource|
                    if resource.is_a?(Resource)
                      [resource.name, resource.media_type, resource.data]
                    elsif resource.is_a?(Array) && resource.length == 2
                      [name, *resource]
                    else
                      raise ArgumentError, 'resource mapping values must be a Resource or [media_type, data]'
                    end
                  end
                end
      buffers = []
      native = FFI::MemoryPointer.new(NativeResource, [entries.size, 1].max)
      total = image_total = font_total = font_count = 0
      seen = {}
      entries.each_with_index do |(name, media_type, data), index|
        unless name.is_a?(String) && media_type.is_a?(String) && data.is_a?(String)
          raise ArgumentError, 'resource name, media_type, and data must be Strings'
        end
        utf8_name = name.dup.force_encoding(Encoding::UTF_8)
        unless utf8_name.valid_encoding? &&
               !name.empty? && name.bytesize <= 4096 &&
               !name.start_with?('/') && !name.match?(/[:\\?#\0]/) &&
               name.split('/', -1).none? { |part| part.empty? || part == '.' || part == '..' }
          raise ArgumentError, 'resource name must be a canonical UTF-8 relative path'
        end
        raise ArgumentError, 'duplicate resource name' if seen[name]
        seen[name] = true
        unless media_type.ascii_only? && media_type.bytesize <= 1024 &&
               media_type.match?(/\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\/[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/)
          raise ArgumentError, 'resource media_type must be token/token MIME text'
        end
        size = data.bytesize
        total += size
        raise ArgumentError, 'resources exceed 96 MiB total' if total > 96 * 1024 * 1024
        lower_type = media_type.downcase
        if lower_type.start_with?('image/')
          image_total += size
          if size.zero? || size >= max_image_bytes || image_total > max_total_image_bytes
            raise ArgumentError, 'image resource exceeds image budgets or is empty'
          end
        elsif lower_type.start_with?('font/', 'application/font-') ||
              lower_type == 'application/vnd.ms-fontobject'
          font_total += size
          font_count += 1
          if size.zero? || size > 16 * 1024 * 1024 ||
             font_total > 64 * 1024 * 1024 || font_count > 32
            raise ArgumentError, 'font resource exceeds font budgets or is empty'
          end
        end
        name_buffer = FFI::MemoryPointer.from_string(name)
        type_buffer = FFI::MemoryPointer.from_string(media_type)
        data_buffer = FFI::MemoryPointer.new(:char, [size, 1].max)
        data_buffer.put_bytes(0, data)
        buffers << name_buffer << type_buffer << data_buffer
        resource = NativeResource.new(native + index * NativeResource.size)
        resource[:name] = name_buffer
        resource[:media_type] = type_buffer
        resource[:bytes] = data_buffer
        resource[:byte_size] = size
      end
      [native, buffers]
    end

    def merge_configs(base, override)
      return override || base unless base && override
      left = config_pairs(base)
      right = config_pairs(override)
      left.merge(right)
    end

    def config_pairs(config)
      if config.is_a?(Hash)
        config
      elsif config.respond_to?(:configured_fields)
        config.configured_fields.to_h { |field| [field, config[field]] }
      else
        raise ArgumentError, 'settings must be a Hash or typed configuration object'
      end
    end

    def configured_field?(config, field)
      (config.is_a?(Hash) && (config.key?(field) || config.key?(field.to_s))) ||
        (config.respond_to?(:configured_fields) && config.configured_fields.include?(field))
    end

    def ensure_open
      raise 'converter is closed' if @closed
    end
  end
end

require_relative 'zhtml2pdf/railtie' if defined?(::Rails::Railtie)
