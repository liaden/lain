# frozen_string_literal: true

module Lain
  module Sandbox
    class Toolchains
      # The installs mise keeps of what the project's own files pin. A file above the root pins for the human's
      # other work too, so it is not read.
      class Mise
        # mise's own aliases.
        ALIASES = { "nodejs" => "node", "golang" => "go" }.freeze
        # The config files mise reads at the root, which pin what it runs there.
        CONFIGS = %w[mise.toml .mise.toml mise.local.toml .mise.local.toml .mise/config.toml .config/mise.toml
                     .config/mise/config.toml mise/config.toml].freeze
        TOOL_VERSIONS = ".tool-versions"
        FILES = [*CONFIGS, TOOL_VERSIONS].freeze

        # @param host [Host]
        # @param root [String]
        def initialize(host:, root:)
          @installs = host.installs
          @root = root
        end

        # @return [Array<String>] the dir of each pinned install
        # @raise [Refused] when a pin has none installed
        def dirs = pins.flat_map { installed(_1) }.uniq

        private

        def pins
          FILES.map { File.join(@root, _1) }.flat_map do |path|
            file = PinFile.new(path, within: @root)
            file.there? ? listed(path, file).map { |tool, spec| Pin.new(path, tool, spec) } : []
          end
        end

        def listed(path, file) = File.extname(path) == ".toml" ? tools(path, file) : lines(file)

        def tools(path, file)
          tools = file.toml.fetch("tools", {})
          tools.is_a?(Hash) ? tools : raise(Refused, "#{path} cannot be read: its tools are no table")
        end

        def lines(file)
          file.text.lines.map { _1.sub(/#.*/, "").split }.reject(&:empty?).map { |tool, *versions| [tool, versions] }
        end

        def installed(pin)
          versions = pin.versions
          dirs = versions.filter_map { dir(pin.tool, _1) }
          return dirs if versions.empty? || dirs.any?

          raise Refused, "#{pin.path} pins #{pin.tool} #{versions.join(" ")} for mise, which is not installed in " \
                         "#{@installs}; lain installs nothing, so install it yourself or change the pin"
        end

        # A backend's tool is kept under its name with each separator a dash, `aqua-errata-ai-vale`.
        def dir(tool, version)
          kept = Toolchains.child(@installs, ALIASES.fetch(tool, tool).gsub(%r{[:/@]+}, "-"))
          kept && Toolchains.child(kept, version)
        end
      end
    end
  end
end
