# frozen_string_literal: true

require "open3"
require "socket"

module Lain
  class Sensitivity
    module Secrets
      Identity = Data.define(:pairs, :aliasing, :restoring, :restoring_paths, :within) do
        # @param env [#[]] where HOME and USER are read
        # @param git [#call] answers a `git config` key with its value or nil
        # @param hostname [String]
        # @return [Identity]
        def self.current(env: ENV, git: method(:git_config), hostname: Socket.gethostname)
          git_keys = { "user.name" => "<lain:git-author>", "user.email" => "<lain:git-email>" }
          known = [[env["HOME"], Identity::HOME], [env["USER"], Identity::ACCOUNT], [hostname, Identity::HOST]]
          known += git_keys.map { |key, placeholder| [asked(git, key), placeholder] }
          new(pairs: ordered(known.map { |real, placeholder| [real.to_s.strip, placeholder] }))
        end

        # The process's own identity, read on first use and kept: the home,
        # account, host and git author do not change under a running process,
        # and every request body and tool call asks for it.
        #
        # @return [Identity]
        def self.session = Identity::SESSION.compute_if_absent(:current) { current }

        # A box without git has no author to hide, and must still start.
        def self.asked(git, key)
          git.call(key)
        rescue SystemCallError
          nil
        end

        def self.git_config(key)
          out, status = Open3.capture2(GitEnv::SPAWN, "git", "config", "--get", key, err: File::NULL)
          out if status.success?
        end

        def self.ordered(known)
          known.reject { _1.first.empty? }.each_with_index.sort_by { |(real, _), index| [-real.length, index] }
               .map(&:first).uniq(&:first)
        end

        # The account name matched anywhere, and HOME as a whole path, as
        # {#alias} matches it, so command output spells a path under HOME as a
        # read does. Every placeholder maps to itself in the same pass, so a
        # name a placeholder spells part of (an account called `lain`) never
        # rescans one.
        def self.within(pairs)
          named = pairs.to_h(&:reverse).slice(Identity::HOME, Identity::ACCOUNT)
          account, home = named.values_at(Identity::ACCOUNT, Identity::HOME)
          return Identity::Swap.over({}, boundary: false) unless account && account.length >= Identity::WITHIN_FLOOR

          held = pairs.flat_map { _1.last.scan(/<lain:[\w-]+>/) }.uniq.to_h { [_1, _1] }
          Identity::Swap.over(named.invert.merge(held), boundary: false, home:)
        end

        # Only what a home path may give back, the host as a whole segment's start, whatever the pattern matched.
        def self.paths(pairs)
          held = pairs.to_h(&:reverse)
          host = held.slice(Identity::HOST).to_h { |placeholder, real| ["/#{placeholder}", "/#{real}"] }
          Identity::Swap.over({ **held.slice(Identity::HOME, Identity::ACCOUNT), **host }, boundary: false)
        end

        private_class_method :asked, :git_config, :ordered

        # Every pattern is compiled here, once: building one per string cost
        # 13 ms on a 228 KB request body.
        def initialize(pairs:, **)
          shared = Ractor.make_shareable(pairs.map { |pair| pair.map(&:-@) })
          home = shared.to_h(&:reverse)[Identity::HOME]
          super(pairs: shared, aliasing: Identity::Swap.over(shared.to_h, boundary: true, home:),
                restoring: Identity::Swap.over(shared.to_h(&:reverse), boundary: false),
                restoring_paths: Identity.paths(shared), within: Identity.within(shared))
        end

        # @param text [String]
        # @return [String] real values as placeholders, whole words only
        def alias(text) = aliasing.call(text)

        # @param text [String]
        # @return [String] placeholders as the real values
        def restore(text) = restoring.call(text)

        # For a call whose text can leave the box: a name in a User-Agent or an email goes out as written.
        #
        # @param text [String]
        # @return [String] the placeholders of each home path as the real values, all else as written
        def restore_paths(text)
          text.gsub(Identity::HOME_PATH) { Regexp.last_match[:url] || restoring_paths.call(_1) }
        end

        # For command output and logs only: a file the model may edit must keep
        # whole-word matching, or an edit would write the placeholder into it.
        #
        # @param text [String]
        # @return [String] the account name as its placeholder wherever it occurs, inside a longer word too
        def alias_within_words(text) = within.call(text)
      end

      # The values that name the person and the box, each paired with a
      # placeholder. Longest value first, so the home path is replaced before
      # the account name inside it. The placeholders are namespaced because
      # ordinary text holds bare `<host>` and `<user>`, which a restore would
      # otherwise turn into the box's values.
      #
      # Reopened to hold the compiled swap and the session memo; YARD keeps
      # only this docstring.
      #
      # @!attribute [r] pairs
      #   @return [Array<Array(String, String)>] real value, placeholder
      # @!attribute [r] aliasing
      #   @return [Identity::Swap] real values to placeholders, whole words only
      # @!attribute [r] restoring
      #   @return [Identity::Swap] placeholders to real values
      # @!attribute [r] restoring_paths
      #   @return [Identity::Swap] what a home path may hold, to real values
      # @!attribute [r] within
      #   @return [Identity::Swap] the account name anywhere in a string
      class Identity
        SESSION = Concurrent::Map.new
        ACCOUNT = "<lain:user>"
        # Its own word, never `<lain:user>`: the account's /home path aliases to `/home/<lain:user>`, and
        # where HOME is elsewhere (a scratch HOME, macOS) that path must not restore into HOME.
        HOME = "/home/<lain:home>"
        HOST = "<lain:host>"
        # A short name inside a longer word is noise, not identity.
        WITHIN_FLOOR = 4

        # A word boundary, or a literal escape sequence such as `\n` written
        # out inside a string leaf holding JSON or source text, whose letter
        # would otherwise read as part of the word that follows.
        BEFORE = '(?:(?<!\w)|(?<=\\\\[ntrbf"\\\\/]))'

        # The rest of a word that is a URL or a query, matched first and kept, or its home path would be sent.
        # `data:` needs its comma, since a container volume may be called data; a later one starts its own
        # scan, or a run of them is quadratic.
        URL = %r{(?::(?:\\?/){2}|(?i:https?:[/\\]|\bmailto:|\bdata:(?:(?!\bdata:)[^,\s])*+,))[^\s"'`]*}

        # A shell operator ends it: `&&` and `&>` are not the `&` between a query's fields.
        QUERY = /(?:\?|(?<![&>])&[\w.-]*=|%\h{2})(?:[^\s"'`;|<>&]|&(?!&))*+/

        # A URL's path or a hostname before the head is not a home; a one-letter flag, `-I/home/...`, is glued to one.
        BEFORE_HOME = %r{(?:(?<![\w/.@])|(?<=\\[ntrbf"\\/])|(?<=\A-[A-Za-z]|[\s"'`]-[A-Za-z]))}

        # An address, `/home/<lain:home>@<lain:host>`, is not a path.
        HOME_EDGE = %r{(?!<lain:)(?=[/\s"'`:;|&<>,)\]\}\\*]|\.(?:[\s"'`)]|\z)|\z)}

        # A bare `~<lain:user>` is as likely a name as a home, so only one a path follows counts.
        TILDE = %r{(?:(?<=[\s"'`=:])|\A)~<lain:user>(?=/)}

        # An allowlist: a character that ends the path costs a later placeholder, one wrongly kept sends a name.
        HOME_PATH = %r{(?<url>#{URL}|#{QUERY})|(?:#{BEFORE_HOME}/home/<lain:(?:home|user)>#{HOME_EDGE}|#{TILDE})
                       (?:/(?:<lain:user>|(?<=/)<lain:host>|[\w./+-])*+)?}x

        # One table and its pattern, applied in one pass, so a placeholder a
        # value spells part of is never rescanned.
        #
        # @!attribute [r] pattern
        #   @return [Regexp, nil] nil when there is nothing to swap
        # @!attribute [r] table
        #   @return [Hash{String=>String}]
        Swap = Data.define(:pattern, :table) do
          # @param table [Hash{String=>String}]
          # @param boundary [Boolean] whether a match must be a whole word
          # @param home [String, nil] the real HOME among the table's keys, matched as a whole path only
          # @return [Swap]
          def self.over(table, boundary:, home: nil)
            return new(pattern: nil, table: Ractor.make_shareable(table)) if table.empty?

            words = [*whole(home), *named(table.keys - [home], boundary:)]
            new(pattern: Ractor.make_shareable(/#{words.join("|")}/), table: Ractor.make_shareable(table))
          end

          # Ended where {Identity#restore_paths} ends a home, so a sibling HOME's name prefixes
          # (`h-old` beside `h`) is never taken for HOME, and an outbound restore gives back what alias took.
          def self.whole(home) = home && "#{Identity::BEFORE}#{Regexp.escape(home)}#{Identity::HOME_EDGE}"

          def self.named(names, boundary:)
            return [] if names.empty?

            alternation = names.sort_by { -_1.length }.map { Regexp.escape(_1) }.join("|")
            [boundary ? "#{Identity::BEFORE}(?:#{alternation})(?!\\w)" : alternation]
          end
          private_class_method :whole, :named

          # Most strings hold none of the values, and a substring search per
          # value rejects them about 3 times faster than the pattern or a bare
          # alternation of the values does.
          #
          # @param text [String]
          # @return [String]
          def call(text) = pattern && table.each_key.any? { text.include?(_1) } ? text.gsub(pattern, table) : text
        end
      end
    end
  end
end
