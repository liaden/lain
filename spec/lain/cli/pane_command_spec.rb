# frozen_string_literal: true

require "open3"
require "rbconfig"

# The PATH/`--` argv split and the `--root`/`--cwd` flags are Thor's work, so
# `up_spec.rb` loads `exe/lain` for its own examples; this file only needs the
# EnvDefaults drift check below, which reads `exe/lain` as text rather than
# running it.

# {Lain::CLI::PaneCommand} -- the one recipe for a command a tmux pane can
# run, promoted out of {Lain::CLI::Up} because it has three production callers
# outside it: `Up`'s own default chat command and cockpit split pane, /fork's
# window, /btw's popup, and {Lain::CLI::FleetWindows}. {Lain::CLI::Up::Cockpit}
# and {Lain::CLI::Up::Hud} stay Up's children, exercised through `up_spec.rb`
# the way `up_spec.rb:646-655`'s comment records -- this class is the opposite
# case, so its examples live here instead.
RSpec.describe Lain::CLI::PaneCommand do
  describe ".call" do
    # The LAIN_ preamble is delegated rather than spelled out: it reads the
    # REAL environment, and this suite's own runner legitimately sets
    # LAIN_-prefixed variables, so a literal here would pass or fail depending
    # on how the developer invoked rspec. {.lain_exports} has its own examples
    # below, which drive an injected env and pin the bytes.
    it "composes the env re-exports, the launching binary, and the escaped argv" do
      expect(described_class.call("chat", "--fork", "a b"))
        .to eq("#{described_class.scrubs}" \
               "export PATH=#{File.dirname(RbConfig.ruby)}:$PATH; " \
               "export GEM_HOME=#{Gem.paths.home}; " \
               "export GEM_PATH=#{Gem.path.join(File::PATH_SEPARATOR)}; " \
               "#{described_class.lain_exports}#{described_class.runtime_exports}" \
               "exec #{$PROGRAM_NAME} chat --fork a\\ b")
    end

    it "execs a relative launcher by its absolute path, escaped, so a pane started elsewhere finds it" do
      Dir.mktmpdir("pane command") do |dir|
        FileUtils.mkdir_p(File.join(dir, "exe"))
        Dir.chdir(dir) do
          program_was = $PROGRAM_NAME
          $PROGRAM_NAME = "exe/lain"
          expect(described_class.call("chat"))
            .to end_with("exec #{Shellwords.escape(File.join(File.realpath(dir), "exe", "lain"))} chat")
        ensure
          $PROGRAM_NAME = program_was
        end
      end
    end

    it "leaves a bare PATH name as it is" do
      program_was = $PROGRAM_NAME
      $PROGRAM_NAME = "lain"
      expect(described_class.call("chat")).to end_with("exec lain chat")
    ensure
      $PROGRAM_NAME = program_was
    end

    # The blocker: `lain up` runs its pre-flight by exporting LAIN_PREFLIGHT
    # into a child, and a variable is inherited by everything downstream of
    # wherever it was set. A tmux SERVER carries it to every pane it spawns
    # (measured), so the chat pane pre-flighted instead of chatting, exited 0
    # -- which `remain-on-exit failed` does not hold -- and took the window,
    # the session and the server with it, saying nothing anywhere.
    #
    # Scrubbed HERE rather than on `new-session`, and that is the stronger
    # place: scrubbing the server lain starts protects only servers lain
    # started, while a pane command scrubs its own line whatever server it
    # lands on -- including one already tainted before `lain up` ran. /fork's
    # window and /btw's popup share the recipe, so they are covered too.
    #
    # Driven through a REAL `sh -c` with the variable exported, because what
    # is under test is what the pane's own shell does with the line, not what
    # the line looks like.
    it "unsets a stray LAIN_PREFLIGHT before the pane execs, so no pane ever runs as a pre-flight" do
      out, = Open3.capture3({ "LAIN_PREFLIGHT" => "1" }, "sh", "-c",
                            "#{described_class.scrubs}printenv LAIN_PREFLIGHT; echo status=$?")

      expect(out).to eq("status=1\n")
    end

    it "puts the scrub AHEAD of the exec, where it can still take effect" do
      expect(described_class.call("chat")).to start_with(described_class.scrubs)
    end

    # `lain up`'s input pane, the newest caller and the one the PATH trap
    # bites hardest: it is the pane the human types in, so a `lain` resolved
    # off an inherited PATH would carry the whole conversation to another
    # checkout rather than failing somewhere it could be read. The socket is
    # a derived path, under $XDG_RUNTIME_DIR, so it is escaped for the shell
    # tmux hands the line to like any other argument.
    it "execs the LAUNCHING binary for the input pane, with its socket escaped" do
      command = described_class.call("input", "--socket", "/run/lain sockets/input.sock")

      expect(command).to end_with("exec #{$PROGRAM_NAME} input --socket /run/lain\\ sockets/input.sock")
    end

    # The regression this pair exists for, and the reason PATH alone was not
    # enough: a tmux SERVER outlives the shell that started it, so a pane can
    # inherit an environment with no GEM_HOME however clean the window that
    # typed `lain up` was. The re-exported PATH then finds the right ruby, and
    # that ruby defaults Gem.dir to the ABI-keyed `~/.gem/ruby/4.0.0` rather
    # than chruby's `4.0.6` -- an empty directory, so `bundler/setup` resolves
    # nothing and the pane dies in Bundler::GemNotFound with every gem named.
    # Observed on macOS 2026-08-05: `lain up` created the session and the chat
    # pane was dead (exit 7) before the frontend drew a frame.
    it "re-exports GEM_HOME and GEM_PATH, which a tmux server started before chruby does not carry" do
      command = described_class.call("chat")

      expect(command).to include("export GEM_HOME=#{Gem.paths.home}; ")
      expect(command).to include("export GEM_PATH=#{Gem.path.join(File::PATH_SEPARATOR)}; ")
    end

    # Same argument as the RbConfig.ruby stub below: the example above cannot
    # tell a live read from a literal that happens to match this box today. A
    # `bundle config path` vendor directory is the case that makes it matter --
    # the pane must land in the bundle its PARENT resolved, not in whatever the
    # spawned ruby would pick for itself.
    it "follows Gem.paths.home when it changes -- proving the gem home is read live" do
      allow(Gem).to receive(:paths)
        .and_return(instance_double(Gem::PathSupport, home: "/opt/vendor/bundle", path: ["/opt/vendor/bundle"]))

      expect(described_class.call("chat")).to include("export GEM_HOME=/opt/vendor/bundle; ")
    end

    # The pane's own `$SHELL -c` reads these, so a directory with a space in it
    # would split into two words and export a truncated GEM_HOME -- silently,
    # into the same Bundler::GemNotFound the whole fix is about.
    it "escapes a gem home containing a space, since tmux hands the line to a shell" do
      allow(Gem).to receive(:paths)
        .and_return(instance_double(Gem::PathSupport, home: "/opt/my bundle", path: ["/opt/my bundle"]))

      expect(described_class.call("chat")).to include('export GEM_HOME=/opt/my\ bundle; ')
    end

    # Not a general /ruby-\d+\.\d+\.\d+/ refusal -- RbConfig.ruby's bindir on
    # a ruby-install layout (this box, and CLAUDE.md's own toolchain note)
    # IS named "ruby-4.0.6", so a correct derivation legitimately contains a
    # version-shaped path segment. What must never reappear is the STALE
    # literal this fix removes.
    it "carries no stale hardcoded ruby-4.0.5 pin -- it re-exports the RUNNING interpreter's bindir" do
      expect(described_class.call("chat")).not_to include("ruby-4.0.5")
      expect(described_class.call("chat")).to include(File.dirname(RbConfig.ruby))
    end

    # The example above can't tell "derived live" from "a second hardcoded
    # literal that happens to match today's interpreter" -- a future
    # regression to a fresh pin (say "ruby-4.0.7") would sail through it
    # unnoticed. Stubbing RbConfig.ruby to an interpreter that could never be
    # this box's real one, and asserting the command follows the stub, is the
    # only way to prove the read is live rather than baked in.
    it "follows RbConfig.ruby when it changes -- proving the bindir is read live, not baked in" do
      allow(RbConfig).to receive(:ruby).and_return("/opt/totally-fake-ruby-9.9.9/bin/ruby")

      expect(described_class.call("chat")).to include("/opt/totally-fake-ruby-9.9.9/bin")
    end
  end

  # A warm spawner forks the pane's program instead of a boot; the pane client asks it, and execs
  # today's command when nothing answers.
  describe ".launch" do
    let(:client) { File.join(Lain::Paths::Shipped::GEM_ROOT, "exe", "lain-pane") }
    let(:socket) { Lain::Paths.new(env: SpecHome.env("XDG_RUNTIME_DIR" => "/run/user/1")).spawner_socket }
    let(:on) { { "XDG_RUNTIME_DIR" => "/run/user/1" } }

    def esc(word) = Shellwords.escape(word)

    it "execs the pane client by absolute paths, with today's command as its fallback and the shell's" do
      expect(described_class.launch("/opt/my lain/exe/lain", %w[chat --fork], env: on, host_os: "linux-gnu"))
        .to eq("test -x #{esc(RbConfig.ruby)} && test -f #{esc(client)} && " \
               "test -S #{esc(socket)} && exec #{esc(RbConfig.ruby)} #{esc(client)} #{esc(socket)} " \
               "-- /opt/my\\ lain/exe/lain chat --fork; " \
               "exec /opt/my\\ lain/exe/lain chat --fork")
    end

    it "keeps today's exec when the daemon is switched off" do
      expect(described_class.launch("/opt/lain", %w[chat], env: on.merge("LAIN_DAEMON" => "off"),
                                                           host_os: "linux-gnu"))
        .to eq("exec /opt/lain chat")
    end

    it "keeps today's exec for a program named by PATH, which no spawner can vouch for" do
      expect(described_class.launch("lain", %w[chat], env: on, host_os: "linux-gnu")).to eq("exec lain chat")
    end

    it "keeps today's exec away from Linux, where no spawner listens for panes" do
      expect(described_class.launch("/opt/lain", %w[chat], env: on, host_os: "darwin23.4.0"))
        .to eq("exec /opt/lain chat")
    end

    it "runs today's command when the pane client is missing" do
      line = described_class.launch("/bin/echo", %w[today], env: on, host_os: "linux-gnu",
                                                            client: "/nonexistent/lain-pane")
      out, = Open3.capture2("/bin/sh", "-c", line)

      expect(out).to eq("today\n")
    end

    it "runs today's command when the Ruby it names is missing" do
      allow(RbConfig).to receive(:ruby).and_return("/nonexistent/bin/ruby")
      line = described_class.launch("/bin/echo", %w[today], env: on, host_os: "linux-gnu")
      out, = Open3.capture2("/bin/sh", "-c", line)

      expect(out).to eq("today\n")
    end

    # The pane's PATH is whatever tmux handed it, so nothing on the line may be found through it.
    it "reaches today's command through the real pane client with no spawner and a PATH that finds nothing" do
      Dir.mktmpdir("pane launch") do |dir|
        line = described_class.launch("/bin/echo", %w[today], env: { "XDG_RUNTIME_DIR" => dir },
                                                              host_os: "linux-gnu")
        out, = Open3.capture2({ "PATH" => "/nonexistent", "RUBYOPT" => nil }, "/bin/sh", "-c", line,
                              unsetenv_others: true)

        expect(out).to eq("today\n")
      end
    end

    # A pane with no spawner to ask would boot Ruby only to fall back, and that boot is what a
    # command that cannot start has to outlive before the pane dies.
    context "with a stand-in client that says it ran" do
      let(:stand_in) { File.join(Dir.mktmpdir("pane client"), "client.rb") }

      before { File.write(stand_in, "puts 'client'\n") }

      after { FileUtils.remove_entry(File.dirname(stand_in)) }

      it "execs today's command directly when no spawner socket exists" do
        Dir.mktmpdir("pane launch") do |dir|
          line = described_class.launch("/bin/echo", %w[today], env: { "XDG_RUNTIME_DIR" => dir },
                                                                host_os: "linux-gnu", client: stand_in)

          expect(Open3.capture2("/bin/sh", "-c", line).first).to eq("today\n")
        end
      end

      it "goes through the pane client when a spawner socket is there" do
        Dir.mktmpdir("pane launch") do |dir|
          env = { "XDG_RUNTIME_DIR" => dir }
          path = Lain::Paths.new(env:).spawner_socket
          FileUtils.mkdir_p(File.dirname(path))
          server = UNIXServer.new(path)
          line = described_class.launch("/bin/echo", %w[today], env:, host_os: "linux-gnu", client: stand_in)

          expect(Open3.capture2("/bin/sh", "-c", line).first).to eq("client\n")
        ensure
          server&.close
        end
      end
    end

    it "hands the shell's own arguments to both execs when it forwards them" do
      Dir.mktmpdir("pane launch") do |dir|
        line = described_class.launch("/bin/echo", %w[chat], env: { "XDG_RUNTIME_DIR" => dir }, host_os: "linux-gnu",
                                                             forwarding: true)
        through_client, = Open3.capture2({ "RUBYOPT" => nil }, "/bin/sh", "-c", line, "sh", "--resume", "a b")
        fallback, = Open3.capture2("/bin/sh", "-c", line.sub(/\A.*?; /, ""), "sh", "--resume", "a b")

        expect([through_client, fallback]).to eq(["chat --resume a b\n"] * 2)
        expect(line.scan('"$@"').size).to eq(2)
      end
    end

    it "is the last step of the command .call builds" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("LAIN_DAEMON").and_return(nil)

      expect(described_class.call("chat")).to end_with(described_class.launch(described_class.launcher, %w[chat]))
        .and include("&& exec #{esc(RbConfig.ruby)} #{esc(client)} ")
    end
  end

  # exe/lain sets up its own bundle from a cache; bundler's -r in RUBYOPT, which a pane inherits from
  # the tmux server, would make every pane pay for bundler/setup before the exe's first line.
  describe ".bundle_exports" do
    let(:exe) { File.expand_path("../../../exe/lain", __dir__) }

    it "drops bundler's -r from RUBYOPT and keeps the rest" do
      env = { "RUBYOPT" => "-W0 -r/gems/bundler-4.0.10/lib/bundler/setup -r/probe.rb", "BUNDLER_SETUP" => "/x" }

      expect(described_class.bundle_exports(env, program: exe))
        .to eq("unset BUNDLER_SETUP; export RUBYOPT=-W0\\ -r/probe.rb; ")
    end

    it "unsets RUBYOPT when bundler's -r was all it held" do
      expect(described_class.bundle_exports({ "RUBYOPT" => "-rbundler/setup" }, program: exe))
        .to eq("unset BUNDLER_SETUP; unset RUBYOPT; ")
    end

    it "leaves the pane's shell with neither bundler's -r nor BUNDLER_SETUP" do
      env = { "RUBYOPT" => "-r/gems/bundler/setup -W0", "BUNDLER_SETUP" => "/gems/bundler/setup" }
      preamble = described_class.bundle_exports(env, program: exe)
      script = "#{preamble}echo \"[$RUBYOPT]\"; printenv BUNDLER_SETUP; echo $?"
      out, = Open3.capture3(env, "sh", "-c", script)

      expect(out).to eq("[-W0]\n1\n")
    end

    # The packaged gem ships no Gemfile beside exe/, so under another project's `bundle exec` the pane
    # keeps that project's bundle.
    it "leaves RUBYOPT alone for a program with no Gemfile beside it" do
      Dir.mktmpdir do |dir|
        program = File.join(dir, "exe", "lain")

        expect(described_class.bundle_exports({ "RUBYOPT" => "-rbundler/setup" }, program:)).to eq("")
      end
    end

    it "runs inside the scrub preamble every pane command starts with" do
      expect(described_class.scrubs(program: exe))
        .to eq("unset LAIN_PREFLIGHT; #{described_class.bundle_exports(program: exe)}")
    end
  end

  # The same stale-server story for variables lain needs but does not own: the
  # OpenSSL library path, the shared temp directory, and the provider
  # concurrency width. None is a flag default, so none can live in PANE_ENV.
  describe ".runtime_exports" do
    it "exports each runtime variable the launching shell set, escaped and in a stable order" do
      env = { "TMPDIR" => "/home/me/my tmp", "LD_LIBRARY_PATH" => "/opt/lib", "LAIN_PROVIDER_CONCURRENCY" => "2" }

      expect(described_class.runtime_exports(env))
        .to eq("export LAIN_PROVIDER_CONCURRENCY=2; export LD_LIBRARY_PATH=/opt/lib; " \
               'export TMPDIR=/home/me/my\ tmp; ' \
               "#{described_class.heap_exports({})}")
    end

    it "omits a name that is unset or blank" do
      expect(described_class.runtime_exports({ "TMPDIR" => " " })).to eq(described_class.heap_exports({}))
    end

    it "carries no credential" do
      expect(described_class.runtime_exports({ "OLLAMA_API_KEY" => "secret" })).not_to include("secret")
    end

    it "reaches the command .call builds from the real environment" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("LD_LIBRARY_PATH").and_return("/opt/lib")

      expect(described_class.call("chat")).to include("export LD_LIBRARY_PATH=/opt/lib; ")
    end
  end

  describe ".heap_exports" do
    it "exports the 3 measured heap settings when the environment holds none" do
      expect(described_class.heap_exports({}))
        .to eq("export RUBY_GC_HEAP_0_INIT_SLOTS=300000; export RUBY_GC_HEAP_1_INIT_SLOTS=150000; " \
               "export RUBY_GC_HEAP_2_INIT_SLOTS=75000; ")
    end

    it "lets the caller's own value win" do
      expect(described_class.heap_exports({ "RUBY_GC_HEAP_0_INIT_SLOTS" => "500000" }))
        .to start_with("export RUBY_GC_HEAP_0_INIT_SLOTS=500000; ")
    end

    it "reaches the command .call builds" do
      allow(ENV).to receive(:to_h).and_return({ "RUBY_GC_HEAP_0_INIT_SLOTS" => "500000" })

      expect(described_class.call("chat")).to include("export RUBY_GC_HEAP_0_INIT_SLOTS=500000; ")
        .and include("export RUBY_GC_HEAP_2_INIT_SLOTS=75000; ")
    end
  end

  # The direnv half of the same stale-server story GEM_HOME told, and a worse
  # one: a pane's `$SHELL -c` is NON-interactive, so zsh reads .zshenv and
  # never .zshrc, direnv's hook never fires, and the pane cannot re-derive
  # these for itself. Measured 2026-08-06 -- a pane on a pre-existing server
  # read an EMPTY value even with the variable set on the `tmux new-window`
  # call, because tmux hands a pane the SERVER's environment, not the client's.
  describe ".lain_exports" do
    it "carries the flag defaults direnv pinned, escaped and in a stable order" do
      env = { "LAIN_PROVIDER" => "ollama", "LAIN_MODEL" => "qwen3:4b" }

      expect(described_class.lain_exports(env))
        .to eq("export LAIN_MODEL=qwen3:4b; export LAIN_PROVIDER=ollama; ")
    end

    it "omits a name that is unset or blank, rather than exporting an empty string over it" do
      expect(described_class.lain_exports({ "LAIN_PROVIDER" => "", "LAIN_MODEL" => nil })).to eq("")
    end

    it "escapes a value the pane's shell would otherwise re-interpret" do
      expect(described_class.lain_exports({ "LAIN_MODEL" => "a b; touch /tmp/pwned" }))
        .to eq('export LAIN_MODEL=a\ b\;\ touch\ /tmp/pwned; ')
    end

    # The prefix is shared with this suite's own controls, and those are set on
    # exactly the machines that also run `lain up` -- a sweep would hand a live
    # chat pane the test wiring of whoever launched it.
    it "ignores LAIN_ names that are suite controls, not flag defaults" do
      env = { "LAIN_OLLAMA" => "1", "LAIN_INTEGRATION" => "1", "LAIN_NVIM" => "0", "LAIN_SPEC_BUDGET" => "30" }

      expect(described_class.lain_exports(env)).to eq("")
    end

    # Never a secret: a pane command is readable from `tmux list-panes` and the
    # process table, so an exported key would be legible to every process on
    # the box. This is the example that fails if someone "fixes" a missing-key
    # crash by forwarding the credential.
    it "never carries an API key into a command line the process table can read" do
      env = { "ANTHROPIC_API_KEY" => "sk-ant-secret", "AWS_SECRET_ACCESS_KEY" => "shh" }

      expect(described_class.lain_exports(env)).to eq("")
      expect(described_class::PANE_ENV).to all(start_with("LAIN_"))
    end

    # PANE_ENV is a hand-maintained list against a set that grows in ANOTHER
    # file, and the failure is silent: a new env-backed flag simply stops
    # reaching panes, which looks exactly like the direnv bug this fixes. So
    # re-derive the truth from exe/lain and the flag modules it includes under
    # lib/lain/cli/exe/ rather than trusting the copy.
    it "lists every name EnvDefaults actually reads -- no drift against exe/lain or its flag modules" do
      sources = [File.expand_path("../../../exe/lain", __dir__),
                 *Dir[File.expand_path("../../../lib/lain/cli/exe/**/*.rb", __dir__)]]
      reads = /EnvDefaults\.(?:string|numeric)\(\s*"(LAIN_[A-Z_]+)"/
      declared = sources.flat_map { |path| File.read(path).scan(reads) }.flatten.uniq

      expect(declared).not_to be_empty
      expect(described_class::PANE_ENV).to match_array(declared)
    end

    # The desktop notifier LAIN_DESKTOP was the consent for is deleted, so the
    # name has no reader anywhere in the tree and a pane exporting it would be
    # carrying a variable nothing consults. The second list went with it, which
    # puts PANE_ENV's exactness against exe/lain -- the drift check above, that a
    # name no `EnvDefaults` call declares would have turned into a list of
    # exceptions -- back to being the whole rule.
    it "keeps ONE list, every name of which exe/lain declares as a flag default" do
      expect(described_class).not_to be_const_defined(:CONSENT_ENV)
      expect(described_class.lain_exports({ "LAIN_DESKTOP" => "0" })).to eq("")
    end

    describe "operator variables" do
      let(:root) { File.expand_path("../../..", __dir__) }

      # Not variables a pane should carry: suite controls named in comments, the
      # Neovim command string LAIN_START, the pre-flight flag PaneCommand scrubs, and
      # LAIN_SUITE_LOCK_HELD, which only a verifier sets, on its own child suite.
      # LAIN_OLLAMA_CLOUD_CONCURRENCY is retired: lain only warns about it, never forwards it to a pane.
      # LAIN_RUN_* and LAIN_KEEP_FAILED are the herdr plugin script's own inputs, passed to one pane by `--env`.
      # LAIN_UP_HOST and LAIN_CHAT_RESTART belong to the one herdr cockpit pane that set them, never a child's.
      let(:excluded) do
        %w[LAIN_INTEGRATION LAIN_LIVE LAIN_NVIM LAIN_START LAIN_PREFLIGHT LAIN_OLLAMA_CLOUD_CONCURRENCY
           LAIN_SUITE_LOCK_HELD LAIN_RUN_COMMAND LAIN_RUN_STATUS LAIN_KEEP_FAILED LAIN_UP_HOST LAIN_CHAT_RESTART
           LAIN_SANDBOX_UNIT]
      end

      it "exports the stream stall remedy" do
        expect(described_class.runtime_exports({ "LAIN_STREAM_STALL_TIMEOUT" => "600" }))
          .to eq("export LAIN_STREAM_STALL_TIMEOUT=600; #{described_class.heap_exports({})}")
      end

      it "exports the human's pass list" do
        expect(described_class.runtime_exports({ "LAIN_ENV_PASS" => "RAILS_ENV" }))
          .to eq("export LAIN_ENV_PASS=RAILS_ENV; #{described_class.heap_exports({})}")
      end

      it "keeps LAIN_ENV_PASS out of the flag-default list" do
        expect(described_class::PANE_ENV).not_to include("LAIN_ENV_PASS")
      end

      it "accounts for every LAIN_ name in lib/ and exe/" do
        # .lua reads no LAIN_ name, and a name built by interpolation is invisible to a text scan.
        files = Dir[File.join(root, "{lib,exe}/**/*")].select { |f| File.file?(f) && f.end_with?(".rb", "lain") }
        found = files.flat_map { |f| File.read(f).scan(/(?<![A-Z])LAIN_[A-Z][A-Z0-9_]*[A-Z0-9]/) }.uniq
        known = described_class::PANE_ENV + described_class::RUNTIME_ENV + excluded

        expect(found - known).to eq([])
      end
    end
  end
end
