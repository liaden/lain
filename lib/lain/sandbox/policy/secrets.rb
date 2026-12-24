# frozen_string_literal: true

module Lain
  module Sandbox
    class Policy
      # What a call that stays inside is still asked about when it names a secret path: the box masks what a plain
      # read prints, but a write, a redirect, a host or a network program can carry the bytes past that mask. Whether
      # a path is a secret is the path policy's to say, so no second classifier is built here.
      #
      # What it does not see, by design of a list a reader can check: a bare IPv6 host, a dotless `host:port`, a writer
      # {Shell::Named#written} misses such as `openssl enc -out` or `split`, a glob or brace that spells the secret
      # only once expanded (`cp .e* o`, `cp {.env,a.txt} o`) and a whole directory (`tar cz . | curl -T - ...`).
      # A word the parse does not place counts only where its file is there now, since a script body names no file by
      # being written: a secret the command creates first and then names by a spelled word alone, such as
      # `bash -c 'git show HEAD:.env > .env && curl -T .env ...'`, is not asked about.
      # A broken parse places no path, so the box, not this check, holds what its words name beyond that.
      class Secrets
        WRITES = "writes a file"
        HOST = "names a host"
        NETWORK = "runs a network program"
        OPAQUE = "cannot be read word by word"
        NETWORK_PROGRAMS = %w[curl wget nc ncat socat ssh scp sftp rsync http https ftp].freeze
        SPLIT = /[\s'"`;|&<>()=]+/
        URL = %r{\A[a-z][a-z0-9+.-]*://[^/\s?#]+}i
        # `host:path` needs a dot in the host, so `a:b` and `/srv/a:b` stay words; `file.txt:3` is read as a host.
        SCP = /\A(?:[\w.-]+@[\w.-]+|[\w-]+(?:\.[\w-]+)+):[^\s:]/
        private_constant :SPLIT, :URL, :SCP, :NETWORK_PROGRAMS

        # @param sensitivity [#judge, #home] the session's path policy
        def initialize(sensitivity)
          @sensitivity = sensitivity
          freeze
        end

        # @param command [String]
        # @param parsed [Shell::Parse::Result] the command as parsed
        # @param root [String] absolute; where the command is read from
        # @param cwd [String] absolute; where the call runs
        # @return [String, nil] why a call that names a secret path is asked about, nil when it names none or only
        #   reads it
        def call(command, parsed, root:, cwd: root)
          home = @sensitivity.home
          named = Shell::Named.from(parsed, cwd: root, home:)
          words = command.split(SPLIT).reject(&:empty?)
          found = secret_in(named.paths, words, parsed, root:, cwd:, home:)
          return unless found.first

          ways = ways_out(parsed, named, words, found, root:, home:)
          format(NAMES_SECRET, path: Policy.shown(found.first), ways: ways.join(" and ")) if ways.any?
        end

        private

        # @!attribute first [String, nil] the secret to name, a placed path ahead of a written word
        # @!attribute paths [Array<Shell::Named::Path>] every path the parse places, judged only when asked
        # @!attribute placed [#call] whether a placed path is a secret, judged once for each
        # @!attribute words [Hash{String => Integer}] each word that names a secret on disk, and how often it is spelled
        Found = Data.define(:first, :paths, :placed, :words)

        # A wrapped command has no paths in the parse, so its words are judged as written too, and each with a
        # leading `@` taken off; the paths the parse does place carry a `cd` the words alone would lose. Each
        # candidate is judged once, with what it is spelled as, so a caller can ask about it any number of ways.
        #
        # @return [Found]
        def secret_in(paths, words, parsed, root:, cwd:, home:)
          landings = {}
          secret = remembered { |path| @sensitivity.judge(path, cwd: root, memo: landings).secret? }
          placed = ->(path) { placed_secret?(path, secret) }
          written = written_secrets(word_places(parsed, words, root:, cwd:, home:), home, secret)
          Found.new(first: paths.find(&placed)&.resolved || written.first&.last, paths:, placed:,
                    words: words.tally.slice(*written.map(&:first)))
        end

        # A path the parse only guessed at is a file when it is there, like a word out of a script body.
        def placed_secret?(path, secret) = (!path.guess || on_disk?(path.resolved)) && secret.call(path.resolved)

        # A chain of `cd`s names a deeper path at every step, and the judge walks each whole path, so a path is
        # only judged when something needs the answer, and then once.
        def remembered
          answers = {}
          ->(path) { answers.fetch(path) { answers[path] = yield(path) } }
        end

        # The stat comes first because the judge walks the whole path, and most candidates are not files.
        #
        # @return [Array<Array(String, String)>] each word that names a secret on disk, and the path it names
        def written_secrets(places, home, secret)
          places.flat_map { |dirs, words| dirs.product(words.flat_map { [[_1, _1], [_1, _1.delete_prefix("@")]] }) }
                .uniq.filter_map do |dir, (word, spelled)|
            path = expanded(spelled, dir, home)
            [word, path] if path && on_disk?(path) && secret.call(path)
          end
        end

        # Every word is tried where the call starts; a word of a stage that a `cd` moved is also tried where that
        # stage runs, and nowhere else a `cd` took the call.
        #
        # @return [Array<Array(Array<String>, Array<String>)>] each set of directories with the words to try there
        def word_places(parsed, words, root:, cwd:, home:)
          stages = Shell::Named.stages(parsed, cwd: root, home:) || []
          moved = parsed.stages.zip(stages).filter_map do |stage, (_, dir)|
            [[dir], tokens_in(parsed, stage)] if dir && ![root, cwd].include?(dir)
          end
          [[[root, cwd].uniq, words], *moved]
        end

        def tokens_in(parsed, stage) = parsed.source.byteslice(stage.byte_range).split(SPLIT).reject(&:empty?)

        # A word out of a script body names no file by being written, so only one that is there counts.
        def on_disk?(path) = File.exist?(path) || File.symlink?(path)

        # `~3.1MB` in prose reads as the home of a user nobody has, which raises and names no file.
        def expanded(word, root, home)
          File.expand_path(tilded(word, home), root)
        rescue ArgumentError
          nil
        end

        def tilded(word, home) = home ? word.sub(%r{\A~(?=/|\z)}) { home } : word

        def ways_out(parsed, named, words, found, root:, home:)
          ways = []
          ways << WRITES if named.written.any? || named.wrapped.any? { _1.writes.any? }
          ways << HOST if words.any? { URL.match?(_1) || SCP.match?(_1) }
          ways << NETWORK if network?([*words, *stage_heads(parsed, root:, home:)])
          ways << OPAQUE if unreadable?(named, found, parsed)
          ways
        end

        # What a wrapper may run is unreadable for every secret the call names, bar one named only by the words
        # that hand it on: `dotenv -f .env run sh -c x` hands the shell no file, and `cat .env | uv run sh -c x`
        # does, as `cat .env | sh -c x` does.
        def unreadable?(named, found, parsed)
          return true if named.plain_opaque?

          named.wrapped.any?(&:opaque) && named_elsewhere?(found, *handing(named, parsed))
        end

        def named_elsewhere?(found, handed, ahead)
          found.paths.any? { !within?(_1, handed) && found.placed.call(_1) } ||
            found.words.any? { |word, count| count > (handed.include?(word) ? ahead.fetch(word, 0) : 0) }
        end

        # A word is handed on when every place the call spells it is ahead of the first reading of some stage, or is
        # program text of a reading of one. Words ahead of a later reading of a stage are not: they are read too.
        #
        # @return [Array(Set<String>, Hash{String => Integer})] the handed words, and how often each is spelled ahead
        def handing(named, parsed)
          stages = named.wrapped.group_by(&:stage).values
          ahead = stages.flat_map { tokens(_1.min_by { |reading| reading.before.size }.before) }.tally
          scripts = stages.flat_map { tokens(_1.flat_map(&:scripts).uniq) }.tally
          [handed_words(ahead, scripts, parsed), ahead]
        end

        def handed_words(ahead, scripts, parsed)
          counted = tokens(parsed.source).tally
          ahead.merge(scripts) { |_, a, b| a + b }.select { |word, count| counted[word] == count }.keys.to_set
        end

        # An option's value after its `=` is the word that names the file, so the option's own name is not asked.
        def within?(path, handed)
          spelled = tokens(path.word.rpartition("=").last)
          spelled.any? && spelled.all? { handed.include?(_1) }
        end

        def tokens(word) = [*word].flat_map { _1.delete(%q('"`)).split(SPLIT) }.reject(&:empty?)

        def network?(programs) = programs.any? { NETWORK_PROGRAMS.include?(File.basename(_1)) }

        # What each stage runs once its quotes are removed, which a word split on the quotes cannot give.
        def stage_heads(parsed, root:, home:)
          (Shell::Named.stages(parsed, cwd: root, home:) || []).filter_map { |argv, _| argv.first }
        end
      end
      private_constant :Secrets
    end
  end
end
