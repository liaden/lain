# frozen_string_literal: true

module Lain
  module Frontend
    class InputPane
      # Holds the input pane at 6 rows on the herdr host. herdr sizes panes by ratio alone and sends
      # no event when its client resizes, but it does signal the pane, so the pane asks herdr for
      # the ratio that gives it back its rows. The tmux host has a window-layout hook and gets
      # {Idle}, which installs nothing.
      #
      # The split to adjust is found from the tab's own tree, so it is right with the editor beside
      # the chat and without it. The trap only writes a byte to a pipe; the round trip runs from a
      # fiber, because a socket call may not run in trap context under the reactor.
      #
      # It must be installed before any Reline read: Reline's WINCH handler calls the one it found,
      # so the line editor's redraw and this re-seat both run, but a trap set after Reline's
      # replaces it until that read ends.
      class Reseat
        ROWS = 6
        BORDER = 2
        # Added to the ratio by the measured re-seat that held 6 rows at 30, 40, 50 and 80.
        NUDGE = 0.001

        # What the tmux host gets: nothing to watch.
        module Idle
          # @return [Object] whatever the block returns
          def self.watching(_task) = yield
        end

        # @param env [Hash{String=>String}] the pane's environment
        # @return [Reseat, Idle] a re-seat when the herdr host started the pane and said where herdr
        #   and the pane are; nothing to do otherwise, so a pane never dies over its height
        def self.from_env(env)
          pane = env["HERDR_PANE_ID"].to_s
          return Idle unless env["LAIN_UP_HOST"] == CLI::Up::Host::HERDR && !pane.empty?

          new(api: Herdr::Api.from_env(env), pane:)
        rescue Herdr::Api::Refused
          Idle
        end

        # @param api [Herdr::Api] the herdr server this pane runs in
        # @param pane [String] this pane's herdr id
        def initialize(api:, pane:)
          @api = api
          @pane = pane
        end

        # Traps SIGWINCH and re-seats from a fiber under `task` for as long as the block runs, then
        # puts back the handler it found.
        #
        # @param task [Async::Task] the reactor the re-seating fiber lives in
        # @return [Object] whatever the block returns
        def watching(task)
          wake, signal = IO.pipe
          previous = Signal.trap("WINCH") { poke(signal) }
          reseating = task.async { serve(wake) }
          yield
        ensure
          reseating&.stop
          Signal.trap("WINCH", previous || "SYSTEM_DEFAULT")
          [wake, signal].each { |pipe| pipe&.close }
        end

        private

        def poke(signal)
          signal.write_nonblock("w", exception: false)
        rescue IOError
          nil
        end

        # One round per burst of signals: whatever else is waiting is the same resize.
        def serve(wake)
          while wake.read(1)
            nil while wake.read_nonblock(64, exception: false).is_a?(String)
            reseat
          end
        end

        def reseat
          layout = @api.call("pane.layout", "pane_id" => @pane)["layout"]
          mine = pane_rect(layout)
          return if mine.nil? || mine["height"] - BORDER == ROWS

          seat(layout, mine)
        rescue Herdr::Api::Refused, TypeError, NoMethodError
          # A pane that cannot be re-seated is only the wrong height; the next resize tries again.
          nil
        end

        def seat(layout, mine)
          tab = layout["tab_id"]
          stack = enclosing_split(layout["splits"], mine)
          found = tab && stack && path_to(@api.call("layout.export", "tab_id" => tab).dig("layout", "root"), [])
          return unless found && found[:split]["direction"] == "down"

          height = stack["rect"]["height"]
          return if height <= ROWS + BORDER

          @api.call("layout.set_split_ratio", "pane_id" => @pane, "path" => found[:path],
                                              "ratio" => ratio(height, found[:second]))
        end

        def pane_rect(layout) = layout["panes"].find { |pane| pane["pane_id"] == @pane }&.fetch("rect")

        # The smallest split whose rectangle holds the pane's own is the one the pane is a child of.
        def enclosing_split(splits, mine)
          Array(splits).select { |split| holds?(split["rect"], mine) }.min_by { |split| area(split["rect"]) }
        end

        def holds?(outer, inner)
          outer["x"] <= inner["x"] && outer["y"] <= inner["y"] &&
            outer["x"] + outer["width"] >= inner["x"] + inner["width"] &&
            outer["y"] + outer["height"] >= inner["y"] + inner["height"]
        end

        def area(rect) = rect["width"] * rect["height"]

        # The path herdr names a split by: from the root, false for the first child and true for the
        # second, down to the split this pane is a direct child of.
        def path_to(node, path)
          return unless node.is_a?(Hash) && node["type"] == "split"

          [[false, "first"], [true, "second"]].each do |second, side|
            child = node[side]
            return { path:, split: node, second: } if child.is_a?(Hash) && child["pane_id"] == @pane

            deeper = path_to(child, [*path, second])
            return deeper if deeper
          end
          nil
        end

        # The ratio is the first child's share, so a pane that is the first child asks for its own
        # rows rather than for the rest.
        def ratio(height, second)
          mine = ROWS + BORDER
          second ? (height - mine).fdiv(height) + NUDGE : mine.fdiv(height) - NUDGE
        end
      end
    end
  end
end
