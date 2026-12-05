# frozen_string_literal: true

module Lain
  module Middleware
    # Hands a tool the real home path, account and host where the model wrote
    # their placeholders. The model only ever sees those placeholders, since
    # {Provider::HTTP::EgressGuard} aliases every request body, so the paths
    # and file contents it writes back carry them. Every string leaf of the
    # input is read, however deeply an input nests its strings. A file the
    # model rewrites keeps its names, so a local tool gets every placeholder;
    # a web tool gets nothing, and any other tool home paths only.
    #
    # A copied-back `/home/lain/...` is repaired in a tool's path field only
    # (the one {Sensitivity::Policy::PATH_FIELDS} names, a bash call's `cwd`
    # included), never in a command string or file content.
    #
    # Only the call is restored, never the model's turn: the turn is the
    # model's own text, and rewriting it would move its digest.
    class RestoreIdentity < Base
      # Every placeholder opens with it, so a string without it is left unread.
      MARK = "<lain:"

      # Closed on purpose: a tool not named here, a new one included, can carry its input off the box.
      LOCAL_TOOLS = %w[
        read_file write_file edit_file grep glob list_files ast_search ast_dump file_symbols test_pattern git_show
      ].to_set.freeze

      # Their whole input goes to a server, which has no use for a home path.
      OUTBOUND_TOOLS = %w[web_fetch web_search].to_set.freeze

      # What a model that copies a restored path back writes for its home.
      COPIED_HOME = "/home/lain"
      COPIED_PREFIX = "#{COPIED_HOME}/".freeze

      # @param identity [#restore, #restore_paths] the run's {Sensitivity::Secrets::Identity}
      # @param file_facts [FileFacts::Live] what decides whether a copied-back path is a real one
      def initialize(identity:, file_facts: FileFacts::LIVE)
        @identity = identity
        @file_facts = file_facts
        @home = identity.pairs.to_h(&:reverse)[::Lain::Sensitivity::Secrets::Identity::HOME]
        super()
        freeze
      end

      def call(env, &app)
        effect = env.fetch(:effect)
        restored = restored_effect(effect)
        downstream(restored.equal?(effect) ? env : env.merge(effect: restored), &app)
      end

      private

      def restored_effect(effect)
        return approval(effect) if effect.approval?

        return effect if OUTBOUND_TOOLS.include?(effect.name)

        swap = LOCAL_TOOLS.include?(effect.name) ? :restore : :restore_paths
        input = copied_back(effect, restored(effect.input) { @identity.public_send(swap, _1) })
        input == effect.input ? effect : effect.with(input:)
      end

      def approval(effect)
        inner = restored_effect(effect.effect)
        inner.equal?(effect.effect) ? effect : Effect::Approval.new(effect: inner)
      end

      # Only where this box has no /home/lain of its own, and the real path exists, so a repair never
      # redirects a call that would have landed.
      def copied_back(effect, input)
        field = ::Lain::Sensitivity::Policy::PATH_FIELDS[effect.name]
        path = field && input[field]
        return input unless @home && path.is_a?(String) && (path == COPIED_HOME || path.start_with?(COPIED_PREFIX))

        real = @home + path.delete_prefix(COPIED_HOME)
        landed = effect.name == "write_file" ? File.dirname(real) : real
        @file_facts.exist?(COPIED_HOME) || !@file_facts.exist?(landed) ? input : input.merge(field => real)
      end

      def restored(value, &swap)
        case value
        when Hash then value.transform_values { restored(_1, &swap) }
        when Array then value.map { restored(_1, &swap) }
        when String then value.include?(MARK) ? yield(value) : value
        else value
        end
      end
    end
  end
end
