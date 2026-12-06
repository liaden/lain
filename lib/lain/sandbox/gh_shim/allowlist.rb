# frozen_string_literal: true

module Lain
  module Sandbox
    class GhShim
      # What a model's gh may be: a closed list of command and subcommand pairs, reads and writes each, and nothing
      # else. A verb gh adds later, an alias, an extension and `api` are none of them on it, so each is refused
      # whole, where a list of what to refuse would let the next one through.
      module Allowlist
        Verdict = Data.define(:kind, :reason)

        READS = {
          "pr" => %w[view list diff checks], "issue" => %w[view list status], "repo" => %w[view],
          "run" => %w[view list], "release" => %w[view list], "label" => %w[list]
        }.freeze
        WRITES = {
          "pr" => %w[create merge comment close reopen edit review ready],
          "issue" => %w[create comment close reopen edit], "run" => %w[rerun cancel]
        }.freeze
        FILE = "reads a file of the host"
        FILTER = "runs a filter over gh's output that can print gh's whole environment"
        TEMPLATE = "formats gh's output through a template, which can print gh's whole environment"
        BARRED = {
          "--hostname" => "names another host", "--body-file" => FILE, "-F" => FILE, "--input" => FILE,
          "--recover" => "reads a recovery file of the host", "--template" => TEMPLATE, "-T" => TEMPLATE,
          "-t" => TEMPLATE, "--jq" => FILTER, "-q" => FILTER, "--watch" => "holds the call open until it is killed",
          "--web" => "opens a window on the host", "-w" => "opens a window on the host",
          "--editor" => "opens an editor on the host", "-e" => "opens an editor on the host"
        }.freeze
        # `-t` is the title here, and the template everywhere else.
        TITLED = [%w[pr create], %w[pr edit], %w[issue create], %w[issue edit]].freeze
        GROUPED = /\A-[A-Za-z]{2,}\z/
        VALUED_SHORT = %w[b H B l a r m L s A S p R F T t q].freeze
        REPO_FLAGS = %w[-R --repo].freeze
        REPO_ATTACHED = /\A(?:--repo=|-R=?)(?=.)/
        REPO = %r{\A(?!\.{1,2}/)[\w.-]+/(?!\.{1,2}\z)[\w.-]+\z}
        WORD = /\A[a-z][a-z-]*\z/
        VALUED = %w[--body -b --title --head -H --base -B --label -l --assignee -a --reviewer -r --milestone -m --json
                    --limit -L --state -s --author -A --search -S --project -p --branch --subject
                    --match-head-commit --event --repo -R].freeze
        FILL = %w[--fill -f --fill-first --fill-verbose].freeze
        DELETES = /\A--delete-branch\z|\A-[A-Za-z]*d[A-Za-z]*\z/
        NUMBERED = { "pr" => %w[merge comment close reopen edit review ready], "issue" => %w[comment close reopen edit],
                     "run" => %w[rerun cancel] }.freeze
        NUMBER = /\A\d+\z/

        UNLISTED = "gh %<words>s is not on the list of what a sandboxed gh may run"
        NO_VERB = "gh %<words>s names no command and subcommand first, and a sandboxed gh takes only those it lists"
        BAD_FLAG = "gh %<words>s uses %<flag>s, which a sandboxed gh may not: it %<why>s"
        BAD_REPO = "gh %<words>s names the repository %<repo>s, and a sandboxed gh takes only owner/repo"
        BAD_HOSTED = "gh %<words>s has the argument %<named>s: a sandboxed gh's repo view takes owner/repo, or " \
                     "host/owner/repo on %<host>s only, and 2 slashes or more is read as host/owner/repo"
        GIT_FILL = "gh %<words>s asks gh to read the checkout's commits for a title and body, which a sandboxed gh " \
                   "cannot: give --title and --body"
        GIT_DELETE = "gh %<words>s deletes or switches a local branch, which runs git in the checkout, and a " \
                     "sandboxed gh runs none"
        NO_NUMBER = "gh %<words>s names no number right after the verb: name the number of the pull request, issue " \
                    "or run, since gh would otherwise act on the branch the checkout is on"

        # @param words [Array<String>] the words after "gh"
        # @param host [String] the one host gh is pinned to
        # @return [Verdict] `:read`, `:write`, or `:refused` with the reason
        def self.verdict(words, host: "github.com")
          shown = words.join(" ")
          rest = verbs(words)
          flagged = flags(words, rest.first(2)).first
          return refused(flagged.first, words: shown, **flagged.last) if flagged
          return refused(NO_VERB, words: shown) if rest.empty?

          kind = listed(*rest.first(2))
          return refused(UNLISTED, words: shown) unless kind
          return refused(NO_NUMBER, words: shown) if kind == :write && unnumbered?(rest)

          unsafe(words, rest, host, shown) || Verdict.new(kind:, reason: nil)
        end

        def self.unsafe(words, rest, host, shown)
          why = runs_git(words, rest)
          return refused(why, words: shown) if why

          named = repo_argument(rest, host)
          refused(BAD_HOSTED, words: shown, named:, host:) if named
        end

        def self.repo_argument(rest, host)
          return unless rest.first(2) == %w[repo view]

          held = %r{\A(?:#{Regexp.escape(host)}/)?[\w.-]+/[\w.-]+\z}
          arguments = rest.drop(2)
          positional_at(arguments).map { arguments[_1] }.find { !held.match?(_1) }
        end

        # @param words [Array<String>]
        # @return [Array<Integer>] where each positional argument stands: not a flag, and not a flag's value
        def self.positional_at(words)
          value = after_dashes = false
          words.each_index.select do |at|
            word = words[at]
            held = value
            value = !held && !after_dashes && VALUED.include?(word)
            was = after_dashes
            after_dashes ||= word == "--"
            !held && word != "--" && (was || !word.start_with?("-"))
          end
        end

        # @param words [Array<String>] the words after "gh"
        # @param flags [Array<String>] flags that take a value, in any of their spellings
        # @return [Array(Array<String>, Array<String>)] the values those flags were given, and the words without them
        def self.take_valued(words, flags)
          values = []
          rest = []
          held = false
          words.each do |word|
            if held
              values << word
              held = false
            elsif flags.include?(word) then held = true
            elsif (joined = attached_value(word, flags)) then values << joined
            else rest << word
            end
          end
          [values, rest]
        end

        def self.attached_value(word, flags)
          flag = flags.find do |name|
            word.start_with?("#{name}=") || (!name.start_with?("--") && word.length > 2 && word.start_with?(name))
          end
          word.delete_prefix(flag).delete_prefix("=") if flag
        end

        # @param words [Array<String>]
        # @param rest [Array<String>] the words with the repo flags set aside
        # @return [String, nil] why this command runs git in the checkout, which a sandboxed gh never does
        def self.runs_git(words, rest)
          command, sub = rest.first(2)
          return GIT_FILL if [command, sub] == %w[pr create] && words.intersect?(FILL)

          GIT_DELETE if command == "pr" && %w[merge close].include?(sub) && words.any? { DELETES.match?(_1) }
        end

        def self.unnumbered?(rest) = NUMBERED.fetch(rest[0], []).include?(rest[1]) && !NUMBER.match?(rest[2].to_s)

        def self.refused(text, **fields) = Verdict.new(kind: :refused, reason: format(text, **fields))

        def self.listed(command, sub)
          return :read if READS.fetch(command, []).include?(sub)

          :write if WRITES.fetch(command, []).include?(sub)
        end

        def self.flags(words, pair)
          words.each_with_index.filter_map do |word, at|
            if (flag = barred_flag(word, pair)) then [BAD_FLAG, { flag:, why: BARRED.fetch(flag) }]
            elsif (repo = repo_named(word, words[at + 1])) && !REPO.match?(repo) then [BAD_REPO, { repo: }]
            end
          end
        end

        def self.barred_flag(word, pair)
          active = BARRED.keys.reject { _1 == "-t" && TITLED.include?(pair) }
          active.find { |flag| word == flag || word.start_with?("#{flag}=") || attached?(flag, word) } ||
            grouped_flag(word, active)
        end

        # `-cF` is `-c` and `-F`, so a barred letter in a group bars it, up to the first letter that takes a value:
        # what follows that letter is its value, as in `-Hfeature`. A repo flag joined to its value is a repo.
        def self.grouped_flag(word, active)
          return unless word.match?(GROUPED) && !word.start_with?("-R")

          flags = word.delete_prefix("-").chars.slice_after { VALUED_SHORT.include?(_1) }.first.map { "-#{_1}" }
          flags.find { active.include?(_1) }
        end

        def self.attached?(flag, word) = !flag.start_with?("--") && word.start_with?(flag) && word.length > 2

        def self.repo_named(word, following)
          return following.to_s if REPO_FLAGS.include?(word)

          word.sub(REPO_ATTACHED, "") if word.match?(REPO_ATTACHED)
        end

        def self.verbs(words)
          rest = repo_split(words).last
          pair = rest.first(2)
          pair.size == 2 && pair.all? { WORD.match?(_1) } ? rest : []
        end

        # @param words [Array<String>]
        # @return [Array(String, Array<String>)] the repo the words name (the last, as gh reads them), and the words
        #   without the repo flags
        def self.repo_split(words)
          named, rest = take_valued(words, REPO_FLAGS)
          [named.last, rest]
        end

        private_class_method :refused, :listed, :flags, :barred_flag, :attached?, :repo_named, :verbs, :unsafe,
                             :repo_argument, :grouped_flag, :unnumbered?, :attached_value
      end
    end
  end
end
