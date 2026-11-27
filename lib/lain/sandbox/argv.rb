# frozen_string_literal: true

module Lain
  module Sandbox
    # The one bwrap argv builder: the base namespace, then each {Part}'s words folded in part order.
    module Argv
      BWRAP = "/usr/bin/bwrap"
      UNSHARE = %w[--unshare-user --unshare-net --unshare-pid --unshare-ipc --unshare-uts].freeze
      NESTED_USERNS_BLOCKED = %w[--disable-userns].freeze
      LIFETIME = %w[--die-with-parent --clearenv].freeze
      # The real root, /etc/passwd included, under an empty tmpfs at each place a user's files live, the home
      # included. Every tmpfs precedes every part's bind, or it would hide what a part binds under it.
      TMPFS_ROOTS = %w[/home /run /tmp /mnt /root].freeze
      ROOT = %w[--ro-bind / / --dev /dev --proc /proc].freeze

      # @param parts [Array<Part>] folded in order
      # @param call [#checkout] the call the sandbox runs
      # @param term [Array<String>] the command, run last
      # @param home [String] the user's home, hidden whole even where it lies outside {TMPFS_ROOTS}
      # @param nested_userns [Boolean] true only for the profile that runs lain's own suite, which starts bwrap
      #   inside bwrap; every model command keeps nested user namespaces blocked
      # @param bwrap [String]
      # @param fence [String] the lain-fence binary, run only when a part gives it a flag
      # @return [Array<String>]
      def self.for(parts, call, term:, home:, nested_userns: false, bwrap: BWRAP,
                   fence: ::Lain::Confine::Bwrap.fence_binary)
        [*parts.flat_map { _1.prefix(call) }, bwrap, *namespace(nested_userns), *filesystem(home),
         *parts.flat_map { _1.binds(call) }, *setenv(parts, call), "--",
         *fenced(fence, parts.flat_map { _1.fence_args(call) }), *term]
      end

      def self.namespace(nested_userns)
        [UNSHARE.first, *(NESTED_USERNS_BLOCKED unless nested_userns), *UNSHARE.drop(1), *LIFETIME]
      end

      def self.filesystem(home) = [*ROOT, *[*TMPFS_ROOTS, home].flat_map { ["--tmpfs", _1] }]

      def self.setenv(parts, call)
        parts.map { _1.env(call) }.reduce({}, :merge).flat_map { |name, value| ["--setenv", name, value] }
      end

      def self.fenced(fence, flags) = flags.empty? ? [] : [fence, *flags, "--"]

      private_class_method :namespace, :filesystem, :setenv, :fenced
    end
  end
end
