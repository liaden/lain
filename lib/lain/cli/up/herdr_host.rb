# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rbconfig"

module Lain
  module CLI
    class Up
      # The cockpit as a tab in the herdr workspace `lain up` runs in, built by 1 `layout.apply`.
      # herdr starts each leaf itself and hands it its own `HERDR_PANE_ID`, so the chat reports
      # from the pane lain made and never from the launching shell's.
      #
      # herdr keeps no user options, so the tab, its label and each pane's id and terminal live in a
      # file under the runtime dir, keyed by project, session and herdr server. Ids prove nothing:
      # a herdr restart restores a session under the same tab and pane ids with bare shells in the
      # panes, and a server whose state was lost numbers from 1 again. Terminal ids do. A launch
      # reattaches while the recorded chat and input pane both run, refuses while anything else of
      # this cockpit runs (a recorded pane, or a process on its input or editor socket, since a
      # second chat or nvim there would exit at once), and builds only when nothing does. lain
      # never closes a tab or pane: the human does.
      #
      # herdr removes a pane the moment its command exits, so the chat runs under
      # `exe/lain-chat-hold`, which starts it again on the restart status and otherwise holds a
      # failed chat's pane open, marking it held for the next launch to name.
      class HerdrHost
        # 6 rows at a 50-row client. herdr sizes panes by ratio only, so the input pane is not
        # held at 6 rows on other heights.
        INPUT_RATIO = 0.84
        EDITOR_RATIO = 0.5
        ROLES = { "nvim" => "editor", "chat" => "chat", "lain input" => "input" }.freeze
        private_constant :ROLES

        # Run with gems and RUBYOPT off: it loads nothing, and the launching bundle's
        # `-rbundler/setup` would only slow every chat pane's start.
        HOLD = [RbConfig.ruby, "--disable=gems,rubyopt", File.join(Paths::Shipped::GEM_ROOT, "exe", "lain-chat-hold")]
               .freeze
        private_constant :HOLD

        # A recorded cockpit whose chat and input pane both still run: the tab the input pane is in,
        # and the tab its editor runs in, nil when it has none running.
        Live = Data.define(:tab, :editor)
        private_constant :Live

        # Something of this cockpit still runs, so building another beside it would start a chat or
        # an nvim that exits at once.
        class StillRunning < Error; end

        # A pane `layout.apply` started exited before herdr could be asked about it.
        class PaneDied < Error; end

        ROLE_NAMES = { "chat" => "the chat", "input" => "the input pane", "editor" => "the editor" }.freeze
        private_constant :ROLE_NAMES

        # A directory name herdr's JSON API cannot carry.
        class Unnamable < Error
          # @param text [String] the bytes that are not UTF-8
          def initialize(text)
            super("herdr's API carries only UTF-8, and #{text.inspect} is not -- use the tmux cockpit " \
                  "(`lain up --host tmux`) for this directory")
          end
        end

        # @param env [Hash{String=>String}] the launching process's environment
        # @param session [String] the cockpit's name, so 2 cockpits on 1 project keep 2 tabs
        # @param cwd [String] the directory every pane is pinned to
        # @return [HerdrHost] a host on the herdr server `env` names
        # @raise [Herdr::Api::Refused] the environment names no herdr socket
        # @raise [Unnamable] `cwd` is not UTF-8
        def self.from_env(env, session:, cwd:)
          new(session:, cwd:, api: Herdr::Api.from_env(env), server: env.fetch("HERDR_SOCKET_PATH"), env:,
              paths: Paths.new(env:))
        end

        # A locale such as C tags a path's bytes as something other than UTF-8 even when they are;
        # herdr's API takes UTF-8, so the bytes are read as that and refused only when they are not.
        # Only the directory needs it: a pane command is already escaped byte by byte by then.
        #
        # @param text [String]
        # @return [String] the same bytes, tagged UTF-8
        # @raise [Unnamable] the bytes are not UTF-8
        def self.utf8(text)
          tagged = text.dup.force_encoding(Encoding::UTF_8)
          tagged.valid_encoding? ? tagged : raise(Unnamable, text)
        end

        # Leaves a restart to the hold wrapper this host runs the chat under, which starts the
        # fresh chat with `extra` once this one exits with `Repl::Outcome::RESTART`. The wrapper
        # restarts only on the file this writes, so a chat that exits 75 for any other reason is held.
        #
        # @param extra [Array<String>] words the restarted chat is given, such as `--resume NAME`
        # @param env [Hash{String=>String}] the chat's environment, where the wrapper names its restart file
        # @return [String, nil] the restart file written; nil, having written nothing, when no hold
        #   wrapper waits on this chat
        def self.write_restart(extra:, env: ENV)
          restart_file = env["LAIN_CHAT_RESTART"].to_s
          return unless env["LAIN_UP_HOST"] == Host::HERDR && !restart_file.empty?

          File.write(restart_file, JSON.generate(extra), perm: 0o600)
          restart_file
        end

        # @param session [String] the cockpit's name
        # @param cwd [String] the directory every pane is pinned to
        # @param api [Herdr::Api] the herdr server's API
        # @param server [String] the herdr server's socket, which keys the record to that server
        # @param env [Hash{String=>String}] where the chat's provider keys are read
        # @param paths [Paths] where the pane ids are recorded
        # @raise [Unnamable] `cwd` is not UTF-8
        def initialize(session:, cwd:, api:, server:, env:, paths:)
          @session = session
          @cwd = self.class.utf8(cwd)
          @api = api
          @env = env
          @input_socket = InputSocket.path(cwd:, name: session, paths:)
          @record = File.join(paths.runtime_dir, "up",
                              "#{paths.project_hash(cwd)}-#{session}-#{Digest::SHA256.hexdigest(server)[0, 12]}.json")
          @chat_state = "#{@record.delete_suffix(".json")}.chat"
        end

        # @return [String] the tab's label: the one it carries now once reattached, else the cockpit's own
        def name = @current_label || label

        # @return [String]
        def kind = "herdr tab"

        # @return [void]
        # @raise [Herdr::Api::Refused] herdr speaks another protocol, or cannot be reached
        def require_usable = @api.require_protocol

        # Asks herdr and changes nothing.
        #
        # @return [Boolean] whether the recorded chat and input pane both still run their terminals
        # @raise [StillRunning] another recorded pane of this cockpit still runs
        def reattach? = !standing.nil?

        # A herdr tab is rebuilt from its project and session alone.
        #
        # @return [Array<String>]
        def up_words = []

        # herdr has no attach: the tab opens in the client already running.
        #
        # @return [nil] nothing to exec
        def attach_argv(**) = nil

        # Every pane's command is composed before herdr is asked for anything, so a command that
        # refuses leaves no tab behind.
        #
        # @param layout [Host::Layout]
        # @return [Array<String>] warnings
        # @raise [Herdr::Api::Refused]
        # @raise [PaneDied] a pane exited as it started
        # @raise [StillRunning] a chat or nvim no record names already listens on this cockpit's socket
        # @raise [StillRunning] another launch built this cockpit after this one read the record
        def build(layout)
          launching do
            refuse_rebuilt
            refuse_listeners(layout)
            panes = applied(layout)
            @api.call("pane.focus", { "pane_id" => panes.fetch("input") })
          end
          []
        end

        # @param editor_wanted [Boolean] whether this launch asked for the editor pane
        # @return [Array<String>, nil] warnings; nil when the tab went between the question and the focus
        def reattach(editor_wanted:)
          @current_label = lookup("tab.get", "tab_id", standing.tab)&.dig("tab", "label")
          @api.call("tab.focus", { "tab_id" => standing.tab })
          @api.call("pane.focus", { "pane_id" => recorded.dig("panes", "input", "id") })
          return [] unless editor_wanted && !standing.editor

          ["tab '#{name}' is already open without the nvim pane -- reattaching as-is " \
           "(close the tab and re-run `lain up --nvim` for the cockpit)"]
        rescue Herdr::Api::Refused
          @current_label = nil
        end

        # herdr has no status line to put the HUD in.
        #
        # @param _hud [Hud]
        # @return [Array<String>] warnings
        def configure(_hud) = []

        # The chat reports from its own pane, so there is no launching pane to record.
        #
        # @return [Array<String>] warnings
        def record_caller(_env, **) = []

        # herdr removes a pane the moment its command exits and keeps no status to read back.
        #
        # @return [Array(nil, nil)]
        def pane_deaths = [nil, nil]

        private

        def label
          project = File.basename(@cwd)
          @session == DEFAULT_SESSION ? "lain: #{project}" : "lain: #{project} (#{@session})"
        end

        def held = "#{@chat_state}.held"

        # Held from the record's read through its write, so of 2 launches racing only 1 builds. The
        # lock file stays: unlinking it would let a waiting launch lock a file the next one no longer sees.
        def launching
          FileUtils.mkdir_p(File.dirname(@record))
          File.open("#{@record}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
            lock.flock(File::LOCK_EX)
            yield
          end
        end

        def applied(layout)
          FileUtils.rm_f(held)
          built = @api.call("layout.apply", { "root" => tree(layout), "tab_label" => label, "focus" => true,
                                              **workspace }).fetch("layout")
          tab = built["tab_id"]
          panes = pane_ids(built)
          records = panes.to_h { |role, id| [role, pane_record(id)] }
          write_record(tab, records.compact)
          refuse_dead(records.key(nil), tab)
          panes
        end

        def refuse_rebuilt
          now = read_record
          return if now == recorded

          raise StillRunning, "another lain up built tab #{described(now["tab"])} for this cockpit while this one " \
                              "was starting -- run lain up again to reattach to it"
        end

        def tree(layout)
          right = split("down", INPUT_RATIO, leaf("chat", held_chat(layout), env: @env.slice(*layout.provider_keys)),
                        leaf("lain input", shell(layout.input.call), env: { "LAIN_UP_HOST" => Host::HERDR }))
          layout.editor ? split("right", EDITOR_RATIO, leaf("nvim", shell(layout.editor.call)), right) : right
        end

        def held_chat(layout) = [*HOLD, @chat_state, layout.fresh_chat.call, layout.chat.call]

        # A leaf runs argv with no shell in front, so a pane command, written for a shell, gets one.
        def shell(command) = ["sh", "-c", command]

        # Read once per launch, so the reattach and the refusal rest on 1 reading. A terminal id is new
        # with each process herdr starts, so a recorded terminal still running is this cockpit's
        # wherever it sits and whatever its tab is called.
        def standing
          return @standing if defined?(@standing)

          @standing = assessed
        end

        def assessed
          running = recorded_panes.transform_values { |pane| running_tab(pane) }.compact
          refuse_held(running["chat"])
          return Live.new(tab: running["input"], editor: running["editor"]) if running["chat"] && running["input"]

          role, tab = running.first
          return unless role

          raise StillRunning, "#{ROLE_NAMES.fetch(role, role)} of this cockpit still runs in tab #{described(tab)} " \
                              "-- close that tab, then run lain up again"
        end

        def refuse_held(tab)
          status = File.read(held).strip if tab && File.exist?(held)
          return unless status

          raise StillRunning, "the chat of this cockpit exited with status #{status}, and its pane in tab " \
                              "#{described(tab)} is held open so its output can be read -- close that tab, then " \
                              "run lain up again"
        end

        def running_tab(pane)
          seen = lookup("pane.get", "pane_id", pane["id"])&.fetch("pane", nil)
          seen["tab_id"] if seen.is_a?(Hash) && seen["terminal_id"] == pane["terminal"]
        end

        def recorded_panes
          panes = recorded["panes"]
          panes.is_a?(Hash) ? panes.select { |_, pane| pane.is_a?(Hash) } : {}
        end

        def described(tab) = "'#{lookup("tab.get", "tab_id", tab)&.dig("tab", "label") || label}' (#{tab})"

        # No record names these, so where they run is unknown: a tab or a tmux cockpit.
        def refuse_listeners(layout)
          if Up.listening?(@input_socket)
            raise StillRunning, "a lain chat for this project and session already listens on #{@input_socket} -- " \
                                "close the tab or tmux session it runs in, then run lain up again, or pass " \
                                "#{layout.editor_socket ? "--session NAME --no-nvim" : "--session NAME"} for a " \
                                "second cockpit"
          end
          editor = layout.editor_socket&.call
          return unless editor && Up.listening?(editor)

          raise StillRunning, "something already listens on #{editor} (most likely the nvim of another lain " \
                              "cockpit) -- close the tab or tmux session it runs in, then run lain up again, or " \
                              "pass --no-nvim for a cockpit without the editor"
        end

        # herdr removes a pane the moment its command exits, so one gone already died as it started.
        #
        # @return [Hash, nil] the pane's id and terminal; nil when herdr no longer has it
        def pane_record(pane)
          seen = @api.call("pane.get", { "pane_id" => pane })["pane"]
          { "id" => pane, "terminal" => seen["terminal_id"] } if seen.is_a?(Hash)
        rescue Herdr::Api::Refused => e
          raise unless e.code == "pane_not_found"
        end

        # Raised after the survivors are recorded, so the next launch refuses beside them.
        def refuse_dead(role, tab)
          return unless role

          raise PaneDied, "the #{role} pane exited as it started and herdr removed it with its output; tab " \
                          "'#{label}' (#{tab}) still holds the rest -- close it, then run lain up again"
        end

        def lookup(method, key, id)
          reply = @api.call(method, { key => id })
          reply if reply.is_a?(Hash)
        rescue Herdr::Api::Refused
          nil
        end

        def split(direction, ratio, first, second)
          { "type" => "split", "direction" => direction, "ratio" => ratio, "first" => first, "second" => second }
        end

        # A herdr server started inside tmux hands its panes TMUX, which would send `Herdr::Target`
        # looking for a tmux cockpit instead of the pane herdr made.
        def leaf(label, argv, env: {})
          { "type" => "pane", "label" => label, "cwd" => @cwd, "env" => env.merge("TMUX" => ""), "command" => argv }
        end

        def workspace
          workspace = @env["HERDR_WORKSPACE_ID"].to_s
          workspace.empty? ? {} : { "workspace_id" => workspace }
        end

        def pane_ids(built)
          leaves(built.fetch("root")).to_h { |leaf| [ROLES.fetch(leaf["label"]), leaf.fetch("pane_id")] }
        end

        def leaves(node)
          node["type"] == "pane" ? [node] : [*leaves(node.fetch("first")), *leaves(node.fetch("second"))]
        end

        def write_record(tab, panes)
          FileUtils.mkdir_p(File.dirname(@record))
          staged = "#{@record}.#{Process.pid}"
          File.write(staged, JSON.generate({ "tab" => tab, "label" => label, "panes" => panes }), perm: 0o600)
          File.rename(staged, @record)
        end

        def recorded = @recorded ||= read_record

        def read_record
          fields = JSON.parse(File.read(@record))
          fields.is_a?(Hash) ? fields : {}
        rescue SystemCallError, JSON::ParserError
          {}
        end
      end
    end
  end
end
