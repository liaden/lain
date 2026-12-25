# frozen_string_literal: true

require "prism"
require "tmpdir"

# Shell::Out spawns with the whole parent environment unless the caller passes
# `environment:`, so a spawn that names none inherits the provider key. The scan
# cannot prove an env is scrubbed; it makes a spawn without one a named decision.
# Open3, Process, Kernel, IO.popen, PTY, bare system/spawn/exec and backticks are
# held to the same rule: a call is clean when its first argument names an
# environment. A method reference to one is never clean, because there is no call
# site to read an environment from. An aliased receiver and `send` are out of reach
# of a syntax scan and stay unreported.
module SpawnEnvScan
  RECEIVER = /\A(@?(shell_out(_factory)?|shell|git)|Shell::Out)\z/

  # file#method => [how many spawns, reason]. A site that forwards an options splat is unknown to
  # the scan, so it is listed by name; only the scrub-* entries get an environment through that
  # splat, the lain-tmux ones pass none. The count makes a second unscrubbed spawn in a listed
  # method a failure rather than a silent pass.
  ALLOWLIST = {
    "lain/bench/hot_paths.rb#history_repo" => [4, "lambda-scrubs-via-system"],
    "lain/cli/daemon_command.rb#uptime" => [1, "read-only-ps"],
    "lain/cli/herdr_link.rb#herdr" => [1, "human-step"],
    "lain/llama_rdna/runner.rb#capture" => [1, "human-step"],
    "lain/cli/tmux_surface.rb#run" => [1, "lain-tmux-no-env"],
    "lain/cli/up.rb#run" => [1, "lain-tmux-no-env"],
    "lain/forge/gh/runner.rb#token_reader" => [1, "human-step"],
    "lain/isolation/checkout.rb#spawned" => [1, "scrub-splat"],
    "lain/review/source/local_branch.rb#at_head?" => [1, "scrub-from-WalkedCheckout"],
    "lain/review/source/local_branch.rb#clean?" => [1, "scrub-from-WalkedCheckout"],
    "lain/sensitivity/secrets/identity.rb#asked" => [1, "not-a-spawn-config-lookup"],
    "lain/sensitivity/history_literals.rb#initialize" => [1, "scrub-from-Checkout#spawned"],
    "lain/isolation/db_index.rb#run" => [1, "human-config"],
    "lain/cli/queue/picker.rb#run" => [1, "human-program-fzf"],
    "lain/chores/runner.rb#initialize" => [1, "chat-child-needs-provider-key"],
    "lain/shell/pipeline.rb#run" => [1, "env-set-per-stage-by-launcher"],
    "lain/liveness.rb#(class body)" => [1, "read-only-ps-pinned-locale"],
    "lain/cli/gc_schedule.rb#(class body)" => [1, "gc-evaluates-project-config"],
    "lain/isolation/merge_coordinator/spawner.rb#(class body)" => [1, "drain-evaluates-project-config"]
  }.freeze

  SPAWNERS = %i[spawn exec system].freeze
  OPEN3 = /\A(capture|popen|pipeline)/
  REFERENCED = /\A(spawn|exec|system|popen|capture|pipeline)/
  ENVIRONMENT_WORDS = %w[env environment environ scrub scrubbed unset].freeze
  PASS_THROUGH = %i[merge merge! to_h dup compact freeze].freeze

  class Visitor < Prism::Visitor
    attr_reader :sites

    def initialize(file)
      super()
      @file = file
      @sites = []
      @methods = []
      @bare = []
      @defined = []
    end

    def visit_def_node(node)
      @defined << node.name
      @methods.push(node.name)
      super
    ensure
      @methods.pop
    end

    def visit_call_node(node)
      @sites << site if reportable?(node)
      super
    end

    def visit_x_string_node(node)
      @sites << site
      super
    end

    def visit_interpolated_x_string_node(node)
      @sites << site
      super
    end

    def finish
      @sites + @bare.reject { |entry| @defined.include?(entry.first) }.map(&:last)
    end

    private

    def site = "#{@file}##{@methods.last || "(class body)"}"

    def reportable?(node)
      return true if reference?(node)
      return !environment_keyword?(node) if shell_receiver?(node)

      if bare?(node)
        @bare << [node.name, site] unless scrubbed?(node)
        return false
      end
      spawn_call?(node) && !scrubbed?(node)
    end

    def receiver(node) = node.receiver&.slice.to_s.delete_prefix("::")

    def shell_receiver?(node) = %i[new call].include?(node.name) && RECEIVER.match?(receiver(node))

    def environment_keyword?(node) = keywords(node).any? { |opt| keyword?(opt, "environment") }

    def keyword?(opt, name)
      opt.respond_to?(:key) && opt.key.is_a?(Prism::SymbolNode) && opt.key.unescaped == name
    end

    def keywords(node) = (node.arguments&.arguments || []).grep(Prism::KeywordHashNode).flat_map(&:elements)

    def reference?(node)
      return false unless %i[method public_method].include?(node.name)

      target = node.arguments&.arguments&.first
      target.is_a?(Prism::SymbolNode) && REFERENCED.match?(target.unescaped) && referencing_receiver?(node)
    end

    def referencing_receiver?(node)
      %w[Process Kernel Open3 IO PTY].include?(receiver(node)) || [nil, "self"].include?(node.receiver&.slice)
    end

    def bare?(node)
      (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)) && SPAWNERS.include?(node.name) && node.arguments
    end

    def spawn_call?(node)
      case receiver(node)
      when "Open3" then OPEN3.match?(node.name)
      when "Process", "Kernel" then SPAWNERS.include?(node.name) || node.name == :`
      when "IO" then node.name == :popen
      when "PTY" then %i[spawn getpty].include?(node.name)
      else false
      end
    end

    def scrubbed?(node) = unsetenv_others?(node) || environment_argument?(node)

    def unsetenv_others?(node)
      keywords(node).any? { |opt| keyword?(opt, "unsetenv_others") && opt.value.is_a?(Prism::TrueNode) }
    end

    def environment_argument?(node)
      first = (node.arguments&.arguments || []).first
      first = first.elements.first if node.name == :popen && first.is_a?(Prism::ArrayNode)
      environment?(first)
    end

    def environment?(node)
      case node
      when Prism::HashNode then node.elements.any? { |el| unsets?(el) }
      when Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::ConstantReadNode,
           Prism::ConstantPathNode then named_environment?(node.respond_to?(:name) ? node.name : node.slice)
      when Prism::CallNode then call_environment?(node)
      else false
      end
    end

    def unsets?(element)
      element.is_a?(Prism::AssocSplatNode) || (element.is_a?(Prism::AssocNode) && element.value.is_a?(Prism::NilNode))
    end

    def call_environment?(node)
      return true if named_environment?(node.name)
      return environment?(node.receiver) if node.receiver && PASS_THROUGH.include?(node.name)

      node.receiver.nil? && (node.arguments&.arguments || []).any? { |arg| environment?(arg) }
    end

    def named_environment?(name)
      name = name.to_s.split("::").last.delete_prefix("@")
      return false if name == "ENV"

      ENVIRONMENT_WORDS.include?(name.downcase.split("_").last) || name == "SPAWN"
    end
  end

  module_function

  def sites(root)
    Dir.glob(File.join(root, "**/*.rb")).flat_map do |path|
      visitor = Visitor.new(path.delete_prefix("#{root}/"))
      Prism.parse_file(path).value.accept(visitor)
      visitor.finish
    end
  end
end

RSpec.describe "Shell::Out spawn sites" do
  let(:lib_tally) { SpawnEnvScan.sites(Lain::LOADER.dirs.first.to_s).tally }
  let(:allowed) { SpawnEnvScan::ALLOWLIST.transform_values(&:first) }

  def scan(source)
    in_tmpdir do |dir|
      File.write(File.join(dir, "a.rb"), "class A\n  def q\n#{source}\n  end\nend\n")
      SpawnEnvScan.sites(dir)
    end
  end

  it "passes an environment at every spawn in lib, or counts the site in the allowlist" do
    over = lib_tally.select { |site, count| count > allowed.fetch(site, 0) }

    expect(over).to be_empty
  end

  it "keeps the allowlist free of sites that now pass an environment" do
    stale = allowed.select { |site, count| lib_tally.fetch(site, 0) < count }

    expect(stale).to be_empty
  end

  it "reports a planted spawn with no environment" do
    in_tmpdir do |dir|
      File.write(File.join(dir, "planted.rb"), <<~RUBY)
        class Planted
          def run = Shell::Out.new("git", "log").run_command
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to eq(["planted.rb#run"])
    end
  end

  it "reports a second spawn in a method that already has one" do
    expect(scan("Process.spawn(*a)\nsystem('b')")).to eq(%w[a.rb#q a.rb#q])
  end

  it "reports an env-less spawn through each widened receiver" do
    in_tmpdir do |dir|
      File.write(File.join(dir, "widened.rb"), <<~RUBY)
        class Widened
          def a = @shell.call("git", "log")
          def b = git.new("git", "log")
          def c = @shell_out.new("git", "log")
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to eq(%w[widened.rb#a widened.rb#b widened.rb#c])
    end
  end

  it "does not report a widened receiver that passes an environment" do
    in_tmpdir do |dir|
      File.write(File.join(dir, "clean.rb"), <<~RUBY)
        class Clean
          def run(git) = git.new("git", environment: {})
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to be_empty
    end
  end

  it "does not report a spawn that passes an environment" do
    in_tmpdir do |dir|
      File.write(File.join(dir, "clean.rb"), <<~RUBY)
        class Clean
          def run = Shell::Out.new("git", "log", environment: {}).run_command
        end
      RUBY

      expect(SpawnEnvScan.sites(dir)).to be_empty
    end
  end

  where(:source) do
    [
      ["Open3.capture2e(*argv)"],
      ['Process.spawn(*argv, chdir: "/")'],
      ['system("true")'],
      ['IO.popen(["true"])'],
      ["IO.popen(*argv)"],
      ["IO.popen(argv)"],
      ["`true`"],
      ["`true \#{x}`"],
      ["%x(true)"],
      ['Kernel.spawn("x")'],
      ['Kernel.system("x")'],
      ['Kernel.exec("x")'],
      ['Kernel.`("x")'],
      ["::Process.spawn(*argv)"],
      ["::Open3.capture2e(*argv)"],
      ["::IO.popen(argv)"],
      ['spawn("x")'],
      ['exec("x")'],
      ['self.system("x")'],
      ['PTY.spawn("x")'],
      ["Process&.spawn(*argv)"],
      ["Open3.popen3(*x)"],
      ["Open3.pipeline_start(x)"],
      ["Open3.capture2e(*argv_from_env)"],
      ["Open3.capture2e(*envelope)"],
      ["Process.spawn(*respawn_argv)"],
      ["Process.spawn(env_command)"],
      ["Process.spawn(@env_cmd)"],
      ["Process.spawn(environment_script)"],
      ['Process.spawn("env", "x")'],
      ['Process.spawn("/usr/bin/env ruby")'],
      ['system("env X=1 x")'],
      ["Process.spawn(\"\#{x}\")"],
      ["Process.spawn(ENV.fetch('EDITOR'), f)"],
      ["Process.spawn(@opener)"],
      ['Process.spawn({ "A" => "1" }, "x")'],
      ['Process.spawn({}, "x")'],
      ["Process.spawn(ENV.to_h, 'x')"],
      ["Process.spawn(*[env, *argv])"],
      ["Open3.method(:capture2e)"],
      ["Process.method(:spawn)"],
      ["Process.public_method(:spawn)"],
      ["Open3.public_method(:capture2e)"],
      ["Kernel.method(:system)"],
      ["method(:system)"],
      ["method(:spawn)"],
      ["IO.method(:popen)"]
    ]
  end
  with_them do
    it "reports that source" do
      expect(scan(source)).to eq(["a.rb#q"])
    end
  end

  [
    'Process.spawn({ "A" => nil }, *argv)', "Process.spawn(scrubbed, *argv)", "Process.spawn(child_environment, *argv)",
    "Process.spawn(SCRUB, *a)", "Process.spawn(GitEnv::SCRUB, *a)", "Process.spawn(GitEnv::SPAWN, *a)",
    "Process.spawn(Exec::SecretNames.unset, *a)", "Open3.capture2(env.merge(Exec::SecretNames.unset(env)), *a)",
    'Open3.capture2(env.merge("A" => nil), *a)', "Process.spawn(launch.env, *a)", "Process.spawn(asking(env), *a)",
    "Process.spawn(*a, unsetenv_others: true)", 'IO.popen([{ "A" => nil }, "x"])', 'IO.popen([env, "x"])',
    "system(GitEnv::SPAWN, 'git')", "x.system('a')", "text = system_name", "Process.method(:clock_gettime)",
    "Process.method(:kill)", "Kernel.method(:sleep)", "Process.public_method(:kill)", "Process.method(:detach)",
    "spawn(environment, 'x')", "Process.spawn({ **scrub }, 'x')"
  ].each do |source|
    it "does not report #{source}" do
      expect(scan(source)).to be_empty
    end
  end

  it "does not report a bare spawn the file defines itself" do
    expect(scan("spawn('x')\n  end\n  def spawn(*) = nil\n  def r\n    nil")).to be_empty
  end
end
