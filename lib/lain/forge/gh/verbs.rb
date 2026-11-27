# frozen_string_literal: true

module Lain
  module Forge
    class Gh
      # Which `gh` argv changes something on GitHub, and which verbs a model may never run.
      #
      # Reads are the short allowlist and everything else is a write, so a verb gh adds later
      # defaults to the cautious side.
      module Verbs
        READ_SUBCOMMANDS = %w[view list diff checks status].freeze
        READ_COMMANDS = %w[search status].freeze
        # `auth token` prints the credential itself; `ext` is gh's own short name for `extension`.
        FORBIDDEN_COMMANDS = %w[auth alias extension ext config].freeze
        REPO_FLAGS = %w[-R --repo].freeze
        # Each makes `gh api` send a body, which gh turns into a POST.
        API_DATA_FLAGS = %w[-f -F --field --raw-field --input].freeze
        API_METHOD_FLAGS = %w[-X --method].freeze
        # The only body flags a GraphQL read may use: gh sends them as the query and its variables.
        GRAPHQL_FIELD_FLAGS = %w[-f -F].freeze
        WRITE_OPERATION = /\b(?:mutation|subscription)\b/
        # A `#` starts a comment only outside a string, so a quoted `#` cannot hide a later operation.
        GRAPHQL_COMMENT = /(?<![^\r\n])((?:[^"#\r\n]|"(?:[^"\\\r\n]|\\.)*")*)#[^\r\n]*/

        # @param argv [Array<String>] the words after "gh"
        def self.write?(argv)
          command, subcommand, *rest = words(argv)
          return api_write?([subcommand, *rest].compact) if command == "api"

          !read?(command, subcommand)
        end

        # `gh auth *` (auth token prints the credential), `gh alias`, `gh extension`, `gh config`.
        # @param argv [Array<String>] the words after "gh"
        def self.forbidden_to_a_model?(argv) = FORBIDDEN_COMMANDS.include?(words(argv).first)

        def self.read?(command, subcommand)
          READ_COMMANDS.include?(command) || READ_SUBCOMMANDS.include?(subcommand)
        end

        def self.words(argv)
          rest = argv.map(&:to_s)
          rest = rest.drop(2) while REPO_FLAGS.include?(rest.first)
          rest = rest.drop(1) while rest.first&.start_with?("--repo=", "-R=")
          rest
        end

        def self.api_write?(args)
          return !graphql_read?(args) if args.first == "graphql"

          args.each_with_index.any? do |arg, index|
            data_flag?(arg) || non_get_method?(arg, args[index + 1])
          end
        end

        # GitHub's GraphQL endpoint is a POST for reads too, so a query is told from a mutation by its text.
        def self.graphql_read?(args)
          query = graphql_query(args)
          !query.nil? && graphql_fields_only?(args) && !query.gsub(GRAPHQL_COMMENT, '\1').match?(WRITE_OPERATION)
        end

        def self.graphql_fields_only?(args)
          args.each_with_index.none? do |arg, index|
            (data_flag?(arg) && !GRAPHQL_FIELD_FLAGS.include?(arg)) || non_get_method?(arg, args[index + 1])
          end
        end

        # Only an inline query is read: `@file` and `@-` hide the text, and a second `query=` field
        # leaves it unknown which gh sends.
        def self.graphql_query(args)
          queries = args.each_cons(2).filter_map do |flag, value|
            value.delete_prefix("query=") if GRAPHQL_FIELD_FLAGS.include?(flag) && value.start_with?("query=")
          end
          queries.first if queries.one? && !queries.first.start_with?("@")
        end

        def self.data_flag?(arg)
          API_DATA_FLAGS.any? { |flag| arg == flag || arg.start_with?("#{flag}=") || short_attached?(flag, arg) }
        end

        def self.non_get_method?(arg, following)
          verb = method_value(arg, following)
          !verb.nil? && verb.upcase != "GET"
        end

        def self.method_value(arg, following)
          return following if API_METHOD_FLAGS.include?(arg)
          return arg.delete_prefix("--method=") if arg.start_with?("--method=")

          arg.delete_prefix("-X") if arg.start_with?("-X")
        end

        def self.short_attached?(flag, arg) = flag.length == 2 && arg.start_with?(flag) && !arg.start_with?("--")

        private_class_method :read?, :words, :api_write?, :graphql_read?, :graphql_fields_only?, :graphql_query,
                             :data_flag?, :non_get_method?, :method_value, :short_attached?
      end
    end
  end
end
