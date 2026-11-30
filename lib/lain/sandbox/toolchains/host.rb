# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # Where the host env puts each toolchain home.
      class Host
        MOVED = %w[CARGO_HOME RUSTUP_HOME UV_TOOL_DIR MISE_DATA_DIR XDG_DATA_HOME].freeze

        attr_reader :home

        # @param env [#to_h]
        # @param home [String]
        def initialize(env, home)
          @env = env.to_h
          @home = Toolchains.landed(home) || home
        end

        # A relative one is read against whatever directory each reader is in, so lain and the tool would differ.
        # @return [Host] itself
        # @raise [Refused]
        def checked
          name = MOVED.find { |moved| value(moved)&.then { !_1.start_with?(File::SEPARATOR) } }
          raise Refused, "#{name} is #{value(name)}, which is not an absolute path" if name

          self
        end

        # @return [String, nil] nil where the name is unset or empty
        def value(name) = @env[name].then { _1 unless _1.to_s.empty? }

        def cargo = value("CARGO_HOME") || File.join(home, ".cargo")

        def rustup = value("RUSTUP_HOME") || File.join(home, ".rustup")

        def installs = File.join(value("MISE_DATA_DIR") || File.join(data, "mise"), "installs")

        def uv_tools = value("UV_TOOL_DIR") || File.join(data, "uv", "tools")

        # @return [Array<String>]
        def path = value("PATH").to_s.split(File::PATH_SEPARATOR)

        # @return [String, nil] the program as PATH spells it
        def find(program) = Shell::Path.find(program, path: path.join(File::PATH_SEPARATOR))

        # @return [Hash{String => String}] the homes the host moved, which no default inside would find
        def moved
          %w[CARGO_HOME RUSTUP_HOME].to_h { |name| [name, value(name)&.then { Toolchains.landed(_1) }] }.compact
        end

        private

        def data = value("XDG_DATA_HOME") || File.join(home, ".local", "share")
      end
    end
  end
end
