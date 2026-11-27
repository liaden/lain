# frozen_string_literal: true

module Lain
  module Isolation
    GitIdentity = Data.define(:name, :email)

    # The author a landing commit is made under, read once from the git config of the project's own checkout. It is
    # the one read that honours the user's global config, and it asks `git config` for each key rather than letting
    # `git commit` guess a name and an address from the hostname.
    class GitIdentity
      class Missing < Error; end

      KEYS = %w[user.name user.email].freeze
      private_constant :KEYS

      # @param dir [String] a directory inside the repository to read
      # @param shell_out_factory [#call]
      # @return [GitIdentity]
      # @raise [Missing] naming the first key that is unset, blank, or holds a line break or NUL
      def self.read(dir, shell_out_factory: Shell::Out.public_method(:new))
        checkout = WalkedCheckout.of(dir, shell_out_factory:)
        new(*KEYS.map { |key| -value(checkout, key) })
      end

      # @return [#pins] reads nothing until the first call, then keeps the answer
      def self.lazy(dir, shell_out_factory: Shell::Out.public_method(:new))
        Lazy.new { read(dir, shell_out_factory:) }
      end

      def self.value(checkout, key)
        shell = checkout.run("config", "--get", key)
        found = Shell::Out.ok?(shell) ? shell.stdout.chomp : ""
        raise Missing, "git config #{key} is not set" if found.strip.empty?
        raise Missing, "git config #{key} holds a line break or NUL" if found.match?(/[\n\r\0]/)

        found
      end
      private_class_method :value

      # @return [Array<String>] `key=value` config for a `-c` pin
      def pins = KEYS.zip([name, email]).map { |key, value| "#{key}=#{value}" }

      # {GitIdentity#pins} that runs {GitIdentity.read} the first time it is asked.
      class Lazy
        def initialize(&read)
          @read = read
          @identity = nil
          @lock = Mutex.new
        end

        def pins = (@identity || @lock.synchronize { @identity ||= @read.call }).pins
      end
    end
  end
end
