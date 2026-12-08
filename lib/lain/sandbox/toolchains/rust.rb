# frozen_string_literal: true

require "pathname"
require "rbconfig"

module Lain
  module Sandbox
    class Toolchains
      # The 1 rustup toolchain that is active at the root, by rustup's own precedence: the env, then, from the root
      # up, its override or the toolchain file of each dir, then the default.
      class Rust
        # The files rustup reads for a project's toolchain, which outrank the default.
        TOOLCHAIN_FILES = %w[rust-toolchain.toml rust-toolchain].freeze

        # @param cwd [String] absolute
        # @return [Boolean] whether it or a directory above it holds one, which outranks rustup's default
        def self.toolchain_file?(cwd)
          Pathname(cwd).ascend.any? { |dir| TOOLCHAIN_FILES.any? { (dir + _1).file? } }
        end

        # @param host [Host]
        # @param root [String]
        # @param guard [Guard]
        def initialize(host:, root:, guard:)
          @toolchains = File.join(host.rustup, "toolchains")
          @named = host.value("RUSTUP_TOOLCHAIN")
          @root = root
          @settings = settings(File.join(host.rustup, "settings.toml"), guard)
        end

        # @return [String, nil] its dir; nil where the host has none active
        # @raise [Refused] when the project's toolchain file names one that is not installed
        def dir
          return installed(@named) if @named

          pinned || @settings["default_toolchain"]&.then { installed(_1) }
        end

        private

        def settings(path, guard)
          file = PinFile.new(path)
          return {} unless file.there?

          guard.unwritten(path)
          file.toml.tap { |table| check(path, table) }
        end

        def check(path, table)
          overrides = table.fetch("overrides", {})
          raise Refused, "#{path}: its overrides are no table" unless overrides.is_a?(Hash)
          raise Refused, "#{path}: an override is not a string" unless overrides.values.all?(String)

          default = table["default_toolchain"]
          raise Refused, "#{path}: its default_toolchain is not a string" unless default.nil? || default.is_a?(String)
        end

        def pinned = Pathname(@root).ascend.lazy.filter_map { overridden(_1.to_s) || filed(_1.to_s) }.first

        def overridden(dir) = @settings.fetch("overrides", {})[dir]&.then { installed(_1) }

        def filed(dir)
          path = TOOLCHAIN_FILES.reverse.map { File.join(dir, _1) }
                                .find { !File.directory?(_1) && PinFile.new(_1, within: dir).there? }
          path && channel(path, PinFile.new(path, within: dir))&.then { installed(_1) || refuse(path, _1) }
        end

        # A legacy rust-toolchain file is the bare name; anything else is TOML.
        def channel(path, file)
          text = file.text.strip
          return text if File.extname(path).empty? && text.match?(/\A[^\s=\[\]]+\z/)

          named(path, file.toml["toolchain"])
        end

        def named(path, table)
          return unless table.is_a?(Hash)
          raise Refused, "#{path} names a rust toolchain by path, which the sandbox never binds" if table["path"]

          name = table["channel"]
          name.nil? || name.is_a?(String) ? name : raise(Refused, "#{path}: its channel is not a string")
        end

        def refuse(path, name)
          raise Refused, "#{path} names the rust toolchain #{name}, which is not installed in #{@toolchains}; " \
                         "lain installs nothing, so install it yourself or change the file"
        end

        def installed(name)
          [name, "#{name}-#{triple}"].filter_map { Toolchains.child(@toolchains, _1) }.first
        end

        def triple = @settings["default_host_triple"] || "#{RbConfig::CONFIG["host_cpu"]}-unknown-linux-gnu"
      end
    end
  end
end
