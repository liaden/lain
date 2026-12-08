# frozen_string_literal: true

module Lain
  module Sandbox
    # The one bwrap argv builder: the base namespace, then each `Part`'s words folded in part order.
    module Argv
      BWRAP = "/usr/bin/bwrap"
      # bwrap's own process is the sandbox's first, and /proc/1/environ shows what it was started with however
      # `--clearenv` empties the command's. After a part's prefix, which may need the environment to run.
      EMPTY_ENV = %w[/usr/bin/env -i].freeze
      UNSHARE = %w[--unshare-user --unshare-net --unshare-pid --unshare-ipc --unshare-uts].freeze
      NESTED_USERNS_BLOCKED = %w[--disable-userns].freeze
      LIFETIME = %w[--die-with-parent --clearenv].freeze
      # The real root, /etc/passwd included, under an empty tmpfs at each place a user's files live, the home
      # included. Every tmpfs precedes every part's bind, or it would hide what a part binds under it.
      TMP = "/tmp"
      TMPFS_ROOTS = ["/home", "/run", TMP, "/mnt", "/root"].freeze
      DEV = "/dev"
      ROOT = ["--ro-bind", "/", "/", "--dev", DEV, "--proc", "/proc"].freeze
      # What a command writes without leaving the sandbox: the null device `--dev` makes, and the scratch tmpfs.
      WRITABLE = [File.join(DEV, "null"), TMP].freeze

      # @param parts [Array<Part>] folded in order
      # @param call [#checkout] the call the sandbox runs
      # @param term [Array<String>] the command, run last
      # @param home [String] the user's home, hidden whole even where it lies outside {TMPFS_ROOTS}
      # @param masks [Array<String>] each other directory that starts empty, as {Unit#masks} answers
      # @param nested_userns [Boolean] true only for the profile that runs lain's own suite, which starts bwrap
      #   inside bwrap; every model command keeps nested user namespaces blocked
      # @param bwrap [String]
      # @param fence [String] the lain-fence binary, run only when a part gives it a flag
      # @param chdir [String, nil] where the command starts; bwrap fails when the sandbox does not show it
      # @return [Array<String>]
      def self.for(parts, call, term:, home:, masks: [], chdir: nil, nested_userns: false, bwrap: BWRAP,
                   fence: ::Lain::Confine::Bwrap.fence_binary)
        [*parts.flat_map { _1.prefix(call) }, *EMPTY_ENV, bwrap, *namespace(nested_userns), *filesystem(home, masks),
         *parts.flat_map { _1.binds(call) }, *(["--chdir", chdir] if chdir), *setenv(parts, call), "--",
         *fenced(fence, parts.flat_map { _1.fence_args(call) }), *term]
      end

      def self.namespace(nested_userns)
        [UNSHARE.first, *(NESTED_USERNS_BLOCKED unless nested_userns), *UNSHARE.drop(1), *LIFETIME]
      end

      # @param home [String]
      # @return [Array<String>] every directory that starts empty: a home reached through a link is emptied where
      #   it lands, or its files would read there
      def self.roots(home)
        landing = ::Lain::Confine::Profile.landing(home)
        [*TMPFS_ROOTS, *(home if in_root?(home)), landing].uniq
      end

      # bwrap refuses to mount over a link. Inside a tmpfs root the link itself is gone, so the name is free.
      def self.in_root?(path) = TMPFS_ROOTS.any? { ::Lain::Landing.under?(path, _1) }

      def self.filesystem(home, masks) = [*ROOT, *[*roots(home), *masks].uniq.flat_map { ["--tmpfs", _1] }]

      def self.setenv(parts, call)
        parts.map { _1.env(call) }.reduce({}, :merge).flat_map { |name, value| ["--setenv", name, value] }
      end

      def self.fenced(fence, flags) = flags.empty? ? [] : [fence, *flags, "--"]

      private_class_method :namespace, :in_root?, :filesystem, :setenv, :fenced
    end
  end
end
