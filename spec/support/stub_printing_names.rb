# frozen_string_literal: true

require "fileutils"

# A stub program on a directory a spec puts on PATH: it writes the names of the environment it was
# started with and exits 0, so a spec can see what a default runner hands a child.
module StubPrintingNames
  # @return [String] the file the stub writes the names to
  def stub_printing_names(program, dir)
    FileUtils.mkdir_p(dir)
    names = File.join(dir, "#{program}.names")
    path = File.join(dir, program)
    File.write(path, "#!/bin/sh\n/usr/bin/env | cut -d= -f1 > #{names}\n")
    File.chmod(0o755, path)
    names
  end
end

RSpec.configure { |config| config.include StubPrintingNames }
