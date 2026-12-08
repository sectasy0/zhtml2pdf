Gem::Specification.new do |s|
  s.name        = "zhtml2pdf"
  s.version     = "0.0.1"
  s.summary     = "Convert HTML to PDF easily"
  s.description = "Ruby bindings for the supervised native zhtml2pdf renderer"
  s.authors     = ["sectasy0"]
  s.email       = "sectasy0@gmail.com"
  s.files       = Dir["lib/**/*.rb"] + ["README.md", "LICENSE", "Rakefile"]
  s.homepage    = "https://rubygems.org/gems/zhtml2pdf"
  s.license     = "MIT"

  s.required_ruby_version = ">= 2.6"
  s.add_runtime_dependency "ffi", "~> 1.15"
end
