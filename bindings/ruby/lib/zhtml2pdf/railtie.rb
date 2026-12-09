require_relative 'rails'

module ZHtml2Pdf
  module Rails
    class Railtie < ::Rails::Railtie
      config.x.zhtml2pdf = ActiveSupport::OrderedOptions.new

      initializer 'zhtml2pdf.action_controller' do
        unless ::Mime::Type.lookup_by_extension(:pdf)
          ::Mime::Type.register('application/pdf', :pdf)
        end

        ActiveSupport.on_load(:action_controller_base) do
          include ZHtml2Pdf::Rails::Controller
        end
      end
    end
  end
end
