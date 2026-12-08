# frozen_string_literal: true

module Lain
  module Sandbox
    class Packages
      # The files HEAD holds as plain files, read as blobs so no filter, textconv or include of the repository's
      # config runs. Two git spawns however many files: one listing, whose object ids are the blobs read, so HEAD is
      # resolved once, and one batch read. A link's blob is its target's name and a gitlink is no blob, so neither is
      # read; a file over {LARGEST} is not read either.
      module HeadLockfiles
        LARGEST = 4 * 1024 * 1024
        TIMEOUT = 10
        MODES = %w[100644 100755].freeze
        private_constant :MODES

        # @param checkout [#run] the repository to read
        # @param paths [Array<String>] pathspecs to list; the whole tree when none
        # @yieldparam entries [Array<Array(String, String, Integer)>] path, object id and size of each plain file
        # @yieldreturn [Array<Array(String, String, Integer)>] those to read, which bounds the batch
        # @return [Hash{String => String}] path => text, for what could be read; nothing when git fails or times out
        def self.read(checkout, paths: [], &select)
          listed = checkout.run("ls-tree", "-r", "-l", "-z", "HEAD", *("--" if paths.any?), *paths, timeout: TIMEOUT)
          files = Shell::Out.ok?(listed) ? yield(plain(listed.stdout)) : []
          return {} if files.empty?

          batch = checkout.run("cat-file", "--batch", input: "#{files.map { _1[1] }.join("\n")}\n", timeout: TIMEOUT)
          Shell::Out.ok?(batch) ? contents(batch.stdout.b, files) : {}
        rescue Shell::Out::Timeout, SystemCallError
          {}
        end

        def self.plain(listing)
          listing.split("\0").filter_map do |entry|
            info, path = entry.split("\t", 2)
            mode, _type, sha, size = info.split
            [path, sha, size.to_i] if MODES.include?(mode) && size.to_i <= LARGEST
          end
        end

        # A header that is not the blob listed ends the reading there, since what follows is no longer placed.
        def self.contents(output, files)
          position = 0
          files.each_with_object({}) do |(path, _sha, size), texts|
            header_end = position && output.index("\n", position)
            listed = header_end && output.byteslice(position...header_end).split.values_at(1, 2) == ["blob", size.to_s]
            texts[path] = output.byteslice(header_end + 1, size).force_encoding(Encoding::UTF_8).scrub if listed
            position = listed ? header_end + size + 2 : nil
          end
        end
        private_class_method :plain, :contents
      end
    end
  end
end
