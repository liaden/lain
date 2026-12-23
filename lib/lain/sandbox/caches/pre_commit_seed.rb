# frozen_string_literal: true

require "digest"
require "json"
require "psych"

module Lain
  module Sandbox
    class Caches
      # The environments of the hooks this project runs, out of the human's pre-commit cache. The rest of it stays
      # behind: the patches and the log hold the human's unstaged diffs, and the db names every other project's hooks.
      class PreCommitSeed
        # The db cannot be read, so there is nothing to seed from.
        class Unread < Error; end

        # What of the project's config says which rows are its own. A config that is odd names none.
        class Config
          # Not a config lain reads, for the reason the message gives.
          class Odd < Error; end

          LARGEST = 64 << 10
          LONGEST = 512
          HOST = /[A-Za-z0-9][A-Za-z0-9.-]*(?::\d+)?/
          PATH = %r{/*[A-Za-z0-9._~+-][A-Za-z0-9._~+/-]*}
          # A path with a colon or an at sign, a query, a fragment or a user but git may hold a password.
          URL = %r{\A(?:https://#{HOST}/#{PATH}|ssh://(?:git@)?#{HOST}/#{PATH}|git@[A-Za-z0-9.-]+:#{PATH})\z}

          # Stops at the first thing a load could be made slow or deep by, before anything is built.
          class Nesting < Psych::Handler
            DEEPEST = 64

            def initialize
              super
              @depth = 0
            end

            # @raise [Odd]
            def start_sequence(*) = down

            # @raise [Odd]
            def start_mapping(*) = down

            # @return [void]
            def end_sequence = @depth -= 1

            # @return [void]
            def end_mapping = @depth -= 1

            # @raise [Odd]
            def alias(*) = raise(Odd, "it holds an alias")

            # @return [void]
            def event_location(*) = nil

            private

            def down
              @depth += 1
              raise Odd, "it is nested more than #{DEEPEST} deep" if @depth > DEEPEST
            end
          end

          # @param text [String]
          # @return [Array<Array(String, String)>] the name and revision of each row
          # @raise [Odd]
          def self.rows(text)
            Psych::Parser.new(Nesting.new).parse(text)
            new(Psych.safe_load(text)).rows or raise Odd, "its repos are not what pre-commit takes"
          end

          # @param table [Object] as it was parsed
          def initialize(table)
            @table = table
          end

          # @return [Array<Array(String, String)>, nil] nil for an odd config
          def rows
            repos = @table["repos"] if @table.is_a?(Hash)
            return unless repos.is_a?(Array) && repos.all? { _1.is_a?(Hash) && sound?(_1) }

            repos.select { url?(_1["repo"]) && _1["rev"] }.flat_map { named(_1) }
          end

          private

          def url?(repo) = repo.size <= LONGEST && URL.match?(repo)

          # A local repo has no revision.
          def sound?(repo)
            text?(repo["repo"]) && (!repo.key?("rev") || text?(repo["rev"])) && hooks?(repo.fetch("hooks", []))
          end

          def hooks?(hooks)
            hooks.is_a?(Array) && hooks.all? { _1.is_a?(Hash) && texts?(_1.fetch("additional_dependencies", [])) }
          end

          def texts?(list) = list.is_a?(Array) && list.all? { text?(_1) }

          def text?(value) = value.is_a?(String) && value.encoding == Encoding::UTF_8 && value.valid_encoding?

          # As pre-commit names a row: the URL, and beside it the dependencies of a hook that has some.
          def named(repo)
            extras = repo.fetch("hooks", []).map { _1.fetch("additional_dependencies", []) }.reject(&:empty?)
            [repo["repo"], *extras.map { "#{repo["repo"]}:#{_1.join(",")}" }].map { [_1, repo["rev"]] }
          end
        end

        # What stays behind of 1 hook's environment, by a denylist: by what a directory holds, then by name. What
        # remains is what neither knows: a secret in a file named as code or as nothing here, in a config file with a
        # name of its own, or written into a file the hook runs. Only hooks this project's config names are copied.
        class Denied
          # What may be left out of an environment that still runs.
          DOTS = %w[.git .github .gitlab .hg .svn .vscode .idea .circleci .husky .tox .nox .pytest_cache .mypy_cache
                    .ruff_cache .cache .config .ssh .aws .azure .kube .docker .gnupg .npm .cargo .bundle .pip .gem
                    .m2 .sbt .terraform.d .password-store].freeze
          # A node module's commands, the shared objects a python wheel loads, and a golang environment's own root.
          KEPT_DOTS = %w[.bin .libs .dylibs .go].freeze
          GIT = %w[head objects refs].freeze
          NAMES = %w[.git* .env* .netrc _netrc .npmrc npmrc .yarnrc .condarc .mambarc .gemrc .bowerrc .pnpmrc .pypirc
                     .terraformrc .pgpass .vault-token .my.cnf .boto .s3cfg .htpasswd .token .databrickscfg
                     .bunfig.toml bunfig.toml pip.conf .pip.conf pip.ini uv.toml poetry.toml auth.toml auth.json
                     settings.xml nuget.config gradle.properties credentials service-account*.json
                     .package-lock.json direct_url.json id_* *.bak *.log* *.patch *.diff].freeze
          # A directory of this name is a package's, so only a file is left out.
          FILES = %w[patch*].freeze
          # What a program may need to verify a host with, or to serve a test.
          KEYS = %w[*.pem *.key *.p12 *.pfx *.p8 *.ppk *.jks *.keystore *.kdbx].freeze
          TESTS = %w[test tests spec specs __tests__ fixtures examples].freeze
          SUFFIXES = %w[py pyi pyc js mjs cjs jsx ts mts cts tsx map rb go rs c cc h hpp pl pm lua java class jar
                        so].freeze
          CODE = /\A[^.].*\.(?:#{SUFFIXES.join("|")})\z/

          # A name with a suffix added is a copy someone kept. 1 pattern a list, since every name copied is asked.
          # @param patterns [Array<String>] in which a star is any letters
          # @param suffix [String] a pattern's source
          # @return [Regexp] over bytes
          def self.any(patterns, suffix = "(?:\\..*|~)?")
            Regexp.new("\\A(?:#{patterns.map { Regexp.escape(_1).gsub("\\*", ".*") }.join("|")})#{suffix}\\z",
                       Regexp::MULTILINE | Regexp::NOENCODING)
          end

          NAMED = any(NAMES)
          EXACT = any([*NAMES, *FILES], "")
          PATCH = any(FILES)
          KEY = any(KEYS)
          private_constant :NAMED, :EXACT, :KEY, :PATCH
          private_class_method :any

          # The certificates a hook's tools verify a host with; a file of that name with a key in it is left out.
          BUNDLE = "cacert.pem"
          BUNDLE_MOST = 1 << 20
          DEEPEST = 128

          def initialize
            @misses = []
          end

          # @return [String, nil] the 1st thing left out that the environment may not run without
          def missed = @misses.first

          # @param trail [Array<String>] a link's
          # @return [Boolean] whether it is made again as it is written
          def links?(trail)
            miss(trail) if denied?(trail)
            true
          end

          # @param held [Array<String>] the names in it
          # @param trail [Array<String>] the directory's, from the repo down
          # @return [Boolean]
          def enter?(held, trail)
            return false if structure?(held.map { _1.b.downcase }, trail)

            name = lower(trail)
            spared = DOTS.any? { name == _1 || name.start_with?("#{_1}.") }
            kept = name.start_with?(".") ? KEPT_DOTS.include?(name) : !named?(name)
            kept &&= trail.size <= DEEPEST
            miss(trail) unless kept || spared
            kept
          end

          # @param trail [Array<String>] the file's
          # @param stat [File::Stat]
          # @return [Boolean]
          def take?(trail, stat)
            return true unless denied?(trail)

            name = lower(trail)
            miss(trail) if key?(name) ? !tested?(trail) : stat.mode.anybits?(0o111) || foreign?(name)
            false
          end

          # A file that could not be copied at all.
          # @param trail [Array<String>]
          # @return [void]
          def miss(trail)
            @misses << Utf8.escaped(trail.drop(1).map(&:b).join("/"))
          end

          # @param path [String] of the copy
          # @param trail [Array<String>]
          # @return [Boolean]
          def keep?(path, trail)
            return true unless lower(trail) == BUNDLE

            kept = bundle?(path)
            miss(trail) unless kept
            kept
          end

          private

          def lower(trail) = trail.last.b.downcase

          def structure?(held, trail)
            (GIT - held).empty? || cargo?(lower(trail), held) || trail.last(2).map { _1.b.downcase } == %w[cache vcs]
          end

          def cargo?(name, held)
            (name == "git" && held.intersect?(%w[db checkouts])) ||
              (name == "registry" && held.intersect?(%w[index cache]))
          end

          def go_env?(trail) = lower(trail) == "env" && trail[-2].b.match?(/\A\.?go/i)

          def denied?(trail)
            name = lower(trail)
            return false if name == BUNDLE || code?(name)

            named?(name) || PATCH.match?(name) || key?(name) || go_env?(trail)
          end

          def code?(name) = CODE.match?(name)

          def named?(name) = NAMED.match?(name)

          def key?(name) = KEY.match?(name)

          def tested?(trail) = trail.any? { TESTS.include?(_1.b.downcase) }

          # Data that only a suffix made match, which a program may read.
          def foreign?(name) = name.end_with?(".json") && !EXACT.match?(name)

          def bundle?(path)
            return false if File.size(path) > BUNDLE_MOST

            text = File.binread(path).delete("\0")
            text.include?("BEGIN CERTIFICATE") && !text.include?("PRIVATE")
          end
        end

        CONFIG = ".pre-commit-config.yaml"
        DB = "db.db"
        READ = "db.read"
        REPO = /\Arepo[A-Za-z0-9_]+\z/
        PYTHON = "/usr/bin/python3"
        UNREAD = "cannot read the pre-commit cache %<home>s: %<reason>s"
        # Neither script does more than open one small sqlite file, so a child that outlives this is stalled, and a
        # chat start must fail by name rather than wait for a caller's watchdog.
        BOUND = 20
        LEFT = "the environment of %<url>s at %<rev>s was left out of the private cache: it holds %<path>s, which is " \
               "not copied, and may not run without it"
        ROWS = <<~PYTHON
          import json, os, re, sqlite3, sys
          source, home = sys.argv[1:3]
          wanted = {tuple(row) for row in json.load(sys.stdin)}
          old = sqlite3.connect('file:%s?mode=ro&immutable=1' % source, uri=True)
          print(json.dumps([[os.path.basename(row[2]), row[0], row[1]]
                  for row in old.execute('SELECT repo, ref, path FROM repos').fetchall()
                  if row[:2] in wanted and isinstance(row[2], str) and os.path.dirname(row[2]) == home
                  and re.fullmatch('repo[A-Za-z0-9_]+', os.path.basename(row[2]))]))
        PYTHON
        # The db is written anew, since a row deleted from a copy stays in its free pages.
        WRITE = <<~PYTHON
          import json, os, sqlite3, sys
          dest, home = sys.argv[1:3]
          new = sqlite3.connect(dest)
          new.execute('CREATE TABLE repos (repo TEXT NOT NULL, ref TEXT NOT NULL, path TEXT NOT NULL, '
                      'PRIMARY KEY (repo, ref))')
          new.execute('CREATE TABLE configs (path TEXT NOT NULL, PRIMARY KEY (path))')
          new.executemany('INSERT INTO repos VALUES (?, ?, ?)',
                          [(url, ref, os.path.join(home, name)) for name, url, ref in json.load(sys.stdin)])
          new.commit()
        PYTHON

        # @return [String, nil] why a config that is there seeds nothing, once {#stamp} was asked
        attr_reader :note
        # @return [Array<String>] why each environment that was left out was, once {#fill} ran
        attr_reader :left

        # @param root [String] the checkout
        # @param home [String] the host's pre-commit cache
        def initialize(root:, home:)
          @config = Source.new(root, CONFIG, Config::LARGEST)
          @home = Toolchains.landed(home) || home
          @left = []
        end

        # @return [String, nil] what changes when the hooks do; nil where the project names none that can be read
        def stamp = rows && Digest::SHA256.hexdigest(@config.text)

        # @param dest [String] empty
        # @return [void]
        # @raise [Unread]
        def fill(dest)
          return unless rows&.any?

          Tree.open(@home) do |home|
            home.copy(DB, File.join(dest, READ))
            next unless File.exist?(File.join(dest, READ))

            rows = repos(dest).group_by(&:first)
            kept = rows.select { |name, (row, *)| repo?(home, name, dest, row) }.values.flatten(1)
            python(WRITE, File.join(dest, DB), @home, input: kept)
          end
        end

        private

        def rows
          return @rows if defined?(@rows)

          @rows, @note = @config.read { Config.rows(_1) }
          @rows
        end

        # A link is a directory of the human's own, so a name that is one copies nothing.
        def repo?(home, name, dest, row)
          return false if home.link?(name)

          denied = Denied.new
          path = File.join(dest, name)
          home.copy(name, path, denied)
          return File.exist?(path) unless denied.missed

          FileUtils.rm_rf(path)
          @left << Utf8.escaped(format(LEFT, url: row[1], rev: row[2], path: denied.missed))
          false
        end

        def repos(dest)
          read = File.join(dest, READ)
          JSON.parse(python(ROWS, read, @home, input: rows)).select { |name, *| REPO.match?(name) }
        ensure
          FileUtils.rm_f(read)
        end

        def python(script, *, input:)
          out = Shell::Out.new(PYTHON, "-I", "-S", "-c", script, *, input: JSON.generate(input),
                                                                    environment: ENV.to_h.transform_values { nil },
                                                                    timeout: BOUND)
          out.run_command
          return out.stdout if out.exitstatus&.zero?

          raise Unread, unread(out.stderr)
        rescue Shell::Out::Timeout
          raise Unread, unread("no answer within #{BOUND}s")
        rescue SystemCallError, JSON::JSONError => e
          raise Unread, unread(Error.reason_of(e))
        end

        def unread(reason) = format(UNREAD, home: @home, reason: Utf8.escaped(reason.lines.last.to_s.strip))
      end
    end
  end
end
