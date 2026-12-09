require 'ffi'
require 'thread'

module ZHtml2Pdf
  class RenderPolicy < FFI::Struct
    layout :struct_size, :size_t, :abi_version, :uint, :timeout_ms, :uint,
           :max_memory_bytes, :size_t, :max_output_bytes, :size_t,
           :max_nodes, :size_t, :max_depth, :size_t, :max_pages, :size_t,
           :strict_css, :uint, :strict_fonts, :uint, :require_sandbox, :uint,
           :worker_path, :pointer
  end

  class RenderError < RuntimeError
    attr_reader :status

    def initialize(status, message)
      @status = status
      super("HTML to PDF conversion failed (status #{status}): #{message}")
    end
  end

  def self.native_library_path
    spec = Gem.loaded_specs['zhtml2pdf'] if defined?(Gem)
    if spec && !spec.extensions.empty?
      return File.join(spec.extension_dir, 'zhtml2pdf', 'native', 'libzhtml2pdf.so')
    end

    File.expand_path('../../../zig-out/lib/libzhtml2pdf.so', __dir__)
  end

  def self.native_worker_path
    spec = Gem.loaded_specs['zhtml2pdf'] if defined?(Gem)
    if spec && !spec.extensions.empty?
      return File.join(spec.extension_dir, 'zhtml2pdf', 'native', 'zhtml2pdf')
    end

    File.expand_path('../../../zig-out/bin/zhtml2pdf', __dir__)
  end

  def self.native(path = native_library_path)
    Class.new do
      extend FFI::Library
      ffi_lib path
      attach_function :zhtml2pdf_render_policy_init, [:pointer, :size_t], :int
      attach_function :zhtml2pdf_task_create, [], :pointer
      attach_function :zhtml2pdf_task_cancel, [:pointer], :int
      attach_function :zhtml2pdf_task_free, [:pointer], :int
      attach_function :zhtml2pdf_render,
                      [:pointer, :pointer, :size_t, :pointer, :pointer, :pointer, :pointer], :int,
                      blocking: true
      attach_function :zhtml2pdf_result_pdf, [:pointer], :pointer
      attach_function :zhtml2pdf_result_pdf_size, [:pointer], :size_t
      attach_function :zhtml2pdf_result_message, [:pointer], :string
      attach_function :zhtml2pdf_result_free, [:pointer], :void
    end
  end

  class Converter
    def initialize(library = ZHtml2Pdf.native, worker_path: ZHtml2Pdf.native_worker_path)
      @library = library
      @lock = Mutex.new
      @task_lock = Mutex.new
      @policy = RenderPolicy.new
      status = @library.zhtml2pdf_render_policy_init(@policy.pointer, RenderPolicy.size)
      raise RenderError.new(status, 'incompatible render policy ABI') unless status.zero?
      raise ArgumentError, 'worker_path contains a NUL byte' if worker_path&.include?("\0")

      @worker_path = worker_path && FFI::MemoryPointer.from_string(worker_path)
      @policy[:worker_path] = @worker_path || FFI::Pointer::NULL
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

    def convert(html)
      raise ArgumentError, 'html must be a String' unless html.is_a?(String)
      data = FFI::MemoryPointer.new(:char, [html.bytesize, 1].max)
      data.put_bytes(0, html)
      @lock.synchronize do
        ensure_open
        result = FFI::MemoryPointer.new(:pointer)
        begin
          status = @library.zhtml2pdf_render(@task, data, html.bytesize, nil, nil, @policy.pointer, result)
          pointer = result.read_pointer
          unless status.zero?
            message = pointer.null? ? nil : @library.zhtml2pdf_result_message(pointer)
            raise RenderError.new(status, message || 'no diagnostic result')
          end
          raise 'HTML to PDF conversion returned no result' if pointer.null?

          size = @library.zhtml2pdf_result_pdf_size(pointer)
          pdf = @library.zhtml2pdf_result_pdf(pointer)
          raise 'HTML to PDF conversion returned no PDF data' if size.zero? || pdf.null?

          pdf.read_bytes(size)
        ensure
          pointer = result.read_pointer
          @library.zhtml2pdf_result_free(pointer) unless pointer.null?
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
      unless timeout_ms.is_a?(Integer) && timeout_ms.between?(1, 3_600_000)
        raise ArgumentError, 'timeout_ms must be an integer in 1..3600000'
      end
      @lock.synchronize do
        ensure_open
        @policy[:timeout_ms] = timeout_ms
      end
    end

    private

    def ensure_open
      raise 'converter is closed' if @closed
    end
  end
end

require_relative 'zhtml2pdf/railtie' if defined?(::Rails::Railtie)
