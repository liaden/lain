# frozen_string_literal: true

require "pathname"

module Lain
  # Is this path ordinary, worth a gate, or off limits entirely -- decided from
  # the NAME alone. It is the first of the secret boundary's three arms: gate on
  # the effect here, filter the result in {Middleware::WithholdSecretPaths},
  # mask the content in {Middleware::RedactSecretReads}. The split is forced
  # rather than chosen -- a path classifier can answer before a file is opened
  # and a region detector cannot until it has the bytes.
  #
  # Several callers need the answer BEFORE the file is opened:
  # {Middleware::Sensitivity} refuses a denied read before any approval,
  # {Sensitivity::Policy} decides whether a tool call reaches a human, and
  # {Approval::Escalation::Triage} reads it off a parsed argv. So the classifier
  # does no IO at all -- no `stat`, no `realpath`, no entropy over the bytes --
  # and is free to call from any of them, in any order, as often as they like.
  # {#rooted} and {TILDE_SEGMENT} hold the rewriting that keeps it that way.
  #
  # Lexical matching is a decision, not an omission: a symlink named `notes.md`
  # pointing at `~/.ssh/id_ed25519` classifies ordinary. It is what
  # {Approval::Root} already chose so that it agrees with
  # {Workspace::Restore} about what "outside the root" means, and
  # resolving links here would both disagree with that and put a syscall in a
  # classifier whose whole contract is that it makes none. The hole has a name
  # and a spec rather than a stat -- and the one caller that cannot afford it
  # closes it on its own side: {Approval::ComposedTerm} resolves a word and
  # classifies where it LANDS as well as what it says, because nobody is asked
  # about what that rule approves.
  #
  # The two halves err in OPPOSITE directions. The widen-never-
  # sharpen rule applies to the GATED half only, where a
  # spurious match costs one prompt. That price is the READ path's, which was
  # the only path when it was written: a caller that APPROVES pays the other
  # error instead, and a gated name this table does not match costs it an
  # unsupervised read of a credential rather than a prompt. So "one prompt" is
  # what a spurious match costs HERE, never what a miss costs everywhere.
  #
  # No policy, no `/mode bypass` and no `ApproveAll` lifts a DENIAL, so a false
  # positive there makes a file permanently unreadable with no move available
  # to anyone -- which is why
  # `id_*` carries a `*.pub` exception, and why {DENIED} is split by how
  # AMBIGUOUS a name is rather than by where the secret usually lives.
  class Sensitivity
    include Declarative

    Verdict = Data.define(:level, :reason)

    # What the classifier answers. Frozen and shareable by being a Data of
    # Symbols, so it journals and crosses a Ractor as-is.
    class Verdict
      include Declarative
      include Comparable

      # The constants live on this reopen rather than in a `Data.define` block,
      # where they would scope to {Sensitivity} instead (see
      # {Request::SYSTEM_PREFIX}).
      LEVELS = %i[ordinary gated denied].freeze
      # The reason is a Symbol from a closed set rather than a sentence, because
      # {Telemetry::ReadRefused} aggregates over it and a human reads
      # {#explanation}. `configured` and `exempt` name the config as the author
      # deliberately: "why is my file denied?" is answerable without us.
      EXPLANATIONS = {
        none: "ordinary",
        credential: "a credential-shaped name",
        named: "a name or directory naming a secret",
        out_of_scope: "a personal directory outside any project",
        outside_project: "outside the project, its related directories and every directory this session was given",
        protected: "a protected path",
        configured: "named by this project's sensitivity config",
        exempt: "exempted by this project's sensitivity config",
        malformed: "a path that cannot be read lexically",
        system: "a system account or privilege file",
        account_database: "the system account database, which a confined agent may not read",
        checksums: "a lockfile of package checksums",
        runs_later: "a file that runs or steers something later",
        tainted: "a file a run that could read the project's secrets left holding one",
        lain_records: "lain's own configuration or records"
      }.freeze
      REASONS = EXPLANATIONS.keys.freeze
      # Ordinary, or gated only by where a path is, never by what it is. A name, a shape or
      # an operator's own rule is a judgement a path-and-tool oracle cannot
      # overrule, and an unreadable path is never waved through. An exempted
      # file is ordinary: the operator lifted its name gate on purpose.
      ORACLE_APPROVABLE = %i[none exempt out_of_scope outside_project checksums].freeze
      # The reasons that say where a path is or what later runs it, and nothing of what it holds. Every other
      # reason, one added later included, counts as a secret, because a miss here lets bytes out unasked.
      NOT_SECRET = %i[none exempt checksums out_of_scope outside_project runs_later].freeze
      # Within a level, stricter first. Every pair the classifier emits has its
      # own rank, because a tie between 2 unequal verdicts would make {#|}
      # answer whichever operand came first. A secret-naming name outranks a
      # credential-shaped one because a survey masks it whole, and an unreadable
      # path outranks a location so it is never relabelled into an approvable one.
      # A checksums file ranks below `none`, so a link landing on any other file
      # loses the entropy exemption its name would grant.
      REASON_RANK = Ractor.make_shareable(
        { denied: %i[account_database protected system configured],
          gated: %i[named credential tainted configured protected lain_records malformed runs_later out_of_scope
                    outside_project],
          ordinary: %i[exempt none checksums] }
      )
      # Nested by level so a comparison builds no key.
      STRICTNESS = Ractor.make_shareable(
        LEVELS.flat_map { |level| REASON_RANK.fetch(level).reverse.map { [level, _1] } }
              .each_with_index.with_object({}) { |((level, reason), rank), table| (table[level] ||= {})[reason] = rank }
      )

      # Checked, not coerced, for the same reason a boundary check never
      # coerces: a wrong value answering the permissive question in silence is
      # exactly what this boundary must not do.
      #
      # Declared HERE, below {LEVELS}/{REASONS}, so both resolve by ordinary
      # lexical lookup -- {Project}'s reason. One declaration and not two guard
      # clauses, so a Verdict built with BOTH fields wrong reports both rather
      # than the first half of the mistake.
      declare do
        attribute :level
        attribute :reason
        validates :level, inclusion: { in: LEVELS, message: "must be one of #{LEVELS.join(", ")}, got %<value>p" }
        validates :reason, inclusion: { in: REASONS, message: "must be one of #{REASONS.join(", ")}, got %<value>p" }
      end

      def initialize(level:, reason:)
        self.class.check!(level:, reason:)

        super
      end

      # Every pair, built once, so classifying a path allocates no carrier.
      TABLE = Ractor.make_shareable(
        LEVELS.to_h { |level| [level, REASONS.to_h { |reason| [reason, new(level:, reason:)] }] }
      )

      # Comparable's `==` would ask {#<=>}, which raises on a pair no rank
      # names; equality stays Data's, field by field.
      define_method(:==, ::Data.instance_method(:==))

      # @param other [Verdict]
      # @return [Integer, nil] by level, then by reason within it; nil for a non-Verdict
      # @raise [KeyError] on a level and reason the classifier never pairs
      def <=>(other) = other.is_a?(Verdict) ? strictness <=> other.strictness : nil

      # @param other [Verdict]
      # @return [Verdict] the stricter of the 2
      def |(other) = strictness >= other.strictness ? self : other

      # @return [Integer] higher is stricter
      def strictness = STRICTNESS.fetch(level).fetch(reason)

      def ordinary? = level == :ordinary
      def gated? = level == :gated
      def denied? = level == :denied
      def credential? = reason == :credential
      def exempt? = reason == :exempt
      def named? = reason == :named
      def explanation = EXPLANATIONS.fetch(reason)

      # Whether {Approval::Parked::SecretSurface} may apply an approve to a call this verdict gated.
      def oracle_approvable? = ORACLE_APPROVABLE.include?(reason)

      # @return [Boolean] whether the path holds, or may hold, a secret, where an unreadable one is asked about
      def secret? = !NOT_SECRET.include?(reason)
    end

    Anchors = Data.define(:home, :root, :base)

    # The two directories a rule's `under` can be anchored on: the injected
    # home, and the project root a config names paths from. `root` is nil for
    # a classifier given none, which {Sensitivity#initialize} allows only while
    # no rule anchors there. `base` is where {NameRule} starts reading
    # directory names: the root, or the cwd when there is none.
    class Anchors
      # Derived once here, since every classify reads it, and held beside the
      # members so {#with} derives it anew rather than carrying a stale one.
      attr_reader :base_prefix

      def initialize(home:, root:, base: root)
        @base_prefix = base && "#{base.chomp(File::SEPARATOR)}#{File::SEPARATOR}".freeze
        super
      end
    end

    # The spellings a credential file's name takes once a backup, an editor or a
    # port from another platform has touched it.
    module Name
      BACKUP = /(?:\.(?:bak|old|orig|save)~?|\.~\d+~|\.\d+|~|\d+)\z/
      DOT = "."
      UNDERSCORE = "_"

      # @param base [String] a basename
      # @return [Array<String>] itself, then with one backup suffix stripped, then
      #   with a leading `_` read as `.` or the missing leading dot added
      def self.stems(base)
        stripped = base.sub(BACKUP, "")
        [base, stripped, dotted(stripped)].uniq
      end

      def self.dotted(base)
        return base if base.start_with?(DOT)

        DOT + base.delete_prefix(UNDERSCORE)
      end

      private_class_method :dotted
    end

    Rule = Data.define(:level, :reason, :under, :inside, :name, :except, :exact, :anchor, :specimens, :core)

    # One rule, as three independent locators, any of which may be absent:
    # `under` is an anchored subtree, `inside` is a directory name that must
    # appear somewhere on the way down, `name` is a basename glob, and `except`
    # takes a basename back. Every entry in both tables below is one of these, so
    # there is a single matcher to read rather than a family of them. `core`,
    # set by `variants:`, widens `name` to its backup and undotted spellings.
    #
    # `under` and `inside` are the two halves of the ruling on anchoring:
    # `inside` matches wherever it sits, which is right for `.ssh/id_*`, and
    # `under` is pinned to an anchor, which is right for `Cookies`. `anchor`
    # says which one: the home for the built-in tables, the filesystem root for
    # a system file, the project root for a config pattern written with a
    # leading `/`. `exact` narrows `under` from a subtree to its one path,
    # which is how a home-anchored exemption is split in two (see
    # {Sensitivity#initialize}). `specimens` are the basenames a built-in
    # entry is probed with when its own locators would name no file anybody
    # writes (see {#samples}).
    class Rule
      # Every rule here is about dotfiles, so a glob that could not match one
      # would be an elaborate way of matching nothing.
      GLOB = File::FNM_DOTMATCH
      # Braces in `except` only, where the built-in table takes back more than
      # one name. A config pattern never compiles an `except`, so its `{` stays
      # the literal it always was.
      EXCEPT_GLOB = GLOB | File::FNM_EXTGLOB
      HOME = :home
      ROOT = :root
      FILESYSTEM = :filesystem
      SEPARATOR_BYTE = File::SEPARATOR.ord
      NO_SPECIMENS = [].freeze

      # `under: ""` anchors at the home directory itself, which is how the
      # browser names are kept out of a project checkout.
      def self.homed(under, level:, reason:, name: nil, except: nil, specimens: NO_SPECIMENS)
        new(level:, reason:, under:, inside: nil, name:, except:, specimens: specimens.freeze)
      end

      # A literal path under the project root: that one path when `exact`,
      # otherwise the directory and everything beneath it.
      def self.rooted(under, level:, reason:, exact:, name: nil, specimens: NO_SPECIMENS)
        new(level:, reason:, under:, inside: nil, name:, except: nil, exact:, anchor: ROOT, specimens: specimens.freeze)
      end

      # Held as written: an absolute path has nothing to anchor it on.
      def self.absolute(path, level:, reason:)
        new(level:, reason:, under: path.dup.freeze, inside: nil, name: nil, except: nil, anchor: FILESYSTEM)
      end

      def self.within(inside, level:, reason:, name: nil, except: nil)
        new(level:, reason:, under: nil, inside:, name:, except:)
      end

      # `variants` matches the name through {Name.stems}, for a file whose
      # backups hold the same secret. It is held as the name without its dot,
      # which lets {#called?} skip a basename that cannot be a spelling without
      # allocating. The specimens name a backup and an undotted spelling so an
      # exemption reaching either is counted against this entry.
      def self.named(name, level:, reason:, except: nil, variants: false)
        core = variants ? name.delete_prefix(Name::DOT).freeze : nil
        specimens = variants ? [name, "#{name}.bak", "#{name}~", core].map(&:freeze).freeze : NO_SPECIMENS
        new(level:, reason:, under: nil, inside: nil, name:, except:, specimens:, core:)
      end

      # The basename a sample carries when the rule names none. A name no
      # config writes, so an exemption is never charged with lifting a
      # directory entry for sharing the placeholder's spelling.
      SAMPLE = "\u2400probe"
      STAR = "*"

      def initialize(level:, reason:, under:, inside:, name:, except:, exact: false, anchor: HOME,
                     specimens: NO_SPECIMENS, core: nil)
        super
      end

      def homed? = !under.nil? && anchor == HOME
      def rooted? = !under.nil? && anchor == ROOT
      def credential? = reason == :credential

      # This rule at its anchored path only. A rule with no `under` has no
      # path to be exact about, so it is its own exact form.
      def exactly = under.nil? ? self : with(exact: true)

      # Whether this rule, as an exemption in the place {Sensitivity#initialize}
      # puts it, lifts `gated`: at its exact path it is consulted before every
      # built-in entry, beneath that only before the personal directories.
      #
      # @param gated [Rule] a built-in gated entry
      # @param anchors [Anchors] what both are anchored on
      def lifts?(gated, anchors)
        lifter = gated.credential? ? exactly : self
        gated.samples(anchors).any? { |sample| lifter.matches?(sample, anchors) }
      end

      def verdict = Verdict::TABLE.fetch(level).fetch(reason)

      # A segment rule reads 1 name anywhere, and an anchored rule its path,
      # which a directory on or below it reaches whole and an ancestor of it
      # reaches only as far as the rest of that path.
      #
      # @param path [String] a directory, already lexically normalized
      # @param anchors [Anchors] the injected home and project root
      # @param segments [Array<String>] `path` split on the separator
      # @return [Symbol, nil] `:segment`, `:under` or `:ancestor`; nil when this rule reads nothing of `path`
      def mark(path, anchors, segments)
        return :segment if !inside.nil? && segments.include?(inside)
        return nil if under.nil?

        target = anchored(anchors)
        return :under if descends?(path, target)

        descends?(target, path) ? :ancestor : nil
      end

      # @param path [String] already lexically normalized and home-rewritten
      # @param anchors [Anchors] the injected home and project root
      # @param base [String] the basename of `path`, read once per classify
      # @param segments [Array<String>] `path` split on the separator, read once per classify
      def matches?(path, anchors, base = File.basename(path), segments = path.split(File::SEPARATOR))
        under?(path, anchors) && inside?(segments) && named?(base)
      end

      # Paths this rule matches, so a question about what another rule would
      # LIFT can be asked without a filesystem to look in. A star matches the
      # empty string, so dropping each one gives the shortest name the glob
      # answers for -- the one a broad exemption is likeliest to catch. An
      # exact rule matches one path, so that path is its sample.
      #
      # Specimens win over both. A subtree with no name probes as the
      # placeholder, which no exemption matches, so `*_rsa` would lift the keys
      # under `~/.ssh` uncounted; and `config*` under `~/.kube` shortens to the
      # kubeconfig a denial judges first, so no exemption of a backup could be
      # counted against it.
      #
      # @param anchors [Anchors] what an anchored rule anchors on
      # @return [Array<String>]
      def samples(anchors)
        return [anchored(anchors)] if exact

        base = [under.nil? ? anchors.home : anchored(anchors), inside].compact
        (specimens.empty? ? [basename_sample] : specimens).map { |name| [*base, name].join(File::SEPARATOR) }
      end

      # How a refusal names this rule to the person who wrote the config.
      def label = [under && "#{prefix}#{under}".chomp(File::SEPARATOR), inside, name].compact.join(File::SEPARATOR)

      private

      def prefix
        case anchor
        when FILESYSTEM then ""
        when HOME then "~/"
        when ROOT then File::SEPARATOR
        else raise ArgumentError, "no anchor named #{anchor.inspect}"
        end
      end

      def basename_sample = name.nil? ? SAMPLE : name.delete(STAR)

      def under?(path, anchors)
        return true if under.nil?

        exact ? path == anchored(anchors) : descends?(path, anchored(anchors))
      end

      def anchored(anchors)
        case anchor
        when FILESYSTEM then under
        when HOME then joined(anchors.home)
        when ROOT then joined(anchors.root)
        else raise ArgumentError, "no anchor named #{anchor.inspect}"
        end
      end

      def joined(base)
        under.empty? ? base : "#{base.chomp(File::SEPARATOR)}/#{under}"
      end

      # The separator after the prefix is the whole guard: a bare `start_with?`
      # would let `/home/tester` swallow `/home/tester2`. A prefix already ending
      # in one is a project root of `/`, where a home may not be. Read by byte so
      # the check allocates nothing, since every classify runs it per rule.
      def descends?(path, prefix)
        path.start_with?(prefix) && (path.bytesize == prefix.bytesize || prefix.end_with?(File::SEPARATOR) ||
                                     path.getbyte(prefix.bytesize) == SEPARATOR_BYTE)
      end

      # A whole SEGMENT of the path, so `.gnupg-backup` is not `.gnupg`, and any
      # segment rather than the immediate parent, so `~/.ssh/keys/id_rsa` is as
      # much a private key as `~/.ssh/id_rsa`. The last segment counts too: a
      # subtree rule that missed the subtree's own root would let a listing show
      # the directory while withholding everything inside it.
      def inside?(segments) = inside.nil? || segments.include?(inside)

      def named?(base) = called?(base) && !excepted?(base)

      def called?(base)
        return true if name.nil?

        core ? variant?(base) : File.fnmatch?(name, base, GLOB)
      end

      def variant?(base)
        base.include?(core) && Name.stems(base).any? { |spelling| File.fnmatch?(name, spelling, GLOB) }
      end

      def excepted?(base) = !except.nil? && File.fnmatch?(except, base, EXCEPT_GLOB)
    end

    # A file, or a directory below the root, whose name says it holds a secret:
    # `password.txt`, `secrets/prod`, `.secrets/x`. Whole words in any case,
    # which no {Rule} can say: `inside` is one literal segment and `name` a
    # case-sensitive glob. Whole words because a substring also catches
    # `AUTHORS`, `tokenizer.json` and `compass.yml`; only the long words,
    # which few ordinary words end in, may follow other letters (`mysecrets`,
    # `1password`).
    #
    # Only below the base, because a path is absolute by the time it is judged
    # and a project rooted under `~/private/` would otherwise gate every file
    # it holds. A path outside the base is judged by its own name alone.
    #
    # Source files and markdown are excepted by extension: `auth.py` and
    # `lib/auth/token.rb` name the code that handles a secret, and a doc about
    # one is prose. Data files are not.
    class NameRule
      WORDS = %w[passwd pass passcode passcodes token tokens private auth].freeze
      SUFFIXES = %w[secret password credential apikey].freeze
      # Asked of the name as it stands rather than of a split copy, because
      # every classify pays for it: a word is bounded by anything but a letter
      # or a digit, a suffix word on the right only, and `api key` is one word
      # across a separator within a name.
      # A lower-to-upper step starts a word too (`dbToken`), and it alone is
      # case-sensitive, since under `/i` every letter is lowercase. Both are
      # fixed to UTF-8, the encoding every path here is held in: a regex left
      # to follow its subject was seen to allocate on each match of an ASCII
      # path once a non-ASCII one had been matched and a Ractor had run.
      WORD = %r{
        (?:
          (?:(?<![A-Za-z0-9])|(?-i:(?<=[a-z])(?=[A-Z])))(?:#{WORDS.join("|")}|api[^A-Za-z0-9/]+keys?)
          |(?:#{SUFFIXES.join("|")})s?
        )
        (?![A-Za-z0-9])
      }ixu
      EXCEPTED = /\.(?:rb|erb|py|pyi|ts|tsx|js|jsx|vue|svelte|go|rs|java|kt|kts|scala|cs|php|dart|c|h|cc|cpp|hpp|hh|hxx
                    |m|mm|sh|lua|ex|exs|swift|md)\z/ixu
      # Every stem in every data extension, and a few files under a named
      # directory, so an exemption that lifts any of them is counted here.
      DATA = %w[txt toml yml yaml json env tfvars csv ini conf cfg xml properties].freeze
      STEMS = [*WORDS, *SUFFIXES.flat_map { |word| [word, "#{word}s"] }, "api_key", "api_keys", "mysecrets",
               "dbToken"].freeze
      SPECIMENS = [*STEMS.product(DATA), *%w[secrets/config secrets/notes secrets/prod].product(DATA)]
                  .map { |name, extension| "#{name}.#{extension}".freeze }.freeze
      LABEL = Verdict::EXPLANATIONS.fetch(:named)
      # Its own reason rather than `credential`, because a survey masks such a
      # file whole: a name can say the whole file is the secret, a shape cannot.
      VERDICT = Verdict.new(level: :gated, reason: :named)
      SLASH = File::SEPARATOR.ord
      # A basename no word matches, and ASCII, so it joins any directory.
      PROBE = "probe"

      def credential? = true
      def verdict = VERDICT
      def label = LABEL

      # Every directory name below the base is read, so a directory whose own
      # names would match marks every data file beneath it.
      #
      # @param path [String] a directory, already lexically normalized
      # @param anchors [Anchors] whose base the directory names are read below
      # @param _segments [Array<String>] unused; this rule reads the whole name
      # @return [Symbol, nil]
      def mark(path, anchors, _segments) = matches?("#{path}#{File::SEPARATOR}#{PROBE}", anchors) ? :named : nil

      # @param anchors [Anchors] whose base the specimens sit under
      # @return [Array<String>]
      def samples(anchors) = SPECIMENS.map { |specimen| "#{anchors.base_prefix}#{specimen}" }

      # @param path [String] already lexically normalized and home-rewritten
      # @param anchors [Anchors] whose base the directory names are read below
      # @param _base [String, nil] unused; this rule reads the whole name
      # @param _segments [Array<String>, nil] unused; this rule reads the whole name
      def matches?(path, anchors, _base = nil, _segments = nil)
        prefix = anchors.base_prefix
        return false if path.match?(EXCEPTED) || covers?(path, prefix)

        path.match?(WORD, path.start_with?(prefix) ? prefix.length : path.rindex(File::SEPARATOR) + 1)
      end

      private

      # The base itself or one of its ancestors, whose names are where the
      # project sits rather than what it holds.
      def covers?(path, prefix)
        prefix.start_with?(path) && (path == File::SEPARATOR || prefix.getbyte(path.bytesize) == SLASH)
      end
    end

    Rules = Data.define(:denied, :gated, :exempt, :related)

    # The `sensitivity` table: what a project adds to the rules below, and the
    # one thing it may take away.
    #
    # Three keys, all lists of patterns. `denied` and `gated` ADD; `exempt`
    # subtracts, and subtracts from the gated half only -- a built-in denial is
    # matched first and nothing in this table is consulted. That is the whole
    # "may widen, may never narrow" rule, expressed as an ORDER rather than as a
    # check somebody has to remember to write.
    #
    # A pattern is a basename glob, a home-anchored path, or a path anchored at
    # the project root by its leading `/`, which is the one a committed config
    # can write wherever the checkout lives. Under `denied` and `gated` a
    # project path covers itself and everything beneath it, trailing `/` or
    # not: those keys restrict, so the spelling a person forgot must fail
    # closed, and a file has nothing beneath it to over-reach into. Under
    # `exempt` it names exactly one file, and a directory is refused -- by its
    # trailing `/` here, and by the disk where a loader can look
    # ({#exempting_files!}) -- because an exempted directory would lift every
    # credential inside it.
    #
    # What one exemption may lift is capped at ONE built-in gated entry, and
    # that is the whole guarantee: it stops a single broad glob (`.*`) from
    # turning a class off by accident. It is not a table-wide cap -- `*.key`
    # is one entry and still a class of files, and a config listing every
    # gated name on its own line lifts them all, deliberately, one line each.
    #
    #   sensitivity denied: %w[*.secret /vault/],
    #               gated: %w[*.private],
    #               exempt: %w[.gitconfig /fixtures/.env]
    #
    # `exempt` is a real key rather than a politely ignored one because
    # {Config::Answers} is right that an entry which can never do anything is
    # indistinguishable from one that was never written: a project whose
    # `.gitconfig` holds no credential has a legitimate reason to say so.
    #
    # `related` is not a pattern list and changes no verdict. Each entry is a
    # directory, home-anchored or absolute -- here a leading `/` is the
    # filesystem's root, not the project's -- whose flagged regions are masked
    # without asking ({Sensitivity#related?}). Masking keeps the boundary; only
    # the prompt goes.
    #
    #   sensitivity related: %w[~/dev/pitchcraft]
    class Rules
      # The constants live on this reopen rather than in a `Data.define` block,
      # where they would scope to {Sensitivity} instead (see
      # {Request::SYSTEM_PREFIX}).
      DENIED = "denied"
      GATED = "gated"
      EXEMPT = "exempt"
      RELATED = "related"
      KEYS = [DENIED, GATED, EXEMPT, RELATED].freeze
      # What each key means as a verdict, and the reason it carries. A config
      # entry says so in its own reason, so a human reading a refusal can tell
      # our table from theirs.
      VERDICTS = { DENIED => %i[denied configured], GATED => %i[gated configured],
                   EXEMPT => %i[ordinary exempt] }.freeze
      HOME = "~/"
      ROOT = "/"
      SHAPES = %(a basename glob ("*.secret"), a home-anchored path ("~/.netrc") or a project-anchored path ("/vault/"))
      # Patterns that match every path there is. Legal where a key can only add.
      UNBOUNDED = ["*", "**", "~", HOME].freeze
      # An anchored pattern compiles to a LITERAL subtree matched against a
      # cleaned path, so a glob character, a `.` or `..` segment, or an empty
      # one names a directory no cleaned path ever has.
      GLOB_METACHARACTERS = /[*?\[{]/

      # An unescaped `[` with no `]` after it.
      UNCLOSED_BRACKET = /(?<!\\)(?:\\\\)*\[(?:[^\]\\]|\\.)*\z/
      UNCLEAN_SEGMENTS = ["", ".", ".."].freeze
      LITERAL = "can never match: an anchored pattern is a literal, clean path -- no glob, no empty, " \
                "`.` or `..` segment"
      DIRECTORY = "names a directory, and an exemption lifts one file: a directory would lift every " \
                  "credential beneath it"
      RELATED_SHAPE = %(is a directory, home-anchored ("~/dev/app") or absolute ("/srv/app"))
      NOT_DIRECTORY = "takes directories, and this is not one"
      UNSPECIFIC = "must name a specific tree, not the filesystem root, the home directory or an ancestor of it"
      UNCLEAN_DIRECTORY = "is not a clean directory path: no empty, `.` or `..` segment"
      # What an exemption is probed against. Any absolute path would do; the
      # samples and an anchored exemption only have to agree on one, and one
      # path for both anchors probes `/.env` exactly as it probes `~/.env`.
      PROBE_HOME = "/home/probe"
      PROBE = Anchors.new(home: PROBE_HOME, root: PROBE_HOME)
      WHOLESALE = "lifts %<count>d built-in gated entries (%<entries>s), and one exemption may lift at most " \
                  "one -- name each file or directory on its own line"

      PROJECT_RUBY_REFUSAL = "reaches the project's own Ruby under .lain, which is always asked about: the " \
                             "model can write it and a later launch would run it"

      # The table the `sensitivity` verb of `.lain/config.rb` declares, as
      # every refusal here names it.
      TABLE = "`sensitivity`"

      # @param table [Object] whatever `raw["sensitivity"]` parsed to; nil when absent
      # @param path [String, nil] the config file, named in every refusal
      # @return [Rules]
      def self.from(table, path: nil)
        table = {} if table.nil?
        raise Config::Refusal.not_a_table(table, path:, table: TABLE) unless table.is_a?(Hash)

        unknown = table.keys - KEYS
        # A silently ignored `denide` reads as a rule that is in force and is not.
        raise Config::Refusal.unknown_keys(unknown, known: KEYS, path:, table: TABLE) unless unknown.empty?

        new(**KEYS.to_h { |key| [key.to_sym, compile(key, table.fetch(key, []), path:)] })
      end

      # @return [Rules] the value an absent table yields
      def self.empty = EMPTY

      # @raise [Config::Refusal]
      def self.compile(key, patterns, path: nil)
        raise not_a_list(key, patterns, path:) unless patterns.is_a?(Array)

        patterns.map { |pattern| rule(key, pattern, path:) }
      end

      # The patterns are frozen COPIES: they arrive from a TOML parse, so they
      # are mutable and the caller keeps them, and this value rides inside a
      # `Ractor.shareable?` {Sensitivity}. `dup.freeze` rather than `-@`:
      # interning an unbounded config string
      # leaks it into the fstring table for the life of the process.
      def self.rule(key, pattern, path: nil)
        return relation(pattern, path:) if key == RELATED

        check!(key, pattern, path:)
        compiled = located(key, pattern, path:)
        lifted = key == EXEMPT ? lifted_by(compiled) : []
        raise malformed(key, pattern, wholesale(lifted), path:) if lifted.size > 1
        raise malformed(key, pattern, PROJECT_RUBY_REFUSAL, path:) if key == EXEMPT && lifts_project_ruby?(compiled)

        compiled
      end

      # A directory, not a pattern, so {.check!}'s glob refusals do not apply:
      # `*` in a directory name is just a character. Kept as written, `~/` and
      # all, so the classifier expands it against its own injected home.
      def self.relation(pattern, path: nil)
        raise malformed(RELATED, pattern, "must be a string", path:) unless pattern.is_a?(String)
        raise malformed(RELATED, pattern, "must be readable text", path:) unless Sensitivity.readable?(pattern)
        raise malformed(RELATED, pattern, UNSPECIFIC, path:) if pattern == Sensitivity::TILDE
        raise malformed(RELATED, pattern, RELATED_SHAPE, path:) unless pattern.start_with?(HOME, ROOT)

        directory = pattern.delete_suffix(ROOT)
        raise malformed(RELATED, pattern, UNSPECIFIC, path:) if ["", Sensitivity::TILDE].include?(directory)
        raise malformed(RELATED, pattern, UNCLEAN_DIRECTORY, path:) if unclean_directory?(directory)

        directory.dup.freeze
      end

      def self.unclean_directory?(directory) = directory.split(ROOT, -1).drop(1).intersect?(UNCLEAN_SEGMENTS)

      def self.located(key, pattern, path: nil)
        level, reason = VERDICTS.fetch(key)
        return Rule.homed(pattern.delete_prefix(HOME).freeze, level:, reason:) if pattern.start_with?(HOME)
        return rooted(key, pattern, level:, reason:, path:) if pattern.start_with?(ROOT)
        raise malformed(key, pattern, "is #{SHAPES}", path:) if pattern.include?("/")

        Rule.named(pattern.dup.freeze, level:, reason:)
      end

      def self.rooted(key, pattern, level:, reason:, path: nil)
        exemption = key == EXEMPT
        raise malformed(key, pattern, DIRECTORY, path:) if exemption && pattern.end_with?(ROOT)

        Rule.rooted(literal(pattern).freeze, level:, reason:, exact: exemption)
      end

      # The path between the anchor and a directory's trailing separator.
      def self.literal(pattern) = pattern.delete_prefix(ROOT).delete_suffix(ROOT)

      # The unbounded list caught `*` and missed `.*`, which ungated every
      # dot-named credential in one line. Enumerating spellings cannot close
      # that, so an exemption is judged by what it LIFTS, and more than one
      # built-in entry refuses. That caps one pattern; it caps nothing across
      # the table (see the class comment).
      def self.lifted_by(exemption)
        Sensitivity::GATED.select { |gated| exemption.lifts?(gated, PROBE) }
      end

      def self.lifts_project_ruby?(exemption) = exemption.lifts?(Sensitivity::PROJECT_RUBY, PROBE)

      def self.wholesale(lifted)
        format(WHOLESALE, count: lifted.size, entries: lifted.map { |gated| gated.label.inspect }.join(", "))
      end

      # A pattern that survives compilation and then raises inside
      # `File.fnmatch?` breaks every LATER call rather than its own, so one line
      # in a committed config would crash the gate for good. Refused here, where
      # the refusal names the file.
      def self.check!(key, pattern, path: nil)
        raise malformed(key, pattern, "must be a string", path:) unless pattern.is_a?(String)
        raise malformed(key, pattern, "must be matchable text", path:) unless Sensitivity.readable?(pattern)
        raise malformed(key, pattern, "must not be blank", path:) if Blankness.blank?(pattern)
        raise malformed(key, pattern, "matches everything", path:) if unbounded?(key, pattern)
        raise malformed(key, pattern, "an unclosed [", path:) if unclosed_bracket?(pattern)
        raise malformed(key, pattern, LITERAL, path:) if unmatchable_home?(pattern) || unmatchable_root?(pattern)
      end

      # `File.fnmatch?` reads an unclosed `[` as matching nothing, so the rule
      # would sit in the config and never fire.
      def self.unclosed_bracket?(pattern) = pattern.match?(UNCLOSED_BRACKET)

      def self.unmatchable_home?(pattern)
        return false unless pattern.start_with?(HOME)

        unclean?(pattern.delete_prefix(HOME))
      end

      # A doubled separator is refused whole, because stripping the anchor and
      # the trailing separator from `//` would leave the root itself.
      def self.unmatchable_root?(pattern)
        return false unless pattern.start_with?(ROOT)

        pattern.include?("#{ROOT}#{ROOT}") || unclean?(literal(pattern))
      end

      def self.unclean?(subtree)
        subtree.match?(GLOB_METACHARACTERS) || subtree.split(File::SEPARATOR, -1).intersect?(UNCLEAN_SEGMENTS)
      end

      # `denied = "*.secret"` -- a single value where the shape is a list.
      #
      # @return [Config::Refusal]
      def self.not_a_list(key, patterns, path: nil)
        Config::Refusal.new("#{key} is a list of patterns, got #{patterns.class}",
                            path:, table: TABLE, key:, value: patterns)
      end

      # A pattern that can never match anything, which is the same failure as an
      # entry nobody wrote. `config/secrets/prod.key` lands here on purpose: a
      # path-shaped pattern with no anchor could mean from the root or from any
      # directory, and a reader of the config cannot tell which.
      #
      # @return [Config::Refusal]
      def self.malformed(key, pattern, detail, path: nil)
        Config::Refusal.new("#{key} #{detail}: #{pattern.inspect}", path:, table: TABLE, key:, value: pattern)
      end

      # `exempt` is the one key that SUBTRACTS, so a wildcard there is not a
      # widening: `exempt = ["*"]` turns the entire gated half off in one line,
      # and `exempt = ["~/"]` compiles to the whole home tree. The same patterns
      # under `denied` or `gated` can only ever add, so they stay legal.
      def self.unbounded?(key, pattern) = key == EXEMPT && UNBOUNDED.include?(pattern)

      private_class_method :compile, :rule, :relation, :unclean_directory?, :located, :rooted, :literal, :lifted_by,
                           :wholesale, :lifts_project_ruby?, :check!, :unbounded?, :unmatchable_home?,
                           :unmatchable_root?, :unclean?, :not_a_list, :unclosed_bracket?

      # Validated in the constructor too, {Config::Answers}' precedent: a value
      # built by hand carries rules that never came through {.from}.
      def initialize(denied: [], gated: [], exempt: [], related: [])
        super(denied: settled(DENIED, denied), gated: settled(GATED, gated), exempt: settled(EXEMPT, exempt),
              related: settled(RELATED, related))
      end

      # Whether any pattern here needs a project root to mean anything.
      def rooted? = [*denied, *gated, *exempt].any?(&:rooted?)

      # The half of the directory refusal this table cannot make itself: it
      # makes no syscall, so whether `/fixtures` is a directory is the loader's
      # to answer.
      #
      # @param directory [#call] `anchored path -> Boolean`, relative to the root
      # @param path [String, nil] the config file, named in the refusal
      # @return [Rules] self
      # @raise [Config::Refusal] naming the first exemption that is a directory
      def exempting_files!(directory, path: nil)
        found = exempt.select(&:rooted?).find { |rule| directory.call(rule.under) }
        raise self.class.malformed(EXEMPT, found.label, DIRECTORY, path:) if found

        self
      end

      # {#exempting_files!}'s sibling for `related`. A missing entry passes,
      # as a missing exemption does. Home and its ancestors are refused here,
      # where the loader names home: the table itself does not know it.
      #
      # @param non_directory [#call] `expanded path -> Boolean`, true when
      #   something is there and it is not a directory
      # @param home [String] what a leading `~` expands to
      # @param path [String, nil] the config file, named in the refusal
      # @return [Rules] self
      # @raise [Config::Refusal] naming the first entry that holds home or is not a directory
      def relating_directories!(non_directory, home:, path: nil)
        home = Landing.lexical(home)
        expanded = related.to_h { |entry| [entry, entry.sub(Sensitivity::TILDE_SEGMENT) { home }] }
        unspecific = expanded.find { |_entry, absolute| Landing.under?(home, absolute) }
        raise self.class.malformed(RELATED, unspecific.first, UNSPECIFIC, path:) if unspecific

        found = expanded.find { |_entry, absolute| non_directory.call(absolute) }&.first
        raise self.class.malformed(RELATED, found, NOT_DIRECTORY, path:) if found

        self
      end

      private

      # Re-frozen rather than stored as handed over: the caller's Array is theirs
      # to keep mutating, and this value rides inside a frozen {Sensitivity}.
      def settled(key, rules)
        rules.map { |rule| rule.is_a?(Rule) ? rule : self.class.send(:rule, key, rule) }.freeze
      end

      EMPTY = new.freeze
      private_constant :EMPTY
    end

    # Off limits: not approvable, not liftable, so each entry is as narrow as it
    # can be while still naming the whole secret.
    DENIED = [
      # Unambiguous. Matched wherever they sit, because an absolute path into
      # another user's home -- `/root/.ssh/id_rsa`, a mounted backup -- is still
      # a private key, and a home-anchored table only ever saw one home.
      Rule.within(".ssh", name: "id_*", except: "*.pub", level: :denied, reason: :protected),
      Rule.within(".gnupg", level: :denied, reason: :protected),
      Rule.within(".aws", name: "credentials", level: :denied, reason: :protected),
      Rule.within(".password-store", level: :denied, reason: :protected),
      Rule.named(".netrc", level: :denied, reason: :protected, variants: true),
      Rule.named("*.kdbx", level: :denied, reason: :protected),
      # The password hashes, the copies the system keeps of them, and the sudo
      # policy. Anchored at `/` rather than matched by name, so a checkout's own
      # `etc/shadow` stays readable.
      *%w[/etc/shadow /etc/gshadow /etc/shadow- /etc/gshadow- /etc/sudoers /etc/sudoers.d]
        .map { |path| Rule.absolute(path, level: :denied, reason: :system) },
      # Ambiguous, so anchored under home: `config`, `config.json`, `Cookies`
      # and `key4.db` are all plausible names in a checkout, and every profile
      # layout holding these puts them under `$HOME`.
      Rule.homed(".config/gh/hosts.yml", level: :denied, reason: :protected),
      # With the name glob, so the temp file a save renames into place is covered too.
      Rule.homed(".config/lain", name: "provider.env*", level: :denied, reason: :protected),
      Rule.homed(".docker/config.json", level: :denied, reason: :protected),
      Rule.homed(".kube/config", level: :denied, reason: :protected),
      Rule.homed("", name: "Cookies", level: :denied, reason: :protected),
      Rule.homed("", name: "Login Data", level: :denied, reason: :protected),
      Rule.homed("", name: "key4.db", level: :denied, reason: :protected)
    ].freeze

    NAME = NameRule.new.freeze

    # Worth asking about. A spurious match here costs one prompt, so these are
    # the half that widens.
    #
    # It was sized for a world where a human is still asked, and an automatic
    # approver asks nobody: `cat config/master.key`, `.pgpass`, a shell history
    # and a bare `id_rsa` were each released verbatim by one. `*.key` is what
    # covers Rails' `config/master.key`, so there is no second entry for it.
    #
    # Names match case-SENSITIVELY. On Linux `server.KEY` is a different file,
    # but a toolchain that writes `.KEY` or `.PEM` still wrote a key, and on a
    # case-insensitive filesystem `CONFIG/MASTER.KEY` opens the lowercase one.
    # Those spellings are ordinary here today.
    #
    # {NAME} comes first, so a name that says the whole file is the secret
    # answers `named` even where an older entry also lists it; DENIED is
    # consulted before any of this, so it never lifts a denial.
    GATED = [
      NAME,
      *%w[.env .env.* .envrc *.pem *.p12 *.key *.keyring credentials.json credentials.yml.enc secrets.y*ml
          .git-credentials .npmrc .pypirc .gitconfig rclone.conf terraform.tfstate *.tfvars *_history
          .vault-token application_default_credentials.json passwords.txt]
        .map { |name| Rule.named(name, level: :gated, reason: :credential) },
      *%w[.pgpass .authinfo .msmtprc .fetchmailrc .htpasswd .vault_pass .vault-password .s3cfg .dockercfg]
        .map { |name| Rule.named(name, level: :gated, reason: :credential, variants: true) },
      # Not `variants:`, whose stem strip would read the AWS SDK's `boto3` as `.boto`.
      *%w[.boto .boto.* .boto~].map { |name| Rule.named(name, level: :gated, reason: :credential) },
      # A private key copied out of `.ssh`, which is where the DENIED rule
      # reaches. Gated rather than denied because outside `.ssh` the name is
      # ambiguous enough that a denial nobody can lift would be the wrong error.
      *%w[id_rsa* id_dsa* id_ed25519* id_ecdsa*]
        .map { |name| Rule.named(name, except: "*.pub", level: :gated, reason: :credential) },
      Rule.within(".gem", name: "credentials", level: :gated, reason: :credential),
      Rule.within(".cargo", name: "credentials.toml", level: :gated, reason: :credential),
      Rule.within(".terraform.d", name: "credentials.tfrc.json", level: :gated, reason: :credential),
      Rule.within(".ssh", name: "config", level: :gated, reason: :credential),
      Rule.within("keyrings", level: :gated, reason: :credential),
      # A key in `~/.ssh` need not be called `id_*`, which is all the denial
      # can name. Everything there but public keys and `known_hosts` is asked
      # about, the directory itself included.
      # One specimen per key type the `id_*` rows name, so a glob over any of
      # them is counted against the keys kept here under other names.
      Rule.homed(".ssh", except: "{*.pub,known_hosts}", level: :gated, reason: :credential,
                         specimens: %w[github_rsa github_dsa github_ecdsa github_ed25519]),
      Rule.homed(".azure", specimens: %w[msal_token_cache.json], level: :gated, reason: :credential),
      # The kubeconfig itself is denied, and a backup beside it is not the file
      # the denial names while holding the same cluster credentials.
      Rule.homed(".kube", name: "config*", specimens: %w[config.bak], level: :gated, reason: :credential),
      *%w[Downloads Documents Desktop Pictures]
        .map { |dir| Rule.homed(dir, level: :gated, reason: :out_of_scope) },
      # The process filesystem, and these two files only. MEASURED, not
      # reasoned about: a canary key set on the session was read straight back
      # out of a child's own `/proc/self/environ`. {Exec::ChildEnv} now
      # withholds a secret-shaped name the session merely inherited, but a key
      # lent on purpose still lands there, and so does every secret of any
      # other same-user process this one can see. So this is a live credential
      # read rather than a theoretical one, and `credential` is its true reason.
      #
      # `cmdline` is here on its own measurement: it is mode 444 and owned by
      # the reader, so a same-user process invoked with `--api-key=...` hands
      # its whole argv to anything that opens it -- verified on this box with a
      # canary argument. Lain deliberately keeps its own key OFF argv
      # (`up.rb`, `pane_command.rb`, `docker.rb` all say so), so what this
      # guards is the OTHER processes a session can see, not one of ours.
      #
      # GATED and not DENIED, on this tier's own criterion: someone debugging
      # their own process may legitimately read an environ, and being wrong
      # costs one prompt. Nothing here claims all of `/proc` is off limits --
      # `maps` leaks address-space layout rather than credentials and is
      # deliberately untouched, because no tier moves on an unmeasured argument.
      #
      # {Rule.within} matches a `proc` SEGMENT anywhere, so `vendor/proc/environ`
      # in a checkout is gated too. Over-broad, failing closed, one prompt --
      # which is the bargain this whole half of the table is written on.
      *%w[environ cmdline]
        .map { |name| Rule.within("proc", name:, level: :gated, reason: :credential) },
      # A repository's own config, which routinely carries a token inside a
      # remote URL (`https://x-access-token:TOKEN@host/...`). `.gitconfig` was
      # already gated for that shape and this was not, which was an asymmetry in
      # the table rather than a considered position. Anchored on the `.git`
      # SEGMENT, on {Rule.within}'s shape, because a bare `config` basename is a
      # plausible name in any checkout.
      Rule.within(".git", name: "config", level: :gated, reason: :credential)
    ].freeze

    # Lockfiles, whose checksum values the entropy detector cannot tell from a
    # token. Ordinary, and after every gated rule, so a name or a config that
    # gates one still wins. For them only, {Regions.detect} lifts the entropy arm
    # and an assignment's value-shape half, for a value behind a checksum key.
    CHECKSUMS = %w[Gemfile.lock Cargo.lock package-lock.json yarn.lock pnpm-lock.yaml poetry.lock Pipfile.lock
                   composer.lock go.sum uv.lock flake.lock Package.resolved mix.lock pubspec.lock deno.lock go.work.sum
                   .terraform.lock.hcl].map { |name| Rule.named(name, level: :ordinary, reason: :checksums) }.freeze
    RAISED_BY_A_CHECKOUT_NAME = %i[none checksums].freeze

    # The project's own Ruby, which a later launch evaluates. The trust digest
    # is the control; this makes a model write to it visible to a human as it
    # happens, and a read of its helpers too, since they may hold what the human
    # typed. The config itself reads freely because the model is sent there for
    # the project's settings; any write to it, a `bash` one included, is held
    # by {Policy::Writes}, which asks of the call what a path cannot say.
    # Only exists where a root does: a classifier with none has no project.
    PROJECT_RUBY_FILES = ["config.rb", *[ProjectDir.services, ProjectDir.summarizers].map { File.basename(_1) }]
                         .map(&:freeze).freeze
    PROJECT_RUBY = Rule.rooted(ProjectDir.join.freeze, level: :gated, reason: :protected, exact: false, name: "*.rb",
                                                       specimens: PROJECT_RUBY_FILES).freeze
    # That one file only: a nested `config.rb` is no project config.
    PROJECT_CONFIG = Rule.rooted(ProjectDir.join("config.rb").freeze, level: :ordinary, reason: :none,
                                                                      exact: true).freeze

    # What lain keeps of every session and every human decision; a trust mark
    # written by the model would grant it trust. The rest of the state home
    # stays readable: the spill home, the epic home and a child's checkout are
    # where an agent is sent to read.
    OWN_RECORDS = %w[sessions queue trust grants improvements.ndjson].freeze

    Records = Data.define(:state, :config)

    # Lain's own records and the user's config, as gated rules, compiled once
    # per {Paths} so a classifier built per call does not rebuild them.
    class Records
      # An empty key names the kind's own directory rather than one project's.
      EVERY_KEY = ""

      # @param paths [Paths] whose state and config homes hold them
      # @param states [Array<String>] further spellings of the records, where
      #   a link lands; this class makes no syscall, so a caller that may
      #   resolves them
      # @param files [Array<String>] further spellings of the user's config
      # @return [Records]
      def self.of(paths, states: [], files: [])
        containers = OWN_RECORDS.map { |kind| paths.container(kind, key: EVERY_KEY) }
        new(state: gated([*containers, *states]), config: gated([paths.user_config, *files]))
      end

      def self.gated(paths)
        paths.map { Landing.lexical(_1) }.uniq.map { Rule.absolute(_1, level: :gated, reason: :lain_records) }.freeze
      end

      private_class_method :gated
    end

    # The Null Object at the end of the chain, so no caller and no branch here
    # asks whether a rule was found.
    ORDINARY = Rule.new(level: :ordinary, reason: :none, under: nil, inside: nil, name: nil, except: nil)

    # GATED split by what a home-anchored exemption may reach beneath its path.
    CREDENTIALS, PERSONAL = GATED.partition(&:credential?).map(&:freeze)

    # A path this classifier cannot read. GATED and not ordinary: gated reaches
    # a human and is liftable, which is the right posture for input nobody can
    # parse.
    MALFORMED = Verdict.new(level: :gated, reason: :malformed)
    # A directory the rules cannot read is walked rather than trusted, and a
    # walk treats this mark as gained on whichever side it appears.
    UNREADABLE_MARKS = [:unreadable].freeze

    ROOT = "/"
    TILDE = "~"
    NUL = "\0"
    # A leading `~`, `~/` or `~someone/`. Rewritten to the INJECTED home by pure
    # string substitution -- never `File.expand_path`, which resolves a named
    # tilde through getpwnam and is a socket to nscd on an SSSD or LDAP-backed
    # host (`Approval::Root`). Another user's `~/.ssh/id_rsa` is unambiguously
    # a secret, so treating every tilde as home widens in the safe direction.
    TILDE_SEGMENT = %r{\A~[^/]*(?=/|\z)}

    # The two inputs that get past a String check and then raise: a NUL byte
    # (`ArgumentError` out of {Landing.lexical} and `File.fnmatch?`) and a
    # non-ASCII-compatible encoding (`Encoding::CompatibilityError`, which is NOT
    # an ArgumentError, so no rescue would catch it). {Approval::Root#contains?}
    # rescues the same pair, and the `&&` order matters: `include?` on a UTF-16
    # String raises the very error being tested for.
    def self.readable?(text)
      text.encoding.ascii_compatible? && text.valid_encoding? && !text.include?(NUL) && Utf8.bytes?(text)
    end

    # A readable path relabelled UTF-8, the one encoding this class compares
    # in, so a binary listing name and a UTF-8 root always compare. Its rules'
    # patterns stay compiled for it, and ASCII, which most paths are, is
    # returned as it is, since classify runs per name.
    #
    # @param text [String] readable, see {.readable?}
    # @return [String]
    def self.text_of(text)
      text.ascii_only? || text.encoding == Encoding::UTF_8 ? text : text.dup.force_encoding(Encoding::UTF_8)
    end

    # A home of "" (HOME unset) or "/" (Docker's default when the uid has no
    # /etc/passwd entry) builds prefixes like "//.ssh" that match nothing,
    # silently disabling every home-anchored rule below. A cwd of "/" is fine,
    # so only `home` is declared.
    #
    # Judged on the ANCHORED path rather than the argument as written, exactly
    # as the guard clause it replaces was -- which is also why the message now
    # reports the anchored form: `"/./"` and `"/"` are one home, and saying so
    # is the more useful of the two answers.
    declare do
      attribute :home
      validates :home, exclusion: { in: [ROOT], message: "must not be the filesystem root, got %<value>p" }
    end

    # @param home [String, Pathname] the user's home directory, INJECTED -- never read from ENV here
    # @param cwd [String, Pathname] what a relative path resolves against, also injected
    # The order is the precedence. A home-anchored exemption appears TWICE:
    # exactly at its path before every built-in gated entry, so `~/.gitconfig`
    # lifts that file, and as a subtree after the credential entries but before
    # the personal directories, so `~/Downloads` opens the directory while
    # `~/Downloads/.env` and `~/src/app/config/master.key` still gate. A
    # project-anchored exemption is one file, so it appears only the first time.
    #
    # @param rules [Rules] what this project added, and what it exempted
    # @param root [String, Pathname, nil] the project root a `/`-anchored
    #   pattern is read from. Optional only while `rules` anchors nothing
    #   there: a denial anchored on no root would match nothing, in silence.
    # @param records [Records, nil] lain's own config and records; nil reads
    #   the XDG defaults under `home`
    def initialize(home:, cwd:, rules: Rules.empty, root: nil, records: nil)
      @home = anchor(:home, home)
      @cwd = anchor(:cwd, cwd)
      self.class.check!(home: @home)
      anchored_root = project_root(root, rules)
      @anchors = Anchors.new(home: @home, root: anchored_root, base: anchored_root || @cwd)

      records ||= Records.of(Paths.new(env: { "HOME" => @home }))
      @rules = ordered(rules, records)
      @added = added(rules, records)
      @related = rules.related.map { |entry| lexical(entry).freeze }.freeze
      freeze
    end

    # What the rules read of a directory's own path, so a name spelled through
    # a link can be told from the same file by its real name: a rule that
    # marks the link's spelling and not the landing's may judge the two apart.
    # A mark is a rule's place in this classifier's list, with the directory's
    # depth for an ancestor of an anchored path: it names no path and no rule,
    # and means something only when compared with another mark from here.
    #
    # @param path [String] an absolute directory, as spelled
    # @return [Array<Integer, Array<Integer>, Symbol>] frozen, of frozen marks;
    #   1 per rule, so a walk needs 1 pass per mark, never per set of them
    def marks(path) = marked(path) { true }

    # The marks of the rules that lift a verdict, which a name spelled through
    # a link escapes when only its landing's real path carries them.
    #
    # @param path [String] an absolute directory, as spelled
    # @return [Array] frozen; see {#marks}
    def lifts(path) = marked(path) { _1.is_a?(Rule) && _1.reason == :exempt }

    # @param path [String, Pathname] a path as it was written, not as it resolves
    # @param within [String, nil] the call's own cwd. A leased worker or
    #   `/mode plan` runs in a checkout outside the root, and directory names
    #   below it count as they do below the root.
    # @return [Verdict] never nil
    # @raise [ArgumentError] when `path` is not path-shaped at all -- see {#text!}
    def classify(path, within: nil) = verdict_for(text!(path), within)

    # @return [String] the cleaned absolute directory a relative path resolves against
    attr_reader :cwd

    # Everything {#classify} answers from besides the built-in tables, which live in lain's source:
    # the anchors and what the project and the records added. Pure string work, so nothing on disk is covered.
    #
    # @return [String] a blake3 content address
    def digest
      Canonical.digest(home: @home, cwd: @cwd, root: @anchors.root, related: @related,
                       added: @added.transform_values { |rules| rules.map(&:to_h) })
    end

    # Whether binding a directory would make visible a path a denied or gated rule names: the directory is one such
    # path, lies inside it, or is an ancestor holding it. Read from the same rules {#classify} walks, so a rule added
    # there changes this answer too. A whole-subtree rule or one that reads a segment reaches what lies inside it; a
    # rule that names a file or a name glob reaches only the directories above it.
    #
    # @param dir [String, Pathname] an absolute directory, as written
    # @return [Boolean] true for a path that cannot be read, which fails closed
    def exposes?(dir)
      clean = lexical(Sensitivity.text_of(text!(dir)))
      segments = clean.split(File::SEPARATOR)
      @rules.any? { |rule| !rule.verdict.ordinary? && shows?(rule, clean, segments) }
    rescue ArgumentError, EncodingError
      true
    end

    def denied?(path) = classify(path).denied?
    def gated?(path) = classify(path).gated?

    # Whether {Regions.detect} may read `path`'s bytes as a lockfile's.
    #
    # @param path [String, Pathname] as on {#classify}
    # @param within [String, nil] as on {#classify}
    # @return [Boolean]
    def checksums?(path, within: nil) = classify(path, within:).reason == :checksums

    # Whether `path` lies under a `related` directory, whose flagged regions
    # {Middleware::RedactSecretReads} masks without asking. Unreadable answers
    # false, which asks.
    #
    # @param path [String, Pathname] as on {#classify}
    # @return [Boolean]
    def related?(path) = under_related?(text!(path))

    # {#related?} plus the related directory itself, which a walk may name
    # even though masking treats it as no file.
    #
    # @param path [String, Pathname] as on {#classify}
    # @return [Boolean]
    def in_related_tree?(path) = under_related?(text!(path), itself: true)

    # @return [Array<String>] each related directory, absolute and expanded, as {#related?} matches it
    def related_directories = @related

    private

    def added(rules, records)
      { denied: rules.denied, gated: rules.gated, exempt: rules.exempt, state: records.state,
        config: records.config }.freeze
    end

    def shows?(rule, clean, segments)
      case rule.mark(clean, @anchors, segments)
      when :ancestor, :segment then true
      when :under then rule.name.nil?
      else false
      end
    end

    def marked(path)
      given = text!(path)
      return UNREADABLE_MARKS unless Sensitivity.readable?(given)

      clean = lexical(Sensitivity.text_of(given))
      segments = clean.split(File::SEPARATOR)
      @rules.each_with_index.filter_map do |rule, index|
        kind = yield(rule) && rule.mark(clean, @anchors, segments)
        kind == :ancestor ? [index, segments.size].freeze : kind && index
      end.freeze
    rescue ArgumentError, EncodingError
      UNREADABLE_MARKS
    end

    # The line this class draws, and it has two sides. A wrong TYPE is the
    # caller's bug and is loud. Malformed BYTES are hostile data and fail closed
    # at {MALFORMED}. `path.to_s` used to erase the difference and answer
    # `:ordinary` for both, which is fail-OPEN on a type error.
    def text!(path)
      text(path) || raise(ArgumentError, "a path must be a String or a Pathname, got #{path.inspect}")
    end

    def text(value)
      return value if value.is_a?(String)

      converted = value.respond_to?(:to_path) ? value.to_path : nil
      converted.is_a?(String) ? converted : nil
    end

    def verdict_for(path, within)
      return MALFORMED unless Sensitivity.readable?(path)

      clean = lexical(Sensitivity.text_of(path))
      base = File.basename(clean)
      segments = clean.split(File::SEPARATOR)
      verdict = @rules.find { |rule| rule.matches?(clean, @anchors, base, segments) }.verdict
      RAISED_BY_A_CHECKOUT_NAME.include?(verdict.reason) && named_within?(clean, within) ? NAME.verdict : verdict
    rescue ArgumentError, EncodingError
      # Defence in depth, {Approval::Root#contains?}'s posture: `readable?`
      # takes the two inputs we know of, and unresolvable is exactly the case
      # that must not be waved through.
      MALFORMED
    end

    def under_related?(written, itself: false)
      return false unless Sensitivity.readable?(written)

      clean = lexical(Sensitivity.text_of(written))
      @related.any? { |directory| Landing.under?(clean, directory) && (itself || clean != directory) }
    rescue ArgumentError, EncodingError
      false
    end

    def named_within?(clean, within)
      checkout = within && checkout_anchors(within)
      !checkout.nil? && NAME.matches?(clean, checkout)
    end

    # Only a cwd outside the base adds one: below it, its names are already
    # read, and at or above it, they are where the project sits.
    def checkout_anchors(within)
      cwd = anchor(:within, within)
      prefix = @anchors.base_prefix
      return nil if "#{cwd.chomp(ROOT)}#{ROOT}".start_with?(prefix) || prefix.start_with?("#{cwd.chomp(ROOT)}#{ROOT}")

      @anchors.with(base: cwd)
    end

    # Lain's records and the user's config come before every exemption: the
    # only exempt list is a project's, and a checkout must not open either.
    def ordered(rules, records)
      [*DENIED, *project_ruby(@anchors), *rules.denied, *records.state, *records.config, *rules.exempt.map(&:exactly),
       *CREDENTIALS, *rules.exempt.select(&:homed?), *PERSONAL, *rules.gated, *CHECKSUMS, ORDINARY].freeze
    end

    def project_ruby(anchors) = anchors.root.nil? ? [] : [PROJECT_CONFIG, PROJECT_RUBY]

    def project_root(root, rules)
      return anchor(:root, root) unless root.nil?
      raise ArgumentError, "root is required: this project's `sensitivity` config anchors a pattern on it" \
        if rules.rooted?

      nil
    end

    # An anchor that is not absolute cannot anchor anything, so it is refused
    # rather than quietly producing a table that matches nothing.
    def anchor(name, value)
      given = text(value)
      raise ArgumentError, "#{name} must be an absolute path, got #{value.inspect}" \
        unless given&.start_with?(ROOT) && Sensitivity.readable?(given)

      # Cleaned directly rather than through {#lexical}, which reads `@cwd` --
      # not yet set while this is anchoring `home`.
      Landing.lexical(Sensitivity.text_of(given)).dup.freeze
    end

    # {Landing.lexical}, not `File.expand_path`: pure string work that leaves a
    # leading `~` alone. Every path here is held as UTF-8, see {.text_of}.
    def lexical(path) = Landing.lexical(rooted(path))

    # Two rewrites, both pure string work: a leading tilde becomes the injected
    # home ({TILDE_SEGMENT}), and anything still relative resolves against the
    # injected cwd. {Approval::Escalation::Triage} classifies bash argv, where
    # relative is the norm, and leaving each caller to normalize first would be
    # three copies of one rule -- the drift this chunk exists to prevent. Nothing
    # is expanded, nothing stat'ed.
    def rooted(path)
      return path.sub(TILDE_SEGMENT) { @home } if path.start_with?(TILDE)
      return path if path.start_with?(ROOT)

      "#{@cwd}/#{path}"
    end
  end
end
