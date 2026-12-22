# frozen_string_literal: true

module Lain
  module Approval
    class Judged
      # The project's config reads as an ordinary file, so a bash call that names it is held as a protected path
      # unless the call only reads. What cannot be shown to only read counts as a write, as the name alone did
      # when the classifier held every read of it too.
      class ConfigHold
        # The flags that make a reader do more than read what it is named: the SHORT letters and the LONG names the
        # real binary accepts. A short word is refused when ANY of its characters is one, and a long word when it is
        # a prefix of one of the names OR one of the names is a prefix of IT, because GNU `getopt_long` takes any
        # unambiguous prefix and `grep --exclude-from=` extends a listed `--exclude`. It over-refuses: a refusal
        # costs one hold.
        Flags = Data.define(:short, :long) do
          def initialize(short: [], long: [])
            super(short: short.map(&:-@).freeze, long: long.map(&:-@).freeze)
          end

          def admits?(arguments) = arguments.none? { |word| disqualifies?(word) }

          private

          def disqualifies?(word)
            return false if word == "--"
            return extends_or_abbreviates?(word.split("=", 2).first) if word.start_with?("--")
            return word.delete_prefix("-").chars.intersect?(short) if word.start_with?("-")

            false
          end

          def extends_or_abbreviates?(written)
            long.any? { |flag| flag.start_with?(written) || written.start_with?(flag) }
          end
        end

        # `sed -n` with scripts that only print lines, by number, range or pattern: nothing that writes, reads
        # another file, runs or substitutes.
        class Prints
          ADDRESS = %r{(?:\d+|\$|/[^/\\\n]*/)}
          SCRIPT = /\A#{ADDRESS}(?:,#{ADDRESS})?p(?:;#{ADDRESS}(?:,#{ADDRESS})?p)*\z/
          QUIET = %w[--quiet --silent].freeze
          LONG = [*QUIET, "--regexp-extended", "--separate", "--unbuffered"].freeze
          SHORT = /\A-[nErsu]+\z/
          EXPRESSION = "-e"
          EXPRESSION_LONG = /\A--expression=/

          def admits?(arguments)
            scripts, options, operands = parts(arguments.dup)
            scripts = operands.first(1) if scripts.empty?
            !options.nil? && quiet?(options) && scripts.any? && scripts.all? { _1.to_s.match?(SCRIPT) }
          end

          private

          # @return [Array(Array<String>, Array<String>, Array<String>)] scripts, options and operands; nil options
          #   for a word no table here reads
          def parts(words)
            scripts = []
            options = []
            operands = []
            until words.empty?
              word = words.shift
              if word == EXPRESSION then scripts << words.shift
              elsif word.match?(EXPRESSION_LONG) then scripts << word.delete_prefix("--expression=")
              elsif LONG.include?(word) || word.match?(SHORT) then options << word
              elsif word.start_with?("-") then return [scripts, nil, operands]
              else operands << word
              end
            end
            [scripts, options, operands]
          end

          def quiet?(switches) = switches.any? { QUIET.include?(_1) || (_1.match?(SHORT) && _1.include?("n")) }
        end

        # Each reads only what it is named and writes nothing, with the flags that keep it so.
        READERS = {
          "cat" => Flags.new,
          "head" => Flags.new,
          "tail" => Flags.new(short: %w[f F], long: %w[--follow --retry]),
          "wc" => Flags.new(long: %w[--files0-from]),
          "nl" => Flags.new,
          "grep" => Flags.new(short: %w[r R f d],
                              long: %w[--recursive --dereference-recursive --directories
                                       --include --exclude --exclude-dir --exclude-from --file]),
          "sort" => Flags.new(short: %w[o T],
                              long: %w[--output --compress-program --files0-from
                                       --random-source --temporary-directory]),
          "cut" => Flags.new,
          "tr" => Flags.new,
          "rev" => Flags.new,
          "sed" => Prints.new
        }.freeze
        VERDICT = ::Lain::Sensitivity::Verdict::TABLE.fetch(:gated).fetch(:protected)
        NONE = ::Lain::Sensitivity::Verdict::TABLE.fetch(:ordinary).fetch(:none)

        # @param policy [Sensitivity::Policy] whose root and file facts say where the config is
        # @param effect [Effect::ToolCall] only a bash call is held
        # @param cwd [String] absolute, where the call starts
        # @param within [String] absolute, the checkout the call runs in
        # @param parsed [Shell::Parse::Result, nil] the parse the stack carried for the command, so none is repeated
        def initialize(policy:, effect:, cwd:, within:, parsed: nil)
          @policy = policy
          @effect = effect
          @cwd = cwd
          @within = within
          @parsed = parsed
        end

        # @param path [String] absolute, a path the call names
        # @return [Sensitivity::Verdict] protected for the config a call may write, else ordinary
        def verdict(path) = holds?(path) ? VERDICT : NONE

        private

        def holds?(path)
          @effect.name == "bash" && !@policy.root.nil? && config?(path) && !reads_only?
        end

        def config?(path)
          configs = [@policy.root, @within].uniq.flat_map { ::Lain::Sensitivity::Roots.spellings(_1, @policy.file_facts) }
                                           .map { File.join(_1, ::Lain::ProjectDir.join("config.rb")) }
          [path, *landings(path)].any? { configs.include?(_1) }
        end

        def landings(path)
          ::Lain::Landing.of(path, cwd: File::SEPARATOR, facts: @policy.file_facts)
        rescue ::Lain::Landing::Dangling, SystemCallError, ArgumentError, EncodingError
          []
        end

        def reads_only?
          return @reads_only if defined?(@reads_only)

          command = ::Lain::Shell::Named.field_of(@effect.input, ::Lain::Shell::Named::COMMAND)
          @reads_only = command.is_a?(String) && reads_only_command?(command)
        end

        def reads_only_command?(command)
          term, = ::Lain::Shell::Reading.from(@parsed || ::Lain::Shell::Parse.new.call(command), @cwd)
          !term.nil? && term.stages.all? { reader?(_1.argv) }
        end

        def reader?(argv)
          program, *arguments = argv
          READERS.key?(program) && READERS.fetch(program).admits?(arguments)
        end
      end
    end
  end
end
