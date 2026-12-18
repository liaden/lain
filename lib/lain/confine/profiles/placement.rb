# frozen_string_literal: true

module Lain
  module Confine
    class Profiles
      # Where a program lives, which decides whether a profile may run it: a user program that shadows another of
      # its name is how an old plant shows. A program in a mise install is the toolchain, which is put ahead of
      # /usr/bin and mise's shims on purpose, and so is rustup's own proxy, a link of a name it proxies that lands
      # on `~/.cargo/bin/rustup`, while this lineage left that rustup alone.
      module Placement
        RUSTUP_PROXY_NAMES = (Approval::ComposedTerm::PIN_CHECKED +
                                 %w[rustdoc rustfmt cargo-fmt cargo-clippy clippy-driver cargo-miri rust-analyzer
                                    rust-gdb rust-gdbgui rust-lldb rls]).freeze
        CARGO_BIN_RUSTUP = ".cargo/bin/rustup"

        # @param stage [Shell::Executable]
        # @param home [String] absolute; where the mise installs and rustup are
        # @param fresh_gates [Boolean] whether a program changed this lineage is refused
        # @return [Boolean]
        def self.placed?(stage, home:, fresh_gates: true)
          Profile::GRANTED_CLASSES.include?(stage.klass) && !stage.realpath.nil? && !(fresh_gates && stage.fresh) &&
            !(stage.klass == :user && stage.shadowed.any? && !toolchain?(stage, home))
        end

        def self.toolchain?(stage, home)
          !Profile.install_bin(stage.realpath, home:).nil? || rustup_proxy?(stage, home)
        end

        def self.rustup_proxy?(stage, home)
          rustup = File.join(Landing.real(home), CARGO_BIN_RUSTUP)
          !stage.fresh && RUSTUP_PROXY_NAMES.include?(stage.name) && stage.realpath == rustup &&
            Landing.real(File.dirname(stage.resolved)) == File.dirname(rustup)
        end
        private_class_method :toolchain?, :rustup_proxy?
      end
    end
  end
end
