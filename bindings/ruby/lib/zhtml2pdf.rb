require 'ffi'

module ZHtml2Pdf
  def self.native
    @native ||= Class.new do
      extend FFI::Library
      ffi_lib 'libzhtml2pdf.so'

      attach_function :init_zhtml2pdf, [], :void
      attach_function :deinit_zhtml2pdf, [], :void
      attach_function :zhtml2pdf, [:string, :string, :string], :void
      attach_function :zhtml2pdf_base64_content, [], :pointer
      attach_function :zhtml2pdf_base64_content_size, [], :int
      attach_function :zhtml2pdf_base64_content_free, [], :void
      attach_function :zhtml2pdf_cancel, [], :void
      attach_function :zhtml2pdf_set_timeout_ms, [:uint], :void
    end
  end

  def self.method_missing(name, *args)
    return native.public_send(name, *args) if native.respond_to?(name)
    super
  end

  def self.respond_to_missing?(name, include_private = false)
    native.respond_to?(name, include_private) || super
  end

  class Converter
    def initialize(library = ZHtml2Pdf.native)
      @library = library
      @library.init_zhtml2pdf
      @closed = false
      ObjectSpace.define_finalizer(self, self.class.finalize(@library))
    end

    def self.finalize(library)
      Proc.new { library.deinit_zhtml2pdf }
    end

    def convert(input_file, settings_ini = nil, css_override = nil)
      raise 'converter is closed' if @closed
      @library.zhtml2pdf(input_file, settings_ini, css_override)
      content_size = @library.zhtml2pdf_base64_content_size
      raise 'HTML to PDF conversion failed' unless content_size.positive?

      begin
        content_ptr = @library.zhtml2pdf_base64_content
        raise 'HTML to PDF conversion returned no data' if content_ptr.null?
        content_ptr.read_bytes(content_size)
      ensure
        @library.zhtml2pdf_base64_content_free
      end
    end

    def _finalize
      return if @closed
      @closed = true
      ObjectSpace.undefine_finalizer(self)
      @library.deinit_zhtml2pdf
    end

    alias close _finalize

    def cancel
      @library.zhtml2pdf_cancel
    end

    def timeout_ms=(timeout_ms)
      raise ArgumentError, 'timeout_ms must be positive' unless timeout_ms.positive?
      @library.zhtml2pdf_set_timeout_ms(timeout_ms)
    end
  end
end
