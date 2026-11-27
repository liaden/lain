# frozen_string_literal: true

module Lain
  module Isolation
    # The one reader of a `.git` file that points at a git dir, matching what git accepts.
    # Git strips a trailing CR and LF and wants exactly `gitdir: ` before the path, so
    # `gitdir:P`, a tab or a leading BOM fail there and fail here. Git and this reader both
    # take the rest of the line as the path, so a second space is part of it.
    module GitPointer
      PREFIX = "gitdir: "

      # @param marker [String] path of a `.git` FILE
      # @return [String, nil] the pointed path as written, nil when the file is no pointer in git's grammar
      def self.read(marker)
        return unless File.file?(marker)

        line = File.binread(marker).sub(/[\r\n]+\z/n, "")
        return unless line.start_with?(PREFIX)

        path = line.delete_prefix(PREFIX).force_encoding(Encoding::UTF_8)
        path if path.valid_encoding? && !path.empty?
      end

      # @return [String, nil] read(marker) expanded against the marker's directory
      def self.target(marker) = read(marker)&.then { File.expand_path(_1, File.dirname(marker)) }
    end
  end
end
