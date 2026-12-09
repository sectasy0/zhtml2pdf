module ZHtml2Pdf
  module Rails
    module Controller
      def render_pdf(
        template: nil,
        filename: 'document.pdf',
        disposition: 'inline',
        status: :ok,
        **render_options
      )
        render_options[:template] = template unless template.nil?
        render_options[:formats] ||= [:html]
        html = render_to_string(**render_options)

        settings = ::Rails.application.config.x.zhtml2pdf
        converter = ZHtml2Pdf::Converter.new(
          ZHtml2Pdf.native(settings.library_path || ZHtml2Pdf.native_library_path),
          worker_path: settings.worker_path || ZHtml2Pdf.native_worker_path
        )
        converter.timeout_ms = settings.timeout_ms if settings.timeout_ms

        send_data(
          converter.convert(html),
          type: 'application/pdf',
          filename: filename,
          disposition: disposition,
          status: status
        )
      ensure
        converter.close if converter
      end
    end
  end
end
