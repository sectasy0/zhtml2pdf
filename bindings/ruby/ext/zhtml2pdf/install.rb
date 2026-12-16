require 'fileutils'
require 'rbconfig'

destination = File.join(ARGV.fetch(0), 'zhtml2pdf', 'native')
FileUtils.mkdir_p(destination)

host_os = RbConfig::CONFIG['host_os']
library_name = if host_os.include?('darwin')
  'libzhtml2pdf.dylib'
elsif host_os =~ /(mswin|mingw|cygwin)/
  'zhtml2pdf.dll'
else
  'libzhtml2pdf.so'
end

library = File.join(__dir__, 'native', library_name)
abort "Missing packaged native library: #{library}" unless File.file?(library)

FileUtils.cp(library, destination)
