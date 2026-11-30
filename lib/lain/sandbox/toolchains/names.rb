# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # What is private in an install whose root shows its bits to no one, where a name is all there is to go on. 2
      # kinds of file every install ships have a secret's name, so those are read: a bundle of certificates, and a
      # shared object.
      class Names
        # Stands for the install where its names are classified, so neither the home it is in nor what its own
        # dirs are called makes every name in it one that a rule anchored there reads.
        ANCHOR = "/install"
        CERTIFICATE = /\.(?:pem|crt)\z/
        KEY = "PRIVATE KEY"
        LARGEST = 1 << 20
        SHARED_OBJECT = /\.so(?:\.\d+)?\z/
        ELF = "\x7FELF".b.freeze

        # @param dir [String] the install, real
        def initialize(dir)
          @dir = Utf8.legible(dir)
          @sensitivity = ::Lain::Sensitivity.new(home: "/nonexistent", cwd: ANCHOR)
        end

        # @param path [String] in the install
        # @param stat [File::Stat] its own, with no link followed
        # @return [Boolean] true for a name Sensitivity cannot read
        def secret?(path, stat)
          return true unless Utf8.bytes?(path)

          private?(Utf8.legible(path), stat)
        end

        # @param path [String] in the install
        # @return [Boolean] whether its name is neither a secret's nor a certificate's
        def plain?(path)
          return false unless Utf8.bytes?(path)

          name = Utf8.legible(path)
          !named?(name) && !name.match?(CERTIFICATE)
        end

        private

        def private?(path, stat)
          return named?(path) if stat.directory?
          return key?(path) if path.match?(CERTIFICATE)

          stat.file? && named?(path) && !shared_object?(path)
        end

        def named?(path) = !@sensitivity.classify(File.join(ANCHOR, path.delete_prefix(@dir))).ordinary?

        def key?(path) = start(path, LARGEST + 1).then { _1.nil? || _1.bytesize > LARGEST || _1.include?(KEY) }

        def shared_object?(path) = path.match?(SHARED_OBJECT) && start(path, ELF.bytesize) == ELF

        # @return [String, nil] its first bytes; nil where it is a link, not a regular file or not readable
        def start(path, length)
          File.open(path, File::RDONLY | File::NONBLOCK | File::NOFOLLOW) do |file|
            file.read(length).to_s if file.stat.file?
          end
        rescue SystemCallError
          nil
        end
      end
    end
  end
end
