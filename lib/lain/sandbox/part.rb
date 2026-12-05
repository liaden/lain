# frozen_string_literal: true

module Lain
  module Sandbox
    # What one piece of a sandbox adds to a call's argv and lifecycle. Every hook answers nothing by default, so a
    # part defines only what it adds; {Argv.for} folds the parts in order.
    module Part
      # @param _call [#checkout] the call the sandbox runs
      # @return [Array<String>] bwrap words, in order; a later part's bind shadows an earlier one at the same path
      def binds(_call) = []

      # @param _call [#checkout]
      # @return [Hash{String => String}] names set inside the sandbox
      def env(_call) = {}

      # @param _call [#checkout]
      # @return [Array<String>] words that run before bwrap
      def prefix(_call) = []

      # @param _call [#checkout]
      # @return [Array<String>] lain-fence flags
      def fence_args(_call) = []

      # Called with the call just before its command is spawned, and {#after} follows it whatever happens, so
      # what a part makes here is what {#after} ends. Building the argv makes nothing.
      # @param _call [#checkout]
      # @return [void]
      def arm(_call) = nil

      # Callers pass journal:, where a part may record what it found.
      # @param _call [#checkout]
      # @return [Array<String>] notes for the tool result, read once the command has ended
      def after(_call, **) = []

      # Called once per unit, a chat or a lease, before its first call.
      # @return [void]
      def start = nil

      # @return [void]
      def stop = nil
    end
  end
end
