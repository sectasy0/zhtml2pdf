require 'fileutils'
require 'rbconfig'
require 'tmpdir'

unless RbConfig::CONFIG['host_os'].include?('linux')
  abort 'zhtml2pdf requires Linux to build its native renderer'
end

unless %w[x86_64 aarch64].include?(RbConfig::CONFIG['host_cpu'])
  abort "Unsupported Linux architecture: #{RbConfig::CONFIG['host_cpu']}"
end

source_dir = File.join(__dir__, 'native-source')
abort 'Packaged zhtml2pdf Zig sources are missing' unless File.file?(File.join(source_dir, 'build.zig'))

webkit_package = ENV['ZHTML2PDF_WEBKIT_PACKAGE']
unless webkit_package
  webkit_package = if system('pkg-config', '--exists', 'webkit2gtk-4.1', out: File::NULL, err: File::NULL)
                    'webkit2gtk-4.1'
                  elsif system('pkg-config', '--exists', 'webkit2gtk-4.0', out: File::NULL, err: File::NULL)
                    'webkit2gtk-4.0'
                  end
end
abort 'Install pkg-config and WebKitGTK development files before installing zhtml2pdf' unless webkit_package

Dir.mktmpdir('zhtml2pdf-build') do |build_dir|
  prefix = File.join(build_dir, 'install')
  command = [
    ENV.fetch('ZIG', 'zig'),
    'build',
    '-Doptimize=ReleaseSafe',
    '-Dcpu=baseline',
    "-Dwebkit-package=#{webkit_package}",
    '--prefix',
    prefix
  ]

  abort "Native zhtml2pdf build failed: #{command.join(' ')}" unless system(*command, chdir: source_dir)

  native_dir = File.join(__dir__, 'native')
  FileUtils.mkdir_p(native_dir)
  FileUtils.cp(File.join(prefix, 'lib', 'libzhtml2pdf.so'), native_dir)
  worker = File.join(native_dir, 'zhtml2pdf')
  FileUtils.cp(File.join(prefix, 'bin', 'zhtml2pdf'), worker)
  FileUtils.chmod(0o755, worker)
end

File.write('Makefile', <<~MAKEFILE)
  all:
  	@true

  clean:
  	@true

  install:
  	mkdir -p "$(sitearchdir)/zhtml2pdf/native"
  	cp native/libzhtml2pdf.so native/zhtml2pdf "$(sitearchdir)/zhtml2pdf/native/"
MAKEFILE
