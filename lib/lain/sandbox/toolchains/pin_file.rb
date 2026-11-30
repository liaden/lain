# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # A file of the project's that names a toolchain. A model can write one, so it is opened only where it is a
      # regular file of the project: a FIFO would hang the launch, and a refusal quotes what does not parse.
      class PinFile
        LARGEST = 1 << 20

        # @param path [String]
        # @param within [String] the dir it must land in; the root of the disk for a file of the human's own
        def initialize(path, within: File::SEPARATOR)
          @path = path
          @within = within
        end

        # @return [Boolean] a link to nothing is there
        def there? = File.symlink?(@path) || File.exist?(@path)

        # @return [Hash]
        # @raise [Refused]
        def toml
          Ext::Toml.parse(text)
        rescue Ext::Toml::Invalid => e
          raise Refused.new("#{@path} cannot be read: ", parsed: e.message)
        end

        # @return [String]
        # @raise [Refused]
        def text
          real = File.realpath(@path)
          raise Refused, "#{@path} lands outside #{@within}" unless Landing.under?(real, Toolchains.landed(@within))

          read = File.open(real, File::RDONLY | File::NONBLOCK | File::NOFOLLOW) { contents(_1) }
          read.valid_encoding? ? read : raise(Refused, "#{@path} cannot be read: it is not UTF-8")
        rescue SystemCallError => e
          raise Refused, "#{@path} cannot be read: #{Error.reason_of(e)}"
        end

        private

        def contents(file)
          raise Refused, "#{@path} is not a regular file" unless file.stat.file?

          read = +file.read(LARGEST + 1).to_s
          raise Refused, "#{@path} is larger than 1 MiB" if read.bytesize > LARGEST

          read.force_encoding(Encoding::UTF_8)
        end
      end
    end
  end
end
