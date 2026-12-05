# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "tmpdir"

RSpec.describe Lain::Config do
  describe "absence is all defaults" do
    it "resolves epics_home to :xdg without raising" do
      Dir.mktmpdir do |root|
        config = described_class.load(root:, paths: Lain::Paths.new)

        expect(config.epics_home).to eq(:xdg)
      end
    end

    it "is the same value .empty returns" do
      Dir.mktmpdir do |root|
        expect(described_class.load(root:, paths: Lain::Paths.new)).to eq(described_class.empty)
      end
    end

    it "gives the worktree lifecycle its ruled defaults" do
      Dir.mktmpdir do |root|
        expect(described_class.load(root:, paths: Lain::Paths.new).isolation.to_h)
          .to eq(retain_days: 7, rebase_retries: 1, diff_algorithm: "histogram", conflict_style: "zdiff3",
                 verifier: "command", verify: [], verify_timeout: 1800, verify_keep: ["target/"],
                 batch_cap: 8, rebuild_cap: 3, check: [], lint: [], lint_files: [], check_retries: 1)
      end
    end
  end

  describe "the todos table" do
    it "makes configs differing only in todos unequal, with different hashes" do
      plain = described_class.new(epics: Lain::Config::Epics.new(home: :xdg))
      other = described_class.new(epics: Lain::Config::Epics.new(home: :xdg),
                                  todos: Lain::Config::Todos.new(file: "X.md"))

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end

    it "is TODOS.md without the verb" do
      Dir.mktmpdir { |root| expect(described_class.load(root:, paths: Lain::Paths.new).todos.file).to eq("TODOS.md") }
    end

    it "is the project's file name" do
      Dir.mktmpdir do |root|
        write_config(root, "todos file: \"CHORES.md\"\n")

        expect(described_class.load(root:, paths: Lain::Paths.new).todos.file).to eq("CHORES.md")
      end
    end
  end

  describe "the approval timeout as a value" do
    it "makes configs differing only in it unequal, with different hashes" do
      epics = Lain::Config::Epics.new(home: :xdg)
      plain = described_class.new(epics:)
      other = described_class.new(epics:, approval_timeout: 7)

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end

    it "has one default, shared with the approval queue" do
      expect(described_class::DEFAULT_APPROVAL_TIMEOUT).to eq(Lain::Approval::Parked::Queue::DEFAULT_TIMEOUT)
    end
  end

  describe "the approval silence" do
    it "is hold unset, and read from the approval table" do
      Dir.mktmpdir do |root|
        write_config(root, "approval silence: :deny\n")

        expect([described_class.load(root:, paths: Lain::Paths.new).approval_silence,
                described_class.empty.approval_silence])
          .to eq(%i[deny hold])
      end
    end

    it "refuses a word that is neither hold nor deny, naming both" do
      Dir.mktmpdir do |root|
        write_config(root, "\napproval silence: :approve\n")

        expect { described_class.load(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /config\.rb:2.*silence must be :hold or :deny, got :approve/)
      end
    end

    it "makes configs differing only in it unequal, with different hashes" do
      epics = Lain::Config::Epics.new(home: :xdg)
      plain = described_class.new(epics:)
      other = described_class.new(epics:, approval_silence: :deny)

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end
  end

  describe ".user_github?" do
    around do |example|
      Dir.mktmpdir("lain-user-github") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end

    def write_user(body)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant!
    end

    it "is false without the user's file" do
      expect(described_class.user_github?(paths:)).to be(false)
    end

    it "is true for a verb that sets any key, even to its default" do
      write_user("github since_days: 14\n")

      expect(described_class.user_github?(paths:)).to be(true)
    end

    it "is false when the file declares no github table" do
      write_user("remote relay: \"100.64.0.1:7820\"\n")

      expect(described_class.user_github?(paths:)).to be(false)
    end
  end

  describe ".roles" do
    around do |example|
      Dir.mktmpdir("lain-roles") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project") }

    def write_user(body)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant!
    end

    it "names no model when neither file declares the table" do
      expect(described_class.roles(root:, paths:).choice_for(:dev))
        .to be(Lain::Tools::Subagent::ModelChoice::Null)
    end

    it "takes the user's model for a role the project does not name" do
      write_user("roles dev: { model: \"user-dev\" }\n")
      write_config(root, "roles reviewer_code: { model: \"project-rev\" }\n", paths:)

      roles = described_class.roles(root:, paths:)

      expect([roles.choice_for(:dev).model, roles.choice_for(:reviewer_code).model]).to eq(%w[user-dev project-rev])
    end

    it "lets the project's model beat the user's for the same role, naming the project's file" do
      write_user("roles dev: { model: \"user-dev\" }\n")
      write_config(root, "roles dev: { model: \"project-dev\" }\n", paths:)

      choice = described_class.roles(root:, paths:).choice_for(:dev)

      expect([choice.model,
              choice.declared_by]).to eq(["project-dev", "#{File.join(root, ".lain", "config.rb")}:1 roles dev"])
    end

    it "refuses an untrusted user file rather than ignoring its roles" do
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, "roles dev: { model: \"user-dev\" }\n")

      expect { described_class.roles(root:, paths:) }.to raise_error(Lain::Project::Trust::Untrusted)
    end
  end

  describe ".grants" do
    around do |example|
      Dir.mktmpdir("lain-grants") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project") }

    def write_user(body)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant!
    end

    def write_project(body)
      FileUtils.mkdir_p(File.join(root, ".lain"))
      File.write(File.join(root, ".lain", "config.rb"), body)
      Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root:, paths:), paths:).grant!
    end

    it "declares nothing when neither file does" do
      expect(described_class.grants(root:, paths:)).to eq(Lain::Config::Grants.empty)
    end

    it "grants what the user's file declares" do
      write_user("grants hosts: %w[crates.io], devices: %w[/dev/kvm]\n")

      expect(described_class.grants(root:, paths:).hosts).to eq(%w[crates.io])
    end

    it "does not grant a project's host while the user file leaves project grants off" do
      write_user("grants project_grants: false, hosts: %w[crates.io]\n")
      write_project("grants hosts: %w[paste.example]\n")

      expect(described_class.grants(root:, paths:).hosts).to eq(%w[crates.io])
    end

    it "grants a project's host once the user file allows project grants" do
      write_user("grants project_grants: true\n")
      write_project("grants hosts: %w[paste.example]\n")

      expect(described_class.grants(root:, paths:).hosts).to eq(%w[paste.example])
    end

    it "asks about a project's always_ask host whatever the user file says" do
      write_user("grants hosts: %w[static.crates.io]\n")
      write_project("grants always_ask: %w[static.crates.io]\n")

      expect(described_class.grants(root:, paths:).always_ask).to eq(%w[static.crates.io])
    end

    it "refuses project_grants in a project's file, since only the user's file may choose it" do
      write_project("grants project_grants: true\n")

      expect { described_class.grants(root:, paths:) }
        .to raise_error(Lain::Config::Refusal,
                        /config\.rb:1.*project_grants belongs in the user's config\.rb, not a project's/)
    end

    it "names the file each declared host came from" do
      write_user("grants project_grants: true, hosts: %w[crates.io]\n")
      write_project("grants hosts: %w[paste.example]\n")

      expect(described_class.declared_grants(root:, paths:).map { [_1.subject, _1.source] })
        .to eq([["crates.io", "user file"], ["paste.example", "project file"]])
    end

    it "refuses an untrusted project file rather than reading its grants" do
      FileUtils.mkdir_p(File.join(root, ".lain"))
      File.write(File.join(root, ".lain", "config.rb"), "grants hosts: %w[paste.example]\n")

      expect { described_class.grants(root:, paths:) }.to raise_error(Lain::Project::Trust::Untrusted)
    end

    it "refuses a malformed table in the user file" do
      write_user("grants hosts: 3\n")

      expect { described_class.grants(root:, paths:) }.to raise_error(Lain::Config::Refusal, /hosts/)
    end
  end

  describe ".project_github?" do
    around do |example|
      Dir.mktmpdir("lain-project-github") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project") }

    def write_project(body, trusted: true)
      FileUtils.mkdir_p(File.join(root, ".lain"))
      File.write(File.join(root, ".lain", "config.rb"), body)
      Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root:, paths:), paths:).grant! if trusted
    end

    it "is false for a project with no config file" do
      expect(described_class.project_github?(root:, paths:)).to be(false)
    end

    it "is false when the project's config has no github verb" do
      write_project("# nothing\n")

      expect(described_class.project_github?(root:, paths:)).to be(false)
    end

    it "is true for a github verb, even when its values match the user's" do
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, "github orgs: %w[acme]\n")
      Lain::Project::Trust.for_user(paths:).grant!
      write_project("github orgs: %w[acme]\n")

      expect(described_class.project_github?(root:, paths:)).to be(true)
    end

    it "is refused while the project's file is untrusted" do
      write_project("github orgs: %w[acme]\n", trusted: false)

      expect { described_class.project_github?(root:, paths:) }.to raise_error(Lain::Project::Trust::Untrusted)
    end
  end

  describe ".remote" do
    around do |example|
      Dir.mktmpdir("lain-remote-config") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end

    def write_user(body)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant!
    end

    it "is unset without the user's file, so no chat dials a relay" do
      expect(described_class.remote(paths:)).to eq({ relay: nil, ntfy: nil })
    end

    it "reads the relay's address and the ntfy topic from the user's file" do
      write_user("remote relay: \"100.64.0.1:7820\", ntfy: \"http://100.101.102.103:8090/lain-x7\"\n")

      expect(described_class.remote(paths:))
        .to eq({ relay: "100.64.0.1:7820", ntfy: "http://100.101.102.103:8090/lain-x7" })
    end

    it "refuses a relay that is not an IP address and a port, naming the user's file and line" do
      write_user("\nremote relay: \"phone.local\"\n")

      expect { described_class.remote(paths:) }
        .to raise_error(Lain::Config::Refusal,
                        /#{Regexp.escape(paths.user_config)}:2.*relay must be an IP address and a port/)
    end

    it "refuses a relay port outside 1 to 65535, and a host name with a port" do
      refusals = ["100.64.0.1:70000", "phone.local:7820"].map do |relay|
        write_user("remote relay: #{relay.inspect}\n")
        described_class.remote(paths:)
      rescue Lain::Config::Refusal => e
        e.message
      end

      expect(refusals).to all(include("relay must be an IP address"))
    end

    it "refuses an address that listens everywhere, naming where the relay may listen" do
      refusals = ["0.0.0.0:7820", "[::]:7820"].map do |relay|
        write_user("remote relay: #{relay.inspect}\n")
        described_class.remote(paths:)
      rescue Lain::Config::Refusal => e
        e.message
      end

      expect(refusals).to all(include("listens only on loopback or this host's tailscale0 address"))
    end

    it "refuses an ntfy URL that names no topic, and one that is not http or https" do
      refusals = ["http://100.101.102.103:8090/", "ftp://host/topic"].map do |url|
        write_user("remote ntfy: #{url.inspect}\n")
        described_class.remote(paths:)
      rescue Lain::Config::Refusal => e
        e.message
      end

      expect(refusals).to all(include("ntfy must be an http or https"))
    end

    it "names each caller's own user config when one project file is loaded under 2 Paths" do
      root = File.join(@tmp, "project").tap { |dir| FileUtils.mkdir_p(dir) }
      write_config(root, "remote relay: \"100.64.0.1:7820\"\n", paths:)
      other = Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "other"),
                                     "XDG_STATE_HOME" => File.join(@tmp, "state") })

      named = [paths, other].map do |each|
        described_class.load(root:, paths: each)
      rescue Lain::Config::Refusal => e
        e.message
      end

      expect(named).to match([include(paths.user_config), include(other.user_config)])
    end

    it "refuses the verb in a project's config.rb, naming the user's file" do
      root = File.join(@tmp, "project").tap { |dir| FileUtils.mkdir_p(dir) }
      write_config(root, "remote relay: \"100.64.0.1:7820\"\n", paths:)

      expect { described_class.load(root:, paths:) }
        .to raise_error(Lain::Config::Refusal,
                        /remote belongs in the user's config\.rb, #{Regexp.escape(paths.user_config)}/)
    end
  end

  describe "the judge timeout" do
    it "is 30 seconds unset, and read from the approval table" do
      Dir.mktmpdir do |root|
        write_config(root, "approval judge_timeout: 90\n")

        expect([described_class.load(root:, paths: Lain::Paths.new).judge_timeout,
                described_class.empty.judge_timeout]).to eq([90, 30])
      end
    end

    it "makes configs differing only in it unequal, with different hashes" do
      epics = Lain::Config::Epics.new(home: :xdg)
      plain = described_class.new(epics:)
      other = described_class.new(epics:, judge_timeout: 90)

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end

    it "has one default, shared with the judge" do
      expect(described_class::DEFAULT_JUDGE_TIMEOUT).to eq(Lain::Approval::Judge::TIMEOUT)
    end
  end

  describe "the judge memo" do
    it "is on unset, and read from the approval table" do
      Dir.mktmpdir do |root|
        write_config(root, "approval judge_memo: false\n")

        expect([described_class.load(root:, paths: Lain::Paths.new).judge_memo,
                described_class.empty.judge_memo]).to eq([false, true])
      end
    end

    it "makes configs differing only in it unequal, with different hashes" do
      epics = Lain::Config::Epics.new(home: :xdg)
      plain = described_class.new(epics:)
      other = described_class.new(epics:, judge_memo: false)

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end
  end

  describe "the judge model keys" do
    around do |example|
      Dir.mktmpdir("lain-user-judge") { |tmp| (@tmp = tmp) && example.run }
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end

    it "are read from the user's file" do
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config,
                 "approval judge_model: \"qwen3:4b\", judge_think: \"low\", judge_max_tokens: 8192\n")
      Lain::Project::Trust.for_user(paths:).grant!

      expect(described_class.judge(paths:).to_h).to eq(model: "qwen3:4b", think: "low", max_tokens: 8192)
    end

    it "are nil when the user has no config.rb" do
      expect(described_class.judge(paths:).to_h).to eq(model: nil, think: nil, max_tokens: nil)
    end
  end

  describe "the env table" do
    it "is read by .load" do
      Dir.mktmpdir do |root|
        write_config(root, "env pass: %w[DATABASE_URL]\n")

        expect(described_class.load(root:, paths: Lain::Paths.new).env_pass).to eq(%w[DATABASE_URL])
      end
    end

    it "tells two configs apart by it alone, as a value and as a hash key" do
      epics = Lain::Config::Epics.new(home: :xdg)
      one = described_class.new(epics:, env_pass: %w[DATABASE_URL])
      other = described_class.new(epics:, env_pass: %w[RAILS_ENV])

      expect([one == other, one.hash == other.hash, one == described_class.new(epics:, env_pass: %w[DATABASE_URL])])
        .to eq([false, false, true])
    end
  end

  describe "the isolation table" do
    it "is read by .load" do
      Dir.mktmpdir do |root|
        write_config(root, "isolation retain_days: 3, rebase_retries: 0\n")

        expect(described_class.load(root:, paths: Lain::Paths.new).isolation.to_h)
          .to include(retain_days: 3, rebase_retries: 0)
      end
    end

    it "refuses a bad value, naming the key and the file's line" do
      Dir.mktmpdir do |root|
        write_config(root, "\nisolation retain_days: -1\n")

        expect { described_class.load(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}:2.*retain_days/)
      end
    end

    it "reads a hand-built table through the same rules, rather than accepting it silently" do
      epics = Lain::Config::Epics.new(home: :xdg)

      expect(described_class.new(epics:, isolation: { "retain_days" => 3 }).isolation.retain_days).to eq(3)
      expect { described_class.new(epics:, isolation: { "retian_days" => 3 }) }
        .to raise_error(Lain::Config::Refusal, /retian_days/)
      expect { described_class.new(epics:, isolation: 3) }
        .to raise_error(Lain::Config::Refusal, /`isolation` must be a table/)
    end

    it "refuses a misspelt key, naming the key and the file" do
      Dir.mktmpdir do |root|
        write_config(root, "isolation retian_days: 7\n")

        expect { described_class.load(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}.*retian_days/)
      end
    end
  end

  describe "the think level" do
    it "is nil when no config declares one" do
      Dir.mktmpdir { |root| expect(described_class.think(root:, paths: Lain::Paths.new)).to be_nil }
    end

    it "reads the level the config names" do
      Dir.mktmpdir do |root|
        write_config(root, "think \"low\"\n")

        expect(described_class.think(root:, paths: Lain::Paths.new)).to eq("low")
      end
    end
  end

  describe "the review model" do
    it "makes configs differing only in review unequal, with different hashes" do
      epics = Lain::Config::Epics.new(home: :xdg)
      plain = described_class.new(epics:)
      other = described_class.new(epics:, review: Lain::Config::Review.new(model: "claude-sonnet-5-5"))

      expect([plain == other, plain.hash == other.hash]).to eq([false, false])
    end

    it "is the author's when no config declares one" do
      Dir.mktmpdir { |root| expect(described_class.review(root:, paths: Lain::Paths.new).choose(author: "glm-5.3").model).to eq("glm-5.3") }
    end

    it "reads the model the config names" do
      Dir.mktmpdir do |root|
        write_config(root, "review model: \"claude-sonnet-5-5\"\n")

        review = described_class.load(root:, paths: Lain::Paths.new).review

        expect(review.choose(author: "glm-5.3").model).to eq("claude-sonnet-5-5")
      end
    end
  end

  describe "the approval timeout" do
    it "is 300 seconds when no config declares one" do
      Dir.mktmpdir do |root|
        expect(described_class.approval_timeout(root:, paths: Lain::Paths.new)).to eq(300)
      end
    end

    it "is 300 seconds when the approval table sets no timeout" do
      Dir.mktmpdir do |root|
        write_config(root, "approval do\n  deny_tool \"web_fetch\"\nend\n")

        expect(described_class.approval_timeout(root:, paths: Lain::Paths.new)).to eq(300)
      end
    end

    it "reads the timeout the approval table declares" do
      Dir.mktmpdir do |root|
        write_config(root, "approval timeout: 900\n")

        expect(described_class.approval_timeout(root:, paths: Lain::Paths.new)).to eq(900)
      end
    end

    it "keeps the table's rules beside the timeout" do
      Dir.mktmpdir do |root|
        write_config(root, "approval timeout: 900 do\n  deny_tool \"web_fetch\"\nend\n")

        expect([described_class.approval_timeout(root:, paths: Lain::Paths.new), described_class.load(root:, paths: Lain::Paths.new).approval.deny_tools])
          .to eq([900, ["web_fetch"]])
      end
    end

    it "is carried by the Config that load returns, and by one built directly" do
      Dir.mktmpdir do |root|
        write_config(root, "approval timeout: 900\n")

        expect([described_class.load(root:, paths: Lain::Paths.new).approval_timeout,
                described_class.new(epics: Lain::Config::Epics.new(home: :xdg), approval_timeout: 7).approval_timeout,
                described_class.empty.approval_timeout]).to eq([900, 7, 300])
      end
    end

    it "refuses a timeout of 0, naming it and saying it must be above 0" do
      Dir.mktmpdir do |root|
        write_config(root, "\napproval timeout: 0\n")

        expect { described_class.approval_timeout(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /config\.rb:2.*timeout.*must be above 0/)
      end
    end

    it "refuses a timeout that is not a number" do
      Dir.mktmpdir do |root|
        write_config(root, "approval timeout: \"soon\"\n")

        expect { described_class.approval_timeout(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /timeout.*must be above 0/)
      end
    end

    it "refuses a timeout that is not finite" do
      Dir.mktmpdir do |root|
        write_config(root, "approval timeout: Float::INFINITY\n")

        expect { described_class.approval_timeout(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /timeout.*must be above 0/)
      end
    end

    it "is refused while the file is untrusted" do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, ".lain"))
        File.write(config_path(root), "# #{SecureRandom.hex}\napproval timeout: 900\n")

        expect { described_class.approval_timeout(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end
  end

  describe "the search table" do
    it "is empty when the file or the table is absent" do
      Dir.mktmpdir do |root|
        expect(described_class.search(root:, paths: Lain::Paths.new)).to eq(Lain::SearchRules.empty)
      end
    end

    it "reads the include globs and the limits" do
      Dir.mktmpdir do |root|
        write_config(root, "search include: [\"notes/**/*.md\"], max_entries: 5, max_bytes: 10\n")

        rules = described_class.search(root:, paths: Lain::Paths.new)

        expect([rules.include, rules.limit.entries, rules.limit.bytes]).to eq([["notes/**/*.md"], 5, 10])
      end
    end

    it "refuses a misspelt key, naming it, the file's line and the known keys" do
      Dir.mktmpdir do |root|
        write_config(root, "\nsearch incldue: [\"x\"]\n")

        expect { described_class.search(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /config\.rb:2.*incldue.*include, max_entries, max_bytes/)
      end
    end

    it "refuses an include glob that leaves the project" do
      Dir.mktmpdir do |root|
        write_config(root, "search include: [\"../other/**\"]\n")

        expect { described_class.search(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, %r{\.\./other/\*\*.*stay under the project root})
      end
    end

    it "is refused while the file is untrusted" do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, ".lain"))
        File.write(config_path(root), "search max_entries: 5\n")

        expect { described_class.search(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end
  end

  describe "a file Ruby cannot run" do
    it "refuses a syntax error, naming the file and line" do
      Dir.mktmpdir do |root|
        write_config(root, "epics home: :repo\nshell exclude: [\n")

        expect { described_class.load(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}:\d+/)
      end
    end

    it "refuses every reader alike, since the file is evaluated whole" do
      Dir.mktmpdir do |root|
        write_config(root, "epics home: :nowhere\nshell exclude: %w[curl]\n")

        expect do
          described_class.shell_exclusions(root:, paths: Lain::Paths.new)
        end.to raise_error(Lain::Config::Refusal, /home/)
      end
    end
  end

  describe "trust" do
    # The spec state home is shared by the process, so the bytes are made
    # unique: a mark another example granted must not make these trusted.
    it "never evaluates an untrusted file" do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, ".lain"))
        File.write(config_path(root), "# #{SecureRandom.hex}\nshell exclude: %w[curl]\n")
        allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

        expect do
          described_class.load(root:, paths: Lain::Paths.new)
        end.to raise_error(Lain::Project::Trust::Untrusted, /lain trust/)
        expect(Lain::Config::Builder).not_to have_received(:evaluate)
      end
    end

    it "is refused while a sibling .lain/*.rb is untrusted, since trust covers the set" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[curl]\n")
        File.write(File.join(root, ".lain", "services.rb"), "# #{SecureRandom.hex}\n")

        expect { described_class.shell_exclusions(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end
  end

  describe "evaluation" do
    def unique = "# #{SecureRandom.hex}\n"

    it "evaluates the bytes trust judged, even when the file changes after they were read" do
      Dir.mktmpdir do |root|
        write_config(root, "#{unique}shell exclude: %w[curl]\n")
        allow(Lain::Project::Trust).to receive(:for).and_wrap_original do |original, **kwargs|
          original.call(**kwargs).tap { File.write(config_path(root), "shell exclude: %w[wget]\n") }
        end

        exclusions = described_class.shell_exclusions(root:, paths: Lain::Paths.new)

        expect([exclusions.permits?("curl"), exclusions.permits?("wget")]).to eq([false, true])
      end
    end

    it "evaluates two roots holding the same bytes apart" do
      Dir.mktmpdir do |one|
        Dir.mktmpdir do |two|
          body = "#{unique}tests preset: :rspec\n"
          write_config(one, body)
          write_config(two, body)
          allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

          described_class.test_layout(root: one, paths: Lain::Paths.new)
          described_class.test_layout(root: two, paths: Lain::Paths.new)

          expect(Lain::Config::Builder).to have_received(:evaluate).twice
        end
      end
    end

    it "runs a failing file once, refusing every reader with the same refusal" do
      Dir.mktmpdir do |root|
        write_config(root, "#{unique}nosuch 1\n")
        allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

        refusals = %i[load sensitivity shell_exclusions test_layout].map do |reader|
          described_class.public_send(reader, root:, paths: Lain::Paths.new)
        rescue Lain::Config::Refusal => e
          e.message
        end

        expect(Lain::Config::Builder).to have_received(:evaluate).once
        expect(refusals.uniq).to contain_exactly(a_string_including("nosuch"))
      end
    end

    it "refuses a file already evaluated once its trust mark is gone" do
      Dir.mktmpdir do |root|
        write_config(root, "#{unique}shell exclude: %w[curl]\n")
        described_class.shell_exclusions(root:, paths: Lain::Paths.new)
        trust = Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root:))
        File.delete(Lain::Project::Trust::Record.new.path_for(trust.digest))

        expect { described_class.shell_exclusions(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end

    # A forked child's cwd and environment are not the ones its parent's memo was built in.
    it "evaluates the file afresh once the memo is forgotten" do
      Dir.mktmpdir do |root|
        write_config(root, "#{unique}raise \"flagged\" if ENV[\"LAIN_CONFIG_SPEC_FLAG\"]\n")
        with_env("LAIN_CONFIG_SPEC_FLAG" => "1") do
          expect do
            described_class.load(root:, paths: Lain::Paths.new)
          end.to raise_error(Lain::Config::Refusal, /flagged/)
        end
        expect { described_class.load(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Config::Refusal, /flagged/)

        described_class.forget!

        expect(described_class.load(root:, paths: Lain::Paths.new)).to be_a(described_class)
      end
    end

    # The restricting tables would be dropped in silence if this read as an
    # absent file.
    it "refuses a config.rb that is not a regular file" do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(config_path(root))

        expect { described_class.shell_exclusions(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Project::Trust::Unreadable, /#{Regexp.escape(config_path(root))}/)
      end
    end

    it "evaluates the file once for all four readers in one process" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[curl]\ntests preset: :rspec\n")
        allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

        described_class.load(root:, paths: Lain::Paths.new)
        described_class.sensitivity(root:, paths: Lain::Paths.new)
        described_class.shell_exclusions(root:, paths: Lain::Paths.new)
        described_class.test_layout(root:, paths: Lain::Paths.new)

        expect(Lain::Config::Builder).to have_received(:evaluate).once
      end
    end

    it "evaluates an edited file afresh once its new bytes are trusted" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[curl]\n")
        described_class.shell_exclusions(root:, paths: Lain::Paths.new)
        write_config(root, "shell exclude: %w[wget]\n")

        expect(described_class.shell_exclusions(root:, paths: Lain::Paths.new).permits?("curl")).to be(true)
      end
    end
  end

  describe "an absent table" do
    it "loads and epics_home is still the default" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[curl]\n")

        expect(described_class.load(root:, paths: Lain::Paths.new).epics_home).to eq(:xdg)
      end
    end
  end

  describe "Config.empty" do
    it "is deeply frozen" do
      expect(described_class.empty).to be_deeply_frozen
    end

    # Panel probe: .empty allocated a fresh instance on every call; a real
    # Null Object is one singleton, not a factory.
    it "is the same object every time, not a fresh allocation" do
      expect(described_class.empty).to equal(described_class.empty)
    end
  end

  describe "equality" do
    it "is symmetric for a subclass instance (instance_of?, not is_a?)" do
      sub = Class.new(described_class)
      a = described_class.empty
      b = sub.new(epics: Lain::Config::Epics.new(home: :xdg))

      expect(a == b).to eq(b == a)
    end

    it "agrees with #hash: equal values never land in different Hash buckets" do
      a = described_class.empty
      b = described_class.new(epics: Lain::Config::Epics.new(home: :xdg))

      expect(a).to eq(b)
      expect({ a => 1 }[b]).to eq(1)
    end

    # A member that equality forgot is a config that compares equal while
    # remembering different answers -- exactly the bug the epics member's own
    # `instance_of?` note is guarding against one field over.
    it "distinguishes two configs that remember different answers" do
      epics = Lain::Config::Epics.new(home: :xdg)
      a = described_class.new(epics:, approval: { "deny_tool" => [{ "tool" => "bash" }] })
      b = described_class.new(epics:)

      expect(a).not_to eq(b)
      expect(a.hash).not_to eq(b.hash)
    end

    it "distinguishes two configs with different worktree lifecycles" do
      epics = Lain::Config::Epics.new(home: :xdg)
      isolation = Lain::Config::Isolation.from({ "retain_days" => 3 }, path: "config.rb")
      a = described_class.new(epics:, isolation:)
      b = described_class.new(epics:)

      expect(a).not_to eq(b)
      expect(a.hash).not_to eq(b.hash)
    end
  end

  describe ".sensitivity" do
    # No working-directory default, unlike {.load}: the caller holds a resolved
    # project root, and defaulting one here is the divergence the resolved
    # project exists to remove.
    it "takes its root from the caller rather than the working directory" do
      expect { described_class.sensitivity }.to raise_error(ArgumentError, /root/)
    end

    it "compiles the project's patterns into rules the classifier can hold" do
      Dir.mktmpdir do |root|
        write_config(root, "sensitivity denied: %w[*.secret], gated: %w[*.private], exempt: %w[.gitconfig]\n")

        rules = described_class.sensitivity(root:, paths: Lain::Paths.new)

        expect([rules.denied.size, rules.gated.size, rules.exempt.size]).to eq([1, 1, 1])
      end
    end

    # Null Object, not nil: an absent table leaves the built-in tables in force,
    # which is the difference between "this project adds nothing" and "this
    # project has no boundary".
    it "answers empty rules when a config file carries no sensitivity table" do
      Dir.mktmpdir do |root|
        write_config(root, "epics home: :repo\n")

        expect(described_class.sensitivity(root:, paths: Lain::Paths.new)).to eq(Lain::Sensitivity::Rules.empty)
      end
    end

    it "answers empty rules for a root with no config file at all" do
      Dir.mktmpdir do |root|
        expect(described_class.sensitivity(root:, paths: Lain::Paths.new)).to eq(Lain::Sensitivity::Rules.empty)
      end
    end

    it "refuses a list where a keyword belongs, naming the file" do
      Dir.mktmpdir do |root|
        write_config(root, "sensitivity denied: \"*.secret\"\n")

        expect { described_class.sensitivity(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}/)
      end
    end

    it "refuses a pattern that could never match, naming the file" do
      Dir.mktmpdir do |root|
        write_config(root, "sensitivity denied: %w[config/secrets/prod.key]\n")

        expect { described_class.sensitivity(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}/)
      end
    end
  end

  describe ".shell_exclusions" do
    it "takes its root from the caller rather than the working directory" do
      expect { described_class.shell_exclusions }.to raise_error(ArgumentError, /root/)
    end

    it "permits every program for a root with no config file at all" do
      Dir.mktmpdir do |root|
        expect(described_class.shell_exclusions(root:, paths: Lain::Paths.new).permits?("curl")).to be(true)
      end
    end

    it "permits every program when the file carries no shell table" do
      Dir.mktmpdir do |root|
        write_config(root, "epics home: :repo\n")

        expect(described_class.shell_exclusions(root:, paths: Lain::Paths.new)).to eq(Lain::Shell::Exclusions.empty)
      end
    end

    it "excludes the programs the table names, by basename" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[curl wget]\n")

        exclusions = described_class.shell_exclusions(root:, paths: Lain::Paths.new)

        expect([exclusions.permits?("/usr/bin/curl"), exclusions.permits?("cat")]).to eq([false, true])
      end
    end

    # The strictest posture the file can express, and legal precisely because
    # this table can only ever restrict.
    it "honours a wildcard entry" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[*]\n")

        expect(described_class.shell_exclusions(root:, paths: Lain::Paths.new).permits?("cat")).to be(false)
      end
    end

    it "refuses a key it does not read, naming the file" do
      Dir.mktmpdir do |root|
        write_config(root, "shell excluded: %w[curl]\n")

        expect { described_class.shell_exclusions(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}/)
      end
    end

    it "refuses a pattern that could never match, naming the file" do
      Dir.mktmpdir do |root|
        write_config(root, "shell exclude: %w[/usr/bin/curl]\n")

        expect { described_class.shell_exclusions(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}/)
      end
    end
  end

  describe ".test_layout" do
    it "takes its root from the caller rather than the working directory" do
      expect { described_class.test_layout }.to raise_error(ArgumentError, /root/)
    end

    it "is TestLayout::None for a root with no config file and no detected framework" do
      Dir.mktmpdir do |root|
        expect(described_class.test_layout(root:, paths: Lain::Paths.new)).to be(Lain::TestLayout::None)
      end
    end

    it "falls back to a detected framework's preset when the file carries no tests table" do
      Dir.mktmpdir do |root|
        write_config(root, "epics home: :repo\n")

        expect(described_class.test_layout(root:, framework: "rspec",
                                           paths: Lain::Paths.new).preset.name).to eq("rspec")
      end
    end

    it "reads the table's preset and source roots" do
      Dir.mktmpdir do |root|
        write_config(root, "tests preset: :rspec, source_roots: %w[app]\n")

        expect(described_class.test_layout(root:, paths: Lain::Paths.new).mapping.test_path("app/models/order.rb",
                                                                                            level: "unit"))
          .to eq("spec/unit/models/order_spec.rb")
      end
    end

    it "reads an untrusted copy of a trusted project's bytes when that project vouches" do
      Dir.mktmpdir do |dir|
        body = "tests preset: :rspec, source_roots: %w[app]\n"
        original = File.join(dir, "original")
        copy = File.join(dir, "copy")
        write_config(original, body)
        FileUtils.mkdir_p(File.join(copy, ".lain"))
        File.write(config_path(copy), body)
        voucher = Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root: original))

        expect { described_class.test_layout(root: copy, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
        expect(described_class.test_layout(root: copy, vouched_by: voucher,
                                           paths: Lain::Paths.new).preset.name).to eq("rspec")

        File.write(config_path(copy), "#{body}# edited\n")
        expect { described_class.test_layout(root: copy, vouched_by: voucher, paths: Lain::Paths.new) }
          .to raise_error(Lain::Project::Trust::Untrusted)
      end
    end

    it "reads the tests table's timeout" do
      Dir.mktmpdir do |root|
        write_config(root, "tests preset: :cargo, timeout: 1800\n")

        expect(described_class.test_layout(root:, paths: Lain::Paths.new).timeout).to eq(1800)
      end
    end

    it "refuses a tests timeout of 0, naming the table and the key" do
      Dir.mktmpdir do |root|
        write_config(root, "tests preset: :cargo, timeout: 0\n")

        expect { described_class.test_layout(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /tests.*timeout/m)
      end
    end

    it "refuses a misspelt key, naming the key and the file" do
      Dir.mktmpdir do |root|
        write_config(root, "tests prest: :rspec\n")

        expect { described_class.test_layout(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(config_path(root))}.*prest/)
      end
    end
  end

  describe ".middleware" do
    let(:stamp) { "class Stamp < Lain::Middleware::Base; end\n" }

    it "takes its root from the caller rather than the working directory" do
      expect { described_class.middleware }.to raise_error(ArgumentError, /root/)
    end

    it "reads a trusted project's registrations" do
      Dir.mktmpdir do |root|
        write_config(root, "#{stamp}middleware do\n  tool Stamp\n  model { |env, &down| down.call(env) }\nend\n")

        middleware = described_class.middleware(root:, paths: Lain::Paths.new)

        expect([middleware.members(:tool).size, middleware.members(:model).map(&:class)])
          .to eq([1, [Lain::Middleware::Inline]])
      end
    end

    it "names the file and line of an unknown area" do
      Dir.mktmpdir do |root|
        write_config(root, "#{stamp}middleware { modle Stamp }\n")

        expect { described_class.middleware(root:, paths: Lain::Paths.new) }
          .to raise_error(Lain::Config::Refusal, %r{\.lain/config\.rb:2: .*model, tool, turn, repl, http})
      end
    end

    it "answers the empty value for a root with no config file" do
      Dir.mktmpdir do |root|
        expect(described_class.middleware(root:, paths: Lain::Paths.new).members(:tool)).to be_empty
      end
    end

    it "refuses an untrusted file before reading any middleware" do
      Dir.mktmpdir do |root|
        FileUtils.mkdir_p(File.join(root, ".lain"))
        File.write(config_path(root), "# #{SecureRandom.hex}\nmiddleware { }\n")

        expect { described_class.middleware(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end

    it "evaluates one file once for middleware and the shell table" do
      Dir.mktmpdir do |root|
        write_config(root, "#{stamp}middleware { tool Stamp }\nshell exclude: %w[curl]\n")
        allow(Lain::Config::Builder).to receive(:evaluate).and_call_original

        described_class.middleware(root:, paths: Lain::Paths.new)
        described_class.shell_exclusions(root:, paths: Lain::Paths.new)

        expect(Lain::Config::Builder).to have_received(:evaluate).once
      end
    end
  end

  describe ".github" do
    around do |example|
      Dir.mktmpdir("lain-github-config") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project").tap { |dir| FileUtils.mkdir_p(dir) } }

    def write_user(body)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant!
    end

    it "lets env beat the project, and the project beat the user" do
      write_user("github account: \"joel-fuze\"\n")
      write_config(root, "github account: \"liaden\"\n", paths:)

      expect(described_class.github(root:, paths:, env: {}).account).to eq("liaden")
      expect(described_class.github(root:, paths:, env: { "LAIN_GH_ACCOUNT" => "other" }).account).to eq("other")
    end

    it "reads only the user file and env with no root" do
      write_user("github account: \"joel-fuze\"\n")

      write_config(root, "github account: \"project\"\n", paths:)

      Dir.chdir(root) { expect(described_class.github(root: nil, paths:, env: {}).account).to eq("joel-fuze") }
    end

    it "has no account when nothing sets one" do
      expect(described_class.github(root:, paths:, env: {}).account).to be_nil
    end
  end

  describe ".middleware with the user's config.rb" do
    around do |example|
      Dir.mktmpdir("lain-user-config") do |tmp|
        @tmp = tmp
        example.run
      end
    end

    # Its own config and state home, so no other example's file or mark is seen.
    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project").tap { |dir| FileUtils.mkdir_p(dir) } }

    def middleware_class(name) = "class #{name} < Lain::Middleware::Base; end\n"

    def write_user(body, trusted: true)
      FileUtils.mkdir_p(File.dirname(paths.user_config))
      File.write(paths.user_config, body)
      Lain::Project::Trust.for_user(paths:).grant! if trusted
    end

    def names(members) = members.map { |member| member.class.name.split("::").last }

    it "puts the user's registrations before the project's" do
      write_user("#{middleware_class("A")}middleware { tool A }\n")
      write_config(root, "#{middleware_class("B")}middleware { tool B }\n", paths:)

      expect(names(described_class.middleware(root:, paths:).members(:tool))).to eq(%w[A B])
    end

    it "reads the user file alone when the root has no .lain/" do
      write_user("#{middleware_class("A")}middleware { model A }\n")

      expect(names(described_class.middleware(root:, paths:).members(:model))).to eq(%w[A])
    end

    it "finds the user mark and the project mark in the injected state home" do
      write_user("# #{SecureRandom.hex}\n#{middleware_class("A")}middleware { turn A }\n")
      write_config(root, "# #{SecureRandom.hex}\n#{middleware_class("B")}middleware { turn B }\n", paths:)

      expect(names(described_class.middleware(root:, paths:).members(:turn))).to eq(%w[A B])
    end

    it "refuses an untrusted user file, naming it, its reach, and the remedy" do
      write_user("middleware { }\n", trusted: false)

      expect { described_class.middleware(root:, paths:) }.to raise_error(Lain::Project::Trust::Untrusted) { |error|
        expect(error.message).to include(paths.user_config).and include("every project")
          .and include("lain trust --user")
      }
    end

    it "is not trusted by a project mark over the same bytes" do
      body = "middleware { }\n"
      write_config(root, body, paths:)
      write_user(body, trusted: false)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Project::Trust::Untrusted, /#{Regexp.escape(paths.user_config)}/)
    end

    it "loses its trust when one byte changes" do
      write_user("middleware { }\n")
      File.write(paths.user_config, "middleware { }\t")

      expect { described_class.middleware(root:, paths:) }.to raise_error(Lain::Project::Trust::Untrusted)
    end

    it "evaluates the bytes trust judged, even when the file changes after they were read" do
      write_user("#{middleware_class("A")}middleware { model A }\n")
      allow(Lain::Project::Trust).to receive(:for_user).and_wrap_original do |original, **kwargs|
        original.call(**kwargs).tap do
          File.write(paths.user_config, "#{middleware_class("B")}middleware { model B }\n")
        end
      end

      expect(names(described_class.middleware(root:, paths:).members(:model))).to eq(%w[A])
    end

    it "refuses a project table in the user file at its line" do
      write_user("shell exclude: [\"rm\"]\n")

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Config::Refusal,
                        %r{#{Regexp.escape(paths.user_config)}:1: .*shell belongs in a project's \.lain/config\.rb})
    end

    it "refuses a user config.rb that is not a regular file" do
      FileUtils.mkdir_p(paths.user_config)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Project::Trust::Unreadable, /#{Regexp.escape(paths.user_config)}/)
    end

    it "reads the approval cycle key the user declared" do
      write_user("keys approval_cycle: \"s-tab\"\n")

      expect(described_class.keys(paths:).approval_cycle).to eq("s-tab")
    end

    it "is Shift+Tab when the user has no config.rb" do
      expect(described_class.keys(paths:).approval_cycle).to eq("S-Tab")
    end

    it "refuses an unknown key name at the user's file and line" do
      write_user("\nkeys approval_cycle: \"Hyper-Q\"\n")

      expect { described_class.keys(paths:) }
        .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(paths.user_config)}:2: .*Hyper-Q/)
    end

    it "reads the theme the user declared, every other token at its default" do
      write_user("theme response: %w[green], tool_header: %w[magenta bold]\n")

      expect(described_class.theme(paths:).tokens)
        .to eq(Lain::Frontend::Theme::DEFAULT_TOKENS.merge(response: %i[green], tool_header: %i[magenta bold]))
    end

    it "is the default theme when the user has no config.rb" do
      expect(described_class.theme(paths:).tokens).to eq(Lain::Frontend::Theme::DEFAULT_TOKENS)
    end

    it "refuses a misspelt token at the user's file and line" do
      write_user("\ntheme respnse: %w[green]\n")

      expect { described_class.theme(paths:) }
        .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(paths.user_config)}:2: .*respnse/)
    end

    it "reads the attention delay the user declared" do
      write_user("attention delay: 5\n")

      expect(described_class.attention(paths:).delay).to eq(5)
    end

    it "is a 30 second attention delay when the user has no config.rb" do
      expect(described_class.attention(paths:).delay).to eq(30)
    end

    it "refuses a bad attention delay at the user's file and line" do
      write_user("\nattention delay: -1\n")

      expect { described_class.attention(paths:) }
        .to raise_error(Lain::Config::Refusal, /#{Regexp.escape(paths.user_config)}:2: .*delay.*-1/)
    end

    it "reads improve auto: false from the user's file" do
      write_user("improve auto: false\n")

      expect(described_class.improve_auto?(paths:)).to be(false)
    end

    it "has the launch-time improve pass on when the user has no config.rb" do
      expect(described_class.improve_auto?(paths:)).to be(true)
    end

    it "reads host_ask from the user's file" do
      write_user("boundary host_ask: true\n")

      expect(described_class.host_ask?(paths:)).to be(true)
    end

    it "has host_ask off when the user has no config.rb" do
      expect(described_class.host_ask?(paths:)).to be(false)
    end

    it "refuses boundary in a project's config.rb, naming the user's file" do
      write_config(root, "boundary host_ask: true\n", paths:)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Config::Refusal, /boundary belongs in the user's config\.rb/)
    end

    it "refuses attention in a project's config.rb" do
      write_config(root, "attention delay: 5\n", paths:)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Config::Refusal, /attention belongs in the user's config\.rb/)
    end

    it "refuses theme in a project's config.rb" do
      write_config(root, "theme response: %w[green]\n", paths:)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Config::Refusal, /theme belongs in the user's config\.rb/)
    end

    it "refuses keys in a project's config.rb" do
      write_config(root, "keys approval_cycle: \"C-x\"\n", paths:)

      expect { described_class.middleware(root:, paths:) }
        .to raise_error(Lain::Config::Refusal, /keys belongs in the user's config\.rb/)
    end

    it "is never read by the project's own readers" do
      with_env("XDG_CONFIG_HOME" => File.join(@tmp, "config")) do
        write_user("# #{SecureRandom.hex}\nmiddleware { }\n", trusted: false)
        write_config(root, "shell exclude: %w[curl]\nisolation retain_days: 3\n")

        expect([described_class.shell_exclusions(root:, paths: Lain::Paths.new).permits?("curl"),
                described_class.load(root:, paths: Lain::Paths.new).isolation.retain_days])
          .to eq([false, 3])
        expect { described_class.middleware(root:, paths: Lain::Paths.new) }.to raise_error(Lain::Project::Trust::Untrusted)
      end
    end
  end

  describe "a linked worktree" do
    def linked(base)
      main = File.join(base, "main")
      admin = File.join(main, ".git", "worktrees", "wt")
      lease = File.join(base, "lease")
      [admin, lease].each { |d| FileUtils.mkdir_p(d) }
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(lease, ".git"), "gitdir: #{admin}\n")
      [main, lease]
    end

    it "reads the main worktree's tables when the lease has no config" do
      Dir.mktmpdir do |base|
        main, lease = linked(base)
        write_config(main, "isolation retain_days: 3\n")
        FileUtils.mkdir_p(File.join(lease, ".lain"))

        expect(described_class.load(root: lease, paths: Lain::Paths.new).isolation.retain_days).to eq(3)
      end
    end

    it "reads its own config in preference to the main worktree's" do
      Dir.mktmpdir do |base|
        main, lease = linked(base)
        write_config(main, "isolation retain_days: 3\n")
        write_config(lease, "isolation retain_days: 5\n")

        expect(described_class.load(root: lease, paths: Lain::Paths.new).isolation.retain_days).to eq(5)
      end
    end
  end

  describe "the injected Paths" do
    around do |example|
      Dir.mktmpdir("lain-injected-paths") do |tmp|
        @tmp = tmp
        @elsewhere = File.join(tmp, "elsewhere").tap { |dir| FileUtils.mkdir_p(dir) }
        with_env("HOME" => @elsewhere, "XDG_CONFIG_HOME" => File.join(@elsewhere, "config"),
                 "XDG_STATE_HOME" => File.join(@elsewhere, "state")) { example.run }
      end
    end

    let(:paths) do
      Lain::Paths.new(env: { "HOME" => @tmp, "XDG_CONFIG_HOME" => File.join(@tmp, "config"),
                             "XDG_STATE_HOME" => File.join(@tmp, "state") })
    end
    let(:root) { File.join(@tmp, "project").tap { |dir| FileUtils.mkdir_p(dir) } }
    let(:body) do
      <<~RUBY
        sensitivity denied: %w[*.secret]
        shell exclude: %w[curl]
        approval timeout: 900
        think "low"
        review model: "claude-sonnet-5-5"
        budget iterations: { default: 7 }
        search include: ["notes/**/*.md"]
        tests preset: :rspec
        github account: "injected"
      RUBY
    end

    before { write_config(root, body, paths:) }

    {
      sensitivity: [->(config, root, paths) { config.sensitivity(root:, paths:).denied.size }, 1],
      shell_exclusions: [->(config, root, paths) { config.shell_exclusions(root:, paths:).patterns }, ["curl"]],
      approval_timeout: [->(config, root, paths) { config.approval_timeout(root:, paths:) }, 900],
      think: [->(config, root, paths) { config.think(root:, paths:) }, "low"],
      review: [lambda { |config, root, paths|
        config.review(root:, paths:).choose(author: "x").model
      }, "claude-sonnet-5-5"],
      budget: [->(config, root, paths) { config.budget(root:, paths:).iterations }, 7],
      search: [->(config, root, paths) { config.search(root:, paths:).include }, ["notes/**/*.md"]],
      test_layout: [->(config, root, paths) { config.test_layout(root:, paths:).preset.name }, "rspec"],
      load: [->(config, root, paths) { config.load(root:, paths:).approval_timeout }, 900],
      github: [->(config, root, paths) { config.github(root:, paths:, env: {}).account }, "injected"]
    }.each do |reader, (read, value)|
      it "reads #{reader} from a trusted project config under the injected Paths, not the environment's" do
        expect(read.call(described_class, root, paths)).to eq(value)
      end
    end
  end

  describe "the readers' signatures" do
    it "require paths: on every public reader, so none builds a default from the environment" do
      readers = described_class.singleton_class.public_instance_methods(false) - %i[empty forget!]
      unrequired = readers.reject { |reader| described_class.method(reader).parameters.include?(%i[keyreq paths]) }

      expect([readers.size > 10, unrequired]).to eq([true, []])
    end
  end
end
