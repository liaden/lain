# frozen_string_literal: true

module Lain
  module Middleware
    # Refuses a call naming a DENIED path outright, one layer ahead of {Gate}.
    #
    # A denied path is not approvable -- no policy, no `/mode bypass`, no
    # {Gate::ApproveAll} lifts it -- which is exactly why it cannot be a gate
    # policy answer: that answer is a Boolean, and every Boolean is approvable
    # by construction. So the two axes sit in two layers, in this order: what
    # may not be touched at all is refused here, and what is merely worth
    # asking about passes on to the gate, where a human still has a move.
    #
    # It refuses READS and WRITES alike, because {Lain::Sensitivity::Policy}'s
    # table names `write_file`, `edit_file` and `bash` beside the readers.
    # Writing to `~/.ssh/id_ed25519` is not a lesser act than reading it, and
    # narrowing this layer to read-shaped fields would open a hole rather than
    # close one.
    #
    # == Loud, because a quiet refusal gets retried
    #
    # A model told only "no" resends the same call spelled differently, so the
    # message names the path, names WHY (the classifier's own
    # {Lain::Sensitivity::Verdict#explanation}, so a project's `sensitivity`
    # denial reads as the project's rather than as ours), and says the boundary
    # cannot be moved. It names no VERB: one sentence answers a refused write.
    #
    # It never names the file's BYTES, and cannot: this is the gate-on-the-
    # effect half of the secret boundary, decided from the path alone before
    # anything is opened, the discipline {RefuseSecretWrites} keeps on the write
    # side. {Telemetry::ReadRefused} is the deliberate widening.
    #
    # == It holds no table and no Null of its own
    #
    # Which input field names a path, per tool, is {Lain::Sensitivity::Policy}'s
    # one piece of tool coupling. This layer asks that same object one further
    # question -- {Lain::Sensitivity::Denial}, or nil -- so the gate's axis and
    # this one read ONE table and cannot drift apart. Its default is that same
    # class's Null for the same reason: a Null answering only `denial` would be
    # an object this layer accepts and the gate rejects (`NoMethodError:
    # gates?`), contradicting the premise that both layers take THE SAME
    # injected object.
    #
    # The policy is asked once per question. Its live delegator re-reads the board
    # on every question, so a layer that asked twice -- once to decide, once to
    # refuse -- could be told two different things about one call.
    class Sensitivity < Base
      FINAL = "no approval can lift this, so name a different path rather than retrying this one in another form"
      private_constant :FINAL

      # Tools whose `path` is read in this process, so the sandbox arm tells them what the sandbox shows.
      IN_PROCESS_READERS = %w[read_file grep glob list_files].freeze
      LISTERS = %w[grep glob list_files].freeze
      EMPTY = {
        "grep" => lambda { |effect, _base|
          ::Lain::Tools::Grep.no_matches_message(effect.input["pattern"], effect.input["path"])
        },
        "glob" => ->(effect, base) { ::Lain::Tools::Glob.no_matches_message(effect.input["pattern"], base) },
        "list_files" => ->(_effect, base) { ::Lain::Tools::ListFiles.empty_message(base) }
      }.freeze
      private_constant :IN_PROCESS_READERS, :LISTERS, :EMPTY

      # @param sensitivity [#denial] the session's ONE path policy, answering
      #   `(effect, cwd:) -> Lain::Sensitivity::Denial | nil`. Injected, never built
      #   here: building a {Lain::Sensitivity} raises on an unusable cwd, and a
      #   raise on the synchronous dispatch path becomes a fault a human is
      #   then invited to allow -- a disarm the model controls the timing of.
      #   ROOT-QUALIFIED, because inside this class body a bare `Sensitivity`
      #   is THIS CLASS.
      # @param journal [#<<] where {Telemetry::ReadRefused} lands
      # @param readable [#absent?] which paths the chat's sandbox shows; the ladder arm shows them all
      def initialize(sensitivity: ::Lain::Sensitivity::Policy::Null.instance, journal: Channel::Null.instance,
                     readable: ::Lain::Sandbox::Readable::ALL)
        @sensitivity = sensitivity
        @journal = journal
        @readable = readable
        super()
        freeze
      end

      # Reported, never raised -- {Gate#call}'s contract, for the same reason:
      # a raised refusal wedges the loop, where an is_error Result is something
      # the next turn can read and act on.
      def call(env, &app)
        denial = @sensitivity.denial(env.fetch(:effect), cwd: ::Lain::Session.cwd_of(env[:context]),
                                                         named: env[:named])
        return env.merge(result: refuse(denial, Telemetry::Escalation.requester_of(env.call_context))) if denial

        effect = ::Lain::Sensitivity::Policy.unwrapped(env.fetch(:effect))
        mark_run_later(effect, env[:context])
        return downstream(env, &app) unless effect.tool_call? && IN_PROCESS_READERS.include?(effect.name)

        reading(env, effect, &app)
      end

      private

      # Recorded before the gate asks, since the mark is for the attempt and a refused or parked write sets it too.
      # A bash call is not a file writer here, so the shell's own records are its only ones.
      def mark_run_later(effect, context)
        cwd = ::Lain::Session.cwd_of(context)
        base = ::Lain::Sensitivity::Policy.base_of(context)
        return unless effect.tool_call? && @sensitivity.runs_later?(effect, cwd:, within: base)

        @journal << Telemetry::LeaveRequested.new(tool_use_id: effect.tool_use_id, kind: Sandbox::RunLaterBinds::KIND,
                                                  subject: landed_name(effect, cwd, base), refused: false)
      end

      # The name the shell's records use: where the write lands, from the checkout's root.
      def landed_name(effect, cwd, base)
        named = File.expand_path(::Lain::Sensitivity::Policy.path_in(effect), cwd)
        landed = landing(named)
        root = landing(base)
        ::Lain::Landing.under?(landed, root) ? landed.delete_prefix(File.join(root, "")) : landed
      end

      def landing(path)
        ::Lain::Landing.of(path, cwd: File::SEPARATOR, facts: @sensitivity.file_facts).first
      rescue ::Lain::Landing::Dangling, SystemCallError
        ::Lain::Landing.lexical(path)
      end

      # The binds are read once the tool is known to read here: asking the parts costs a scan of the checkout.
      def reading(env, effect, &app)
        readable = @readable.settled
        absent = absent_path(effect, env, readable)
        return env.merge(result: Tool::Result.error("refused: #{readable.sentence(absent)}")) if absent

        unlinked(downstream(env, &app), effect, readable)
      end

      def absent_path(effect, env, readable)
        path = walked(effect, ::Lain::Session.cwd_of(env[:context]))
        path if path && readable.absent?(path)
      end

      # A glob walks from where its pattern's fixed directories lead, which an absolute or climbing pattern takes
      # away from its path, as {Lain::Sensitivity::Policy::Confined} judges it.
      def walked(effect, cwd)
        named = ::Lain::Sensitivity::Policy.path_in(effect)
        pattern = effect.input["pattern"] if effect.name == "glob"
        return named && File.expand_path(named, cwd) unless pattern.is_a?(String)

        ::Lain::Tools::Glob.walk_root(pattern, File.expand_path(named || ".", cwd))
      end

      # A link in a walked tree leads out of it, and the tool reads or names what it leads to, where a sandboxed
      # command would find the link dangling. Only links are asked of the binds.
      def unlinked(carried, effect, readable)
        result = carried.fetch(:result)
        return carried if readable.reads_all? || !listing?(effect, result)

        base = File.expand_path(::Lain::Sensitivity::Policy.path_in(effect) || ".",
                                ::Lain::Session.cwd_of(carried[:context]))
        rows = result.content.split("\n")
        kept = seen_rows(effect, rows, base, readable)
        kept.size == rows.size ? carried : carried.merge(result: Tool::Result.ok(told(effect, kept, base)))
      end

      def told(effect, kept, base) = kept.empty? ? EMPTY.fetch(effect.name).call(effect, base) : kept.join("\n")

      def listing?(effect, result)
        effect.tool_call? && LISTERS.include?(effect.name) && !result.error? && result.content.is_a?(String)
      end

      def seen_rows(effect, rows, base, readable)
        shape = WithholdSecretPaths::GUARDED_TOOLS.fetch(effect.name)
        rows.reject { |row| shape.paths_in(row).any? { unseen?(_1, base, readable) } }
      end

      def unseen?(path, base, readable)
        readable.absent_link?(path.start_with?(File::SEPARATOR) ? path : File.join(base, path))
      end

      def refuse(denial, requester)
        @journal << Telemetry::ReadRefused.new(tool_use_id: denial.tool_use_id, tool: denial.tool,
                                               path: Landing.real(denial.path), reason: denial.reason.to_s,
                                               requester:)
        Tool::Result.error("refused: #{[named(denial), denial.advice, FINAL].compact.join("; ")}")
      end

      def named(denial) = "#{denial.path} is #{denial.verdict.explanation}"
    end
  end
end
