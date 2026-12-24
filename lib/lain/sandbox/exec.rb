# frozen_string_literal: true

module Lain
  module Sandbox
    # Runs each bash call in the unit's sandbox, as a decorator of {::Lain::Exec::Local}: the inner exec keeps the
    # deadline, the group kill and the capture, and each stage it runs is prefixed with the bwrap argv the unit's
    # parts make for the call this fiber is inside.
    class Exec
      ELSEWHERE = "REFUSED by the sandbox, not a transient error: the sandbox does not show the directory %<cwd>s, " \
                  "so nothing ran there. It shows the checkout %<root>s. Retrying will be refused again. Run the " \
                  "command from the checkout, or stop and tell the human which directory the call needs."
      BOUNDARY = "sandbox"
      NOTED = "[ran: in the workspace sandbox; %<notes>s]"
      BARE = "[ran: unsandboxed, no limits; %<notes>s]"
      DECLINED = "REFUSED: the human declined to run this call unsandboxed (%<reason>s), so nothing ran."
      NOBODY = "REFUSED: nobody could be asked to run this call unsandboxed (%<reason>s), so nothing ran."

      # @param inner [::Lain::Exec::Local] takes `launch:`
      # @param units [Units] answers the unit a call's env names, or the chat's
      # @param gap [Gap::Missing, nil] what the box lacks, found once at launch
      # @param host_ask [#call, nil] takes the one sentence and the command's digest, and answers whether the human
      #   allows this call to run bare: true, false, or nil when nobody could be asked;
      #   no host_ask under a gap refuses every call
      # @param secrets [#call] takes the call's env and answers every value known secret for that call, to mask in
      #   what the human is asked
      def initialize(inner:, units:, gap: nil, host_ask: nil, secrets: ->(_env) { [] })
        @inner = inner
        @units = units
        @gap = gap
        @host_ask = host_ask
        @secrets = secrets
      end

      # @param term [Shell::Term]
      # @return [Boolean] the inner exec's answer, since it runs the term
      def takes_term?(term) = @inner.takes_term?(term)

      # @return [::Lain::Exec::ChildEnv] the inner exec's, since its child is the one that runs
      def child_env = @inner.child_env

      # @param command [String, Shell::Term]
      # @param cwd [String]
      # @param env [Hash]
      # @param timeout [Numeric]
      # @param rest [Hash] whatever else {::Lain::Exec::Local#call} takes, handed to it
      # @return [::Lain::Exec::Capture] the inner exec's, with the parts' notes at the end of its stderr
      # @raise [::Lain::Exec::Timeout] when the deadline passed and the group was killed
      # @raise [Error] when the sandbox does not show the cwd, with nothing spawned
      def call(command:, cwd:, env:, timeout:, **rest)
        return bare(command:, cwd:, env:, timeout:, **rest) if @gap

        current = CallContext.current
        unit = @units.for(env)
        Telemetry::Exec::Draft.current.plan(boundary: BOUNDARY, parts: unit.parts.map { named(_1) })
        landing = shown(unit, cwd)
        plain = env.except(Units::KEY)
        ran(unit, current, told: { command:, cwd: landing }) do
          @inner.call(**rest, command:, cwd: landing, env: plain, timeout:, launch: launch(unit, current, landing))
        end
      rescue Pinning::Refused => e
        ::Lain::Exec::Sandboxed::Displaced.capture(e, unit.root, ceiling: Tool::Bounds::CEILINGS.fetch("bash"),
                                                                 **rest.slice(:stdout_sink, :stderr_sink))
      end

      private

      # The limits are absent because this box cannot build the sandbox, so the inner exec is given no launch;
      # the "no limits" marker is how the human sees that afterwards.
      def bare(command:, cwd:, env:, timeout:, **rest)
        Telemetry::Exec::Draft.current.plan(boundary: BOUNDARY, sandbox: "none", reason: @gap.reason)
        allowed = allowed_bare?(command, env)
        raise Error, format(DECLINED, reason: @gap.reason) unless allowed

        capture = @inner.call(**rest, command:, cwd:, env: env.except(Units::KEY), timeout:)
        noted(capture, [@gap.reason], BARE)
      end

      def allowed_bare?(command, env)
        raise Error, @gap.refusal if @host_ask.nil?

        known = @secrets.call(env.except(Units::KEY))

        answer = @host_ask.call(@gap.unsandboxed(command, secrets: known), @gap.digest(command, secrets: known))
        raise Error, format(NOBODY, reason: @gap.reason) if answer.nil?

        answer
      end

      # In the root of what it shows a hidden directory reads as `/`, where a relative path reaches the checkout.
      # A directory swapped between this check and the spawn is the race any bash call has, and what it can reach is
      # the same sandbox.
      def shown(unit, cwd)
        landing = Landing.real(cwd)
        raise Error, format(ELSEWHERE, cwd:, root: unit.root) if unit.hidden.hides?(landing)

        landing
      end

      # A timeout is a result to report, so it unwinds nothing while the parts run.
      def ran(unit, current, told:, &block)
        begin
          unit.parts.each { _1.arm(current) }
          outcome = reported(&block)
        rescue Exception => e # rubocop:disable Lint/RescueException
          crash = e
          raise
        ensure
          notes = after(unit, current, crash, outcome, told)
        end
        outcome.is_a?(::Lain::Exec::Timeout) ? timed_out(outcome, notes) : noted(outcome, notes)
      end

      def refused_by(unit, current) = unit.parts.grep(ProxyPart).flat_map { |part| part.take_refusals(current) }

      def named(part) = (part.class.name || "anonymous").demodulize.underscore

      def reported
        yield
      rescue ::Lain::Exec::Timeout => e
        e
      end

      def timed_out(timeout, notes)
        raise timeout if notes.empty?

        raise ::Lain::Exec::Timeout, ended(timeout.message, notes), cause: timeout
      end

      def noted(capture, notes, line = NOTED)
        return capture if notes.empty?

        ::Lain::Exec::Capture.new(**capture.to_h, stderr: ended(capture.stderr, notes, line))
      end

      def launch(unit, current, landing)
        lambda do |term|
          Shell::Term.new(pipelines: term.pipelines.map do |pipeline|
            Shell::Term::Pipeline.new(stages: pipeline.stages.map do |stage|
              Shell::Term::Stage.new(argv: argv(unit, current, landing, stage.argv), discards: stage.discards)
            end)
          end).tap { checked(_1) }
        end
      end

      # Every stage mounts the same paths, so one judgement covers the term, read from the disk at one moment.
      def checked(term)
        term.pipelines.flat_map(&:stages).take(1).each { Pinning.check(_1.argv) }
      end

      def argv(unit, current, landing, term)
        Argv.for(unit.parts, current, term:, home: unit.home, masks: unit.masks, chdir: landing)
      end

      def after(unit, current, crash, outcome, told)
        capture = outcome if outcome.is_a?(::Lain::Exec::Capture)
        unit.in_turn(unit.parts, unwinding: crash) do |part|
          part.after(current, journal: unit.journal, capture:, **told)
        end.compact.flatten
      ensure
        # Taken even when a later part's after leaves, or the proxy keeps this call's refusals for the unit's life.
        Telemetry::Exec::Draft.current.observe(proxy_refusals: refused_by(unit, current))
      end

      # Shaped as {::Lain::Exec::Sandboxed::Tier}'s line and left out of the size, as that is: a result that spills
      # ends with the line, and the line never moves a result across the spill. Joined as bytes, because what the
      # command printed need not be text, and left for the tool to judge as it would have been.
      def ended(text, notes, template = NOTED)
        line = format(template, notes: notes.map { Utf8.escaped(_1) }.join("; "))
        "#{text.b}#{"\n" unless text.empty? || text.end_with?("\n")}#{line.b}\n".force_encoding(text.encoding)
      end
    end
  end
end
