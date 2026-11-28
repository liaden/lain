# frozen_string_literal: true

require "async"

module Lain
  module Approval
    # The judge's requests for a turn's gated calls, started together so the turn waits one judge latency
    # instead of one per call. The calls still run in order: each reaches the judged rung as it always did,
    # which asks for the verdict by the digest of the request it would make and takes it only if it is the
    # request that was started. A call whose facts moved since (an earlier call changed the tree) makes another
    # request, and asks again.
    #
    # Nothing a verdict implies happens when it is fetched. The memo and the journal read it when the
    # call's turn takes it, so a rule that settled the call first leaves it unused.
    class JudgePrefetch
      MINIMUM = 2

      # One request the judged rung would make.
      #
      # @!attribute [r] key
      #   @return [String] the digest of the request, which is how its call's turn finds the verdict
      # @!attribute [r] call
      #   @return [String] the call as {Telemetry::JudgeRuled} names it
      # @!attribute [r] ask
      #   @return [#call] `-> [verdict, fault cause, digests of what was read]`
      Inquiry = Data.define(:key, :call, :ask)

      # What a request in flight is, until its call's turn takes it or the turn ends.
      Fetch = Data.define(:inquiry, :task, :call_id)
      private_constant :Fetch

      # The requests one {#start} began, which only that turn's end settles.
      class Turn
        # @param settle [#call] `(keys, journaled:)`, ending the requests those keys name
        # @param keys [Array<String>]
        def initialize(settle, keys)
          @settle = settle
          @keys = keys
        end

        # The turn ended: each request it never used is journaled so, and one still in flight is stopped.
        def finish = @settle.call(@keys, journaled: true)

        # The turn was stopped, so nothing is journaled after it.
        def cancel = @settle.call(@keys, journaled: false)
      end

      # The turn of a prefetch that began nothing.
      module Idle
        # @return [nil]
        def self.finish = nil

        # @return [nil]
        def self.cancel = nil
      end

      # The contexts of a caller that minted none: every request asks outside any call.
      module Unminted
        # @return [CallContext]
        def self.fetch(_call_id) = CallContext::NONE
      end

      # The prefetch of a run that never fetches: every {#take} answers nothing.
      module NONE
        # @return [Idle]
        def self.start(*, **) = Idle

        # @return [nil]
        def self.take(*) = nil
      end

      # @param inquire [#call] `(effect, context) -> Inquiry or nil`, nil for a call the judge need not be asked
      # @param auto [#call] `-> Boolean`, whether the approval level in force now is `auto`
      # @param journal [#<<]
      def initialize(inquire:, auto:, journal:)
        @inquire = inquire
        @auto = auto
        @journal = journal
        @fetches = {}
        @lock = Mutex.new
      end

      # Begins one request per call that needs one, on the caller's reactor. Only under `auto`, for a turn
      # of 2 or more calls, and only inside a reactor, since a request has to be stopped when its turn is.
      #
      # @param calls [Enumerable<Effect::ToolCall>] the turn's calls that need approval, walked only once the
      #   level and the reactor allow a request, since deciding which need it costs a lookup each
      # @param context [Object, nil] as {Middleware::Gate} threads it through
      # @param call_contexts [#fetch] by tool_use id; the call each request asks inside, so a request and the
      #   call it is about read one value. A call it holds none for raises, before any request starts.
      # @return [Turn, Idle] what ends the requests it began
      def start(calls, context:, call_contexts: Unminted)
        return Idle unless @auto.call && Async::Task.current? && calls.first(MINIMUM).size == MINIMUM

        reactor = Async::Task.current
        asked = inquiries(calls, context, call_contexts).map { |id, inquiry| [id, inquiry, call_contexts.fetch(id)] }
        Turn.new(method(:settle), asked.map { |id, inquiry, call| fetch(id, inquiry, reactor, call) })
      end

      # A call asking for a request that was not fetched makes its own, so the fetch it was given is stopped
      # at once rather than held until the turn ends.
      #
      # @param key [String] the digest of the request the call's turn would make
      # @param call_id [String] the call's `tool_use_id`
      # @return [Array, nil] the verdict as the judged rung asks for it, awaited; nil when no request of that
      #   digest is in flight, or the one fetched failed
      def take(key, call_id)
        fetch = @lock.synchronize { @fetches.delete(key) }
        return stale(call_id) unless fetch

        verdict = fetch.task.wait
        journal(fetch.inquiry, used: !verdict.nil?)
        verdict
      rescue StandardError
        nil
      end

      private

      # @param keys [Array<String>] the requests to end
      # @param journaled [Boolean] whether each one still unused is recorded as wasted
      def settle(keys, journaled:)
        ended = @lock.synchronize { keys.filter_map { @fetches.delete(_1) } }
        ended.each { drop(_1, journaled:) }
      end

      def stale(call_id)
        entry = @lock.synchronize do
          @fetches.find { |_, held| held.call_id == call_id }&.tap { |key, _| @fetches.delete(key) }
        end
        drop(entry.last, journaled: true) if entry
        nil
      end

      def drop(fetch, journaled:)
        fetch.task.stop
        journal(fetch.inquiry, used: false) if journaled
      end

      # Evidence about a call must never cost it, so a request that cannot be described is not made.
      def inquiries(calls, context, call_contexts)
        asked = calls.to_a.filter_map do |call|
          described(call, context, call_contexts.fetch(call.tool_use_id))&.then do |inquiry|
            [call.tool_use_id, inquiry]
          end
        end
        asked.uniq { |_, inquiry| inquiry.key }
      end

      def described(call, context, asked_in)
        CallContext.within(asked_in) { @inquire.call(call, context) }
      rescue StandardError
        nil
      end

      def fetch(call_id, inquiry, parent, call)
        fetch = Fetch.new(inquiry:, task: parent.async { CallContext.within(call) { answer(inquiry) } }, call_id:)
        @lock.synchronize { @fetches[inquiry.key] = fetch }
        inquiry.key
      end

      # An error a request raises outside the judge's own rescue is a miss, so it is neither logged by the
      # reactor nor left for the call's turn to trip on.
      def answer(inquiry)
        inquiry.ask.call
      rescue StandardError
        nil
      end

      def journal(inquiry, used:)
        @journal << Telemetry::JudgePrefetch.new(call: inquiry.call, used:)
      end
    end
  end
end
