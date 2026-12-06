# frozen_string_literal: true

module Lain
  module Sandbox
    class RunLaterBinds
      # The config files inside a checkout that git could be made to read through a chain of includes. Each file's own
      # include lines are read whatever their condition says, because a call can write the file or the branch that
      # turns a condition on before the host's git next runs.
      class Includes
        DEPTH = 10

        # @param root [String] the checkout, absolute
        def initialize(root:)
          @root = root
        end

        # @param seeds [Array<String>] absolute paths a config names, whether or not they exist yet
        # @param seen [Array<String>] the files already reached, which the walk adds to
        # @param depth [Integer] how many includes deep the seeds are
        # @return [Array<String>] the seeds and every file they name in turn, inside the checkout; a cycle and a chain
        #   deeper than git itself follows end the walk
        def reach(seeds, seen = [], depth = 0)
          fresh = seeds.select { |path| Landing.under?(path, @root) && path != @root && file_or_absent?(path) } - seen
          seen += fresh
          depth >= DEPTH ? seen : fresh.inject(seen) { |all, file| reach(named_by(file), all, depth + 1) }
        end

        private

        # A directory or a fifo is no config git can read, and a directory bound whole would pin the checkout's source.
        def file_or_absent?(path) = File.file?(path) || !File.exist?(path)

        def named_by(file) = File.file?(file) ? Confine::Profiles.named_by(file) : []
      end
      private_constant :Includes
    end
  end
end
