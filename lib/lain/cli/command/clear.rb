# frozen_string_literal: true

module Lain
  module CLI
    module Command
      # `/clear`: ends this chat through a restart exit (a {Quit} that leaves the input pane
      # waiting) while the cockpit's tmux server, or on the herdr host the chat pane's hold
      # wrapper, starts the chat again in its pane, so the next chat
      # starts on a fresh session file with the same epic mounted and the input and editor
      # panes left standing. Nothing is cleared in place: lease release, the journal close
      # and the parked-approval drop are the ordinary exit's, which is why the exit has to
      # be clean.
      class Clear
        USAGE = "/clear -- restart this chat fresh in the same cockpit"

        # @param pane [String, nil] the pane this chat runs in
        # @param restart [#call] schedules the respawn; answers false outside a cockpit
        # @param in_place [#call] leaves the restart to the herdr hold wrapper; answers nil without one
        def initialize(pane: ENV.fetch("TMUX_PANE", nil), restart: Up.method(:respawn_chat),
                       in_place: Up::HerdrHost.method(:write_restart))
          @pane = pane
          @restart = restart
          @in_place = in_place
          freeze
        end

        def name = "clear"

        def usage = USAGE

        def returns_action?(_args) = true

        def call(_args, _env)
          return :relaunch if @in_place.call(extra: [])
          raise Error, refusal unless restarting?

          :restart
        end

        private

        # Quitting without a waiter armed would leave a dead pane, so a tmux that refuses keeps the chat.
        def restarting?
          @restart.call(pane: @pane)
        rescue Up::TmuxUnavailable => e
          raise Error, "the restart could not be set up, so this chat stays: #{e.message}"
        end

        def refusal
          "/clear restarts the chat pane of a `lain up` cockpit, and this plain chat has no cockpit pane to restart " \
            "-- use /rewind 0 to empty its context in place"
        end
      end
    end
  end
end
