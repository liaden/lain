# frozen_string_literal: true

module Lain
  module CLI
    # Tells tmux to redraw the status line when the parked-approval count or the unseen egress flag
    # count changes, because `status-interval` alone leaves a new approval unseen for up to 5 seconds
    # under `lain up` and 15 under the plugin.
    #
    # Every change sends its own redraw, with no gap between them: a held-back change would sit
    # unseen after the last park of an idle epic, which is the delay this removes, and a redraw
    # is one short fork. It is best effort, so a missing tmux or a slow one never raises into
    # the {StatusFeed} that called it.
    class HudRepaint
      REFRESH_TIMEOUT = 2

      # The repaint for the process's own environment: inside tmux, `$TMUX` already names the
      # server a bare `tmux` reaches, so no socket is needed; outside it there is nothing to
      # repaint. Any lain chat in any tmux pane sends the refresh, which is harmless to a
      # session that was not its own.
      #
      # @param env [#[]]
      # @param shell_out_factory [#call] `Shell::Out.new`, or a double
      # @return [#call] takes a published state struct
      def self.from_environment(env = ENV, shell_out_factory: Shell::Out.public_method(:new))
        return StatusFeed::NO_REPAINT if env["TMUX"].to_s.empty?

        new(tmux: Up::Tmux.new(socket: nil, shell_out_factory:))
      end

      # @param tmux [Up::Tmux] the tmux the cockpit lives in
      def initialize(tmux:)
        @tmux = tmux
        @shown = [0, 0]
      end

      # @param state [Hash] a published state struct
      # @return [void]
      def call(state)
        counts = [state["approvals_pending"].to_i, state["egress_flagged"].to_i]
        return if counts == @shown

        @shown = counts
        @tmux.run("refresh-client", "-S", timeout: REFRESH_TIMEOUT)
      rescue Up::TmuxUnavailable, Shell::Out::Timeout
        nil
      end
    end
  end
end
