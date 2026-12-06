# frozen_string_literal: true

module Lain
  module Sandbox
    class GhShim
      # The repository and branch a model's gh acts on, read by lain from the chat's root through a sealed, read-only
      # git, and never from the directory the model stands in: a repository the sandbox made anywhere under the root
      # can name a program for git to run, and the host gh would run it with the token.
      #
      # The words that go to gh are the model's own with its repo flags set aside and the resolved ones put in their
      # place, so what a human is asked about is what runs.
      class Repo
        # The repository or the branch cannot be named, so the call is refused.
        class Unresolved < Error; end

        REMOTE = %w[config --get remote.origin.url].freeze
        BRANCH = %w[symbolic-ref --short HEAD].freeze
        HEAD_FLAGS = %w[--head -H].freeze
        ADDRESS = %r{\A(?:[a-z+]+://)?(?:[^@/]+@)?(?<host>[^/:]+)(?::\d+)?[/:](?<slug>[\w.-]+/[\w.-]+?)(?:\.git)?/?\z}i
        SCHEME = %r{\A[A-Za-z][A-Za-z0-9+.-]*://}
        PLAIN = %r{\A[A-Za-z0-9_][\w./-]*\z}
        TARGETS = [%w[pr view], %w[pr diff], %w[pr checks]].freeze
        NO_URL = "gh names the url %<url>s, and a sandboxed gh takes a url only for a pull request or an issue of " \
                 "%<repo>s on %<host>s"
        BAD_BRANCH = "the checkout's branch %<name>s is not a plain branch name, so it is not given to gh"
        NO_ORIGIN = "the checkout has no origin remote on %<host>s to act on (it has %<url>s): name the repository " \
                    "with -R owner/repo"
        OTHER_HEAD = "the head of a pull request is the checkout's branch %<branch>s, and %<given>s was named"

        # @return [#out] what git is read through
        attr_reader :checkout

        # @param root [String] the chat's root, where git is read
        # @param host [String] the one host gh acts on
        # @param checkout [#out] answers `out(*git_words, error:)`; sealed over the root unless given
        def initialize(root:, host:, checkout: Isolation::Checkout.sealed(root))
          @host = host
          @checkout = checkout
        end

        # @param words [Array<String>] a model's words after "gh", which the allowlist took
        # @return [Array<String>] the words gh is run with
        # @raise [Unresolved] when the repository, the branch or a url cannot be named
        def argv(words)
          named, plain = Allowlist.repo_split(words)
          command, sub, *rest = plain
          slug = named || origin
          return [command, sub, *rest, *(slug unless Allowlist.positional_at(rest).any?)] if command == "repo"

          [command, sub, "-R", slug, *targeted([command, sub], numbered(rest, slug))]
        end

        private

        def targeted(verb, rest)
          return head(rest) if verb == %w[pr create]

          TARGETS.include?(verb) && Allowlist.positional_at(rest).empty? ? [branch, *rest] : rest
        end

        def head(rest)
          given, others = Allowlist.take_valued(rest, HEAD_FLAGS)
          current = branch
          raise Unresolved, format(OTHER_HEAD, branch: current, given: given.first) unless (given - [current]).empty?

          ["--head", current, *others]
        end

        def branch
          name = @checkout.out(*BRANCH, error: Unresolved).strip
          parts = name.split("/", -1)
          plain = name.match?(PLAIN) && parts.none? { _1.empty? || _1.start_with?(".") || _1.end_with?(".lock") }
          raise Unresolved, format(BAD_BRANCH, name: masked(name).inspect[0, 80]) unless plain && !name.include?("..")

          name
        end

        # A pull request or issue given by its url is given to gh by its number, once it is shown to be one of this
        # repository's.
        def numbered(rest, slug)
          at = Allowlist.positional_at(rest)
          rest.each_with_index.map { |word, i| at.include?(i) && word.match?(SCHEME) ? number_of(word, slug) : word }
        end

        def number_of(url, slug)
          found = %r{\Ahttps://#{Regexp.escape(@host)}/#{Regexp.escape(slug)}/(?:pull|issues)/(\d+)(?:[/?#]\S*)?\z}.match(url)
          raise Unresolved, format(NO_URL, url: masked(url), repo: slug, host: @host) unless found

          found[1]
        end

        def masked(text) = text.sub(%r{\A([a-z+]+://)?[^@/\s]*@}i, '\1').sub(/[?#].*\z/m, "")

        def origin
          url = @checkout.out(*REMOTE, error: Unresolved).strip
          found = ADDRESS.match(url)
          return found[:slug] if found && found[:host].casecmp?(@host)

          raise Unresolved, format(NO_ORIGIN, host: @host, url: masked(url))
        end
      end
    end
  end
end
