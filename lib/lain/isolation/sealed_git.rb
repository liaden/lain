# frozen_string_literal: true

module Lain
  module Isolation
    # How lain's own git runs in a tree a child wrote, over a {Checkout} that already pins which repository it
    # reads. The programs a repository can name are pinned off, and a command that compares file content reads no
    # attributes, so none selects a filter: a name cannot be pinned off before it is known, but a filter nothing
    # selects never runs. The drivers the config does name are blanked too, because `info/attributes` is still read.
    #
    # What that costs: content is compared as raw bytes, and {Changes} settles what a conversion alone changed. A file
    # a filter driver wrote since the cut reads as changed, and its tree is kept.
    #
    # A command that writes a tree, such as a rebase or checkout, still applies the attributes and the drivers of
    # the pinned config: without them it would write content the project cannot read. A child may SELECT a driver
    # that config names there, but not name one; under no box it writes all the user can, so drivers bound nothing.
    module SealedGit
      PINS = [*Checkout::FSMONITOR_OFF, "core.untrackedCache=false", "core.attributesFile=/dev/null",
              "submodule.recurse=false", "status.submoduleSummary=false", "core.sshCommand=false",
              "log.showSignature=false", "gpg.program=false", "gpg.openpgp.program=false",
              "gpg.ssh.program=false", "gpg.ssh.defaultKeyCommand=false", "gpg.x509.program=false"].freeze
      HOOKS_OFF = ["core.hooksPath=/dev/null"].freeze

      # Last over a caller's own env, as is whatever pins the repository.
      DROPPED = %w[GIT_SSH GIT_EXTERNAL_DIFF GIT_ATTR_SOURCE GIT_CONFIG_PARAMETERS].to_h { [_1, ""] }.freeze
      UNSET = GitEnv.ambient(env: DROPPED).freeze
      SEALED_ENV = { **UNSET, "GIT_NO_REPLACE_OBJECTS" => "1", "GIT_SSH_COMMAND" => "false" }.freeze
      LOCATION = %w[GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE].freeze
      COUNT = "GIT_CONFIG_COUNT"
      ATTR_SOURCE = "GIT_ATTR_SOURCE"

      # Conversion is off as well as attributes: with a `-text` attribute unread, `core.autocrlf` would hide a
      # line ending change, and the tree holding it would be removed as clean.
      RAW_PINS = ["core.autocrlf=false"].freeze

      # The empty tree by object format, each an id git knows without the object existing.
      EMPTY_TREES = { "sha1" => "4b825dc642cb6eb9a060e54bf8d69288fbee4904",
                      "sha256" => "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321" }.freeze

      # git's own options that stand before the subcommand with their value in the next word. One missing here reads
      # its value as the subcommand, which is no known one and so is sealed whole.
      VALUED = %w[-c -C --namespace --exec-path --config-env --attr-source].freeze

      # Commands that compare no file with the index and draw no diff, so no attribute can reach a driver. Every
      # command outside this list and {WRITERS} is taken to: even `write-tree` runs a clean filter over a file
      # whose stat is too new to trust.
      QUERIES = %w[cat-file clone commit-tree config fetch for-each-ref ls-tree merge-base rev-list rev-parse
                   show-ref symbolic-ref update-ref worktree].freeze

      WRITERS = %w[am apply checkout cherry-pick clean commit merge read-tree rebase reset restore revert
                   switch].freeze

      # A submodule is never entered: its config is the child's, and `.gitmodules` could ask for it unless the
      # command line says otherwise.
      DRAWN = %w[--no-ext-diff --no-textconv].freeze
      FLAGS = { "status" => %w[--ignore-submodules=all], "blame" => %w[--no-textconv], "grep" => %w[--no-textconv],
                **%w[diff diff-files diff-index].to_h { [_1, ["--ignore-submodules=all", *DRAWN]] },
                **%w[log show diff-tree].to_h { [_1, DRAWN] } }.freeze

      # Commands that start a program the config or a submodule names and no pin reaches, and the options that
      # ask any other for one, by every abbreviation git takes.
      REFUSED = %w[archive difftool mergetool submodule].freeze
      ASKED = /\A--(?:textc(?:o(?:nv?)?)?|ext-d(?:i(?:ff?)?)?)\z/
      ASKED_OF_CAT_FILE = /\A--(?:t(?:e(?:x(?:t(?:c(?:o(?:nv?)?)?)?)?)?)?|fi(?:l(?:t(?:e(?:rs?)?)?)?)?)\z/
      RUNS_PROGRAMS = "lain does not run `git %<words>s` here: it runs programs the repository names"

      # git config exits 1 when no key matches. Any other failure answers for the command, which is never run.
      LISTED = [0, 1].freeze
      LISTING = '^(filter\.|extensions\.objectformat$|core\.(autocrlf|eol)$)'
      FILTER = /\Afilter\..*\.(?:clean|smudge|process)\z/mn
      REQUIRED = /\Afilter\..*\.required\z/mn
      GITLINK = /\A160000 \h+ \d+\t(.+)\z/mn
      ENV_HELD = Checkout.unreplaced
      private_constant :ENV_HELD, :PINS, :DROPPED, :UNSET, :SEALED_ENV, :LOCATION, :COUNT, :ATTR_SOURCE, :RAW_PINS,
                       :EMPTY_TREES, :VALUED, :QUERIES, :WRITERS,
                       :DRAWN, :FLAGS, :REFUSED, :ASKED, :ASKED_OF_CAT_FILE, :RUNS_PROGRAMS, :LISTED, :LISTING,
                       :FILTER, :REQUIRED, :GITLINK

      # @param listed [String] what `ls-files --stage -z` printed
      # @return [Array<String>] each gitlink's path
      def self.gitlinks(listed) = listed.b.split("\0").filter_map { |line| line[GITLINK, 1] }

      # @param top [String] a working tree
      # @param gitlink [String] a path in it
      # @return [Boolean] whether anything but an empty directory stands there
      def self.populated?(top, gitlink)
        path = File.join(top.b, gitlink)
        File.symlink?(path) || (File.exist?(path) && !Dir.empty?(path))
      end

      # @return [Array<String>] the `key=value` config every sealed git runs under, for a caller that spells its
      #   own `-c` options
      def self.pins = [*PINS, *HOOKS_OFF]

      # @param format [String] the repository's object format, whose empty tree is the attribute source
      # @return [Hash{String => String}] the env that keeps a git a caller spawns itself from a replace ref, a graft,
      #   and an attribute that selects a filter driver
      def self.env(format: "sha1")
        { **ENV_HELD, ATTR_SOURCE => EMPTY_TREES.fetch(format) { EMPTY_TREES.fetch("sha1") } }.freeze
      end

      # @param attributes [Boolean] whether the attribute source is emptied too; `git apply` dies on one, so it
      #   asks for the blank drivers alone
      # @return [Hash] {Checkout#run}'s keywords for a tree write that must put back a raw snapshot's bytes
      # @raise [Checkout::Failed] when git could not list the filters, since a missed name is a program that runs
      def raw(attributes: true)
        listing = filter_listing
        raise Checkout::Failed, failure(["config"], listing) unless LISTED.include?(listing.exitstatus)

        env = raw_env(listing, {})
        { env: attributes ? env : env.except(ATTR_SOURCE), pins: RAW_PINS }
      end

      # @param entries [Array<Changes::Entry>] files whose raw bytes are not their blobs'
      # @return [Boolean] whether git's built-in conversions account for every one
      def converted?(entries) = conversion(@listing || filter_listing).settles?(entries)

      # @return [Boolean] whether the config names a filter driver
      def drivers? = conversion(@ahead = filter_listing).drivers.any?

      # @param names [Array<String>] paths in the tree
      # @return [Array<String>] those whose attributes choose a driver the config names
      def driven(names) = conversion(@listing || filter_listing).driven(names)

      private

      def conversion(listing)
        settings = LISTED.include?(listing.exitstatus) ? settings(listing) : []
        # Past this module's own pins and env, which would hold the scratch git dir to the lease's.
        Conversion.new(settings, format: object_format(listing), top: @env.fetch("GIT_WORK_TREE")) do |words, **options|
          Checkout.instance_method(:spawned).bind_call(self, *words, **options)
        end
      end

      def spawned(*words, env: {}, pins: [], **)
        at = subcommand_index(words)
        command = words[at]
        return unsealed(words) if unsealing?(command, words.drop(at + 1))

        sealed = [*PINS, *hook_pins]
        env = env.except(*LOCATION)
        return super(*words, env: { **env, **sealed_env(env) }, pins: [*sealed, *pins], **) unless raw?(command)

        listing = listed
        return listing unless LISTED.include?(listing.exitstatus)

        super(*flagged(words, at), env: { **env, **SEALED_ENV, **raw_env(listing, env) },
                                   pins: [*sealed, *RAW_PINS, *pins], **)
      rescue ArgumentError => e
        Checkout::Done.refused(e.message)
      end

      # Read for each command, but for the one {#drivers?} just read for.
      def listed
        @listing = @ahead || filter_listing
        @ahead = nil
        @listing
      end

      def subcommand_index(words)
        at = 0
        at += VALUED.include?(words[at]) ? 2 : 1 while words[at].to_s.start_with?("-")
        at
      end

      def unsealing?(command, words)
        options = words.take_while { _1 != "--" }
        REFUSED.include?(command) || options.grep(command == "cat-file" ? ASKED_OF_CAT_FILE : ASKED).any?
      end

      def unsealed(words) = Checkout::Done.refused(format(RUNS_PROGRAMS, words: words.join(" ")))

      # `reflog` takes a subcommand of its own, and a diff option only after it.
      def flagged(words, at)
        return words.dup.insert(at + 2, *DRAWN) if words[at] == "reflog" && words[at + 1] == "show"

        words.dup.insert(at + 1, *FLAGS.fetch(words[at], []))
      end

      def raw?(command) = !QUERIES.include?(command) && !WRITERS.include?(command)

      # {#raw} hands a writer its own attribute source through the caller's env.
      def sealed_env(env) = SEALED_ENV.merge(env.slice("GIT_ATTR_SOURCE").select { EMPTY_TREES.value?(_2) })

      def hook_pins = HOOKS_OFF

      # Ours after the caller's own, since git reads the last value of a key.
      def raw_env(listing, env)
        held = Integer(env[COUNT] || "0", 10)
        keyed = blanks(listing).each.with_index(held).flat_map do |(name, value), index|
          [["GIT_CONFIG_KEY_#{index}", name], ["GIT_CONFIG_VALUE_#{index}", value]]
        end
        { "GIT_ATTR_SOURCE" => empty_tree(listing), COUNT => (held + (keyed.size / 2)).to_s, **keyed.to_h }
      end

      # Each key the config sets is blanked itself: a blank driver section would still inherit the rest.
      def blanks(listing)
        names = settings(listing).map(&:first).uniq
        names.grep(FILTER).to_h { [_1, ""] }.merge(names.grep(REQUIRED).to_h { [_1, "false"] })
      end

      def empty_tree(listing)
        EMPTY_TREES.fetch(object_format(listing))
      end

      def object_format(listing)
        named = settings(listing).to_h["extensions.objectformat"].to_s.downcase
        EMPTY_TREES.key?(named) ? named : "sha1"
      end

      # A key set with no value, such as a bare `autocrlf`, is listed with no line for one.
      def settings(listing)
        listing.stdout.to_s.split("\0").map { |entry| entry.split("\n", 2).then { |key, value| [key, value] } }
      end

      # The object format rides along, so a raw command costs 1 spawn over its own.
      def filter_listing = spawned("config", "-z", "--get-regexp", LISTING)
    end
  end
end
