# frozen_string_literal: true

module Lain
  module Middleware
    # Gates dangerous tool calls behind an approval decision before anything
    # downstream may run them. A tool-phase middleware: it passes a call on, or
    # answers it with a refusal and stops.
    #
    # What gets gated is TIER, not effect kind. The axis that predicts danger
    # is not read-versus-write, it is whether the model controls the command
    # string. A tool reports this about itself via `Tool#requires_approval?`,
    # so "what needs a human" stays a property of the tool rather than a list
    # here that could drift out of sync with it. An explicit {Effect::Approval}
    # wrapper is gated regardless of the tool's own tier: wrapping is how
    # something upstream says "this one, specifically" without the gate
    # needing to know why.
    #
    # The gate holds NO Toolset of its own. It judges the tool the env
    # carries, which {Agent::ToolRunner#dispatch} resolved and hands on to the
    # interpreter only while the name still resolves to it -- so authorization
    # is decided against the object that runs, or nothing runs. That holds by
    # POSITION: the gate must be the last layer before the interpreter, because
    # a layer after it could rewrite the effect or the tool it approved.
    #
    # The approval decision is an injected policy answering
    # `#rule(effect, context)` with an {Approval::Escalation::Ruling}, never a
    # hardcoded terminal prompt: `lib/` may not touch the terminal
    # (the Lain/TerminalOutput cop), so a real interactive policy belongs to
    # the frontend and is handed in. A ruling rather than a Boolean because a
    # refusal the session decided before anyone was asked has to say so, or the
    # model takes "denied" for a missing tool and routes around it.
    #
    # Middleware is the Rack-idiom public API, so a bare `#call(effect,
    # context) -> Boolean` stays a legitimate policy too. It is adapted ONCE,
    # here at construction ({Callable}), and its rulings carry no reason.
    #
    # {ApproveAll} is an explicit, named opt-out; {DenyAll} is its Null-Object
    # opposite and the default -- safer to refuse an unattended gate than to
    # silently run it. Neither is what a mode resolves to: every approval level
    # is an {Approval::Escalation} ladder, so a session's own triage and rule
    # denies decide under `/mode bypass` too.
    class Gate < Base
      # Approves every gated call without consulting a rung: for a gate built
      # where no session rules exist to consult, never for a chat's mode.
      class ApproveAll
        RUNG = "approve_all"
        BECAUSE = "the policy approves every gated call"

        def call(_effect, _context) = true
        def rule(_effect, _context) = Approval::Escalation::Ruling.allow(rung: RUNG, because: BECAUSE)
      end

      # Correct when no interactive frontend is attached to answer for a
      # human, and the safe default.
      class DenyAll
        RUNG = "deny_all"
        BECAUSE = "the policy refuses every gated call"

        def call(_effect, _context) = false
        def rule(_effect, _context) = Approval::Escalation::Ruling.deny(rung: RUNG, because: BECAUSE)
      end

      # A bare callable policy, answering the ruling its Boolean implies and
      # nothing more: no reason, and never final. Only `true` approves: a
      # rung's deny Ruling is truthy, and reading it as a Boolean approved it.
      Callable = Data.define(:policy) do
        # The one normalisation, shared by every slot a policy is handed to:
        # a policy answering `#rule` as it is, anything else wrapped.
        def self.of(policy) = policy.respond_to?(:rule) ? policy : new(policy)

        def rule(effect, context)
          answer = policy.call(effect, context)
          return answer if answer.is_a?(Approval::Escalation::Ruling)

          Approval::Escalation::Ruling.public_send(answer == true ? :allow : :deny, rung: "callable", because: "")
        end
      end

      # What a refused call is reported as when nothing more specific was
      # wired.
      DENIAL = "approval denied for tool %<name>s"

      # What a FINAL refusal is reported as, whatever denial was injected: the
      # session's own rules refused it before anyone could be asked, so the
      # sentence has to say why and that asking again cannot help.
      FINAL = "refused tool %<name>s: %<because>s; no approval will lift this, " \
              "so do not re-send the same command in another form"

      # What a FINAL refusal is reported as when a human in ask could still lift
      # it: the rung's own clause already says what to do, and FINAL's promise
      # would be false and would repeat it.
      LIFTABLE = "refused tool %<name>s: %<because>s"

      # The last line of a result whose approval came with words.
      APPROVAL_NOTE = "the human approved this, and said: %<said>s"

      # The rung a whole-tool refusal from the config is journaled under: no
      # ladder rung is asked about it, so the gate records it itself.
      CONFIG_RUNG = "config"

      # Frozen explicitly: interpolation makes a mutable String whatever the
      # magic comment says, and a reason travels into the Journal.
      TOOL_REFUSED = "remembered in #{ProjectDir.config}: `deny_tool` in its `approval` block refuses every %s call"
                     .freeze

      # A tool stack this gate does not close.
      class Unclosed < Error; end

      # The check every agent's tool stack is held to before a tool runs
      # through it: the path refusal and then this gate end it. The gate last,
      # because its guarantee is positional -- a layer after it could rewrite
      # the tool or the input it approved. {Sensitivity} just ahead, because a
      # denied path is not approvable and must be refused before a human is
      # asked about it.
      #
      # @param stack [Middleware::Stack]
      # @return [Middleware::Stack] the same stack
      # @raise [Unclosed] naming the layers the stack does end in
      def self.closes!(stack)
        ending = stack.to_a.last(2)
        return stack if ending.map(&:class) == [Sensitivity, self]

        raise Unclosed, "a tool stack must end in the path refusal and then the gate, with nothing after the " \
                        "gate to rewrite what it approved; this one ends in #{ending.map(&:class).inspect}"
      end

      # @param policy [#rule, #call] the approval decision, `(effect, context)
      #   -> Ruling`, or a bare `-> Boolean` callable adapted once here; receives
      #   the inner ToolCall even when wrapped in an Approval
      # @param sensitivity [#gates?, #judge, #root, #home, #confined] the second gating axis, `(effect, cwd:)
      #   -> Boolean`, over the PATH a call names rather than the tool's tier.
      #   ROOT-QUALIFIED because {Middleware::Sensitivity} is a sibling under
      #   this very namespace, and a bare `Sensitivity` resolves to it.
      # @param denial [String] the sentence a refusal that is not final is
      #   reported as, with `%<name>s` standing in for the tool. Injected
      #   because the DEFAULT one is only honest when a human was actually
      #   asked and said no -- which reads to a model as a decision that could
      #   go the other way, so it tries again. A session where nobody was
      #   asked, and nobody can be, has to say so or it invites exactly that
      #   retry. That is a fact about the SESSION, not about one ruling, which
      #   is why it is injected here rather than carried on the policy's answer.
      # @param denied_tools [Set<String>] the tools a trusted config refuses
      #   outright with `deny_tool`. Asked here, ahead of the tier, because a
      #   tool that asks no approval never reaches the policy at all.
      # @param journal [#<<] where a whole-tool refusal lands as an `escalation` record
      # @param cell [Sensitivity::Bounds::Cell, nil] the asking agent's bounds, which a write is judged outside of;
      #   nil judges by the worker's own
      def initialize(policy: DenyAll.new, sensitivity: ::Lain::Sensitivity::Policy::Null.instance, denial: DENIAL,
                     denied_tools: Set[].freeze, journal: Channel::Null.instance, cell: nil)
        @policy = Callable.of(policy)
        @sensitivity = sensitivity
        @denial = denial
        @denied_tools = denied_tools.to_set { |name| -name.to_s }.freeze
        @journal = journal
        @cell = cell
        super()
        freeze
      end

      # Approved, the call goes downstream UNWRAPPED, so the interpreter sees
      # the tool call itself. A denial is reported, never raised, so the loop
      # continues instead of wedging on a refused call.
      #
      # The ruling is handed to a context that takes one, whichever policy
      # made it: {WithholdAutomaticOutput} scans only what ran under an
      # automatic allow, and a fixed policy that asks no ladder is one.
      def call(env, &app)
        asked = unwrapped(env.fetch(:effect))
        return refused_by_config(env, asked) if denied?(asked)
        return downstream(env, &app) unless gated?(env)

        ruling = witnessed(@policy.rule(asked, noting(env, asked)), env[:context])
        return approved(downstream(env.merge(effect: asked), &app), ruling) if ruling.allow?

        env.merge(result: Tool::Result.error(refusal(ruling, asked.name.inspect), human: ruling.shown))
      end

      private

      # A human's words on an approval ride the result the call produced, so the
      # model learns them whether or not it asked; only a person's allow carries any.
      # Masked here because the note is typed text no tool-specific reader sees.
      def approved(env, ruling)
        return env unless ruling.human? && ruling.said

        said = ::Lain::Sensitivity::TextMask.text(ruling.said, secrets: [])
        result = env.fetch(:result)
        env.merge(result: result.with(content: noted(result.content, format(APPROVAL_NOTE, said:))))
      end

      def noted(content, line)
        content.is_a?(String) ? "#{content}\n#{line}" : [*content, { "type" => "text", "text" => line }]
      end

      def denied?(effect) = effect.tool_call? && @denied_tools.include?(effect.name.to_s)

      def refused_by_config(env, effect)
        ruling = Approval::Escalation::Ruling.deny(rung: CONFIG_RUNG, because: format(TOOL_REFUSED, effect.name),
                                                   final: true)
        requester = Telemetry::Escalation.requester_of(env.call_context)
        Telemetry::Escalation.write(@journal, ruling, effect, requester:)
        env.merge(result: Tool::Result.error(refusal(ruling, effect.name.inspect)))
      end

      # Inside the one tool result, so the model reads them as the reason.
      def refusal(ruling, name)
        return format(ruling.liftable? ? LIFTABLE : FINAL, name:, because: ruling.told) if ruling.final?

        [format(@denial, name:), ruling.said].compact.join(": ")
      end

      # The path rule's reason travels to the human as a note on the context, the
      # way a rung's abstention does; {Sensitivity::Policy#judge} is the same call
      # {Approval::Parked::PathGate#verdict_for} makes, so the two cannot disagree.
      def noting(env, effect)
        context = env[:context]
        return context unless effect.tool_call? && (env.fetch(:effect).approval? || env.fetch(:tool).held?)

        outside = writes_outside?(effect, context)
        return context unless outside || @sensitivity.gates?(effect, **where(context))

        Approval::Escalation::Noted.new(context, path_verdict(effect, context, outside:).explanation)
      end

      def path_gated?(effect, context)
        @sensitivity.gates?(effect, **where(context)) || writes_outside?(effect, context)
      end

      # The strictest of what the named path is, what a write to it is held to and where the call writes, so a
      # credential name outside the root still says it is a credential.
      def path_verdict(effect, context, outside:)
        named = ::Lain::Sensitivity::Policy.path_in(effect)
        verdicts = [*(@sensitivity.judge(named, **where(context)) if named),
                    @sensitivity.write_verdict(effect, **where(context)),
                    *(::Lain::Sensitivity::Policy::OUTSIDE_PROJECT if outside)]
        verdicts.inject(:|)
      end

      # Checkout scope confines no write, so the gate asks where one lands; a
      # policy with no root has no project to be outside of.
      def writes_outside?(effect, context)
        written = written(effect, context)
        return false if written.empty? || @sensitivity.root.nil?

        project = ::Lain::Sensitivity::Policy.confined_at(@sensitivity, context, @cell)
        cwd = ::Lain::Session.cwd_of(context)
        written.any? { project.writes_outside?(_1, cwd:) }
      end

      def written(effect, context)
        named = ::Lain::Sensitivity::Policy.path_in(effect)
        case effect.name
        when "write_file", "edit_file" then [*named]
        when "bash" then [*named, *commanded(effect, context)]
        else []
        end
      end

      # The parse is always given, so Reach's own command and cwd go unread.
      def commanded(effect, context)
        parsed = ParsedCommand.named_in(effect, context, home: @sensitivity.home)
        ConfineToScope::Reach.new(home: @sensitivity.home).call(nil, nil, parsed)
      end

      def where(context)
        { cwd: ::Lain::Session.cwd_of(context), within: ::Lain::Sensitivity::Policy.base_of(context) }
      end

      def unwrapped(effect) = effect.approval? ? effect.effect : effect

      def witnessed(ruling, context)
        context.ruled(ruling) if context.respond_to?(:ruled)
        ruling
      end

      def gated?(env)
        effect = env.fetch(:effect)
        effect.approval? || (effect.tool_call? && judged?(effect, env.fetch(:tool), env[:context]))
      end

      # Two axes, OR'd: the TIER the tool declares about itself, and the PATH
      # this particular call names. Neither can ungate the other -- a policy
      # that gates nothing leaves `bash` gated, and a tier-1 tool still reaches
      # a human for `.env`.
      #
      # Both stay behind `held?`: a name the toolset does not hold passes on to
      # the interpreter, which reports it by name, rather than being gated on a
      # path in an input nothing will read.
      def judged?(effect, tool, context)
        tool.held? && (tool.requires_approval? || path_gated?(effect, context))
      end
    end
  end
end
