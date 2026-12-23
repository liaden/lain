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
          secret = secret_in(named, words, parsed, root:, cwd:, home:)
          return unless secret

          ways = ways_out(parsed, named, words, root:, home:)
          format(NAMES_SECRET, path: Policy.shown(secret), ways: ways.join(" and ")) if ways.any?
        end

        private

        # A wrapped command has no paths in the parse, so its words are judged as written too, and each with a
        # leading `@` taken off; the paths the parse does place carry a `cd` the words alone would lose.
        def secret_in(named, words, parsed, root:, cwd:, home:)
          spelled = words.flat_map { [_1, _1.delete_prefix("@")] }.uniq
          dirs = [root, cwd, *stage_directories(parsed, root:, home:)].uniq
          placed = placed_files(named)
          written = dirs.product(spelled).filter_map { |dir, word| expanded(word, dir, home) }
          secret = ->(path) { @sensitivity.judge(path, cwd: root).secret? }
          placed.find(&secret) || written.lazy.select(&secret).find { on_disk?(_1) }
        end

        # A path the parse only guessed at is a file when it is there, like a word out of a script body.
        def placed_files(named) = named.paths.filter_map { _1.resolved if !_1.guess || on_disk?(_1.resolved) }

        # Where each stage runs, so a word after a `cd` is looked for there.
        def stage_directories(parsed, root:, home:)
          (Shell::Named.stages(parsed, cwd: root, home:) || []).filter_map { |_, directory| directory }
        end

        # A word out of a script body names no file by being written, so only one that is there counts.
        def on_disk?(path) = File.exist?(path) || File.symlink?(path)

        # `~3.1MB` in prose reads as the home of a user nobody has, which raises and names no file.
        def expanded(word, root, home)
          File.expand_path(tilded(word, home), root)
        rescue ArgumentError
          nil
        end

        def tilded(word, home) = home ? word.sub(%r{\A~(?=/|\z)}) { home } : word

        def ways_out(parsed, named, words, root:, home:)
          ways = []
          ways << WRITES if named.written.any?
          ways << HOST if words.any? { URL.match?(_1) || SCP.match?(_1) }
          ways << NETWORK if network?([*words, *stage_heads(parsed, root:, home:)])
          ways << OPAQUE if named.opaque?
          ways
        end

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
