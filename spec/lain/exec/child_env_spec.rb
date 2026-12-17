# frozen_string_literal: true

require "open3"
require "rbconfig"

# The one rule every exec backend asks for a child's environment. Driven with an
# injected environment, so each example states the whole parent it reasons about.
RSpec.describe Lain::Exec::ChildEnv do
  subject(:child_env) { described_class.new(env: parent) }

  let(:parent) do
    { "PATH" => "/usr/bin", "HOME" => "/home/u", "OLLAMA_API_KEY" => "sk-o", "SSH_AUTH_SOCK" => "/run/agent",
      "GITHUB_TOKEN" => "ghp_x", "EDITOR" => "vim" }
  end

  def child_of(lent) = child_env.call(lent).compact

  describe "#received" do
    it "is what a child handed that env holds: the kept, the passed and the lent, never a scrubbed loader" do
      process = { "PATH" => "/usr/bin", "LD_LIBRARY_PATH" => "/opt/lib", "RUBYOPT" => "-W0", "EDITOR" => "vi",
                  "TOOL_DIR" => "/opt/t" }

      received = described_class.new(env: process, pass: %w[TOOL_DIR]).received(process.merge("ADDED" => "1"))

      expect(received).to eq("PATH" => "/usr/bin", "TOOL_DIR" => "/opt/t", "ADDED" => "1")
    end
  end

  describe "#environment" do
    it "is the live parent environment" do
      live = { "PATH" => "/usr/bin" }
      env = described_class.new(env: live)
      live["EDITOR"] = "vim"

      expect(env.environment).to eq("PATH" => "/usr/bin", "EDITOR" => "vim")
    end
  end

  describe "a parent's environment" do
    it "withholds every secret-shaped name from a child handed the parent's own environment" do
      expect(child_of(parent).keys).not_to include("OLLAMA_API_KEY", "SSH_AUTH_SOCK", "GITHUB_TOKEN")
    end

    it "withholds a name it does not keep, by an explicit nil the spawn deletes" do
      expect(child_env.call(parent)).to include("EDITOR" => nil, "GITHUB_TOKEN" => nil)
    end

    it "withholds herdr's pane variables, so a bash child cannot report into lain's pane" do
      herdr = { "HERDR_ENV" => "1", "HERDR_PANE_ID" => "w1:p7", "HERDR_BIN_PATH" => "/opt/herdr",
                "HERDR_SOCKET_PATH" => "/run/herdr.sock" }

      expect(described_class.new(env: parent.merge(herdr)).call(parent.merge(herdr)).compact.keys.grep(/\AHERDR_/))
        .to be_empty
    end

    it "withholds the herdr cockpit's restart names, so a bash child cannot restart lain's chat" do
      cockpit = { "LAIN_UP_HOST" => "herdr", "LAIN_CHAT_RESTART" => "/run/lain/up/x.chat.restart" }

      expect(described_class.new(env: parent.merge(cockpit)).call(parent.merge(cockpit)))
        .to include("LAIN_UP_HOST" => nil, "LAIN_CHAT_RESTART" => nil)
    end

    it "withholds a secret the caller omitted, which would otherwise be inherited" do
      expect(child_env.call({})).to include("OLLAMA_API_KEY" => nil, "SSH_AUTH_SOCK" => nil, "GITHUB_TOKEN" => nil)
    end

    it "keeps the toolchain, each with its value" do
      toolchain = { "PATH" => "/usr/bin", "HOME" => "/home/u", "LANG" => "C.UTF-8", "TERM" => "xterm",
                    "TMPDIR" => "/home/u/tmp", "GEM_HOME" => "/home/u/gems",
                    "MISE_SHELL" => "zsh", "MISE_DATA_DIR" => "/home/u/.mise", "CARGO_HOME" => "/home/u/.cargo" }
      kept = described_class.new(env: toolchain)

      expect(kept.call(toolchain)).to eq(toolchain)
    end

    it "withholds LD_LIBRARY_PATH unless it is passed by name" do
      env = { "LD_LIBRARY_PATH" => "/opt/lib" }

      expect(described_class.new(env:).call(env)).to eq("LD_LIBRARY_PATH" => nil)
      expect(described_class.new(pass: %w[LD_LIBRARY_PATH], env:).call(env)).to eq(env)
    end

    it "keeps the isolated git config the specs set" do
      git = { "GIT_CONFIG_GLOBAL" => "/tmp/gitconfig", "GIT_CONFIG_NOSYSTEM" => "1" }

      expect(described_class.new(env: git).call(git)).to eq(git)
    end

    it "keeps a container client's daemon connection" do
      connection = { "DOCKER_HOST" => "ssh://box", "DOCKER_CONTEXT" => "remote", "DOCKER_CONFIG" => "/home/u/.docker",
                     "DOCKER_CERT_PATH" => "/certs", "DOCKER_TLS_VERIFY" => "1",
                     "CONTAINER_HOST" => "unix:///run/podman.sock", "CONTAINER_CONNECTION" => "box" }

      expect(described_class.new(env: connection).call({})).to be_empty
    end

    it "withholds a secret-shaped name even where the kept namespace covers it" do
      parent = { "LAIN_SPEC_TOKEN" => "t", "MISE_GITHUB_TOKEN" => "m" }

      expect(described_class.new(env: parent).call(parent)).to eq("LAIN_SPEC_TOKEN" => nil, "MISE_GITHUB_TOKEN" => nil)
    end
  end

  describe "what the caller lent" do
    it "passes a variable the parent lacks" do
      expect(child_of(parent.merge("DATABASE_URL" => "postgres://db"))).to include("DATABASE_URL" => "postgres://db")
    end

    it "passes a changed value of a variable the parent holds" do
      expect(child_of(parent.merge("EDITOR" => "nano"))).to include("EDITOR" => "nano")
    end

    it "passes a secret-shaped name the parent lacks, because it was lent on purpose" do
      expect(child_of(parent.merge("LAIN_LENT_TOKEN" => "lent"))).to include("LAIN_LENT_TOKEN" => "lent")
    end

    it "keeps an explicit nil as the removal it asks for" do
      expect(child_env.call(parent.merge("PATH" => nil))).to include("PATH" => nil)
    end
  end

  describe "an exported token" do
    it "is withheld from every child, with nothing lent to bring it back" do
      exported = parent.merge("GH_TOKEN" => "exported-token")

      expect(described_class.new(env: exported).call(exported)).to include("GH_TOKEN" => nil)
    end

    it "leaves #environment equal to the parent's once a child has been built" do
      exported = parent.merge("GH_TOKEN" => "exported-token")
      env = described_class.new(env: exported)
      env.call(exported)

      expect(env.environment).to eq(exported)
    end
  end

  describe "names the human passes" do
    let(:parent) { { "RAILS_ENV" => "test", "JAVA_HOME" => "/opt/jdk", "EDITOR" => "vim" } }

    it "passes each named variable from the parent" do
      passing = described_class.new(pass: %w[RAILS_ENV JAVA_HOME], env: parent)

      expect(passing.call(parent)).to eq("RAILS_ENV" => "test", "JAVA_HOME" => "/opt/jdk", "EDITOR" => nil)
    end

    it "reads them from LAIN_ENV_PASS" do
      env = parent.merge("LAIN_ENV_PASS" => "RAILS_ENV,JAVA_HOME")

      passed = described_class.from(env).call(env).compact.keys

      expect(passed).to contain_exactly("RAILS_ENV", "JAVA_HOME", "LAIN_ENV_PASS")
    end

    it "ignores an empty entry in LAIN_ENV_PASS" do
      env = parent.merge("LAIN_ENV_PASS" => "RAILS_ENV,,JAVA_HOME")

      expect(described_class.from(env).passes?("")).to be(false)
    end

    it "joins the names a project passes to the ones LAIN_ENV_PASS lists" do
      env = parent.merge("LAIN_ENV_PASS" => "JAVA_HOME")

      passed = described_class.from(env, pass: %w[RAILS_ENV]).call(env).compact.keys

      expect(passed).to contain_exactly("RAILS_ENV", "JAVA_HOME", "LAIN_ENV_PASS")
    end

    it "says whether a name is one it passes" do
      passing = described_class.new(pass: %w[RAILS_ENV], env: parent)

      expect(%w[RAILS_ENV EDITOR].map { |name| passing.passes?(name) }).to eq([true, false])
    end

    it "refuses a secret-shaped name at construction, naming it and the remedy" do
      expect { described_class.new(pass: %w[RAILS_ENV GITHUB_TOKEN], env: parent) }
        .to raise_error(described_class::Refused, /GITHUB_TOKEN.*remove/)
    end

    it "refuses a secret-shaped name whatever its case" do
      expect { described_class.new(pass: %w[github_token], env: parent) }.to raise_error(described_class::Refused)
    end
  end

  describe "names that make a shell or loader run code" do
    refused = %w[BASH_ENV ENV SHELLOPTS BASHOPTS PS4 PROMPT_COMMAND BASH_FUNC_deploy%% LAIN_CHAT_RESTART
                 LD_PRELOAD LD_AUDIT]

    refused.each do |name|
      it "refuses #{name} in a project's pass list, with the same refusal a secret gets" do
        expect { described_class.from({}, pass: [name]) }
          .to raise_error(described_class::Refused, format(described_class::REFUSAL, names: name))
      end

      it "refuses #{name} in LAIN_ENV_PASS" do
        expect { described_class.from({ "LAIN_ENV_PASS" => "RAILS_ENV,#{name}" }) }
          .to raise_error(described_class::Refused, /#{Regexp.escape(name)}/)
      end
    end

    it "names every refused entry of one pass list" do
      expect { described_class.new(pass: %w[RAILS_ENV BASH_ENV GITHUB_TOKEN PS4], env: {}) }
        .to raise_error(described_class::Refused, /BASH_ENV, GITHUB_TOKEN, PS4/)
    end

    it "still lets LD_LIBRARY_PATH and an ordinary name through" do
      env = { "LD_LIBRARY_PATH" => "/opt/lib", "RAILS_ENV" => "test" }

      expect(described_class.new(pass: %w[LD_LIBRARY_PATH RAILS_ENV], env:).call(env)).to eq(env)
    end

    it "refuses before a sandbox exec over the launch's env is built, so nothing spawns" do
      expect do
        launched = described_class.from({}, pass: %w[BASH_ENV])
        Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new(child_env: launched),
                                units: instance_double(Lain::Sandbox::Units))
      end.to raise_error(described_class::Refused, /LAIN_ENV_PASS names variables.*BASH_ENV.*run as code/)
    end
  end

  describe ".lends_code?" do
    it "is false for the kept toolchain names, which the model cannot set in a call" do
      expect(described_class.lends_code?({ "PATH" => "/usr/bin", "HOME" => "/h", "GEM_HOME" => "/g" })).to be(false)
    end

    it "is true for a name past the kept set, since nothing says what reads it" do
      expect(described_class.lends_code?({ "RAILS_ENV" => "test" })).to be(true)
    end

    it "is true for a name that loads code", :aggregate_failures do
      expect(described_class.lends_code?({ "PYTHONPATH" => "/x" })).to be(true)
      expect(described_class.lends_code?({ "BASH_ENV" => "/rc" })).to be(true)
    end

    it "bars a loader name by name even when the kept set lets it through" do
      stub_const("#{described_class}::KEEP", /\A(?:PATH|PYTHONPATH)\z/)
      expect(described_class.lends_code?({ "PYTHONPATH" => "/x" })).to be(true)
      expect(described_class.lends_code?({ "PATH" => "/usr/bin" })).to be(false)
    end

    it "names the stage a lend bars as unresolved, with its reason" do
      expect(described_class::LENT_CODE).to have_attributes(klass: :unresolved, name: a_string_matching(/loads code/))
    end
  end

  describe "the scrubs that hold whether lent or not" do
    let(:scrubbed) do
      { "BUNDLE_GEMFILE" => "/lain/Gemfile", "RUBYOPT" => "-rbundler/setup", "CDPATH" => "/elsewhere",
        "LD_PRELOAD" => "/x.so", "LD_AUDIT" => "/a.so", "BASH_FUNC_x%%" => "() { :; }" }
    end

    it "deletes each one inherited from the parent" do
      expect(described_class.new(env: scrubbed).call({})).to eq(scrubbed.transform_values { nil })
    end

    it "deletes each one the caller lent" do
      expect(described_class.new(env: {}).call(scrubbed)).to eq(scrubbed.transform_values { nil })
    end

    it "deletes one the human named in the pass list" do
      passing = described_class.new(pass: %w[RUBYOPT], env: scrubbed)

      expect(passing.call(scrubbed)).to include("RUBYOPT" => nil)
    end
  end

  # A fresh boot, because the default is built from the environment lain
  # starts under and a spec process has long since started.
  describe "the default a fresh boot builds", :seam do
    def boot(script, env)
      Open3.capture3(env, RbConfig.ruby, "-I", File.expand_path("../../../lib", __dir__), "-e", script)
    end

    it "passes the names LAIN_ENV_PASS lists to a child" do
      script = 'require "lain"; print Lain::Exec::Local.new.call(command: "printenv RAILS_ENV", ' \
               "cwd: Dir.pwd, env: ENV.to_h, timeout: 10).stdout"

      stdout, stderr, = boot(script, "RAILS_ENV" => "staging", "LAIN_ENV_PASS" => "RAILS_ENV")

      expect([stdout, stderr]).to eq(["staging\n", ""])
    end

    it "refuses a secret-shaped pass at lain's launch in one line, before any command" do
      exe = File.expand_path("../../../exe/lain", __dir__)

      _stdout, stderr, status = Open3.capture3({ "LAIN_ENV_PASS" => "GITHUB_TOKEN" }, RbConfig.ruby, exe, "--help")

      expect(status.exitstatus).to eq(1)
      expect(stderr.lines.size).to eq(1)
      expect(stderr).to include("GITHUB_TOKEN", "LAIN_ENV_PASS")
    end

    it "refuses a name that makes bash run code at launch, so a BASH_ENV rc file never runs" do
      exe = File.expand_path("../../../exe/lain", __dir__)

      _stdout, stderr, status = Open3.capture3({ "LAIN_ENV_PASS" => "BASH_ENV" }, RbConfig.ruby, exe, "--help")

      expect([status.exitstatus, stderr.lines.size, stderr]).to match([1, 1, /BASH_ENV.*LAIN_ENV_PASS/])
    end
  end

  it "is what Exec.child_env answers with for the live process" do
    with_env("LAIN_SPEC_CHILD_ENV_TOKEN" => "sk-live") do
      expect(Lain::Exec.child_env(ENV.to_h)).to include("LAIN_SPEC_CHILD_ENV_TOKEN" => nil)
    end
  end
end
