# frozen_string_literal: true

module Lain
  # Where a path really leads, asked where a record naming it is written and where a write is checked against what
  # was withheld, so a fold, a resume and a write check all hold the place and never a link to it. A path the disk
  # cannot resolve stays as given.
  module ResolvedPath
    # @param path [String, #to_s]
    # @return [String] the real path of an absolute one; the path as given when it is relative or cannot be resolved
    def self.of(path)
      text = path.to_s
      text.start_with?("/") ? File.realpath(text) : text
    rescue SystemCallError, ArgumentError
      text
    end
  end
end
