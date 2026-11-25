# frozen_string_literal: true

module Lain
  module CLI
    class Up
      # Where `lain up` builds its cockpit. {Up} decides what the cockpit holds -- which panes,
      # running what, saying which warnings -- and a host is the one thing that knows how to
      # lay that out in a terminal multiplexer, read it back on a reattach, and hand the
      # launching shell over to it.
      module Host
        # The panes a launch asks for, each command composed only when the host gives that
        # pane its command: composing one can refuse (a relative `--nvim-socket`), and a
        # refusal must land after the host has something to clear, exactly where it did before
        # there was a host.
        #
        # @!attribute [r] editor
        #   @return [#call, nil] the editor pane's command; nil for a cockpit without one
        # @!attribute [r] chat
        #   @return [#call] the chat pane's command
        # @!attribute [r] fresh_chat
        #   @return [#call] the chat's command without the flags that pick an existing session
        # @!attribute [r] input
        #   @return [#call] the input pane's command
        # @!attribute [r] resume_words
        #   @return [Array<String>] the `lain` words that rebuild this cockpit
        # @!attribute [r] provider_keys
        #   @return [Array<String>] provider key names this launch holds and the chat will need
        Layout = Data.define(:editor, :chat, :fresh_chat, :input, :resume_words, :provider_keys)

        # @param _env [Hash{String=>String}] the launching process's environment
        # @param options [Hash] the host's own keywords
        # @option options [String] :session the tmux session the cockpit lives in
        # @option options [String, nil] :socket tmux's `-L`; the default socket when nil
        # @option options [String] :cwd the directory every pane is pinned to
        # @option options [#call] :shell_out_factory `Shell::Out.new`, or a double
        # @return [TmuxHost] the only host there is yet
        def self.for(_env, options) = TmuxHost.new(**options)
      end
    end
  end
end
