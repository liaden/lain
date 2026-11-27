# frozen_string_literal: true

require "json"

module Lain
  module Middleware
    # The environment threaded through a {Stack}, as a read-only whole value
    # rather than a bare Hash passed hand to hand.
    #
    # {Stack#call} wraps its input ONCE at the boundary, so every caller keeps
    # passing plain hashes and every hash-duck middleware (fetch/[]/merge) keeps
    # working unchanged -- {Lain::Context::MessageEnvelope}'s philosophy. `merge`
    # is functional, which is safe precisely because no middleware in the tree
    # mutates env by `env[k] = v`; the value carries that discipline in its type.
    #
    # == Per-phase key contract (pinned by the phase specs)
    #
    #   model phase (ModelCaller):  :request in  -> :response out
    #   tool  phase (ToolRunner):   :effect, :context, :tool in -> :result out
    #   turn  phase (Agent#run):    :iteration, :timeline in -> :response, :settled out
    #   repl  phase (exe/lain):     :text, :agent in -> :response out
    #
    # A reader for an absent key raises KeyError (it is {#fetch}), so a phase that
    # forgets to populate its out-key fails loudly rather than reading a silent nil.
    class Env
      # Idempotent, so a Stack nested inside a Stack does not double-wrap.
      def self.wrap(env) = env.is_a?(self) ? env : new(env)

      def initialize(hash)
        @hash = hash
        freeze
      end

      def fetch(...) = @hash.fetch(...)

      def [](key) = @hash[key]

      # A NEW Env over the merged entries. Accepts a Hash or another Env.
      def merge(other) = self.class.new(@hash.merge(other.is_a?(self.class) ? other.to_h : other))

      def to_h = @hash

      # Delegated, never inherited: an un-delegated lens serializes as the `to_s`
      # of its own object header -- VALID JSON carrying a debug string, which the
      # NDJSON Journal accepts in silence where a raise would be caught. See
      # {Response::ToolUse#to_json}, which states it at length.
      def to_json(...) = @hash.to_json(...)

      def request = fetch(:request)
      def response = fetch(:response)
      def effect = fetch(:effect)
      def result = fetch(:result)

      # @return [CallContext] the call this env is for, or {CallContext::NONE} in a phase that has none
      def call_context = CallContext.of(self[:call_context])
    end
  end
end
