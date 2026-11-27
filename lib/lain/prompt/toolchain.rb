# frozen_string_literal: true

module Lain
  module Prompt
    # What a project's own files say about its toolchain, handed to a role child
    # in its system prompt so it never spends a turn probing for ruby, cargo or
    # the test runner. It reads files and runs nothing, so two renders over the
    # same files are the same bytes.
    #
    # `withheld` answers for a path the sensitivity policy keeps from the model:
    # the card must not say what a file the model may not read would have said.
    class Toolchain
      ROOT_FILES = %w[.ruby-version .tool-versions mise.toml rust-toolchain rust-toolchain.toml Cargo.toml Gemfile
                      package.json].freeze
      private_constant :ROOT_FILES

      HEADING = "Toolchain, read from the project's files (no need to probe for it):"
      private_constant :HEADING

      def initialize(root:, layout: -> { TestLayout::None }, withheld: ->(_path) { false })
        @root = root
        @layout = layout
        @withheld = withheld
      end

      def to_s
        files = ROOT_FILES.to_h { |name| [name, read(name)] }
        lines = facts(files)
        (lines.empty? ? "" : ["#{HEADING}\n", *lines].join("\n")).freeze
      end

      # Nothing known: a role renders the role text unchanged, as before the card existed.
      NONE = Class.new { def to_s = "" }.new.freeze

      private

      def facts(files)
        [*versions(files), *manifests(files), *tests]
      end

      def versions(files)
        [ruby_version(files), *tool_versions(files), *mise_tools(files), rust_toolchain(files)].compact
      end

      def ruby_version(files)
        text = files[".ruby-version"]&.strip
        "- ruby #{text} (.ruby-version)" if text && !text.empty?
      end

      def tool_versions(files)
        files[".tool-versions"].to_s.lines.filter_map do |line|
          name, version = line.split
          "- #{name} #{version} (.tool-versions)" if name && version && !name.start_with?("#")
        end
      end

      # Only the tools table: the rest of a mise file is environment and settings.
      def mise_tools(files)
        in_tools = false
        files["mise.toml"].to_s.lines.filter_map do |line|
          header = line.chomp.sub(/\s*#.*\z/, "").strip
          in_tools = header == "[tools]" if header.start_with?("[")
          match = !header.start_with?("[") && in_tools && line.match(/\A\s*([\w-]+)\s*=\s*"([^"]+)"/)
          "- #{match[1]} #{match[2]} (mise.toml)" if match
        end
      end

      def rust_toolchain(files)
        %w[rust-toolchain.toml rust-toolchain].each do |name|
          text = files[name].to_s
          channel = text[/^\s*channel\s*=\s*"([^"]+)"/, 1] || text[/\A\s*([\w.-]+)\s*\z/, 1]
          return "- rust #{channel} (#{name})" if channel
        end
        nil
      end

      def manifests(files)
        { "Cargo.toml" => "cargo", "Gemfile" => "bundler", "package.json" => "npm" }.filter_map do |file, tool|
          "- #{tool} (#{file})" if files[file]
        end
      end

      def tests
        layout = @layout.call
        return [] unless layout.in_force?

        timeout = layout.timeout ? ", timeout #{layout.timeout}" : ""
        ["- tests: preset #{layout.preset.name}#{timeout}"]
      end

      def read(name)
        path = File.join(@root, name)
        File.read(path, encoding: "UTF-8").scrub if File.file?(path) && !@withheld.call(path)
      end
    end
  end
end
