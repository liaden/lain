# frozen_string_literal: true

require "tmpdir"

# A per-example temporary directory, always real-pathed: macOS hands out /var paths that resolve under /private, so
# a spec comparing against a path the kernel reports would otherwise disagree about the same directory.
module InTmpdir
  module Group
    # @param ivar [Symbol] the instance variable each example finds its directory in
    # @param prefix [String] the directory name's prefix
    def in_tmpdir(ivar = :@dir, prefix: "lain-spec")
      around do |example|
        Dir.mktmpdir(prefix) do |dir|
          instance_variable_set(ivar, File.realpath(dir))
          example.run
        end
      end
    end
  end

  module Example
    # @yieldparam dir [String]
    def in_tmpdir(prefix: "lain-spec")
      Dir.mktmpdir(prefix) { |dir| yield File.realpath(dir) }
    end
  end
end

RSpec.configure do |config|
  config.extend InTmpdir::Group
  config.include InTmpdir::Example
end
