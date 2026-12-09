Gem::Specification.new do |s|
  s.name        = "zhtml2pdf"
  s.version     = "0.0.3"
  s.summary     = "Convert HTML to PDF easily"
  s.description = "Ruby bindings for the supervised native zhtml2pdf renderer"
  s.authors     = ["sectasy0"]
  s.email       = "sectasy0@gmail.com"
  s.files       = Dir["lib/**/*.rb"] + Dir["ext/**/*"].select { |path| File.file?(path) } +
                  ["README.md", "LICENSE"]
  s.homepage    = "https://rubygems.org/gems/zhtml2pdf"
  s.license     = "AGPL-3.0-only"

  s.required_ruby_version = ">= 2.6"
  s.add_runtime_dependency "ffi", "~> 1.15"
  s.extensions = ["ext/zhtml2pdf/extconf.rb"]
end
