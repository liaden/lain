# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # What an interpreter's or shell's command line hands it: the script it names, the program text it takes
        # as a `-c` string or `-e` code, and whether an option moves or hides either.
        module Inline
          # @param argv [Array<String>] a stage, wrappers peeled
          # @return [String, nil] the command string a shell is handed with `-c`, or `bun exec` runs; nil for any other
          def self.command_string(argv)
            program = Programs.canonical(File.basename(argv.first.to_s))
            return argv[2..].join(" ") if program == BUN && argv[1] == BUN_EXEC && argv.size > 2

            shell_string(argv.drop(1)) if Programs::SHELLS.include?(program)
          end

          # @param argv [Array<String>] a stage, wrappers peeled
          # @return [Array<String>] the code an interpreter is handed inline (`ruby -e`, `python -c`, `node --eval`)
          def self.code(argv)
            program = Programs.canonical(File.basename(argv.first.to_s))
            letters, longs = Programs::INLINE_CODE.fetch(program, ["", []])
            letters = letters.delete("m")
            return [] if letters.empty? || !INTERPRETERS.include?(program)

            codes(argv.drop(1), letters, longs)
          end

          # @param args [Array<String>]
          # @param letters [String] the short options that take code
          # @param longs [Array<String>] the long ones
          # @return [Array<String>]
          def self.codes(args, letters, longs)
            args.each_with_index.filter_map do |word, at|
              long = longs.find { word.start_with?("#{_1}=") }
              if longs.include?(word) || word.match?(/\A-[a-z]*[#{letters}]\z/) then args[at + 1]
              elsif long then word.delete_prefix("#{long}=")
              else word[/\A-[a-z]*?[#{letters}](.+)\z/m, 1]
              end
            end
          end

          # A `-c` makes the first word after the shell's options its command string.
          #
          # @param args [Array<String>]
          # @param inline [Boolean] whether a `-c` has been seen
          # @return [String, nil]
          def self.shell_string(args, inline: false)
            word = args.first
            return if word.nil?
            return (args[1] if inline) if word == "--"
            return shell_string(args.drop(2), inline:) if SHELL_VALUED.include?(word)
            return shell_string(args.drop(1), inline: inline || word.match?(/\A-[a-z]*c/)) if word.start_with?("-", "+")

            word if inline
          end

          def self.information?(args) = args.intersect?(INFORMATION) && !args.include?("-")

          # @return [String, Array, :inline, :unplaceable, nil] a script path; a python module and its
          #   arguments; {UNPLACEABLE} when an option moves or hides it; or nil when nothing names the program
          def self.operand(program, args)
            word = args.first
            return if word.nil? || word == "-"
            return UNPLACEABLE if unplaceable?(program, word)

            word == "--" ? args[1] : after_options(program, word, args)
          end

          def self.after_options(program, word, args)
            if PYTHONS.include?(program) && word.match?(/\A-[a-z]*?m/) && !word.match?(/\A-[a-z]*?c/)
              module_operand(word, args)
            elsif inline?(program, word)
              :inline
            elsif valued(program).include?(word)
              operand(program, args.drop(2))
            elsif word.start_with?("-", "+")
              operand(program, args.drop(1))
            else
              word
            end
          end

          def self.module_operand(word, args)
            attached = word.sub(/\A-[a-z]*?m/, "")
            attached.empty? ? [args[1], args.drop(2)] : [attached, args.drop(1)]
          end

          def self.unplaceable?(program, word)
            (program == "ruby" && word.match?(RUBY_REDIRECTS)) || (program == BUN && word.match?(BUN_REDIRECTS)) ||
              (Programs::SHELLS.include?(program) && word.match?(/\A-[a-z]*s/) && !word.match?(/\A-[a-z]*c/))
          end

          def self.valued(program) = Programs::SHELLS.include?(program) ? SHELL_VALUED : VALUED.fetch(program, [])

          # Only an all-lowercase cluster counts: a false "inline" hides a script,
          # while a false "file" only classes one more path.
          def self.inline?(program, word)
            letters, longs = Programs::INLINE_CODE.fetch(program,
                                                         Programs::SHELLS.include?(program) ? ["c", []] : ["", []])
            return longs.include?(word.split("=").first) if word.start_with?("--")

            !letters.empty? && word.match?(/\A-[a-z]*[#{letters.delete("m")}]/)
          end

          private_class_method :codes, :shell_string, :after_options, :module_operand, :unplaceable?, :valued, :inline?
        end
      end
    end
  end
end
