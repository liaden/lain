# frozen_string_literal: true

require "tmpdir"
require "json"
require "open3"
require "fileutils"
require "time"

# The in-repo tmux plugin -- a tpm-style install surface over the SAME
# state feed `lain up` builds inline (lib/lain/cli/up.rb). One
# `run-shell .../plugin/tmux/lain.tmux` from any tmux.conf must:
#
# * interpolate `#{lain_status}` in status-left/-right into a
#   `#('lain.tmux' status #{q:pane_current_path})` job -- printing the line
#   Lain::StatusFeed published, and an honest "lain: no state yet" when the
#   pane's project has no state file yet;
# * bind prefix keys for the /btw popup and /fork window, each wrapped in
#   if-shell so a machine without `lain` degrades to a display-message,
#   never a bound error;
# * take every default from an overridable `@lain_*` option.
#
# Same two-tier idiom as spec/lain/cli/up_spec.rb: examples that need a real
# tmux run against a scratch `-L` server (never Joel's real session) and
# skip -- never fail -- when tmux is absent from PATH; everything the status
# script can prove alone runs directly through `sh`, on every machine. Nothing
# here skips for a missing renderer any more: the HUD is composed in Ruby and
# published as one field, so the script needs no binary at all. The --btw/--fork
# flags themselves land elsewhere -- these examples pin the COMMAND LINES the
# bindings would run, not the flags' effect.
#
# The plugin's two shell files are split by what each is ALLOWED to know.
# The feed lives at `$XDG_STATE_HOME/lain/status/<hash>/state.json`,
# and reproducing `sha256(realpath(dir))[0, 12]` needs a digest binary that
# POSIX does not mandate -- so `scripts/lain-status` is TOLD a FILE and
# computes nothing (its whole contract is `[ -s "$state" ]`), while
# `lain.tmux`, which is bash and is the plugin's own entry point, resolves
# the pane's directory to that file at RENDER time. It has to be render time:
# `#{pane_current_path}` is expanded per pane by tmux, long after the
# run-shell line has finished, so nothing can be precomputed when the plugin
# is sourced. `lain.tmux state-path` is the resolver alone, and it is
# cross-pinned against Ruby's locator here for the same reason
# `nvim_plugin_spec.rb` cross-pins the Lua copy: a third spelling of one
# recipe drifts into a blank status bar otherwise.
#
# The HUD itself is no longer such a recipe. Lain::StatusFeed::Reading composes
# the line, Lain::StatusFeed publishes it as a field, and both renderers print
# that field -- so what is pinned below is that the script prints what a REAL
# feed wrote, which is stronger than the byte-for-byte filter comparison it
# replaces.
RSpec.describe "plugin/tmux" do
  def tmux_present? = system("tmux", "-V", out: File::NULL, err: File::NULL)

  let(:plugin_dir) { File.expand_path("../../plugin/tmux", __dir__) }
  let(:plugin_entry) { File.join(plugin_dir, "lain.tmux") }
  let(:status_script) { File.join(plugin_dir, "scripts", "lain-status") }

  around do |example|
    Dir.mktmpdir { |dir| @dir = dir and example.run }
  end

  # A scratch `$XDG_STATE_HOME` per example, exported into every shell these
  # examples drive, so nothing here can read or write the real one -- and so
  # the resolver's answer is checkable rather than being wherever this box
  # happens to keep its state.
  def state_home = File.join(@dir, "xdg-state")
  def plugin_env = { "XDG_STATE_HOME" => state_home }

  # Resolved through the REAL locator, never a hand-built spelling: a spec
  # that composes the path itself can agree with a plugin that both got wrong.
  def state_path(dir = @dir)
    Lain::ProjectDir.new(root: dir, paths: Lain::Paths.new(env: SpecHome.env(plugin_env))).state_path
  end

  # The renderers print a FIELD now, so a fixture has to carry the one a real
  # publish would have stamped -- composed through the same object StatusFeed
  # composes it with, so a fixture can never agree with a plugin that both got
  # wrong. Every rendered string the examples below assert is unchanged from
  # when a jq program produced it, which is the migration's own evidence.
  def write_state(cache_deadline:, fleet:, inbox_count:, dir: @dir, **extra)
    struct = PublishedFeedState.build({ "cache_deadline" => cache_deadline, "fleet" => fleet,
                                        "inbox_count" => inbox_count }.merge(extra.transform_keys(&:to_s)))
    write_json(state_path(dir), JSON.generate(rendered(struct)))
  end

  def rendered(struct) = struct.merge("hud" => Lain::StatusFeed::Reading.new(struct).hud(now: Time.now))

  def write_json(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
    path
  end

  # Both describes below build a cut-down PATH out of symlinks, so each needs
  # the real location of a binary before removing it from view.
  def which(binary)
    ENV.fetch("PATH").split(File::PATH_SEPARATOR)
       .map { |dir| File.join(dir, binary) }.find { |path| File.executable?(path) }
  end

  describe "scripts/lain-status" do
    # One argument, and it is the FILE. The script joins nothing.
    def run_status(env = {}, path: state_path)
      Open3.capture3(env, status_script, path)
    end

    # What replaced the byte-for-byte pin against `Up::Hud::JQ_FILTER`: there is
    # no filter to compare any more, and comparing two program texts never
    # proved they agreed on real bytes anyway. This drives a REAL StatusFeed at
    # the very path the script is handed -- real JSON, real emoji, a real atomic
    # publish -- and holds the script's output against the line that feed says
    # it published.
    it "prints the line a real StatusFeed published, over the file that feed wrote" do
      now = Time.utc(2026, 9, 13, 12, 0, 0)
      feed = Lain::StatusFeed.new(path: state_path, clock: -> { now })
      feed << Lain::Ext::Event.new(kind: :spawn, payload_digest: "blake3:spawn-a", from: "parent", to: nil)

      out, _err, status = run_status

      expect(out.chomp).to eq(feed.state["hud"])
      expect(out.chomp).to eq("\u2744 agents 1 · inbox 0 ")
      expect(status.exitstatus).to eq(0)
    end

    # The other half of the same claim. Asserted by READING the script, for the
    # reason the digest-binary example below is: a runtime check passes
    # vacuously on the day someone adds the call back behind a `command -v`
    # guard.
    it "invokes no filter program, and is executable" do
      code = File.read(status_script).lines.grep_v(/^\s*#/).join

      expect(code).not_to match(/\bjq\b/)
      expect(File.executable?(status_script)).to be true
    end

    it "renders the warm HUD line from state.json" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a b], inbox_count: 3)

      out, _err, status = run_status

      expect(out.strip).to eq("🔥 agents 2 · inbox 3")
      expect(status.exitstatus).to eq(0)
    end

    # The shipped script and Up::Hud move together or not at all -- the
    # verbatim-embedding example above is the mechanism, this is the effect:
    # the fields StatusFeed gained render identically out of the tmux plugin.
    it "renders the parked-approval count and the context occupancy the state feed now publishes" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a b], inbox_count: 3,
                  approvals_pending: 1, occupancy: 0.34)

      out, _err, status = run_status

      expect(out.strip).to eq("🔥 agents 2 · ctx 34% · inbox 3 · approve 1")
      expect(status.exitstatus).to eq(0)
    end

    # Same discipline: the mode lighter arrives already composed, so the
    # script renders it without knowing an axis from a layer -- and stays
    # quiet under the silent default, whose lighter is the empty string.
    it "renders the composed mode lighter, and nothing when it is empty" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0, approval: "auto", mode_lighter: "AUTO AA")
      expect(run_status.first.strip).to eq("❄ agents 0 · inbox 0 · AUTO AA")

      write_state(cache_deadline: nil, fleet: [], inbox_count: 0, approval: "ask", mode_lighter: "")
      expect(run_status.first.strip).to eq("❄ agents 0 · inbox 0")
    end

    # The token spend and its pad ship in the shipped script too, for the same
    # reason the clamp does: the verbatim-embedding example above is the
    # mechanism, this is the effect. Chomped rather than stripped, because the
    # trailing pad is the assertion.
    it "renders the session's token spend, and pads the line with one trailing space" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0, occupancy: 0.34, run_tokens: 27_997)

      out, _err, status = run_status

      expect(out.chomp).to eq("❄ agents 0 · ctx 34% · inbox 0 · tokens 28k ")
      expect(status.exitstatus).to eq(0)
    end

    # The clamp ships in the script too, or a status bar reads "ctx 244%". A
    # live chat now divides by the window its provider reports serving
    # (Lain::CLI::Backend#context_window), but a model no book carries and no
    # server reports on still measures against ContextWindow's 8,192-token
    # conservative fallback -- so a ratio above 1.0 still reaches this renderer.
    it "clamps the occupancy percentage at 100, exactly as Up::Hud does" do
      write_state(cache_deadline: nil, fleet: [], inbox_count: 0, occupancy: 2.44)

      out, _err, status = run_status

      expect(out.strip).to eq("❄ agents 0 · ctx 100% · inbox 0")
      expect(status.exitstatus).to eq(0)
    end

    it "shows the cold glyph once the cache deadline has passed" do
      write_state(cache_deadline: (Time.now - 300).utc.iso8601, fleet: [], inbox_count: 0)

      out, _err, status = run_status

      expect(out.strip).to eq("❄ agents 0 · inbox 0")
      expect(status.exitstatus).to eq(0)
    end

    it "prints 'lain: no state yet' and exits 0 when there is no state file" do
      out, _err, status = run_status

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end

    it "prints 'lain: no state yet', never an error, on a corrupt state file" do
      write_json(state_path, "{half a jso")

      out, _err, status = run_status

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end

    # A bare existence check would let a zero-byte file render a silently blank
    # segment -- the exact never-blank violation the script's own contract
    # forbids. A zero-byte state file is a mid-write or truncated one, and it
    # reads as "no state yet".
    it "prints 'lain: no state yet', never a blank segment, on a zero-byte state file" do
      write_json(state_path, "")

      out, _err, status = run_status

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end

    # The renderer's whole input is a FILE, and it does not care
    # whose or where: no `.lain` join, no XDG root, no project hash. This is
    # what lets the two callers that DO know -- `lain up`, which interpolates
    # an absolute path into a session-scoped status-right, and `lain.tmux`,
    # which resolves the pane's directory at render time -- share one renderer
    # without either of them teaching it their own way of finding the file.
    it "renders the HUD from whatever state file path it is handed" do
      arbitrary = write_json(File.join(@dir, "somewhere else", "feed.json"),
                             JSON.generate(rendered({ "cache_deadline" => nil, "fleet" => %w[a b c],
                                                      "inbox_count" => 2 })))

      out, _err, status = run_status({}, path: arbitrary)

      expect(out.strip).to eq("❄ agents 3 · inbox 2")
      expect(status.exitstatus).to eq(0)
    end

    # The mechanism: Open decision 4 protects this script from growing
    # a hard dependency on a binary POSIX does not mandate. Asserted by
    # READING it, because a missing-binary runtime check passes vacuously on
    # the day someone adds the call behind a `command -v` guard.
    #
    # Comment lines are dropped first, for the reason `project_dir_spec.rb`
    # parses instead of grepping: the file's own header explains WHY it may
    # not call `realpath`, and a scan that cannot tell prose from code makes
    # the explanation the violation.
    it "names no digest or path-resolution binary at all" do
      code = File.read(status_script).lines.grep_v(/^\s*#/).join

      expect(code).not_to match(/sha256sum|shasum|openssl|realpath|readlink/)
    end

    # The effect, and the strongest form this example has ever taken: an EMPTY
    # PATH. Reading the file and picking the published field out of it are both
    # shell builtins now, so there is no binary left to take away -- `/bin/sh`
    # itself is found by the absolute shebang, not through PATH.
    it "renders with an empty PATH, having no binary left to lose" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a], inbox_count: 1)

      out, _err, status = run_status({ "PATH" => "" })

      expect(out.strip).to eq("🔥 agents 1 · inbox 1")
      expect(status.exitstatus).to eq(0)
    end

    # "Renders nothing" means renders no HUD: the never-blank contract
    # this script exists for makes the honest sentence the right answer, and
    # the zero-byte and no-state examples above pin the same one.
    it "exits 0 with the honest sentence when the path it was given is not there" do
      out, _err, status = run_status({}, path: File.join(@dir, "no", "such", "state.json"))

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end

    # The resolver's degrade path hands over an EMPTY argument rather than
    # inventing a path it could not compute, so no-argument has to be as
    # honest as a missing file.
    it "exits 0 with the honest sentence when it is handed no path at all" do
      out, _err, status = Open3.capture3(status_script)

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end

    # A state file from before the line was published -- an older `lain`, or a
    # hand-built fixture. There is nothing to print and nothing here that could
    # derive it, so the honest sentence is the answer. The jq-less fallback this
    # replaces dumped raw JSON into the status bar instead, which was never a
    # HUD; it only satisfied "never blank".
    it "prints 'lain: no state yet' for a state file carrying no published line" do
      write_json(state_path, JSON.generate({ "cache_deadline" => nil, "fleet" => %w[a], "inbox_count" => 1 }))

      out, _err, status = run_status

      expect(out.strip).to eq("lain: no state yet")
      expect(status.exitstatus).to eq(0)
    end
  end

  describe "scripts/lain-status, with a review count beside the state" do
    def reviews_path = Lain::Paths.new(env: SpecHome.env(plugin_env)).review_counts

    def write_reviews(fields) = write_json(reviews_path, JSON.generate(fields))

    def run_status = Open3.capture3(plugin_env, status_script, state_path)

    before { write_state(cache_deadline: nil, fleet: [], inbox_count: 0) }

    it "appends the segment once, and leaves state.json's own hud alone" do
      write_reviews("hud" => "reviews 7+2", "stale" => false)

      out, = run_status

      expect(out).to eq("❄ agents 0 · inbox 0 · reviews 7+2\n")
      expect(JSON.parse(File.read(state_path))["hud"]).not_to include("reviews")
    end

    it "prints exactly what it printed before when there is no reviews file" do
      out, = run_status

      expect(out).to eq("❄ agents 0 · inbox 0 \n")
    end

    it "marks a stale count" do
      write_reviews("hud" => "reviews 7+2", "stale" => true)

      out, = run_status

      expect(out).to eq("❄ agents 0 · inbox 0 · reviews 7+2?\n")
    end

    it "prints no segment for a hud that is not a count" do
      write_reviews("hud" => "reviews 1\e[31m#(id)", "stale" => false)

      out, = run_status

      expect(out).to eq("❄ agents 0 · inbox 0 \n")
    end

    it "prints no segment for any hud that is not reviews, digits and an optional +digits" do
      ["reviews 7#[fg=red]", "reviews 7\n", "reviews +", "reviews 7++", "reviews 7+", "reviews", "rv 7",
       "reviews #{"9" * 100_000}a"].each do |text|
        write_reviews("hud" => text, "stale" => false)

        expect(run_status.first).to eq("❄ agents 0 · inbox 0 \n")
      end
    end

    it "marks a stale count whatever the key order" do
      write_json(reviews_path, '{"stale":true,"hud":"reviews 7+2"}')

      expect(run_status.first).to eq("❄ agents 0 · inbox 0 · reviews 7+2?\n")
    end

    it "prints the honest sentence, not a bare segment, for a state file with no hud field" do
      write_json(state_path, JSON.generate({ "fleet" => [] }))
      write_reviews("hud" => "reviews 7", "stale" => false)

      expect(run_status.first).to eq("lain: no state yet\n")
    end

    it "prints no segment when the state is missing, only the honest sentence" do
      write_reviews("hud" => "reviews 7", "stale" => false)

      out, = Open3.capture3(plugin_env, status_script, File.join(@dir, "none", "state.json"))

      expect(out).to eq("lain: no state yet\n")
    end
  end

  # The half of the plugin that IS allowed to compute. These need no tmux
  # at all: the resolver is an ordinary argument-in, path-out program, and
  # driving it directly is what makes its agreement with Ruby checkable on
  # every machine rather than only where tmux is installed.
  describe "lain.tmux as the pane's resolver" do
    def resolve(dir = @dir, env: plugin_env)
      out, _err, status = Open3.capture3(env, plugin_entry, "state-path", dir)
      [out.strip, status.exitstatus]
    end

    def render(dir = @dir, env: plugin_env)
      out, _err, status = Open3.capture3(env, plugin_entry, "status", dir)
      [out.strip, status.exitstatus]
    end

    # The cross-language pin CORRECTION 4 asks for, and the reason this
    # subcommand is worth having at all: one recipe now has three spellings
    # (Ruby, Lua, bash), and the two that are not Ruby drift into a silently
    # blank status bar rather than into an error.
    it "resolves a directory to exactly the file Ruby's locator names" do
      expect(resolve).to eq([state_path, 0])
    end

    # `sha256(REALPATH(dir))`, not of the spelling: `lain up PATH` may hand
    # over a symlink while the pane's own `Dir.pwd` is kernel-resolved, and
    # the two have to name one file. Done with `cd -- "$dir" && pwd -P`, a
    # shell builtin, so this costs no `realpath` binary.
    it "resolves through a symlink the way File.realpath does" do
      link = File.join(@dir, "link-to-project")
      File.symlink(@dir, link)

      expect(resolve(link)).to eq([state_path(@dir), 0])
    end

    # $HOME/.local/state when XDG_STATE_HOME is unset, and the SAME when it is
    # set to something relative -- the XDG spec says a non-absolute value is
    # invalid and must be ignored, which is `Paths#present`'s rule and has to
    # be this copy's too.
    it "falls back to $HOME/.local/state, and ignores a relative XDG_STATE_HOME" do
      expect(resolve(env: { "HOME" => @dir, "XDG_STATE_HOME" => nil })).to eq([ruby_state_path("HOME" => @dir), 0])
      expect(resolve(env: { "HOME" => @dir, "XDG_STATE_HOME" => "relative/state" }))
        .to eq([ruby_state_path("HOME" => @dir), 0])
    end

    # Ruby composes these with `File.join`, which collapses ONE separator at
    # the join, so the shell's `${base%/}` has to sit on BOTH bases and not
    # just the XDG one. `$HOME=/` is not a hypothetical: it is what root gets
    # in a container, and `Paths::NonAbsoluteHome`'s docstring accepts it by
    # name (`/.local/state/lain` is a real answer) while
    # `Project::Resolver::UnusableHome` refuses it. A leading `//` is
    # implementation-defined in POSIX rather than merely ugly.
    it "agrees with Ruby on a base spelled with a trailing separator" do
      [{ "XDG_STATE_HOME" => "#{state_home}/" },
       { "HOME" => "#{@dir}/", "XDG_STATE_HOME" => nil },
       { "HOME" => "/", "XDG_STATE_HOME" => nil }].each do |env|
        expect(resolve(env:)).to eq([ruby_state_path(env), 0])
      end
    end

    # `cd` resolves a RELATIVE operand against $CDPATH when one is exported,
    # and echoes the directory it landed on -- so `resolved` became two lines
    # and the hash was of neither directory (measured: the doubled string
    # hashes to 01825ae7aa81, the right directory to 22b239bea2d3, the decoy
    # to 33386425385c). `File.expand_path` always resolves against the cwd.
    # The status bar is safe because #{pane_current_path} is absolute; the
    # blast radius is the `state-path [DIR]` diagnostic, answering silently
    # and confidently -- the failure class every rejected alternative lost on.
    it "ignores an exported CDPATH, which cd would otherwise resolve against" do
      decoy = File.join(@dir, "decoy")
      real = File.join(@dir, "proj")
      [File.join(decoy, "proj"), real].each { |dir| FileUtils.mkdir_p(dir) }

      out, _err, status = Open3.capture3(plugin_env.merge("CDPATH" => decoy),
                                         plugin_entry, "state-path", "proj", chdir: @dir)

      expect([out.strip, status.exitstatus]).to eq([state_path(real), 0])
    end

    # The Ruby side of every cross-pin above, built from the SAME env the
    # shell is handed, so neither side can be tuned to agree with the other.
    def ruby_state_path(env)
      Lain::ProjectDir.new(root: @dir, paths: Lain::Paths.new(env: SpecHome.env(env.compact))).state_path
    end

    it "renders the HUD for a directory by resolving it and handing the file over" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a b], inbox_count: 3)

      expect(render).to eq(["🔥 agents 2 · inbox 3", 0])
    end

    it "renders the honest sentence for a directory whose project has published nothing" do
      expect(render).to eq(["lain: no state yet", 0])
    end

    # The cost of moving the digest here rather than into the POSIX renderer:
    # a machine with no sha256 binary cannot resolve. It must then supply NO
    # path rather than a guessed one -- so the HUD reads "no state yet", which
    # is true, instead of a confident number from the wrong project.
    it "degrades to the honest sentence when no digest binary exists to resolve with" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a], inbox_count: 1)

      expect(render(env: plugin_env.merge("PATH" => bin_holding("bash", "cat")))).to eq(
        ["lain: no state yet", 0]
      )
    end

    # The render path now runs THROUGH this file, so every binary it looks up
    # before its own degrade logic runs is a new way to blank the segment --
    # the exact failure the renderer exists to prevent, and one the old job
    # (which called scripts/lain-status directly, looking nothing up) did not
    # have. `dirname` was such a binary: CURRENT_DIR ran above every guard, so
    # a PATH without it exited 1 with EMPTY stdout rather than degrading.
    # Nothing outside the digest chain may be reachable on PATH now.
    it "renders with no coreutils on PATH beyond the digest tool" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a], inbox_count: 1)

      expect(render(env: plugin_env.merge("PATH" => bin_holding("bash", "sha256sum")))).to eq(
        ["\u{1f525} agents 1 · inbox 1", 0]
      )
    end

    # A digest tool can be ON PATH and still produce nothing: `shasum` is a
    # perl script and dies without perl, a FIPS-restricted `openssl` refuses
    # digests outright. The realpath leg guards its own emptiness and this one
    # did not -- and `set -e` does not cover it, because errexit is suppressed
    # inside `$( )` when the caller tests with `|| return 1`. The answer was
    # `<state_home>/status//state.json` at exit 0: the diagnostic README
    # advertises for "which file is my status bar reading" naming nothing, and
    # naming it confidently.
    it "refuses to answer when a digest tool is present but yields no digest" do
      %w[3 0].each do |code|
        expect(resolve(env: plugin_env.merge("PATH" => bin_with_mute_digest(code)))).to eq(["", 1])
      end
    end

    # A PATH holding exactly the named binaries and nothing else, so each
    # example names the one thing it is taking away. Artificial -- a box with
    # coreutils has sha256sum -- but a box with neither `shasum` nor `openssl`
    # either is the one the degrade path exists for.
    def bin_holding(*names, as: nil)
      bin = File.join(@dir, as || "bin-#{names.join("-")}")
      FileUtils.mkdir_p(bin)
      names.filter_map { |name| which(name) }
           .each { |path| File.symlink(path, File.join(bin, File.basename(path))) }
      bin
    end

    # `sha256sum` is FIRST in the chain, so a shim there is the one the
    # resolver commits to and the later two are never consulted -- which is
    # what makes a mute first tool the interesting case rather than an absent
    # one. Named per exit code so each row of the example gets its own PATH.
    def bin_with_mute_digest(exit_code)
      bin = bin_holding("bash", "cat", as: "mute-#{exit_code}-bin")
      shim = File.join(bin, "sha256sum")
      File.write(shim, "#!/bin/sh\nexit #{exit_code}\n")
      FileUtils.chmod(0o755, shim)
      bin
    end
  end

  describe "lain.tmux against a real tmux server" do
    before { skip("tmux not found on PATH") unless tmux_present? }

    let(:socket) { "lain-spec-#{Process.pid}-#{object_id}" }

    # kill-server returns before the panes' processes are gone, and a pane
    # shell's startup hooks (mise) keep writing into the exported
    # XDG_STATE_HOME, so the temp dir's removal would race them (ENOTEMPTY)
    # on a loaded box. Waiting for them lost that race under load, and a
    # child that ignores HUP never leaves at all, so each pane's session is
    # ended outright. A pane shell leads a session, which its children keep
    # even when they leave its process group, so the session id finds them.
    after { stop_server_and_panes if tmux_present? }

    def stop_server_and_panes
      sessions = tmux("list-panes", "-a", "-F", "\#{pane_pid}").split.map(&:to_i).select(&:positive?)
      system("tmux", "-L", socket, "kill-server", out: File::NULL, err: File::NULL)
      sessions.each { |sid| end_session(sid) }
    end

    def end_session(sid)
      signal_session(sid, "TERM")
      wait_for_session_exit(sid, within: 0.2)
      signal_session(sid, "KILL")
      wait_for_session_exit(sid, within: 5)
      raise "pane session #{sid} survived SIGKILL" if session_alive?(sid)
    end

    def signal_session(sid, signal)
      session_members(sid).each_key do |pid|
        Process.kill(signal, pid)
      rescue Errno::ESRCH
        nil
      end
    end

    def wait_for_session_exit(sid, within:)
      deadline = Time.now + within
      sleep(0.02) while Time.now < deadline && session_alive?(sid)
    end

    def wait_for_session_command(sid, command)
      deadline = Time.now + 5
      sleep(0.02) while Time.now < deadline && !session_members(sid).value?(command)
      raise "pane session #{sid} never started #{command}" unless session_members(sid).value?(command)
    end

    def session_alive?(sid) = session_members(sid).any?

    def session_members(sid)
      Dir.glob("/proc/[0-9]*/stat").each_with_object({}) do |stat, members|
        head, _, tail = File.read(stat).rpartition(")")
        state, _ppid, _pgrp, session = tail.split
        members[head.to_i] = head.partition("(").last if session.to_i == sid && state != "Z"
      rescue Errno::ENOENT, Errno::ESRCH
        nil
      end
    end

    def tmux(*args) = Open3.capture2("tmux", "-L", socket, *args).first.strip

    # Boots a scratch server whose conf carries the tpm-style run-shell line,
    # with `extra_conf` (the @lain_* overrides) sourced BEFORE the plugin so
    # lain.tmux reads them the way a real tmux.conf would order them. The
    # first session ("hud") starts in @dir, so its pane cwd is the scratch
    # project the examples write state into.
    # The run-shell target is INNER-quoted ("'#{entry}'"): tmux hands
    # run-shell's argument to `sh -c` unquoted, so an install path with
    # spaces word-splits (returns 127, plugin never loads) unless the conf
    # line itself carries shell quotes. This is the documented install form
    # (plugin/tmux/README.md) and is what makes the spaced-install example
    # exercise the JOB-BODY fix rather than dying at load.
    def boot(extra_conf = "", entry: plugin_entry)
      conf_path = File.join(@dir, "tmux.conf")
      File.write(conf_path, <<~CONF)
        set -g status-right '\#{lain_status}'
        #{extra_conf}
        run-shell "'#{entry}'"
      CONF
      system(plugin_env, "tmux", "-L", socket, "-f", conf_path, "new-session", "-d", "-s", "hud",
             "-c", @dir, "-x", "80", "-y", "24", out: File::NULL, err: File::NULL) ||
        raise("scratch tmux server failed to start")
      wait_for_plugin
    end

    # run-shell in a sourced conf is synchronous in practice, but nothing
    # pins that; polling on the plugin's LAST acts (both keybindings, bound
    # after interpolation) keeps the examples deterministic without sleeping
    # a fixed interval.
    def wait_for_plugin
      deadline = Time.now + 5
      sleep(0.05) while Time.now < deadline && !plugin_loaded?
      raise "lain.tmux did not finish loading within 5s" unless plugin_loaded?
    end

    def plugin_loaded?
      tmux("list-keys").scan("not found on PATH").size >= 2
    end

    def binding_line(key)
      tmux("list-keys").lines.find { |line| line.match?(/-T prefix\s+#{Regexp.escape(key)}\s/) }
    end

    # up_spec.rb's eval_status_job (:37-41), made faithful to tmux's OWN
    # pipeline: the status job's format variables are expanded by a REAL
    # tmux against the named pane (display-message -p expands exactly as the
    # status renderer does, quoting modifiers and all), and only THEN does
    # the result reach `sh -c` -- the same two steps tmux performs, minus
    # the async status-bar refresh timing up_spec.rb records as the flake to
    # avoid. This is what makes the hostile-cwd regression below honest: the
    # expansion, not the spec, decides what the shell sees.
    def pane_path(target) = tmux("display-message", "-p", "-t", target, "\#{pane_current_path}")

    # tmux resolves a pane's cwd by reading the /proc entry of the pane's
    # FOREGROUND PROCESS GROUP, at expansion time -- so a pane whose shell has
    # not been made that group yet expands `#{pane_current_path}` to nothing,
    # and nothing is not a visible failure here: the job then carries no path
    # argument at all, `lain.tmux` falls back to `$PWD` (the rspec process's
    # cwd, this repository), and the render is a perfectly honest
    # "lain: no state yet" -- for the WRONG directory. Every example below
    # would then be comparing renders of a project it never wrote state for.
    #
    # Polled, with the deadline as the assertion, exactly like
    # `wait_for_plugin`: `boot` happens to give the "hud" pane that time by
    # accident, but an example that opens its OWN session has none, which is
    # how this reached CI green here and red there.
    def wait_for_pane_cwd(target)
      deadline = Time.now + 5
      sleep(0.05) while Time.now < deadline && pane_path(target).empty?
      raise "pane #{target.inspect} never reported a cwd; the status job would resolve $PWD" \
        if pane_path(target).empty?
    end

    def eval_status_job(target)
      wait_for_pane_cwd(target)
      raw = tmux("show-options", "-gv", "status-right")
      job = raw.strip.delete_prefix("#(").delete_suffix(")")
      expanded = tmux("display-message", "-p", "-t", target, job)
      out, = Open3.capture3(plugin_env, "sh", "-c", expanded)
      out.strip
    end

    # The job now calls the PLUGIN, not the renderer, and that is the whole
    # shape of the split: `#{pane_current_path}` is expanded per pane at render
    # time, so the directory-to-file step has to run then too -- and it runs in
    # the bash entry point, never in the POSIX renderer.
    it "interpolates \#{lain_status} in status-right into a resolver job on the pane's cwd" do
      boot

      status_right = tmux("show-options", "-gv", "status-right")

      expect(status_right).to eq("#('#{plugin_entry}' status \#{q:pane_current_path})")
    end

    it "renders the same warm HUD line `lain up` shows, through the interpolated job" do
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a b], inbox_count: 3)
      boot

      expect(eval_status_job("hud")).to eq("🔥 agents 2 · inbox 3")
    end

    it "renders 'lain: no state yet' when the pane's project has no state file" do
      boot

      expect(eval_status_job("hud")).to eq("lain: no state yet")
    end

    # tmux substitutes #{pane_current_path} into the job body WITHOUT
    # re-quoting before /bin/sh -c runs it, so a quoted slot in the format
    # string is an injection surface: a pane cwd of x'; touch PWNED; :'y
    # executed its payload (panel probe probe_real_tmux2.sh, fix round). The
    # #{q:...} shell-quote modifier makes tmux itself produce the quoting --
    # the only layer that can do it correctly, because only tmux sees the
    # literal path.
    it "neutralizes a hostile pane cwd -- the HUD renders, the payload never runs" do
      canary = File.join(@dir, "PWNED")
      # Every metacharacter the status job's shell could act on, not just the
      # quote the original regression used: `$(...)` substitution and a
      # backtick both run at expansion time rather than needing the slot to
      # close first, and the split widened this surface by making the job carry a
      # SUBCOMMAND before the path -- so a cwd that escaped the slot would now
      # land as an argument to a program that dispatches on its first word.
      evil = File.join(@dir, "x'; touch #{canary}; :'y $(touch #{canary}) " \
                             "`touch #{canary}` \"q\" $HOME")
      # Created BEFORE its state is written: the identifier is
      # sha256(REALPATH(dir)), and realpath of a directory that is not there
      # yet falls back to the lexical form -- a different hash from the one
      # the resolver will compute once tmux is sitting in it.
      FileUtils.mkdir_p(evil)
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a], inbox_count: 1, dir: evil)
      boot
      system("tmux", "-L", socket, "new-session", "-d", "-s", "evil", "-c", evil,
             "-x", "80", "-y", "24", out: File::NULL, err: File::NULL)
      wait_for_pane_cwd("evil")

      rendered = eval_status_job("evil")

      # The half that is about LAIN, and it holds on every tmux: nothing in
      # that cwd ever reached a shell as code.
      expect(File.exist?(canary)).to be false

      # The other half is about TMUX, and tmux 3.4 gets it wrong. It reports
      # `#{pane_current_path}` with a backslash inserted before every `$` -- a
      # pane sitting in `a$b` formats as `a\$b`, while `/proc/<pane_pid>/cwd`,
      # where that pane's shell demonstrably IS, says `a$b`. Fixed upstream by
      # 3.7. Ubuntu 24.04 LTS ships 3.4, so every GitHub runner has it and no
      # developer box does: this example was green here and red there for three
      # runs before the difference was measured rather than guessed at.
      #
      # It cannot be spelled around, because the `$` is the attack: `$(...)`
      # substitution is precisely what this example exists to prove inert. And
      # lain cannot resolve a path tmux misreports -- so where tmux lies, the
      # RIGHT answer is the plugin's honest fallback, and that is what gets
      # pinned. Compared against the pane rather than parsed out of `tmux -V`,
      # because a distro backport makes the version string lie.
      if pane_path("evil") == File.realpath(evil)
        expect(rendered).to eq("🔥 agents 1 · inbox 1")
      else
        expect(rendered).to eq("lain: no state yet")
      end
    end

    # The other half of the same quoting hole: the SCRIPT-PATH side of the
    # job splits on an install path with spaces (panel probe
    # probe_plugin_dir_spaces.sh, fix round).
    it "survives an install path with spaces in it" do
      spaced = File.join(@dir, "plugin dir")
      FileUtils.mkdir_p(spaced)
      FileUtils.cp_r(File.join(plugin_dir, "."), spaced)
      write_state(cache_deadline: (Time.now + 300).utc.iso8601, fleet: %w[a], inbox_count: 1)
      boot("", entry: File.join(spaced, "lain.tmux"))

      expect(eval_status_job("hud")).to eq("🔥 agents 1 · inbox 1")
    end

    it "ends a pane child that ignores SIGHUP and SIGTERM rather than waiting on it" do
      boot
      system("tmux", "-L", socket, "new-session", "-d", "-s", "stubborn", "trap '' HUP TERM; sleep 300",
             out: File::NULL, err: File::NULL)
      sid = tmux("display-message", "-p", "-t", "stubborn", "\#{pane_pid}").to_i
      wait_for_session_command(sid, "sleep")

      stop_server_and_panes

      expect(session_alive?(sid)).to be false
    end

    it "binds a prefix key that opens the btw popup, guarded down to a message" do
      boot

      line = binding_line("b")

      expect(line).to include("if-shell")
      expect(line).to include("display-popup")
      expect(line).to include("lain chat --btw")
      expect(line).to include("display-message")
    end

    it "binds a prefix key that opens the fork window, guarded down to a message" do
      boot

      line = binding_line("F")

      expect(line).to include("if-shell")
      expect(line).to include("new-window")
      expect(line).to include("lain chat --fork")
      expect(line).to include("display-message")
    end

    it "honors @lain_* overrides for both keys and both command lines" do
      boot(<<~CONF)
        set -g @lain_btw_key "x"
        set -g @lain_fork_key "y"
        set -g @lain_btw_command "mylain chat --btw --profile demo"
        set -g @lain_fork_command "mylain chat --fork"
      CONF

      expect(binding_line("b").to_s).not_to include("display-popup")
      expect(binding_line("x")).to include("display-popup").and include("mylain chat --btw --profile demo")
      expect(binding_line("y")).to include("new-window").and include("mylain chat --fork")
    end
  end
end
