require 'fileutils'
require 'rbconfig'
require 'tmpdir'

host_os = RbConfig::CONFIG['host_os']
library_name, library_dir = if host_os.include?('darwin')
  ['libzhtml2pdf.dylib', 'lib']
elsif host_os =~ /(mswin|mingw|cygwin)/
  ['zhtml2pdf.dll', 'bin']
else
  ['libzhtml2pdf.so', 'lib']
end

source_dir = File.join(__dir__, 'native-source')
abort 'Packaged zhtml2pdf Zig sources are missing' unless File.file?(File.join(source_dir, 'build.zig'))

Dir.mktmpdir('zhtml2pdf-build') do |build_dir|
  prefix = File.join(build_dir, 'install')
  command = [
    ENV.fetch('ZIG', 'zig'),
    'build',
    '-Doptimize=ReleaseSafe',
    '-Dcpu=baseline',
    '-Dwebkit=false',
    '--prefix',
    prefix
  ]

  abort "Native zhtml2pdf build failed: #{command.join(' ')}" unless system(*command, chdir: source_dir)

  native_dir = File.join(__dir__, 'native')
  FileUtils.mkdir_p(native_dir)
  FileUtils.cp(File.join(prefix, library_dir, library_name), native_dir)
end

source_dir_name = __dir__.gsub('\\', '/')
ruby = RbConfig.ruby.gsub('\\', '/')
File.write('Makefile', <<~MAKEFILE)
  RUBY = "#{ruby}"
  srcdir = "#{source_dir_name}"

  all:
  	@true

  clean:
  	@true

  install:
  \t"$(RUBY)" "$(srcdir)/install.rb" "$(sitearchdir)"
MAKEFILE
