# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "neovim"
require "socket"
require "tmpdir"

# The in-repo nvim plugin (plugin/nvim) -- thin, public API only. It owns
# the CONVENTIONS around the editor frontend (the deterministic server socket,
# :LainStart's layout, socket_path()/status()) and none of the protocol: the
# lain:// buffers, the :Lain* agent commands, and all RPC stay injected by the
# gem's runtime.lua at attach, so a bare `nvim --listen` attaches identically
# with no plugin installed. Same headless-nvim harness as
# neovim_runtime_spec.rb: a real editor driven over a control socket.
RSpec.describe "lain nvim plugin", :nvim do
  # Four fixture directories, and the last two are not decoration. The state
  # feed's path is computed from `$XDG_STATE_HOME` (falling back to `$HOME`)
  # since it moved out of the project tree, so an editor booted with the
  # operator's own environment resolves into the operator's own home -- and
  # this file WRITES at that path. Both variables are fixture-owned for every
  # boot, on both sides of the cross-pin.
  around do |example|
    @project = socket_tmpdir("lain-plugin-project")
    @runtime_dir = socket_tmpdir("lain-plugin-runtime")
    @state_home = socket_tmpdir("lain-plugin-state")
    @home = socket_tmpdir("lain-plugin-home")
    @control = File.join(@runtime_dir, "control.sock")
    example.run
  ensure
    stop_nvim
    [@project, @runtime_dir, @state_home, @home].compact.each { |dir| FileUtils.remove_entry(dir) }
  end

  def plugin_root
    File.expand_path("../../plugin/nvim", __dir__)
  end

  # "the help file names this command" -- word-boundaried, which is the whole of
  # it: without the boundary a LONGER command's name certifies a shorter one, and
  # `:LainNote` has been a prefix of `:LainNoteDone` since protocol 9. A method
  # rather than an inline regex so the example that pins the boundary constrains
  # the sweep itself rather than a second copy of the same expression.
  def documents?(doc, name) = doc.match?(/:#{name}\b/)

  # The prose that hangs off one `*tag*` line, up to whichever comes first:
  # the next tag-only line, or the end of the file. The reason to need
  # this rather than the buffers sweep's whole-SECTION split
  # (`doc.split(/^-{78}$/)`): several commands share one `-{78}`-delimited
  # section in 6.4 RUNTIME COMMANDS, so that split cannot tell
  # `*:LainSurveyAdd*`'s paragraph from `*:LainReviewOpen*`'s. A tag can sit
  # directly above ANOTHER tag with no blank line between (`*:LainReviewOpen*`
  # then `*lain://review*`) -- those are both this entry's own header, not the
  # next entry starting, so the leading run of tag-only lines is skipped
  # before the paragraph is collected.
  def any_tag_line?(line) = line.match?(/\A\s*\*\S+\*\s*\z/)

  def tag_section(doc, tag)
    lines = doc.lines
    start = lines.find_index { |line| line.match?(/\A\s*\*#{Regexp.escape(tag)}\*\s*\z/) }
    raise "no *#{tag}* in doc/lain.txt" if start.nil?

    after_header = lines[(start + 1)..].drop_while { |line| any_tag_line?(line) }
    after_header.take_while { |line| !any_tag_line?(line) }.join
  end

  # --clean skips the human's config but still sources plugin/ files from any
  # rtp we add, which is exactly how an installed plugin loads.
  # `state:` and `home:` are spelled with an explicit default rather than
  # `|| @state_home`, because `nil` has to mean UNSET here: a nil value in a
  # spawn env hash removes the variable from the child, which is how the
  # XDG-absent branch gets exercised at all.
  def boot_nvim(plugin: true, xdg: nil, state: :fixture, home: :fixture, extra_args: [])
    args = [HeadlessEditor.binary, "--headless", "--clean"]
    args += ["--cmd", "set rtp+=#{plugin_root}"] if plugin
    args += extra_args
    args += ["--listen", @control]
    env = { "XDG_RUNTIME_DIR" => xdg || @runtime_dir,
            "XDG_STATE_HOME" => fixture_default(state, @state_home),
            "HOME" => fixture_default(home, @home) }
    @pid = spawn(env, *args, chdir: @project, out: File::NULL, err: File::NULL)
    wait_for_boot(@control)
  end

  # The socket FILE appears at bind, before listen, so existence is not
  # readiness: only a completed connect is. A `pid` that has already exited
  # fails now, naming the exit, rather than after the deadline.
  def wait_for_listen(path, timeout: 10, pid: nil, &on_reaped)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    begin
      UNIXSocket.new(path).close
    rescue Errno::ENOENT, Errno::ECONNREFUSED
      raise_if_exited(pid, path, &on_reaped)
      raise "nvim control socket #{path} never accepted a connection within #{timeout}s" if
        Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.02
      retry
    end
  end

  def raise_if_exited(pid, path)
    return if pid.nil?

    _, status = Process.wait2(pid, Process::WNOHANG)
    return unless status

    yield if block_given?
    raise "nvim exited (#{status}) before listening on #{path}"
  end

  # The wait reaps a dead child, so @pid is dropped for teardown to skip.
  def wait_for_boot(path)
    wait_for_listen(path, pid: @pid) { @pid = nil }
  end

  def fixture_default(value, fallback) = value == :fixture ? fallback : value

  def stop_nvim
    @inspector = nil
    return if @pid.nil?

    Process.kill("TERM", @pid)
    Process.wait(@pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    @pid = nil
  end

  def inspector
    @inspector ||= Neovim.attach_unix(@control)
  end

  def lua(code, *args)
    inspector.exec_lua(code, args)
  end

  def wait_until(timeout: 8)
    deadline = Time.now + timeout
    result = yield
    until result
      raise "timed out waiting for editor state" if Time.now > deadline

      sleep 0.02
      result = yield
    end
    result
  end

  # The editor's own cwd feeds the hash, so a symlinked tmpdir can never make
  # the expectation and the implementation disagree about the path.
  def nvim_cwd
    lua("return vim.fn.getcwd()")
  end

  def deterministic_socket
    File.join(@runtime_dir, "lain", "nvim-#{Digest::SHA256.hexdigest(nvim_cwd)[0, 12]}.sock")
  end

  # The relocated state feed, from the SAME authority the gem itself reads
  # ({Lain::ProjectDir}) rather than a hand-rolled third copy of the recipe --
  # rooted at the editor's own (kernel-resolved) cwd, over the same XDG bases
  # the editor was spawned with. `paths:` is injected and not defaulted on
  # purpose: {Lain::Paths} defaults to the real `ENV`, so the bare
  # `ProjectDir.new(root:)` this helper used to be resolved into the operator's
  # own `~/.local/state/lain/status/` -- and the two examples below write
  # there, once per run, keyed by a tmpdir hash nothing ever collects.
  def deterministic_state_path(state: @state_home, home: @home)
    paths = Lain::Paths.new(env: { "XDG_STATE_HOME" => state, "HOME" => home })
    Lain::ProjectDir.new(root: nvim_cwd, paths:).state_path
  end

  def serverlist
    lua("return vim.fn.serverlist()")
  end

  def setup!(lua_opts = "{}")
    lua("require('lain').setup(#{lua_opts})")
  end

  # A state feed published where the gem publishes it, returning the path so an
  # example asserts against the file it actually wrote.
  def publish(state)
    deterministic_state_path.tap do |path|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, JSON.generate(state))
    end
  end

  def layout_views
    %w[lain://journal lain://timeline lain://inbox lain://request]
  end

  describe "waiting for the control socket" do
    # bind makes the file appear; only listen makes a connect succeed.
    def bind_only(path)
      Socket.new(:UNIX, :STREAM).tap { |sock| sock.bind(Addrinfo.unix(path)) }
    end

    it "returns only after a listen that lags the bind arrives" do
      sock = bind_only(@control)
      listening = false
      lagging = Thread.new do
        sleep 0.4
        listening = true
        sock.listen(1)
      end
      wait_for_listen(@control, timeout: 5)
      expect(listening).to be(true)
    ensure
      lagging&.join
      sock&.close
    end

    it "names the exit when nvim dies before it listens, without waiting out the deadline" do
      @pid = spawn("sh", "-c", "exit 3")
      expect { wait_for_listen(@control, timeout: 5, pid: @pid) }
        .to raise_error(RuntimeError, /exited.*#{Regexp.escape(@control)}|#{Regexp.escape(@control)}.*exited/)
    end

    it "leaves teardown clean after the boot wait reaped a dead nvim" do
      @pid = spawn("sh", "-c", "exit 3")
      expect { wait_for_boot(@control) }.to raise_error(RuntimeError, /exited/)
      expect { stop_nvim }.not_to raise_error
    end

    it "fails naming the socket when nothing ever listens" do
      sock = bind_only(@control)
      expect { wait_for_listen(@control, timeout: 0.3) }
        .to raise_error(RuntimeError, /#{Regexp.escape(@control)}/)
    ensure
      sock&.close
    end
  end

  describe "setup() owns the conventions" do
    it "serves the deterministic runtime-dir socket from VimEnter" do
      boot_nvim(extra_args: ["--cmd", "lua require('lain').setup({})"])
      sock = deterministic_socket
      wait_until { File.exist?(sock) }
      expect(serverlist).to include(sock)
    end

    it "honors the project .lain/nvim.sock override" do
      Dir.mkdir(File.join(@project, ".lain"))
      boot_nvim
      setup!
      sock = File.join(nvim_cwd, ".lain", "nvim.sock")
      expect(File.exist?(sock)).to be(true)
      expect(serverlist).to include(sock)
    end

    it "reclaims a socket left behind by a dead instance" do
      boot_nvim
      sock = deterministic_socket
      FileUtils.mkdir_p(File.dirname(sock))
      UNIXServer.new(sock).close # bound then dead: the file stays, connects refuse
      setup!
      expect(serverlist).to include(sock)
      expect { UNIXSocket.new(sock).close }.not_to raise_error
    end

    it "respects a live instance that already owns the socket" do
      boot_nvim
      sock = deterministic_socket
      FileUtils.mkdir_p(File.dirname(sock))
      server = UNIXServer.new(sock)
      begin
        setup!
        expect(serverlist).not_to include(sock)
        expect(File.exist?(sock)).to be(true)
      ensure
        server.close
      end
    end

    it "lets setup opts override the socket, beating vim.g.lain_*" do
      boot_nvim
      g_sock = File.join(@runtime_dir, "from-g.sock")
      opt_sock = File.join(@runtime_dir, "from-opts.sock")
      lua("vim.g.lain_socket = ...", g_sock)
      expect(lua("return require('lain').socket_path()")).to eq(g_sock)
      setup!("{ socket = '#{opt_sock}' }")
      expect(lua("return require('lain').socket_path()")).to eq(opt_sock)
      expect(serverlist).to include(opt_sock)
    end

    # Panel fix 3 / probe b1: reclaim may only ever delete a SOCKET. A user's
    # regular file parked at the deterministic path survives; this instance
    # just serves no socket (serverstart fails inside its pcall).
    it "never deletes a regular file parked at the socket path" do
      boot_nvim
      sock = deterministic_socket
      FileUtils.mkdir_p(File.dirname(sock))
      File.write(sock, "precious user bytes")
      setup!
      expect(File.read(sock)).to eq("precious user bytes")
      expect(serverlist).not_to include(sock)
    end

    it "makes serverstart opt-out" do
      boot_nvim
      setup!("{ serverstart = false }")
      expect(serverlist).to eq([@control])
    end
  end

  describe "public API only, protocol stays injected" do
    it "socket_path() computes the path without serving or creating it" do
      boot_nvim
      sock = lua("return require('lain').socket_path()")
      expect(sock).to eq(deterministic_socket)
      expect(File.exist?(sock)).to be(false)
      expect(serverlist).to eq([@control])
    end

    # Panel fix 2 / probe a: the GLOBAL cwd feeds the hash -- :lcd in a window
    # must not fork the socket identity away from the one VimEnter served.
    it "socket_path() is unmoved by :lcd" do
      Dir.mkdir(File.join(@project, "sub"))
      boot_nvim
      before = lua("return require('lain').socket_path()")
      lua("vim.cmd('lcd sub')")
      expect(lua("return require('lain').socket_path()")).to eq(before)
    end

    # Panel fix 1: the XDG spec says a non-absolute XDG_RUNTIME_DIR is invalid
    # and must be ignored, so the path falls back to /tmp/lain.
    it "ignores a non-absolute XDG_RUNTIME_DIR" do
      boot_nvim(xdg: "not/absolute")
      sock = lua("return require('lain').socket_path()")
      expect(sock).to eq("/tmp/lain/nvim-#{Digest::SHA256.hexdigest(nvim_cwd)[0, 12]}.sock")
    end

    # The state feed moved out of the project tree; this pins the
    # renderer against the file's actual (new) home rather than the retired
    # in-tree spelling.
    it "status() reads the relocated XDG state file, nil when absent" do
      boot_nvim
      expect(lua("return require('lain').status()")).to be_nil
      publish("cache" => "warm", "inbox" => 2)
      expect(lua("return require('lain').status()")).to eq("cache" => "warm", "inbox" => 2)
    end

    # The HUD arrives ALREADY RENDERED in the published struct, so a lualine
    # component asks for a string rather than re-deriving a glyph, a deadline
    # comparison and a clamped percentage in Lua. That derivation lives in
    # Lain::StatusFeed::Reading, once, and nothing here carries a copy of it.
    it "hud() returns the published line, and nothing when none has been published" do
      boot_nvim
      expect(lua("return require('lain').hud()")).to be_nil

      publish("inbox_count" => 2, "hud" => "\u{1F525} agents 1 · inbox 2 ")

      expect(lua("return require('lain').hud()")).to eq("\u{1F525} agents 1 · inbox 2 ")
    end

    it "hud() appends the review count once, marks a stale one, and ignores a hud that is not a count" do
      boot_nvim
      state = publish("hud" => "\u{1F525} agents 1 · inbox 2 ")
      reviews = File.join(@state_home, "lain", "reviews.json")
      expect(File.dirname(state, 3)).to eq(File.dirname(reviews))

      File.write(reviews, JSON.generate("hud" => "reviews 7+2", "stale" => false))
      expect(lua("return require('lain').hud()")).to eq("\u{1F525} agents 1 · inbox 2 · reviews 7+2")

      File.write(reviews, JSON.generate("hud" => "reviews 7+2", "stale" => true))
      expect(lua("return require('lain').hud()")).to eq("\u{1F525} agents 1 · inbox 2 · reviews 7+2?")

      ["reviews 1\e[31m#(id)", "reviews 7#[fg=red]", "reviews 7\n", "reviews +", "reviews 7++", "reviews 7+", "rv 7",
       "reviews #{"9" * 100_000}a"].each do |text|
        File.write(reviews, JSON.generate("hud" => text, "stale" => false))
        expect(lua("return require('lain').hud()")).to eq("\u{1F525} agents 1 · inbox 2 ")
      end

      File.write(reviews, '{"stale":true,"hud":"reviews 7+2"}')
      expect(lua("return require('lain').hud()")).to eq("\u{1F525} agents 1 · inbox 2 · reviews 7+2?")
    end

    # A state file from a lain too old to publish the line: absence, not an
    # error and not a half-derived guess.
    it "hud() answers nothing for a state file carrying no published line" do
      boot_nvim
      publish("inbox_count" => 2)

      expect(lua("return require('lain').hud()")).to be_nil
    end

    # AC: given a session whose state file lives outside the project, the
    # plugin's own resolver names THAT file -- not merely "some path".
    it "state_path() resolves to the file at the new XDG location" do
      boot_nvim
      published = publish("ok" => true)
      resolved = lua("return require('lain').state_path()")
      expect(resolved).to eq(published)
      expect(File.exist?(resolved)).to be(true)
      expect(resolved).not_to start_with(@project)
    end

    # The cross-language pin, with nothing written to disk to make it true --
    # the property `socket_path()`'s cross-pin holds for the socket, held for
    # the state path.
    it "state_path() agrees with Ruby's ProjectDir, byte for byte" do
      boot_nvim
      resolved = lua("return require('lain').state_path()")
      expect(resolved).to eq(deterministic_state_path)
      expect(File.exist?(resolved)).to be(false)
    end

    # The branch the default spelling never reaches: with no XDG_STATE_HOME the
    # base is `$HOME/.local/state/lain`, and Ruby agrees there too.
    it "state_path() falls back to $HOME/.local/state without XDG_STATE_HOME" do
      boot_nvim(state: nil)
      resolved = lua("return require('lain').state_path()")
      expect(resolved).to eq(deterministic_state_path(state: nil))
      expect(resolved).to start_with("#{@home}/.local/state/lain/status/")
    end

    # An absolute XDG_STATE_HOME must never consult $HOME at all -- the refusal
    # below is a property of the PATH, not of the plugin, and a renderer that
    # validated $HOME eagerly would go dark on a session that resolves fine.
    it "state_path() never consults a hostile HOME when XDG_STATE_HOME is absolute" do
      boot_nvim(home: "not/absolute")
      expect(lua("return require('lain').state_path()")).to eq(deterministic_state_path)
    end

    # File.join strips exactly one trailing separator and a `..` concatenation
    # does not, so a base spelled `/x/state/` is where "byte for byte" stops
    # being true -- silently, since POSIX collapses `//` and the HUD renders
    # either way. The fixture is canonical everywhere else in this file, which
    # is precisely why this needs its own example.
    it "matches File.join's trailing-separator rule on the XDG base" do
      trailing = "#{@state_home}/"
      boot_nvim(state: trailing)
      resolved = lua("return require('lain').state_path()")
      expect(resolved).to eq(deterministic_state_path(state: trailing))
      expect(resolved).not_to include("//")
    end

    # The trap {Lain::Paths::NonAbsoluteHome} closes on the Ruby side, closed
    # here too: libuv's os_homedir() reads $HOME first and hands a relative one
    # straight back, exactly as ruby's `Dir.home` does. A relative base
    # resolves against the editor's cwd, which is the project -- that same
    # relocation wearing an XDG-shaped hat -- so there is NO path rather than a
    # relative one.
    it "refuses a non-absolute HOME rather than naming a path inside the project" do
      boot_nvim(state: nil, home: "not/absolute")
      expect(lua("return require('lain').state_path()")).to be_nil
      expect(lua("return require('lain').status()")).to be_nil
    end

    # The retired default, kept settable for anyone who pinned it: an override
    # bypasses the XDG computation entirely and resolves the legacy way.
    it "honors a state_path override, absolute as given and relative to cwd" do
      boot_nvim
      setup!("{ state_path = '.lain/state.json' }")
      expect(lua("return require('lain').state_path()")).to eq(File.join(nvim_cwd, ".lain", "state.json"))
      setup!("{ state_path = '/srv/pinned/state.json' }")
      expect(lua("return require('lain').state_path()")).to eq("/srv/pinned/state.json")
    end

    it ":LainStart lays out windows over the runtime-injected buffers once attached" do
      boot_nvim
      setup!
      channel = Lain::Channel.new
      frontend = Lain::Frontend::Neovim.new(forks: no_forks, channel:, socket_path: deterministic_socket)
      frontend.run do
        wait_until do
          layout_views.none? { |name| lua("return vim.fn.bufnr(...)", name) == -1 }
        end
        inspector.command("LainStart")
        shown = lua(<<~LUA)
          local out = {}
          for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            table.insert(out, vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
          end
          return out
        LUA
        expect(shown).to match_array(layout_views)
      end
    end

    # THE AUTOMATIC PATH, which the example above does not exercise: it waits
    # for every buffer and only then types :LainStart. The cockpit types
    # :LainStart at STARTUP, before any attach, so what has to work is the
    # one-shot -- and it did not. It armed on LainAttach, which the runtime
    # fires carrying buffer NAMES because "the buffers themselves are created
    # lazily by the first render". At that instant nothing has primed, every
    # column filters to empty, and the hook is spent warning "no lain:// buffers
    # to lay out yet". Measured in a live cockpit: augroup consumed, tabs=1,
    # wins=1, six buffers present and none displayed.
    it "lays out automatically when :LainStart precedes the attach, as the cockpit types it" do
      boot_nvim
      setup!
      inspector.command("LainStart") # armed BEFORE anything attaches

      channel = Lain::Channel.new
      frontend = Lain::Frontend::Neovim.new(forks: no_forks, channel:, socket_path: deterministic_socket)
      frontend.run do
        shown = wait_until do
          names = lua(<<~LUA)
            local out = {}
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
              table.insert(out, vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
            end
            return out
          LUA
          names if names.any? { |name| name.start_with?("lain://") }
        end

        expect(shown).to match_array(layout_views)
      end
    end

    # The runtime injected the way the frontend injects it, with no frontend
    # behind it, so each prime below is its own batch rather than the
    # frontend's single burst.
    def inject_runtime
      lua(Lain::Frontend::Neovim::RuntimeLoader.new.source,
          Lain::VERSION, Lain::Frontend::Neovim.protocol, inspector.channel_id)
    end

    # The session tab's window tree with each leaf named for its buffer, which is
    # what "in the configured columns" means: a row of columns, each a stack.
    def session_layout
      lua(<<~LUA)
        local function named(node)
          if node[1] == "leaf" then return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(node[2])) end
          local out = { node[1] }
          for _, child in ipairs(node[2]) do table.insert(out, named(child)) end
          return out
        end
        for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
          if vim.t[tab].lain_session then
            return named(vim.fn.winlayout(vim.api.nvim_tabpage_get_number(tab)))
          end
        end
        return nil
      LUA
    end

    def lain_messages = lua("return vim.api.nvim_exec2('messages', { output = true }).output").scan(/^lain: .*/)

    it "fills the session layout in as each buffer arrives in a batch of its own" do
      boot_nvim
      setup!
      inspector.command("LainStart")
      inject_runtime

      primes = ["_G.__lain.render({ 'journal' })",
                "_G.__lain.set_view('lain://timeline', { 'timeline' })",
                "_G.__lain.set_view('lain://inbox', { 'inbox' })",
                "_G.__lain.set_request('lain://request', { 'request' })"]
      primes.each_with_index do |prime, index|
        lua(prime)
        wait_until { session_layout.to_s.scan("lain://").size == index + 1 }
      end

      expect(session_layout).to eq(["row", "lain://journal",
                                    ["col", "lain://timeline", "lain://inbox", "lain://request"]])
    end

    it "switches to the one session tab when :LainStart runs again, never opening a second" do
      boot_nvim
      setup!
      inject_runtime
      lua("_G.__lain.render({ 'journal' })")
      inspector.command("LainStart")
      inspector.command("tabfirst")

      inspector.command("LainStart")

      expect(lua("return { #vim.api.nvim_list_tabpages(), vim.t.lain_session == true }")).to eq([2, true])
    end

    # An attached runtime older than the placement policy: the plugin says so
    # once rather than raising on every render.
    it "says once that an attached runtime is too old to place windows" do
      boot_nvim
      setup!
      lua("vim.g.lain_rpc_version = 9; _G.__lain = { protocol = 9 }")
      inspector.command("LainStart")
      2.times { lua("vim.api.nvim_exec_autocmds('User', { pattern = 'LainRender' }); vim.wait(50)") }

      expect(lain_messages).to contain_exactly(a_string_including("runtime"))
    end

    it "warns once when :LainStart is typed before anything attached" do
      boot_nvim
      setup!
      2.times { inspector.command("LainStart") }

      expect(lain_messages.size).to eq(1)
    end

    it "says nothing when the cockpit runs :LainStart at startup" do
      boot_nvim(extra_args: ["-c", "LainStart"])
      wait_until { lua("return vim.v.vim_did_enter") == 1 }

      expect(lain_messages).to be_empty
    end

    # The card's discipline clause, pinned mechanically the way
    # the Lain/TerminalOutput cop pins stdout: the plugin may READ buffer names,
    # never create or write buffers, and never speak RPC -- that all belongs
    # to the injected runtime.
    it "ships no buffer logic and no RPC handling" do
      sources = Dir[File.join(plugin_root, "**", "*.lua")]
      expect(sources).not_to be_empty
      forbidden = %w[nvim_create_buf nvim_buf_set_lines rpcrequest rpcnotify __lain]
      # The one runtime name the plugin may use is the placement call, and only
      # inside the function that makes it.
      placement = /^local function place_session\(.*?^end$/m
      holders = sources.select { |path| File.read(path).match?(placement) }
      expect(holders).to eq([File.join(plugin_root, "lua/lain/init.lua")])
      expect(File.read(holders.first)[placement].scan("_G.__lain.place(").size).to eq(1)
      named = File.read(holders.first)[placement].scan(/[\w.]*__lain[\w.]*/).uniq
      expect(named).to all(satisfy { |name| ["_G.__lain", "_G.__lain.place"].include?(name) })
      sources.each do |path|
        content = File.read(path).sub(placement, "")
        forbidden.each do |token|
          expect(content).not_to include(token), "#{path} must not reference #{token}"
        end
      end
    end

    # The panel's doc obligations: trust LainAttach data.protocol over
    # g:lain_rpc_version, name the priming burst, and table the User events
    # and lain* highlight groups (source of truth: runtime.lua's comments).
    it "documents the injected contract and generates helptags" do
      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      expect(doc).to include("LainAttach").and include("LainRender")
      expect(doc).to include("data.protocol").and include("g:lain_rpc_version")
      expect(doc).to match(/prim/i)
      %w[lainToolName lainDigest lainRole lainEventKind lainAge lainSender].each do |group|
        expect(doc).to include(group)
      end

      # The stamps are GONE, and their absence is the assertion. Every heading in
      # this doc used to carry a parenthesised "(protocol n)" pinned to the gem's
      # constant -- which worked, and cost a sweep across seven headings on every
      # bump. There is no constant now: the handshake token is a digest of the
      # injected runtime, so a number written here would be a number with nothing
      # to be checked against, which is the defect the digest replaced.
      #
      # Prose recording when a feature landed ("since protocol 9, b:lain_view no
      # longer names a view") is a different shape and is deliberately left alone:
      # it is history, and history does not go stale.
      expect(doc).to include("LainReviewDone").and include("LainAnnotate")
      stamps = doc.scan(/\(protocol \d+\)/i)
      expect(stamps).to be_empty,
                        "doc/lain.txt carries hand-written protocol stamps again: #{stamps.uniq.inspect}"

      # The contract section's own heading and its TOC line, anchored by name --
      # the two places a sweep that renamed or dropped the section would show, and
      # the one thing the stamps were structurally good for.
      expect(doc).to match(/^6\. THE ATTACH CONTRACT\s+\*lain-contract\*/)
      expect(doc).to match(/^\s+6\. The attach contract [. ]+\|lain-contract\|/)

      Dir.mktmpdir("lain-helptags") do |dir|
        FileUtils.cp(File.join(plugin_root, "doc", "lain.txt"), dir)
        system(HeadlessEditor.binary, "--clean", "--headless", "-c", "helptags #{dir}", "-c", "qa!",
               out: File::NULL, err: File::NULL)
        expect(File.exist?(File.join(dir, "tags"))).to be(true)
      end
    end

    # A refused attach is the one contract change a human meets as a
    # REFUSAL rather than as a capability, so the doc owes them the whole of it:
    # what happened, that the editor is untouched, what to do instead, and --
    # the part a "just say it refuses" paragraph drops -- that a lain which
    # crashed does NOT wedge their editor. That last sentence is the difference
    # between the guard as built and the guard that detects presence, which is
    # exactly the confusion a human hits at the worst moment.
    it "documents one lain per editor, its marker, and the crashed case" do
      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      expect(doc).to include("*lain-ownership*").and include("*__lain.channel*")
      expect(doc).to match(/refused/i).and match(/crashed/i).and match(/live/i)
    end

    # `:LainSurveyAdd` sends nothing today -- `Gestures#routes`
    # (`human_replies.rb:843-852`) has no `survey_add` entry -- so the manual
    # must say so rather than describing a working gesture. Scoped to the
    # `*:LainSurveyAdd*` paragraph itself, {#tag_section}'s own reason: a
    # whole-file `match?` would pass with the caveat sitting anywhere in the
    # doc while the paragraph beside the tag still claimed it works.
    # `:LainReviewOpen` is the control -- a gesture that DOES work -- so this
    # also catches the words drifting onto every entry and going meaningless.
    it "marks :LainSurveyAdd as not yet available, unlike a gesture that works" do
      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))

      expect(tag_section(doc, ":LainSurveyAdd")).to match(/not yet available/i)
      expect(tag_section(doc, ":LainReviewOpen")).not_to match(/not yet available/i)
    end

    # The command list is READ OFF the runtime rather than written down here,
    # because a written-down list is what drifted: :LainPin shipped undocumented
    # and stayed that way through two doc passes. The runtime's `define` is the
    # one place a runtime command comes into existence, so scanning it makes
    # "documented" a property of the runtime rather than of somebody's memory --
    # a new command now fails this example BY NAME until doc/lain.txt names it.
    #
    # Read through {RuntimeLoader} rather than off runtime.lua, which is now only
    # the chunk's HEAD: every `define` site moved into runtime/*.lua, so a
    # single-file read scanned the one file that defines no commands and answered
    # a confident []. The loader is what nvim is actually sent, which makes this
    # the one scan that cannot go stale as modules are added -- and adding them is
    # the plan for the next six cards.
    #
    # Only the runtime's own commands are checked. :LainStart is the plugin's
    # and is documented in |lain-api|, which is the section this doc owns
    # outright; the contract section documents what the gem injects.
    it "documents every command the runtime defines" do
      runtime = Lain::Frontend::Neovim::RuntimeLoader.new.source
      commands = runtime.scan(/define\("(\w+)"/).flatten
      expect(commands).to include("LainPin", "LainOpen", "LainSend")

      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      expect(commands.reject { |name| documents?(doc, name) }).to be_empty
    end

    # The predicate above, stated on two sentences instead of on the shipped help
    # file, because nothing in the suite established that its word boundary is the
    # guard rather than decoration -- the panel replaced it with a bare `include?`
    # and every example stayed green. It is the same method the sweep calls, so this
    # constrains the sweep and not a copy of it, and it needs no editor.
    #
    # A bare include? lets a LONGER command certify a shorter one, which stopped
    # being hypothetical at protocol 9: `:LainNote` IS a prefix of `:LainNoteDone`,
    # so the boundary is the only thing between an undocumented `:LainNote` and a
    # green run. (nvim itself is not confused -- `exists(':LainNote')` answers 2, an
    # exact full match, because an exact name beats an abbreviation.)
    it "refuses to let a longer command's name certify a shorter one" do
      expect(documents?("Inside a review: `:LainNoteDone`.", "LainNote")).to be(false)
      expect(documents?("Inside a review: `:LainNote`, `:LainNoteDone`.", "LainNote")).to be(true)
    end

    # The same sweep from the other side, and only this direction catches the defect
    # that prompted it: the plan for this chunk assumed a `:LainDiffOpen`, and nothing
    # ever defined one. A doc naming a command that does not exist passes `helptags`,
    # passes the sweep above (which only walks runtime -> doc), and answers E492 to
    # the first human who types it. `:LainStart` is the exception BY SOURCE, not by
    # name: the plugin defines it, so it is read off plugin/nvim the same way the
    # runtime's are read off the loader, and neither list is written down here.
    #
    # Scanned WITHOUT requiring the colon, because requiring it was a hole the panel
    # walked through: `Use LainDiffOpen to open the pair.` named a command nothing
    # defines and passed. The Lain-named things that are legitimately not commands
    # are the two User autocmd patterns, subtracted by reading the runtime's own
    # `pattern = "Lain..."` sites -- the same by-source rule :LainStart follows.
    it "names no command that neither the runtime nor the plugin defines" do
      runtime = Lain::Frontend::Neovim::RuntimeLoader.new.source
      plugin = Dir[File.join(plugin_root, "**", "*.lua")].map { |path| File.read(path) }.join
      defined_commands = runtime.scan(/define\("(\w+)"/).flatten |
                         plugin.scan(/nvim_create_user_command\("(\w+)"/).flatten
      expect(defined_commands).to include("LainStart")

      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      events = runtime.scan(/pattern = "(Lain\w+)"/).flatten
      documented = doc.scan(/\bLain[A-Z]\w+\b/).uniq - events
      expect(documented).not_to be_empty
      undefined = documented - defined_commands
      expect(undefined).to be_empty, "doc/lain.txt names commands nothing defines: #{undefined.inspect}"
    end

    # The first documentation correction, and the half nothing read: deleting the
    # whole `Since protocol 9, b:lain_view no longer always names a VIEW` paragraph
    # left the suite green at 0 failures. The history entry's copy is doubly pinned;
    # the help file's -- the one a human writing a config actually reads, which is
    # the group that was being misled -- was pinned nowhere.
    #
    # Scoped to the SECTION that documents b:lain_view, because both strings appear
    # again in |lain-review-diff| and a whole-file `include?` would pass with 6.2
    # still saying the set is closed. The old side's prefix is read off the runtime
    # that writes it, never written down here: it is one constant in one module, and
    # a second spelling of it in a spec is the drift this file keeps closing.
    it "warns, where it documents b:lain_view, that the name is no longer a closed set" do
      runtime = Lain::Frontend::Neovim::RuntimeLoader.new.source
      old_prefix = runtime[/OLD_PREFIX = "([^"]+)"/, 1]
      expect(old_prefix).not_to be_nil

      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      buffers = doc.split(/^-{78}$/).find { |section| section.include?("*lain-buffers*") }
      expect(buffers).not_to be_nil, "doc/lain.txt has no *lain-buffers* section"
      expect(buffers).to include(old_prefix).and include("b:lain_review_side")
    end

    # `helptags` builds an index of the tags a file DEFINES and never looks at
    # the ones it REFERENCES, so a |lain-review| pointing at a section that was
    # never written generates tags happily and answers E149 the moment a human
    # follows it. The TOC did exactly that. Only lain's own tags are checked --
    # references to vim's help (|User|, |E89|, |za|) resolve against runtime
    # files this spec has no business indexing.
    #
    # `lain[-.]`, not `lain-`: the FUNCTION tags (|lain.status()|,
    # |lain.socket_path()|, |lain.state_path()|) are spelled with a dot and sat
    # outside this sweep entirely until they were counted in. All of them
    # resolve today; the point of the example is that a typo in one could not
    # have been caught, which is the exact hole it exists to close.
    it "resolves every lain tag it points at" do
      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      defined_tags = doc.scan(/\*(lain[^\s*]*|:Lain\w+|b:lain\w+|User-Lain\w+)\*/).flatten
      referenced = doc.scan(/\|(lain[-.][^|\s]+)\|/).flatten.uniq

      expect(referenced).not_to be_empty
      expect(referenced - defined_tags).to be_empty
    end

    # The same rule as above, from the OTHER side, and nothing else can see it.
    # `helptags` indexes the tags a doc DEFINES and never the ones it
    # REFERENCES; the sweep above closes that by scanning the DOC for |tag|. A
    # `:h <tag>` held in Ruby or Lua source is structurally outside its reach --
    # and lain's source does hold them, because a rendered buffer can be too
    # narrow to carry its own caveats and has to point at help instead
    # (`ReviewView::WALK_LEGEND`, 38 columns of a 40-column sidebar). Written
    # against a tag that was never defined, such a pointer generates tags
    # happily, passes every example here, and answers E149 to the first human
    # who follows it. That is exactly what happened once, and review missed it.
    it "resolves every :h tag the gem's own source points at" do
      doc = File.read(File.join(plugin_root, "doc", "lain.txt"))
      defined_tags = doc.scan(/\*(lain[^\s*]*|:Lain\w+|b:lain\w+|User-Lain\w+)\*/).flatten

      sources = Dir[File.expand_path("../../lib/**/*.{rb,lua}", __dir__)]
      referenced = sources.flat_map { |path| File.read(path).scan(/:h ([^\s"'`]+)/) }.flatten.uniq

      expect(referenced).not_to be_empty
      expect(referenced - defined_tags).to be_empty
    end
  end

  describe "the cockpit's pane command" do
    def pane_argv(plugin_root: nil)
      paths = Lain::Paths.new(env: SpecHome.env({ "XDG_RUNTIME_DIR" => @runtime_dir }),
                              **{ nvim_plugin_root: plugin_root }.compact)
      Shellwords.split(Lain::CLI::Up::Cockpit.new(option: @control, cwd: @project, paths:).nvim_pane_command)
    end

    def boot_pane(argv, init:)
      env = { "XDG_RUNTIME_DIR" => @runtime_dir, "XDG_STATE_HOME" => @state_home, "HOME" => @home }
      @pid = spawn(env, argv.first, "--headless", "-u", init, "-i", "NONE", *argv.drop(1),
                   chdir: @project, out: File::NULL, err: File::NULL)
      wait_for_boot(@control)
    end

    it "defines :LainStart under an init that replaces runtimepath" do
      init = File.join(@project, "init.lua")
      File.write(init, "vim.o.runtimepath = vim.env.VIMRUNTIME\n")

      boot_pane(pane_argv, init:)

      expect(wait_until { lua("return vim.fn.exists(':LainStart')") == 2 }).to be(true)
    end

    it "names the start buffer on a clean nvim and keeps the plugin's :LainStart" do
      init = File.join(@project, "init.lua")
      File.write(init, "")

      boot_pane(pane_argv, init:)

      expect(wait_until { lua("return vim.fn.exists(':LainStart')") == 2 }).to be(true)
      expect(lua("return vim.api.nvim_buf_get_name(0)")).to end_with("lain-cockpit://start")
    end

    it "sources the plugin once when it already loaded at startup" do
      init = File.join(@project, "init.lua")
      File.write(init, <<~LUA)
        vim.g.lain_sourced = 0
        vim.api.nvim_create_autocmd("SourcePre", {
          pattern = "*/plugin/lain.lua",
          callback = function() vim.g.lain_sourced = vim.g.lain_sourced + 1 end,
        })
      LUA

      boot_pane(pane_argv, init:)

      expect(wait_until { lua("return vim.fn.exists(':LainStart')") == 2 }).to be(true)
      expect(lua("return vim.g.lain_sourced")).to eq(1)
    end

    it "reports the missing plugin in nvim, naming :LainStart and the path" do
      init = File.join(@project, "init.lua")
      File.write(init, "")
      missing = File.join(@project, "no-such-plugin")

      boot_pane(pane_argv(plugin_root: missing), init:)

      messages = wait_until { lua("return vim.api.nvim_exec2('messages', { output = true }).output").presence }
      expect(messages).to include(":LainStart").and include(missing)
    end
  end

  describe "works without the plugin" do
    it "a bare nvim --listen attaches exactly as today" do
      boot_nvim(plugin: false)
      channel = Lain::Channel.new
      frontend = Lain::Frontend::Neovim.new(forks: no_forks, channel:, socket_path: @control)
      frontend.run do
        # The CONSTANT, not a literal: this example is about a bare nvim
        # attaching at all, and a hardcoded token turns every protocol bump
        # into a false failure here (an earlier bump did).
        wait_until { lua("return vim.g.lain_rpc_version") == Lain::Frontend::Neovim.protocol }
        expect(lua("return vim.fn.exists(':LainSend')")).to eq(2)
        expect(lua("return vim.fn.exists(':LainStart')")).to eq(0)
      end
    end
  end
end
