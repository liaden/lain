# frozen_string_literal: true

module Lain
  module Sandbox
    # The closed list of commands that change something outside the workspace, so they ask even inside it:
    # `git push`, `cargo publish`, `gem push`, `npm publish` and the `gh` writes. A stage is matched on its argv
    # head after the wrappers {Shell::Executable::Resolver::Peel} reads (`env`, `nice`, `time`, `timeout`, `command`,
    # `builtin`, `exec`, `bundle exec`, `direnv exec`) and any options before the verb of `git` or `gh`.
    #
    # It misses the same commands inside `bash -c`, a script, `rake release`, and `curl -X PUT` to a granted host.
    # It also misses every wrapper Peel cannot read: `sudo`, `xargs`, `env -S`, `env -C`/`--chdir`,
    # and an option before the verb of `cargo` or `npm`, such as `cargo +nightly` or `npm --registry x`.
    # That is the price of a list a reader can check by eye; the sandbox's own limits are what hold those.
    module Danger
      # What a command with no listed stage answers, so a caller never guards on nil.
      NONE = Data.define(:name) do
        def named? = false
      end.new(name: nil)

      Named = Data.define(:name) do
        def named? = true
      end

      PUBLISHERS = { "cargo" => "publish", "gem" => "push", "npm" => "publish" }.freeze
      GIT_OPERAND_OPTIONS = %w[-C -c --git-dir --work-tree --namespace --config-env].freeze

      # @param stages [Array<#argv>] a command's exec'd stages, as {Shell::Stages} reads them
      # @return [Named, NONE] the first stage on the list
      def self.of(stages)
        stages.each do |stage|
          name = layered_name(stage.argv)
          return Named.new(name:) if name
        end
        NONE
      end

      def self.name_of(argv)
        head, *rest = argv
        case File.basename(head.to_s)
        when "git" then "git push" if without_options(rest, GIT_OPERAND_OPTIONS).first == "push"
        when "gh" then gh_name(rest)
        else publisher_name(File.basename(head.to_s), rest.first)
        end
      end

      def self.publisher_name(program, subcommand)
        "#{program} #{subcommand}" if PUBLISHERS[program] && PUBLISHERS[program] == subcommand
      end

      def self.gh_name(rest)
        return unless Forge::Gh::Verbs.write?(rest)

        # A bare `gh` is a write by Verbs.write?([]), so it is named as plain "gh".
        words = without_options(rest, Forge::Gh::Verbs::REPO_FLAGS)
        words.first == "api" ? "gh api" : ["gh", *words.first(2)].join(" ")
      end

      # Each layer is tried before it is peeled, because Peel reads `npm` as a runner and leaves it unreadable.
      # A wrapper Peel cannot read leaves no words, so it names nothing.
      def self.layered_name(argv)
        name_of(argv) || ((peel = Shell::Executable::Resolver::Peel.of(argv, {})) && layered_name(peel.command))
      end

      # @return [Array<String>] the words after leading options, each operand option taking its next word
      def self.without_options(words, operand_options)
        rest = words
        rest = rest.drop(operand_options.include?(rest.first) ? 2 : 1) while rest.first&.start_with?("-")
        rest
      end

      private_class_method :name_of, :publisher_name, :gh_name, :layered_name, :without_options
    end
  end
end
