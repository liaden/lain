# frozen_string_literal: true

require "fileutils"

module SpecCleanup
  # A forked child that leaves through `exit` runs the hooks it inherited, which
  # likely deleted directories its parent worker was still using, so only the
  # registering process removes one.
  #
  # @param dir [String] a directory the calling process made
  # @return [void]
  def self.remove_at_exit(dir)
    owner = Process.pid
    at_exit { FileUtils.remove_entry(dir, true) if Process.pid == owner }
  end
end
