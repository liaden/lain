# frozen_string_literal: true

require "shellwords"

module Lain
  module Shell
    class Executable
      # What a test runner reads from its config files and puts before the command line: `.rspec` and
      # `.rspec-local` for rspec, `addopts` and the collection settings for pytest. They can name code the run loads
      # as surely as the command does, so a caller reads their words with the options it reads the command's by.
      #
      # The files are parsed, never searched, so a quoted, dotted or inline key reads as the plain one. As a
      # backstop, a pytest file that names a setting more often than the parse accounted for is not read at all.
      class RunnerConfig
        PYTEST_INI = %w[pytest.ini .pytest.ini tox.ini setup.cfg].freeze
        PYTEST_TOML = %w[pytest.toml .pytest.toml pyproject.toml].freeze
        RSPEC_FILES = %w[.rspec .rspec-local].freeze
        ADDOPTS = "addopts"
        PYTHON_FILES = "python_files"
        NORECURSEDIRS = "norecursedirs"

        # What names a setting this reads, or an option that loads code.
        MENTION = /addopts|python_files|norecursedirs|testpaths|doctest|(?<![\w-])-p/
        INI_HEADER = /\A\[([^\[\]]+)\]\s*(?:[#;].*)?\z/
        TOML_COMMENT = /((?m:""".*?(?<!\\)""")|(?m:'''.*?''')|"(?:\\.|[^"\\])*"|'[^']*')|#.*/

        # @!attribute [r] words
        #   @return [Array<String>] the options the config puts before the command line
        # @!attribute [r] python_files
        #   @return [Boolean] whether it sets which files pytest collects
        # @!attribute [r] norecursedirs
        #   @return [Boolean] whether it sets which directories pytest passes over
        Settings = Data.define(:words, :python_files, :norecursedirs)

        # @param stat [Stat]
        def initialize(stat:)
          @stat = stat
        end

        # @param directories [Array<String>] where pytest looks for a config
        # @return [Settings, nil] nil when a file cannot be read, parsed or accounted for
        def pytest(directories)
          paths = directories.flat_map { |directory| [*PYTEST_INI, *PYTEST_TOML].map { File.join(directory, _1) } }
          found = paths.select { exist?(_1) }.map { read(_1) }
          return if found.any?(&:nil?)

          combined(found)
        rescue SystemCallError, ArgumentError, ::Lain::Ext::Toml::Invalid
          nil
        end

        # @param directory [String] the cwd
        # @return [Settings, nil] its option files' words; nil when one cannot be read or split
        def rspec(directory)
          paths = RSPEC_FILES.map { File.join(directory, _1) }.select { exist?(_1) }
          Settings.new(words: paths.flat_map { Shellwords.split(uncommented_lines(text(_1))) }, python_files: false,
                       norecursedirs: false)
        rescue SystemCallError, ArgumentError
          nil
        end

        private

        # @return [Array<Array(String, Object)>, nil] every setting the file names, in any table or section, as
        #   name and value pairs; nil when a name was missed
        def read(path)
          body = text(path)
          pairs, strings, shown = PYTEST_TOML.include?(File.basename(path)) ? toml(path, body) : ini(body)
          return unless pairs && shown.scan(MENTION).size <= strings.sum { _1.scan(MENTION).size }

          pairs
        end

        # A setting in any table or section counts, so a decoy beside pytest's own hides none of its words.
        def combined(found)
          pairs = found.flatten(1)
          words = pairs.select { _1.first == ADDOPTS }.flat_map { split(_1.last) }
          Settings.new(words:, python_files: sets?(pairs, words, PYTHON_FILES),
                       norecursedirs: sets?(pairs, words, NORECURSEDIRS))
        end

        def sets?(pairs, words, name) = pairs.any? { _1.first == name } || words.any? { _1.include?(name) }

        # An addopts is one string, or a toml array of words.
        def split(value)
          return [] if value.nil?

          value.is_a?(Array) ? value.map(&:to_s) : Shellwords.split(value.to_s)
        end

        # @return [Array(Array, Array<String>, String)] the settings of the pytest tables, every key and string
        #   read, and the text outside comments
        def toml(path, body)
          tree = ::Lain::Ext::Toml.parse(body)
          tables = if File.basename(path) == "pyproject.toml"
                     pytest = tree.dig("tool", "pytest")
                     [pytest, (pytest.is_a?(Hash) ? pytest["ini_options"] : nil)]
                   else
                     [tree["pytest"]]
                   end
          [tables.grep(Hash).flat_map(&:to_a), strings(tree), body.gsub(TOML_COMMENT) { ::Regexp.last_match(1) }]
        end

        def strings(node)
          case node
          when Hash then node.flat_map { |key, value| [key.to_s, *strings(value)] }
          when Array then node.flat_map { strings(_1) }
          when String then [node]
          else []
          end
        end

        # As iniconfig reads one: `=` or `:` after the name, an indented line continuing the value, `#` and `;`
        # lines as comments. Every section is read and none is chosen between: the words of all of them are taken.
        #
        # @return [Array(Array, Array<String>, String)] nil pairs when a line is no header, pair or continuation
        def ini(body)
          lines = body.lines.reject { _1.strip.empty? || _1.strip.start_with?("#", ";") }
          entries = lines.slice_when { |_, line| !line.match?(/\A\s/) }.map { entry(_1) }
          return [nil, [], ""] unless placed?(entries)

          [entries.grep(Array), entries.flat_map { Array(_1) }, lines.map { without_header_comment(_1) }.join]
        end

        # Nothing at all, or a header first and then only what the reader could place.
        def placed?(entries) = (entries.empty? || entries.first.is_a?(String)) && entries.none?(&:nil?)

        def without_header_comment(line) = line.strip[INI_HEADER, 1] || line

        # @return [Array<String>, String, nil] a pair, a section's name, or nil for a line the reader cannot place
        def entry(group)
          head = group.first.strip
          return group.one? ? head[INI_HEADER, 1] : nil if head.start_with?("[")

          name, value = pair(head)
          [name, [value, *group.drop(1).map(&:strip)].join("\n").strip] if name
        end

        def pair(line)
          name, value = line.split("=", 2)
          name, value = line.split(":", 2) if value.nil? || name.include?(":")
          [name.strip, value.strip] if value
        end

        def uncommented_lines(text) = text.lines.reject { _1.strip.start_with?("#") }.join

        def text(path) = File.binread(path).force_encoding(Encoding::UTF_8).scrub

        def exist?(path)
          @stat.lstat(path)
          true
        rescue SystemCallError
          false
        end
      end
    end
  end
end
