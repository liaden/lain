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
        #   @return [#call] the chat's command without the flags that pick an existing session, ending in
        #     the shell's own arguments so a restart can add words
        # @!attribute [r] input
        #   @return [#call] the input pane's command
        # @!attribute [r] resume_words
        #   @return [Array<String>] the `lain` words that rebuild this cockpit
        # @!attribute [r] provider_keys
        #   @return [Array<String>] provider key names this launch holds and the chat will need
        # @!attribute [r] editor_socket
        #   @return [#call, nil] the editor's listen socket, composed when called; nil without the editor
        Layout = Data.define(:editor, :chat, :fresh_chat, :input, :resume_words, :provider_keys, :editor_socket)

        HERDR = "herdr"
        TMUX = "tmux"

        # A flag only the tmux cockpit reads, given to a launch that builds a herdr tab. Refused
        # rather than dropped, as {Flags::SocketWithoutCockpit} is: a herdr tab is rebuilt from its
        # project and session alone, so a socket it was given would not survive a reattach.
        class TmuxOnlyFlag < Error
          def initialize(flag)
            super("#{flag} is a tmux cockpit flag, and this launch builds a herdr tab -- drop #{flag}, " \
                  "or pass --host tmux for the tmux cockpit")
          end
        end

        # herdr when the launch runs in a herdr pane, unless `--host` names the other.
        #
        # @param env [Hash{String=>String}] the launching process's environment
        # @param host [String, nil] `--host`: `tmux`, `herdr`, or nil to choose from `env`
        # @param nvim_socket [String, nil] an editor socket the launch named; nil when derived
        # @param options [Hash] the tmux host's keywords; the herdr host reads only its session and cwd
        # @option options [String] :session the cockpit's name
        # @option options [String, nil] :socket tmux's `-L`; the default socket when nil
        # @option options [String] :cwd the directory every pane is pinned to
        # @option options [#call] :shell_out_factory `Shell::Out.new`, or a double
        # @return [TmuxHost, HerdrHost]
        # @raise [Herdr::Api::Refused] herdr is asked for and the environment names no herdr socket
        # @raise [TmuxOnlyFlag] herdr is chosen and a tmux-only flag was given
        def self.for(env, host: nil, nvim_socket: nil, **options)
          return TmuxHost.new(**options) unless chosen(env, host) == HERDR
          raise TmuxOnlyFlag, "--socket" if options[:socket]
          raise TmuxOnlyFlag, "--nvim-socket" if nvim_socket

          HerdrHost.from_env(env, session: options.fetch(:session), cwd: options.fetch(:cwd))
        end

        # @param env [Hash{String=>String}]
        # @param host [String, nil]
        # @return [String] the host's name
        def self.chosen(env, host) = host || (env["HERDR_ENV"] == "1" ? HERDR : TMUX)
        private_class_method :chosen
      end
    end
  end
end
