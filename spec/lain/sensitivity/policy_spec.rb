# frozen_string_literal: true

require "tmpdir"

module SensitivityPolicySpecSupport
  # The table this spec drives from, written out rather than read off the
  # subject: an assertion that iterates `described_class::PATH_FIELDS` passes
  # whatever that table says, including an empty one.
  #
  # `ast_search` and `file_symbols` are here because the panel drove them
  # against a real `.env` and got the secret's own bytes back --
  # `ast_search path=.env pattern="$A = $B"` returns the captured VALUES, which
  # is byte-for-byte what `read_file` returns and what this boundary exists to
  # gate. An earlier edition of this file allowlisted them as deliberately
  # outside; that made a green suite state known bypasses as intended.
  # There is no allowlist now, which is the point: EVERY shipped tool that takes
  # a path is in this table.
  DECLARED = { "read_file" => "path", "glob" => "path", "grep" => "path", "list_files" => "path",
               "edit_file" => "path", "write_file" => "path",
               "ast_search" => "path", "file_symbols" => "path", "git_show" => "path",
               "bash" => "cwd" }.freeze

  # The field spellings a path can arrive under, asked of the tool's own
  # {Lain::Tool::Input} declaration rather than of the table under test.
  PATH_ISH = %w[path cwd].freeze

  def self.path_fields(name)
    model = ToolRegistry.build(name).input_model
    model ? model.fields.keys & PATH_ISH : []
  end

  def self.takes_a_path = ToolRegistry.names.reject { |name| path_fields(name).empty? }

  # A classifier that keeps every path it was asked about.
  class Counting
    attr_reader :asked

    def initialize(inner)
      @inner = inner
      @asked = []
    end

    def classify(path, **)
      @asked << path
      @inner.classify(path, **)
    end
  end
end

RSpec.describe Lain::Sensitivity::Policy do
  subject(:policy) { described_class.new(sensitivity:) }

  def confined_to(policy, *dirs) = policy.confined(policy.bounds | Lain::Sensitivity::Bounds.of(writes: dirs))

  let(:home) { "/home/tester" }
  let(:cwd) { "/home/tester/project" }
  let(:rules) { Lain::Sensitivity::Rules.empty }
  let(:sensitivity) { Lain::Sensitivity.new(home:, cwd:, rules:) }

  let(:declared) { SensitivityPolicySpecSupport::DECLARED }

  def call(name, input) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)

  describe "the read tools" do
    it "are every path-taking tool but the three that write or run" do
      expect(described_class::PATH_FIELDS.keys - described_class::READ_TOOLS).to eq(%w[edit_file write_file bash])
      expect(described_class::READ_TOOLS - described_class::PATH_FIELDS.keys).to be_empty
    end
  end

  describe "the tool-to-field table" do
    it "maps every path-taking tool to the field that names its path" do
      expect(described_class::PATH_FIELDS).to eq(declared)
    end

    # Drift guard, and the reason the table is data rather than a case: each
    # field must really be declared on that tool's own Tool::Input, so a
    # renamed field fails HERE rather than by silently gating nothing.
    it "names a field every one of those tools really declares" do
      declared.each do |name, field|
        fields = ToolRegistry.build(name).input_model.fields.keys
        expect(fields).to include(field), "#{name} declares no #{field} field"
      end
    end

    # A newly shipped tool that takes a path must fail by NAME here rather than
    # arriving ungated in silence -- {ToolRegistry}'s own pattern, one property
    # over. There is deliberately no allowlist to land in: the table and the
    # shipped set must be the SAME set, so the only way to satisfy this example
    # is to decide what the new tool's path means to the boundary.
    it "covers every shipped tool that takes a path, with nothing allowlisted out" do
      expect(SensitivityPolicySpecSupport.takes_a_path).to match_array(declared.keys)
    end
  end

  describe "#gates?" do
    it "gates a read_file naming .env" do
      expect(policy.gates?(call("read_file", { "path" => ".env" }), cwd:)).to be(true)
    end

    it "leaves an ordinary path alone" do
      expect(policy.gates?(call("read_file", { "path" => "README.md" }), cwd:)).to be(false)
    end

    # Every entry in the table, driven through its OWN field. `.env` is a
    # basename glob, so it gates wherever it sits and the same fixture serves
    # both axes.
    it "gates every tool in the table through the field that tool declares" do
      declared.each do |name, field|
        expect(policy.gates?(call(name, { field => ".env" }), cwd:)).to be(true), "#{name}.#{field} was not gated"
      end
    end

    it "leaves every tool in the table alone for an ordinary value in the same field" do
      declared.each do |name, field|
        expect(policy.gates?(call(name, { field => "README.md" }), cwd:)).to be(false), "#{name}.#{field} was gated"
      end
    end

    # The table is per TOOL, not "any field spelled path". A command tool's
    # `path` and a file tool's `cwd` are fields neither declares, so reading
    # them would be reading input the tool will never act on.
    it "reads only the field the table names for that tool" do
      expect(policy.gates?(call("bash", { "path" => ".env" }), cwd:)).to be(false)
      expect(policy.gates?(call("read_file", { "cwd" => ".env" }), cwd:)).to be(false)
    end

    it "declines a tool the table does not name at all" do
      expect(policy.gates?(call("todo_write", { "path" => ".env" }), cwd:)).to be(false)
    end

    # `glob`'s path and `bash`'s cwd are both optional, so absence is the
    # common case rather than an error.
    it "declines when the field is absent" do
      expect(policy.gates?(call("glob", { "pattern" => "**/*.rb" }), cwd:)).to be(false)
    end

    it "declines a field whose value is not a path at all" do
      expect(policy.gates?(call("read_file", { "path" => 42 }), cwd:)).to be(false)
      expect(policy.gates?(call("read_file", { "path" => nil }), cwd:)).to be(false)
    end

    # The fail-OPEN this class had, and the reason it was not a theoretical one:
    # {Tool::Input} COERCES rather than refuses, so a value the policy declined
    # to judge and the value the tool then acts on are different objects. A
    # Pathname is the case where that coercion lands on a REAL path -- the gate
    # saw a non-String and declined, ReadFile read the file, and the bytes came
    # back with no approval asked.
    #
    # {Sensitivity#classify} takes a String OR a Pathname, so the classifier was
    # never the limit; this class narrowed it. Same argument as the Symbol/String
    # key spellings above: whichever spelling is not read fails open.
    it "gates a Pathname exactly as it gates the same path spelled as a String" do
      expect(policy.gates?(call("read_file", { "path" => Pathname.new(".env") }), cwd:)).to be(true)
      expect(policy.gates?(call("read_file", { "path" => Pathname.new("README.md") }), cwd:)).to be(false)
    end

    # The benign half of the same miss, kept so the asymmetry is stated rather
    # than left to luck: an Array coerces to its own `inspect`, which names no
    # file, so declining it leaks nothing. Pathname was the one that bit because
    # `to_path` is the one coercion that yields a path somebody can open.
    it "still declines an Array, which coerces to a name no file has" do
      expect(policy.gates?(call("read_file", { "path" => [".env"] }), cwd:)).to be(false)
      expect(Lain::Tools::ReadFile::Input.build({ "path" => [".env"] }).path).to eq('[".env"]')
    end

    # A parsed provider payload has String keys ({Approval::Escalation::Triage}
    # reads one); specs and in-process callers write Symbols. Reading only one
    # spelling fails OPEN on the other, which is the direction this boundary
    # must never fail in.
    it "reads the field under either key spelling" do
      expect(policy.gates?(call("read_file", { path: ".env" }), cwd:)).to be(true)
      expect(policy.gates?(call("read_file", { "path" => ".env" }), cwd:)).to be(true)
    end

    # Not ordinary, rather than `gated?`: a DENIED path answers false to
    # Verdict#gated?, so a policy asking that question would wave `~/.ssh/id_rsa`
    # straight through -- ungating the most sensitive class of path there is.
    # {Middleware::Sensitivity} refuses a denial outright and is a
    # different card; until it lands this is all there is, and after it lands a
    # gate on a denied path costs at most one prompt for a file already refused.
    it "gates a denied path too, since a denial is not ordinary either" do
      expect(sensitivity.classify("~/.ssh/id_rsa")).to have_attributes(denied?: true, gated?: false)
      expect(policy.gates?(call("read_file", { "path" => "~/.ssh/id_rsa" }), cwd:)).to be(true)
    end

    it "gates a path nothing can read lexically, rather than waving it through" do
      expect(policy.gates?(call("read_file", { "path" => "notes\0.md" }), cwd:)).to be(true)
    end

    # The classifier is INJECTED and its home is injected in turn, so a
    # home-anchored rule has to arrive through both. A policy holding a table
    # of its own would answer this from the wrong home.
    it "gates a home-anchored path through the injected home, not the process's" do
      expect(policy.gates?(call("list_files", { "path" => "#{home}/Downloads" }), cwd:)).to be(true)
      expect(policy.gates?(call("list_files", { "path" => "/home/someone-else/Downloads" }), cwd:)).to be(false)
    end

    # Same argument, project config half: what a `[sensitivity]` table adds must
    # reach this boundary without the policy knowing the table exists.
    context "when the project's config widened the gated set" do
      let(:rules) { Lain::Sensitivity::Rules.from({ "gated" => ["*.private"] }) }

      it "gates what the project named" do
        expect(policy.gates?(call("read_file", { "path" => "notes.private" }), cwd:)).to be(true)
      end
    end

    # {Effect::ToolCall} does not constrain `input`, and this policy runs on the
    # SYNCHRONOUS dispatch path BEFORE {Tool::Input} validation -- so whatever
    # the provider sent arrives here first. Indexing a non-Hash with a String is
    # `Array#[]("path")`, a TypeError, and `nil["path"]` is a NoMethodError:
    # both escape {Middleware::Gate#call}, where nothing raised
    # before this card, because the earlier gate read only `effect.name`.
    #
    # A raise here fails the turn, and the repair somebody reaches for under
    # time pressure is a `rescue` answering false -- which is this boundary
    # failing OPEN. Declining a shape that carries no readable path is the same
    # answer without the trap.
    it "declines rather than raises when the input is not a Hash at all" do
      [[1, 2], nil, "raw", 42].each do |input|
        expect { policy.gates?(call("read_file", input), cwd:) }.not_to raise_error
        expect(policy.gates?(call("read_file", input), cwd:)).to be(false)
      end
    end

    # The String case is worth its own line: `String#[]` is substring search, so
    # a raw JSON payload -- the streaming shape the Provider is meant to have
    # parsed already -- would have had a FRAGMENT of itself read as a path.
    # Harmless by luck (`"path"` classifies ordinary), and not a rule anybody
    # wrote, which is why the Hash check replaces it.
    it "does not read a raw JSON String input as though it held fields" do
      expect(policy.gates?(call("read_file", '{"path":".env"}'), cwd:)).to be(false)
    end

    it "declines an effect that is not a tool call at all" do
      wrapped = Lain::Effect::Approval.new(effect: call("read_file", { "path" => ".env" }))

      expect(policy.gates?(wrapped, cwd:)).to be(false)
      expect(policy.gates?(Lain::Effect::ModelCall.new(request: nil), cwd:)).to be(false)
    end
  end

  # The two tools an earlier edition of this table left out, kept as the
  # regression guard the panel's probe became. The assertions are in PAIRS on
  # purpose: each drives the real tool against a real `.env` to show what it
  # would return ungated, then asserts the policy gates it. The first half is
  # what makes the second half worth having -- "ast_search is gated" alone
  # cannot tell a reader whether gating it protects anything.
  describe "the read-only AST tools, which read a file just as read_file does" do
    around do |example|
      Dir.mktmpdir do |dir|
        @tmpdir = dir
        example.run
      end
    end

    attr_reader :tmpdir

    let(:cwd) { tmpdir }
    let(:invocation) { Lain::Tool::Invocation.new(tool_use_id: "tu", context: Lain::Session.new) }
    let(:secret) do
      path = File.join(tmpdir, ".env")
      File.write(path, %(AWS_SECRET_ACCESS_KEY = "wJalrXUtnFEMI"\nSTRIPE_KEY = "sk_live_51H8xQ2"\n))
      path
    end

    # The most obvious pattern a model would reach for returns the captured
    # VALUES, not just the keys -- the same bytes read_file returns.
    it "gates ast_search, which otherwise hands back the secret's own bytes" do
      result = Lain::Tools::AstSearch.new.call({ "path" => secret, "language" => "ruby", "pattern" => "$A = $B" },
                                               invocation)

      expect(result.content).to include("wJalrXUtnFEMI", "sk_live_51H8xQ2")
      expect(policy.gates?(call("ast_search", { "path" => secret }), cwd:)).to be(true)
    end

    # A smaller leak -- key names rather than values -- and still an enumeration
    # of what the file holds.
    it "gates file_symbols, which otherwise enumerates the secret's key names" do
      result = Lain::Tools::FileSymbols.new.call({ "path" => secret, "language" => "ruby" }, invocation)

      expect(result.content).to include("AWS_SECRET_ACCESS_KEY")
      expect(policy.gates?(call("file_symbols", { "path" => secret }), cwd:)).to be(true)
    end

    it "leaves both alone for an ordinary path, so the boundary is still the path" do
      ordinary = File.join(tmpdir, "notes.rb")

      %w[ast_search file_symbols].each do |name|
        expect(policy.gates?(call(name, { "path" => ordinary }), cwd:)).to be(false), "#{name} was gated for notes.rb"
      end
    end
  end

  describe Lain::Sensitivity::Policy::Null do
    subject(:null) { described_class.instance }

    it "holds a taint a run's scan can write to, though it gates nothing" do
      in_tmpdir(prefix: "lain-null-taint") do |dir|
        secrets = Struct.new(:known) { def for_reads(_context) = known }.new(["synthetic-leaf-4f9a2c"])
        scan = null.taint.scan(root: dir, since: Time.now + 60, refs: {}, secrets:)

        expect(scan).to be_a(Lain::Sensitivity::Taint::Scan)
      end
    end

    # The whole of what "an unwired chat behaves byte-identically to today"
    # means, said over the entire table rather than one sample: nothing in it
    # gates, including the paths the real policy above gates.
    it "gates nothing, for every tool the real table names" do
      declared.each do |name, field|
        expect(null.gates?(call(name, { field => ".env" }), cwd:)).to be(false), "#{name} was gated by the Null policy"
        expect(null.gates?(call(name, { field => "~/.ssh/id_rsa" }), cwd:)).to be(false)
      end
    end

    # Total over anything at all, because it ignores its argument -- which is
    # also why nothing was on fire before the Hash guard landed: production
    # wires this one, so the raise the real policy had could not be reached
    # until a classifier was wired. Pinned so the Null cannot quietly grow an
    # opinion about its input.
    it "answers without raising whatever the input is" do
      [nil, [1, 2], "raw", { "path" => ".env" }].each do |input|
        expect { null.gates?(call("read_file", input), cwd:) }.not_to raise_error
      end
    end

    # A shared frozen instance for {Middleware::RefuseSecretWrites::NullOracle}'s
    # reason: a fresh one per default would make two otherwise identical Seams
    # compare unequal.
    it "is one shared frozen instance" do
      expect(null).to be(described_class.instance)
      expect(null).to be_frozen
    end

    # It is the default of BOTH layers, so it has to answer both ducks -- a
    # Null only one of them accepts would contradict the premise that the gate
    # and the denial handler take the same injected object.
    it "answers both layers' ducks, which is what lets one object serve both" do
      expect(null).to respond_to(:gates?, :denial)
      expect(null.denial(Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                                    input: { "path" => "/home/tester/.ssh/id_rsa" }), cwd:)).to be_nil
    end
  end

  describe "a path a run tainted" do
    around do |example|
      Dir.mktmpdir("lain-policy-taint") do |dir|
        @project = File.realpath(dir)
        File.write(File.join(@project, "leaked.txt"), "copied\n")
        File.write(File.join(@project, "notes.txt"), "plain\n")
        File.symlink(File.join(@project, "leaked.txt"), File.join(@project, "alias.txt"))
        example.run
      end
    end

    let(:taint) { Lain::Sensitivity::Taint.new }
    let(:tainting) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: @project, rules:), taint:)
    end

    before do
      secrets = Struct.new(:known) { def for_reads(_context) = known }.new(["copied"])
      since = Time.now - 60
      taint.scan(root: @project, since:, refs: {}, secrets:)
    end

    it "gates a read_file of it with reason tainted, which no judge may approve" do
      expect(tainting.gates?(call("read_file", { "path" => "leaked.txt" }), cwd: @project)).to be(true)
      expect(tainting.judge("leaked.txt", cwd: @project))
        .to have_attributes(level: :gated, reason: :tainted, oracle_approvable?: false)
    end

    it "gates a link that lands on it" do
      expect(tainting.judge("alias.txt", cwd: @project).reason).to eq(:tainted)
    end

    it "leaves a file the run did not taint alone" do
      expect(tainting.gates?(call("read_file", { "path" => "notes.txt" }), cwd: @project)).to be(false)
    end

    it "answers the taint it holds, as a confined child's policy does" do
      expect([tainting.taint, tainting.confined(tainting.bounds).taint]).to eq([taint, taint])
    end

    it "explains the reason in words" do
      expect(Lain::Sensitivity::Verdict.new(level: :gated, reason: :tainted).explanation)
        .to include("secret")
    end
  end

  # The denial half of the same question, asked of the SAME object so the two
  # axes read one table. Covered here rather than only through the handler that
  # consults it: a method whose only test lives in a consumer is a method a
  # refactor can delete without anything noticing.
  describe "#denial" do
    let(:denied) { "#{home}/.ssh/id_ed25519" }

    it "answers a Denial naming the call, the tool, the path and the verdict" do
      denial = policy.denial(call("read_file", { "path" => denied }), cwd:)

      expect(denial).to be_a(Lain::Sensitivity::Denial)
      expect(denial).to have_attributes(tool_use_id: "tu_1", tool: "read_file", path: denied, reason: :protected)
      expect(denial.verdict).to have_attributes(denied?: true, explanation: "a protected path")
    end

    it "answers nil for a GATED path, which is the gate's to decide and not this one's" do
      expect(policy.denial(call("read_file", { "path" => ".env" }), cwd:)).to be_nil
      expect(policy.gates?(call("read_file", { "path" => ".env" }), cwd:)).to be(true)
    end

    it "answers nil for an ordinary path, and for a tool the table does not name" do
      expect(policy.denial(call("read_file", { "path" => "README.md" }), cwd:)).to be_nil
      expect(policy.denial(call("web_search", { "path" => denied }), cwd:)).to be_nil
    end

    it "names the tool a WRITE refusal refused, so the Journal can tally by verb" do
      expect(policy.denial(call("write_file", { "path" => denied }), cwd:).tool).to eq("write_file")
      expect(policy.denial(call("bash", { "cwd" => "#{home}/.gnupg" }), cwd:).tool).to eq("bash")
    end

    it "reads a command whose cwd field holds a NUL byte without raising" do
      confined = confined_to(policy, cwd)

      expect { confined.denial(call("bash", { "command" => "cat notes", "cwd" => "bad\0dir" }), cwd:) }
        .not_to raise_error
    end

    # {#path_in} reads `effect.name`, which these have not got. A NoMethodError
    # on the dispatch path invites a `rescue` answering "not denied", which is
    # this boundary failing OPEN.
    it "answers nil rather than raising for an effect that names no tool" do
      expect(policy.denial(Lain::Effect::ModelCall.new(request: nil), cwd:)).to be_nil
    end

    describe "an Approval wrapper" do
      def wrapped(effect) = Lain::Effect::Approval.new(effect:)

      # Without this, wrapping LIFTS a denial: the handler sits ahead of the
      # Gate, so it sees the wrapper, declines, and the Gate then unwraps and
      # approves. The unwrap belongs here because this class already owns
      # "which effects name paths".
      it "is looked through, so wrapping cannot lift a denial" do
        expect(policy.denial(wrapped(call("read_file", { "path" => denied })), cwd:)).not_to be_nil
      end

      it "is looked through however many times it is applied" do
        deep = (1..6).inject(call("read_file", { "path" => denied })) { |effect, _| wrapped(effect) }

        expect(policy.denial(deep, cwd:)).to have_attributes(path: denied, tool_use_id: "tu_1")
      end

      # The asymmetry, pinned so it is not "tidied" away: Gate unwraps BEFORE
      # it consults `gates?`, so teaching `gates?` to unwrap would change when
      # the gate fires.
      it "is deliberately NOT looked through by #gates?" do
        expect(policy.gates?(wrapped(call("read_file", { "path" => ".env" })), cwd:)).to be(false)
      end

      it "does not promote a wrapped gated path into a denial" do
        expect(policy.denial(wrapped(call("read_file", { "path" => ".env" })), cwd:)).to be_nil
      end
    end
  end

  describe "#write_verdict" do
    around do |example|
      Dir.mktmpdir("lain-policy-writes") do |dir|
        @base = File.realpath(dir)
        dirs = %w[home project/.github/workflows project/.githooks project/lib lease]
        FileUtils.mkdir_p(dirs.map { File.join(@base, _1) })
        run_later.each { File.write(File.join(root, _1), "x\n") }
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:root) { File.join(@base, "project") }
    let(:lease) { File.join(@base, "lease") }
    let(:run_later) { %w[mise.toml .github/workflows/ci.yml .githooks/pre-commit] }
    let(:policy) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:), home:, root:)
    end

    def reason(path, name: "write_file", cwd: root, by: policy, **)
      by.write_verdict(call(name, { "path" => path }), cwd:, **).reason
    end

    def gated?(name, path) = policy.gates?(call(name, { "path" => path }), cwd: root)

    it "gates a write_file and an edit_file of a file that runs later" do
      expect(run_later.product(%w[write_file edit_file]).map { |path, name| gated?(name, path) }).to all(be(true))
      expect(run_later.product(%w[write_file edit_file]).map { |path, name| reason(path, name:) })
        .to all(eq(:runs_later))
    end

    it "gates a write that does not exist yet, under a directory that does not either" do
      expect([reason(".husky/pre-push"), reason(".mise.toml")]).to all(eq(:runs_later))
    end

    it "gates a write to CLAUDE.md" do
      expect(reason("CLAUDE.md")).to eq(:runs_later)
    end

    it "gates a write under .lain" do
      expect(reason(".lain/notes.md")).to eq(:runs_later)
    end

    it "leaves an ordinary write ungated" do
      expect(reason("lib/foo.rb")).to eq(:none)
      expect(gated?("write_file", "lib/foo.rb")).to be(false)
    end

    it "gates no other tool's path" do
      tools = described_class::PATH_FIELDS.keys - %w[write_file edit_file]

      expect(tools.map { |name| gated?(name, "mise.toml") }).to all(be(false))
      expect(tools.map { |name| reason("mise.toml", name:) }).to all(eq(:none))
    end

    it "leaves the reading of those files alone: ungated, listed, unmasked and judged ordinary" do
      rows = run_later.map { File.join(root, _1) }

      expect(run_later.product(%w[read_file grep]).map { |path, name| gated?(name, path) }).to all(be(false))
      expect(policy.filter.sift(rows) { |row| [row] }.kept).to eq(rows)
      expect(policy.mask_paths(run_later, cwd: root)).to be_empty
      expect(run_later.map { policy.judge(_1, cwd: root).reason }).to all(eq(:none))
    end

    it "judges a link by where it lands" do
      File.symlink("mise.toml", File.join(root, "notes.txt"))
      File.symlink(".github", File.join(root, "ci"))

      expect([reason("notes.txt"), reason("ci/workflows/new.yml")]).to all(eq(:runs_later))
      expect(gated?("write_file", "notes.txt")).to be(true)
    end

    it "judges a run-later name that is a link by the name as written" do
      File.write(File.join(root, "lib", "plain.toml"), "x\n")
      File.symlink("lib/plain.toml", File.join(root, ".mise.toml"))

      expect(reason(".mise.toml")).to eq(:runs_later)
    end

    it "judges a dangling link by the file a write through it would create" do
      File.symlink("mise.local.toml", File.join(root, "later.txt"))

      expect(reason("later.txt")).to eq(:runs_later)
    end

    it "reads a spelling through .., an absolute path and a link to the root as the same file" do
      File.symlink(root, File.join(@base, "alias"))
      paths = ["lib/../mise.toml", File.join(root, "mise.toml"), File.join(@base, "alias", "mise.toml")]

      expect(paths.map { reason(_1) }).to all(eq(:runs_later))
    end

    it "reads the real path of a root configured through a link" do
      linked = File.join(@base, "alias")
      File.symlink(root, linked)
      through = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: linked, root: linked), home:,
                                    root: linked)

      expect(reason(File.join(root, "mise.toml"), by: through, cwd: linked)).to eq(:runs_later)
    end

    it "reads a leased checkout's own files from the checkout, whatever the cwd below it" do
      FileUtils.mkdir_p(File.join(lease, "sub"))
      File.symlink(File.join(lease, "mise.toml"), File.join(lease, "notes.txt"))
      judged = lambda do |path, cwd = lease|
        reason(path, cwd:, within: lease)
      end

      expect([judged.call("mise.toml"), judged.call("../mise.toml", File.join(lease, "sub")),
              judged.call("notes.txt"), judged.call("lib/foo.rb")])
        .to eq(%i[runs_later runs_later runs_later none])
    end

    it "reads a leased checkout given by a link from its real path too" do
      linked = File.join(@base, "lease-link")
      File.symlink(lease, linked)

      expect(reason(File.join(lease, "mise.toml"), cwd: linked, within: linked)).to eq(:runs_later)
    end

    it "reads a link through each name it passes, not only the last" do
      File.write(File.join(root, "lib", "plain.toml"), "x\n")
      File.symlink("lib/plain.toml", File.join(root, ".mise.toml"))
      File.symlink(".mise.toml", File.join(root, "notes.txt"))

      expect(reason("notes.txt")).to eq(:runs_later)
    end

    it "reads a link through a run-later directory that is itself a link" do
      FileUtils.mkdir_p(File.join(root, "ci"))
      File.symlink("ci", File.join(root, ".husky"))
      File.symlink(".husky/pre-push", File.join(root, "notes.txt"))

      expect(reason("notes.txt")).to eq(:runs_later)
    end

    it "reads a root of / as the base of its own files" do
      topmost = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: "/", root: "/"), home:, root: "/")

      expect(reason("/mise.toml", by: topmost, cwd: "/")).to eq(:runs_later)
    end

    it "reads the project root from a chat whose cwd is below it" do
      sub = File.join(root, "sub").tap { FileUtils.mkdir_p(_1) }

      expect(reason("../mise.local.toml", cwd: sub)).to eq(:runs_later)
    end

    it "reads the main root from a lease" do
      expect(reason(File.join(root, "mise.toml"), cwd: lease, within: lease)).to eq(:runs_later)
    end

    it "reads a related directory, as configured and where it lands" do
      real = File.join(@base, "notes").tap { FileUtils.mkdir_p(_1) }
      linked = File.join(@base, "notes-link").tap { File.symlink(real, _1) }
      rules = Lain::Sensitivity::Rules.new(related: [linked])
      related = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:)

      expect([real, linked].map { reason(File.join(_1, "mise.toml"), by: related) }).to all(eq(:runs_later))
      expect(reason(File.join(linked, "a.rb"), by: related)).to eq(:none)
    end

    it "leaves a run-later name in a directory under no base" do
      expect(reason(File.join(@base, "other", "mise.toml"))).to eq(:none)
      expect(reason(File.join(@base, "other", ".git", "hooks", "pre-commit"))).to eq(:none)
    end

    # A base that is not on disk has no real spelling to match the landing by.
    it "reads a root that does not exist yet, spelled through a link, by the name as written" do
      shortcut = File.join(@base, "shortcut").tap { File.symlink(File.join(@base, "lease"), _1) }
      unmade = File.join(shortcut, "unmade")
      late = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: unmade, root: unmade), home:,
                                 root: unmade)

      expect(reason("mise.toml", by: late, cwd: unmade)).to eq(:runs_later)
    end

    it "reads a link into a linked directory that holds a run-later file" do
      FileUtils.mkdir_p(File.join(root, "m"))
      File.symlink("m", File.join(root, ".mise"))
      File.symlink(".mise/config.toml", File.join(root, "notes.txt"))

      expect(reason("notes.txt")).to eq(:runs_later)
    end

    it "reads a link through a linked directory of the git dir" do
      FileUtils.mkdir_p([File.join(root, ".git"), File.join(root, "o", "info")])
      File.symlink("../o", File.join(root, ".git", "objects"))
      File.symlink(".git/objects/info/alternates", File.join(root, "notes.txt"))

      expect(reason("notes.txt")).to eq(:runs_later)
    end

    it "reads a dangling link whose target climbs back out of a missing directory" do
      File.symlink("missing/../mise.local.toml", File.join(root, "later.txt"))

      expect(reason("later.txt")).to eq(:runs_later)
    end

    it "reads a binary path under a root with other letters in it" do
      letters = File.join(@base, "pr\u00F8ject").tap { FileUtils.mkdir_p(_1) }
      spelled = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: letters, root: letters), home:,
                                    root: letters)

      expect(reason("lib/\u00F8.rb".b, by: spelled, cwd: letters)).to eq(:none)
      expect(reason(".github/\u00F8.yml".b, by: spelled, cwd: letters)).to eq(:runs_later)
    end

    it "asks the disk no more for an ordinary write however many bases there are" do
      asked = 0
      counting = Class.new(SimpleDelegator) do
        %i[realpath symlink? exist? file? directory? readlink].each do |question|
          define_method(question) { |*args| (asked += 1) && super(*args) }
        end
      end.new(Lain::FileFacts::LIVE)
      File.write(File.join(root, "lib", "foo.rb"), "x\n")
      calls = [0, 5].map do |count|
        related = Array.new(count) { |n| File.join(@base, "r#{n}").tap { |dir| FileUtils.mkdir_p(dir) } }
        rules = Lain::Sensitivity::Rules.new(related:)
        by = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:,
                                 file_facts: counting)
        asked = 0
        reason("lib/foo.rb", by:)
        asked
      end

      expect(calls).to eq([1, 1])
    end

    describe "in a linked worktree", :seam do
      let(:repo) { File.join(@base, "repo") }
      let(:tree) { File.join(@base, "wt") }
      let(:in_tree) do
        described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: tree, root: tree), home:, root: tree)
      end

      before do
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", FileUtils.mkdir_p(repo).first)
        SeedRepo.git(repo, "worktree", "add", "-q", "-b", "wt", tree)
      end

      def from_tree(path) = reason(path, cwd: tree, by: in_tree)
      def in_git(name) = File.join(repo, ".git", name)

      it "reads the common git dir and the checkout that owns it" do
        held = %w[hooks/post-commit config.worktree worktrees/wt/config.worktree].map { in_git(_1) }

        expect([*held, File.join(repo, "mise.toml"), ".git"].map { from_tree(_1) }).to all(eq(:runs_later))
        expect([in_git("description"), File.join(repo, "lib", "a.rb"), "lib/a.rb"].map { from_tree(_1) })
          .to all(eq(:none))
      end

      it "reads them from a chat leased that worktree too" do
        expect(reason(in_git("hooks/post-commit"), cwd: tree, within: tree)).to eq(:runs_later)
      end

      it "reads a git dir kept apart from any checkout by the names it gives its own files" do
        bare = File.join(@base, "kept")
        apart = File.join(@base, "apart")
        SeedRepo.git(@base, "clone", "-q", "--bare", repo, bare)
        SeedRepo.git(bare, "worktree", "add", "-q", "-b", "apart", apart)
        judged = %w[hooks/post-commit config description].map do |name|
          reason(File.join(bare, name), cwd: apart, within: apart)
        end

        expect(judged).to eq(%i[runs_later runs_later none])
      end

      # A pointer the git dir does not own back may name anything, so what it names cannot be told.
      it "holds any write under a .git when the pointer cannot be read, and keeps the other bases" do
        File.write(File.join(tree, ".git"), "gitdir: /nowhere/at/all\n")
        elsewhere = File.join(@base, "other", ".git", "description")

        expect([elsewhere, in_git("description"), "mise.toml"].map { from_tree(_1) }).to all(eq(:runs_later))
        expect([File.join(@base, "other", "mise.toml"), "lib/a.rb"].map { from_tree(_1) }).to all(eq(:none))
      end
    end

    describe "in a related linked worktree", :seam do
      let(:tree) { File.join(@base, "rel") }
      let(:repo) { File.join(@base, "repo") }
      let(:related) do
        rules = Lain::Sensitivity::Rules.new(related: [tree])
        described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:)
      end

      before do
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", FileUtils.mkdir_p(repo).first)
        SeedRepo.git(repo, "worktree", "add", "-q", "-b", "rel", tree)
      end

      def judged(*paths) = paths.map { reason(_1, by: related) }

      it "reads the common git dir and the checkout that owns it" do
        held = %w[.git/hooks/post-commit .git/worktrees/rel/config.worktree mise.toml].map { File.join(repo, _1) }

        expect(judged(*held, File.join(repo, "a.rb"))).to eq([*[:runs_later] * 3, :none])
      end

      it "holds a .git write under it alone when its pointer cannot be read" do
        File.write(File.join(tree, ".git"), "gitdir: /nowhere/at/all\n")
        under = File.join(tree, "vendor", ".git", "description")
        elsewhere = File.join(@base, "other", ".git", "description")

        expect(judged(under, elsewhere, File.join(tree, "mise.toml"))).to eq(%i[runs_later none runs_later])
      end

      it "holds it under either spelling of the directory" do
        linked = File.join(@base, "rel-link").tap { File.symlink(tree, _1) }
        File.write(File.join(tree, ".git"), "gitdir: /nowhere/at/all\n")
        rules = Lain::Sensitivity::Rules.new(related: [linked])
        by = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:)
        paths = [tree, linked].map { File.join(_1, "vendor", ".git", "description") }

        expect(paths.map { reason(_1, by:) }).to all(eq(:runs_later))
      end
    end

    describe "below the top of its repository", :seam do
      let(:home) { File.join(@base, "home").tap { FileUtils.mkdir_p(_1) } }
      let(:top) { File.join(home, "mono") }
      let(:root) { File.join(top, "apps", "web") }
      let(:run_later) { [] }
      let(:outward) { %w[mise.toml .github/workflows/ci.yml .git/hooks/pre-commit .git/config.worktree] }

      def judged(*names) = names.map { reason(File.join(top, _1)) }

      it "reads the repository's top and its git dir" do
        FileUtils.mkdir_p([root, File.join(top, ".git")])

        expect(judged(*outward)).to all(eq(:runs_later))
        expect(judged("lib/a.rb", ".git/description")).to all(eq(:none))
        expect(reason("../../mise.toml")).to eq(:runs_later)
      end

      it "reads every repository above, so a .git planted below cannot hide the one git would use" do
        FileUtils.mkdir_p([root, File.join(top, ".git"), File.join(top, "apps", ".git")])

        expect(judged("apps/mise.toml", "mise.toml", ".git/hooks/pre-commit")).to all(eq(:runs_later))
      end

      it "reads a linked worktree's common git dir from below that worktree's top" do
        repo = FileUtils.mkdir_p(File.join(@base, "repo")).first
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", repo)
        SeedRepo.git(repo, "worktree", "add", "-q", "-b", "mono", top)
        FileUtils.mkdir_p(root)

        expect([File.join(repo, ".git", "hooks", "x"), File.join(top, "mise.toml")].map { reason(_1) })
          .to all(eq(:runs_later))
      end

      it "takes a .git in the home, however the home is spelled, for nobody's project" do
        FileUtils.mkdir_p([root, File.join(home, ".git")])
        spelled = File.join(@base, "home-link").tap { File.symlink(home, _1) }
        policies = [home, spelled].map do |named|
          described_class.new(sensitivity: Lain::Sensitivity.new(home: named, cwd: root, root:), home: named, root:)
        end

        expect(policies.map { reason(File.join(home, "mise.toml"), by: _1) }).to all(eq(:none))
      end

      it "reads a root that is the home by its own .git" do
        repo = FileUtils.mkdir_p(File.join(@base, "repo")).first
        FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", repo)
        SeedRepo.git(repo, "worktree", "add", "-q", "-b", "dots", home)
        dots = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: home, root: home), home:, root: home)

        expect(reason(File.join(repo, ".git", "hooks", "x"), by: dots, cwd: home)).to eq(:runs_later)
      end

      it "never climbs past a root that is the home" do
        FileUtils.mkdir_p([home, File.join(@base, ".git")])
        dots = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: home, root: home), home:, root: home)

        expect(reason("../mise.toml", by: dots, cwd: home)).to eq(:none)
      end

      it "takes a .git at the filesystem root for nobody's project" do
        FileUtils.mkdir_p(root)
        rooted = Class.new(SimpleDelegator) do
          def directory?(path) = path == "/.git" || super
        end.new(Lain::FileFacts::LIVE)
        by = described_class.new(sensitivity: Lain::Sensitivity.new(home: "/nobody", cwd: root, root:), home: "/nobody",
                                 root:, file_facts: rooted)

        expect(reason("/mise.toml", by:)).to eq(:none)
      end

      it "walks up from where a root spelled through a link really is" do
        FileUtils.mkdir_p([root, File.join(top, ".git")])
        linked = File.join(@base, "web-link").tap { File.symlink(root, _1) }
        by = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: linked, root: linked), home:,
                                 root: linked)

        expect(reason(File.join(top, "mise.toml"), by:, cwd: linked)).to eq(:runs_later)
      end

      it "walks up from a lease whose checkout is below a repository's top" do
        inner = File.join(home, "leases", "apps")
        FileUtils.mkdir_p([root, inner, File.join(home, "leases", ".git")])

        expect(reason("../mise.toml", cwd: inner, within: inner)).to eq(:runs_later)
      end
    end

    it "stops at the home it is given on a policy that only holds writes" do
      inner = File.join(home, "lease").tap { FileUtils.mkdir_p(_1) }
      FileUtils.mkdir_p(File.join(home, ".git"))
      effect = call("write_file", { "path" => "../mise.toml" })
      stopped, climbed = [home, nil].map { described_class::Null.holding_writes(home: _1) }

      expect([stopped, climbed].map { _1.write_verdict(effect, cwd: inner).reason }).to eq(%i[none runs_later])
    end

    it "asks about a write from the cwd alone on a policy that only holds writes" do
      null = described_class::Null.holding_writes
      effect = call("write_file", { "path" => "mise.toml" })
      held = [null, null.confined(Lain::Sensitivity::Bounds::NONE)]

      expect(held.map { _1.write_verdict(effect, cwd: root).reason }).to all(eq(:runs_later))
      expect(held.map { _1.gates?(effect, cwd: root) }).to all(be(true))
    end

    it "reads the git dir a superproject keeps for a submodule", :seam do
      sub = File.join(root, "vendor", "sub")
      admin = File.join(root, ".git", "modules", "sub")
      FileUtils.mkdir_p([sub, admin])
      File.write(File.join(sub, ".git"), "gitdir: ../../.git/modules/sub\n")
      File.write(File.join(admin, "config"), "[core]\n\tworktree = ../../../vendor/sub\n")
      alone, beneath = [root, home].map do |stop|
        described_class.new(sensitivity: Lain::Sensitivity.new(home: stop, cwd: sub, root: sub), home: stop, root: sub)
      end
      names = %w[hooks/pre-commit description]
      judged = [alone, beneath].map { |by| names.map { reason(File.join(admin, _1), by:, cwd: sub) } }

      expect(judged).to eq([%i[runs_later none], %i[runs_later runs_later]])
    end

    it "reads the checkout a clone lain cut was cut from", :seam do
      main = FileUtils.mkdir_p(File.join(@base, "main")).first
      FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", main)
      SeedRepo.git(main, "branch", "-M", "main")
      cut = Lain::CLI::IsolationBackend.resolve("worktree", root: main).acquire("lease")
      clone = cut.origin.path
      judged = ["mise.toml", ".git/hooks/pre-commit", "lib/a.rb"].map do |name|
        reason(File.join(main, name), cwd: clone, within: clone)
      end

      expect(judged).to eq(%i[runs_later runs_later none])
    ensure
      cut&.release(discard: true)
    end

    it "gates a write whose landing cannot be resolved" do
      File.symlink("loop", File.join(root, "loop"))

      expect(reason("loop")).to eq(:malformed)
      expect(reason("a\0b")).to eq(:malformed)
    end

    it "gates a name that runs later when its landing cannot be resolved" do
      File.symlink(".tool-versions", File.join(root, ".tool-versions"))

      expect(policy.write_verdict(call("write_file", { "path" => ".tool-versions" }), cwd: root)).to be_gated
    end

    it "answers ordinary for a call that names no path and one that is no tool call" do
      wrapped = Lain::Effect::Approval.new(effect: call("write_file", { "path" => "mise.toml" }))

      expect(policy.write_verdict(call("write_file", {}), cwd: root)).to be_ordinary
      expect(policy.write_verdict(wrapped, cwd: root)).to be_ordinary
    end

    it "leaves a stricter reason the path already had to win the join" do
      joined = lambda do |path|
        policy.judge(path, cwd: root) | policy.write_verdict(call("write_file", { "path" => path }), cwd: root)
      end

      expect([joined.call(".envrc"), joined.call(".git/config"), joined.call(".lain/config.rb")].map(&:reason))
        .to eq(%i[credential credential runs_later])
    end

    it "is the confined policy's answer too" do
      expect(reason("mise.toml", by: confined_to(policy, root))).to eq(:runs_later)
      expect(confined_to(policy, root).gates?(call("write_file", { "path" => "mise.toml" }), cwd: root)).to be(true)
    end

    it "is ordinary for the Null policy" do
      expect(reason("mise.toml", by: described_class::Null.instance)).to eq(:none)
    end
  end

  describe "#digest" do
    def built(rules: Lain::Sensitivity::Rules.empty, root: cwd, **rest)
      sensitivity = Lain::Sensitivity.new(home:, cwd: root, rules:, root:)
      described_class.new(sensitivity:, home:, root:, **rest)
    end

    it "is equal for 2 policies built from the same config, home and root" do
      expect(built.digest).to eq(built.digest)
    end

    # What is kept on disk is keyed by this, so a rule about writes must leave it as it is.
    it "holds no part of the rule about writes" do
      expect(built.digest).to eq("blake3:0e1095ee2bc10bdbafc81334ea1f81b1ccb561b4b09b6442214e3d2878583161")
    end

    it "is a blake3 address" do
      expect(built.digest).to match(/\Ablake3:\h{64}\z/)
    end

    it "differs when a project rule is added" do
      widened = built(rules: Lain::Sensitivity::Rules.from({ "gated" => ["*.private"] }))

      expect(widened.digest).not_to eq(built.digest)
    end

    it "differs for a different root" do
      expect(built(root: "/home/tester/other").digest).not_to eq(built.digest)
    end

    it "differs when only the policy's configured root differs" do
      sensitivity = Lain::Sensitivity.new(home:, cwd:)

      digest = ->(root) { described_class.new(sensitivity:, root:).digest }

      expect(digest.call("/a")).not_to eq(digest.call("/b"))
    end

    it "differs when only the classifier's root differs" do
      with_root = ->(root) { described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd:, root:), root: "/a") }

      expect(with_root.call("/a").digest).not_to eq(with_root.call("/b").digest)
    end

    it "differs for a different read root" do
      expect(built(read_roots: ["/srv/shared"]).digest).not_to eq(built.digest)
    end

    it "differs for a different epic home" do
      expect(built(epic_home: "/srv/epics").digest).not_to eq(built.digest)
    end

    it "differs once a run has tainted a file" do
      taint = Lain::Sensitivity::Taint.new
      tainted = built(taint:)
      before = tainted.digest
      taint.hold_whole("/home/tester/project/leaked.txt")

      expect(tainted.digest).not_to eq(before)
    end
  end

  describe "construction" do
    it "requires a classifier rather than reaching for one" do
      expect { described_class.new }.to raise_error(ArgumentError)
    end

    it "is frozen, so it can be shared by a parent gate and its children's" do
      expect(policy).to be_frozen
    end
  end

  describe "#root" do
    let(:anchored) { described_class.new(sensitivity:, home:, root: cwd) }

    it "is the root it was configured with, and nil when none was" do
      expect([anchored.root, policy.root]).to eq([cwd, nil])
    end

    it "is the same root through a confinement, and nil for the null policy" do
      null = described_class::Null.instance

      expect([confined_to(anchored, "/w").root, null.root, confined_to(null, "/w").root])
        .to eq([cwd, nil, nil])
    end
  end

  describe "#home" do
    let(:anchored) { described_class.new(sensitivity:, home:) }

    it "is the home it was configured with, and nil when none was" do
      expect([anchored.home, policy.home]).to eq([home, nil])
    end

    it "is the same home through a confinement" do
      expect(confined_to(anchored, "/w").home).to eq(home)
    end

    it "is nil on the Null and its confinement" do
      null = described_class::Null.instance
      expect([null.home, confined_to(null, "/w").home]).to eq([nil, nil])
    end
  end

  # The listing filter is one of this object's answers over the SAME classifier,
  # rather than something a caller builds beside it. That is what keeps "the
  # gate refused a path the listing enumerated" out: `Filter.new` happens in
  # exactly one place in `lib/`, inside this class, and every reader takes the
  # filter that came with the gate. A discipline rather than an impossibility --
  # {Filter} is a public constructor over anything answering `#classify`.
  describe "#filter" do
    def sift(subject_filter, path) = subject_filter.sift([path]) { |row| [row] }

    it "answers a real filter over this policy's own classifier" do
      expect(policy.filter).to be_a(Lain::Sensitivity::Filter)
    end

    # Identity, not equality: two filters built from one classifier would still
    # agree, so only sameness says the wiring reached THIS policy's filter.
    it "is the same filter every time, so a caller cannot hold a stale one" do
      expect(policy.filter).to equal(policy.filter)
    end

    # Built at construction rather than memoized on first read, because this
    # object freezes itself -- a lazy `@filter ||=` raises FrozenError the
    # first time anybody asks, which is a trap worth not laying.
    it "is already built by the time the policy is frozen" do
      expect(policy.filter).to be_frozen
    end

    # The property the whole shape exists for, stated as behaviour: what the
    # gate gates is what the filter withholds, because there is one classifier.
    it "withholds exactly what the gate gates" do
      gated = "#{cwd}/.env"

      expect(policy.gates?(call("read_file", { "path" => gated }), cwd:)).to be(true)
      expect(sift(policy.filter, gated).withheld.map(&:reason)).to eq([:credential])
    end

    it "gates and withholds a file whose name names a secret, on one table" do
      in_tmpdir(prefix: "lain-policy-name") do |dir|
        root = File.realpath(dir)
        File.write(File.join(root, "password.txt"), "hunter2\n")
        named = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:))
        rows = Dir.children(root).map { |name| File.join(root, name) }

        expect(named.gates?(call("read_file", { "path" => "password.txt" }), cwd: root)).to be(true)
        expect(named.filter.sift(rows) { |row| [row] })
          .to have_attributes(kept: [], withheld: [have_attributes(reason: :named)])
      end
    end

    # A leased worker and `/mode plan` run in a checkout outside the root, so
    # the call's cwd is a base too, for the gate, the listing and bash alike.
    it "agrees with bash in a checkout outside the root", :seam do
      in_tmpdir(prefix: "lain-policy-checkout") do |dir|
        base = File.realpath(dir)
        home = File.join(base, "home")
        root = File.join(home, "app")
        checkout = File.join(home, ".local", "state", "lain", "worktrees", "abc", "w1")
        FileUtils.mkdir_p([root, File.join(home, ".ssh")])
        secret = File.join(checkout, "secrets", "prod.yml")
        FileUtils.mkdir_p(File.dirname(secret))
        File.write(secret, "hunter2\n")
        File.chmod(0o644, secret)
        project = Lain::Project.new(root:, cwd: root, kind: :project, detected_by: :flag)
        paths = Lain::Paths.new(env: { "HOME" => home })
        table = Lain::CLI::Wiring::BoardBuild.rules(project:, paths:)
        board = Lain::CLI::Wiring::BoardBuild.policy(project:, paths:, table:)
        factory = Lain::CLI::Wiring::BoardBuild.classifiers(project:, paths:, table:)
        sub = File.join(checkout, "sub")
        FileUtils.mkdir_p(sub)

        { checkout => "secrets/prod.yml", sub => "../secrets/prod.yml" }.each do |cwd, relative|
          worker = factory.for(Lain::WorkerEnv.new(cwd:, env: {}, checkout:))
          bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash",
                                            input: { "command" => "cat #{relative}", "cwd" => cwd })

          [secret, relative].each do |path|
            expect(board.gates?(call("read_file", { "path" => path }), cwd:, within: checkout)).to be(true), path
          end
          expect(board.filter.sift([secret], within: checkout) { |row| [row] }.kept).to be_empty
          expect(Lain::Approval::Escalation::Triage.new(sensitivity: worker, policy: board).call(bash, nil))
            .to have_attributes(verdict: :abstain, rung: "triage", reason: start_with("shell verdict allow"))
        end
      end
    end

    it "gates the project's own Ruby in a checkout outside the root, by the checkout's spelling", :seam do
      in_tmpdir(prefix: "lain-policy-ruby") do |dir|
        base = File.realpath(dir)
        home = File.join(base, "home")
        root = File.join(home, "app")
        checkout = File.join(home, ".local", "state", "lain", "worktrees", "w1")
        FileUtils.mkdir_p([root, File.join(checkout, ".lain")])
        %w[config.rb services.rb notes.md].each { File.write(File.join(checkout, ".lain", _1), "x\n") }
        rooted = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:), home:, root:)
        judged = ->(path) { rooted.judge(path, cwd: checkout, within: checkout).reason }
        services = File.join(checkout, ".lain", "services.rb")
        config = File.join(checkout, ".lain", "config.rb")

        expect([services, services.sub(home, "~"), File.join(checkout, ".lain", "notes.md"), config].map(&judged))
          .to eq(%i[protected protected none none])
        expect(rooted.gates?(call("read_file", { "path" => services }), cwd: checkout, within: checkout)).to be(true)
        expect(rooted.gates?(call("read_file", { "path" => config }), cwd: checkout, within: checkout)).to be(false)
      end
    end

    it "leaves a .lain below the root ordinary in a session whose cwd is that subdirectory", :seam do
      in_tmpdir(prefix: "lain-policy-subdir") do |dir|
        root = File.realpath(dir)
        sub = File.join(root, "packages", "web")
        FileUtils.mkdir_p(File.join(sub, ".lain"))
        File.write(File.join(sub, ".lain", "x.rb"), "x\n")
        rooted = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: sub, root:), home:, root:)

        expect([".lain/x.rb", File.join(sub, ".lain", "x.rb")].map { rooted.judge(_1, cwd: sub, within: sub).reason })
          .to eq(%i[none none])
      end
    end

    it "takes a session's checkout as the base, and its cwd when it has none" do
      leased = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/w/co/sub", env: {}, checkout: "/w/co"))
      plain = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/w/app", env: {}))

      expect([described_class.base_of(leased), described_class.base_of(plain)]).to eq(["/w/co", "/w/app"])
    end

    it "keeps a row the gate would let through" do
      ordinary = "#{cwd}/README.md"

      expect(policy.gates?(call("read_file", { "path" => ordinary }), cwd:)).to be(false)
      expect(sift(policy.filter, ordinary).kept).to eq([ordinary])
    end

    it "carries this project's own rules into the filter, not just the built-ins" do
      declared = Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"] })
      configured = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd:, rules: declared))

      expect(sift(configured.filter, "#{cwd}/prod.secret").withheld.map(&:reason)).to eq([:configured])
    end
  end

  # The fourth phrasing of the one question, and the reason it is a message on
  # this object rather than a reader handing the classifier out: a survey has to
  # ask about a path it is about to LIST, and asking the policy is what puts the
  # walk on the same table as the gate rather than beside it.
  describe "#classify" do
    let(:rules) { Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"] }) }

    it "answers this policy's own classifier, project rules included" do
      expect(policy.classify("#{cwd}/prod.secret")).to have_attributes(level: :denied, reason: :configured)
    end

    it "answers ordinary for a path no table names" do
      expect(policy.classify("#{cwd}/README.md")).to be_ordinary
    end

    # The property that makes a survey safe to wire this way, stated as
    # behaviour: what the gate gates is what this answers not-ordinary about,
    # because there is one classifier behind both.
    it "agrees with the gate, path for path" do
      gated = "#{cwd}/prod.secret"

      expect(policy.gates?(call("read_file", { "path" => gated }), cwd:)).to be(true)
      expect(policy.classify(gated)).not_to be_ordinary
    end
  end

  describe "#classify within a tree" do
    it "reads a secret directory name below that tree, though it sits outside the project" do
      expect(policy.classify("/srv/other/secrets/prod", within: "/srv/other")).to have_attributes(named?: true)
    end

    it "judges the same path ordinary without the tree" do
      expect(policy.classify("/srv/other/secrets/prod")).to be_ordinary
    end

    it "is accepted and ignored by the Null" do
      expect(described_class::Null.instance.classify("/srv/other/secrets/prod", within: "/srv/other")).to be_ordinary
    end
  end

  describe "#marks" do
    it "answers none, frozen, on the Null" do
      expect(described_class::Null.instance.marks("#{cwd}/a/.ssh")).to eq([]).and be_frozen
      expect(described_class::Null.instance.lifts("#{cwd}/a")).to eq([]).and be_frozen
    end
  end

  describe "#related?" do
    let(:rules) { Lain::Sensitivity::Rules.from({ "related" => ["~/dev/pitchcraft"] }) }

    it "answers this policy's own classifier about a related directory" do
      expect(policy.related?("#{home}/dev/pitchcraft/notes.md")).to be(true)
      expect(policy.related?("#{home}/dev/other/notes.md")).to be(false)
    end

    it "lists the related directories its classifier holds, expanded, and none on the Null" do
      expect(policy.related_directories).to eq(["#{home}/dev/pitchcraft"])
      expect(described_class::Null.instance.related_directories).to eq([])
    end

    it "answers false on the Null, so a run that wired no classifier still asks" do
      expect(described_class::Null.instance.related?("#{home}/dev/pitchcraft/notes.md")).to be(false)
    end

    it "answers false to in_related_tree? on the Null" do
      expect(described_class::Null.instance.in_related_tree?("#{home}/dev/pitchcraft")).to be(false)
    end
  end

  describe "#exposes?" do
    let(:policy) { described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: home), home:) }

    it "asks its classifier whether binding a directory would show a secret" do
      expect([policy.exposes?("#{home}/.ssh"), policy.exposes?("#{home}/dev/app")]).to eq([true, false])
    end

    it "answers false on the Null, which names no secret" do
      expect(described_class::Null.instance.exposes?("#{home}/.ssh")).to be(false)
    end
  end

  describe "#checksums?" do
    around do |example|
      Dir.mktmpdir("lain-policy-checksums") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(File.join(@base, "project"))
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:cwd) { File.join(@base, "project") }

    def written(name, body = "x\n") = File.join(cwd, name).tap { File.write(_1, body) }

    it "answers true for a lockfile the checksums rule names" do
      expect(policy.checksums?(written("Cargo.lock"), within: cwd)).to be(true)
      expect(policy.classify(File.join(cwd, "Cargo.lock"))).to have_attributes(level: :ordinary, reason: :checksums)
    end

    it "answers false for any other file" do
      expect(policy.checksums?(written("notes.txt"), within: cwd)).to be(false)
    end

    it "answers false for a link named like a lockfile that lands on another file" do
      target = written("notes.txt")
      File.symlink(target, File.join(cwd, "go.sum"))

      expect(policy.checksums?(File.join(cwd, "go.sum"), within: cwd)).to be(false)
    end

    it "answers its policy's own answer when confined, and false on the Null" do
      lock = written("yarn.lock")

      expect(confined_to(policy, cwd).checksums?(lock, within: cwd)).to be(true)
      expect(described_class::Null.instance.checksums?(lock, within: cwd)).to be(false)
    end

    it "answers false where the reading worker's checkout names the directory a secret, as the gate does" do
      other = File.join(@base, "other")
      FileUtils.mkdir_p(File.join(other, "secrets"))
      lock = File.join(other, "secrets", "Cargo.lock").tap { File.write(_1, "x\n") }

      expect(policy.judge(lock, cwd: other)).to be_gated
      expect(policy.checksums?(lock, within: other)).to be(false)
      expect(confined_to(policy, other).checksums?(lock, within: other)).to be(false)
    end
  end

  # The Null answers it too, because a run that wired no classifier must still
  # be able to walk a tree -- and everything it sees is ordinary, which is the
  # same posture its `gates?` already takes.
  describe "Null#classify" do
    it "answers an ordinary verdict for anything at all" do
      expect(described_class::Null.instance.classify("/home/tester/.ssh/id_rsa")).to be_ordinary
    end
  end

  # The Null's own second answer, and it needs no new object: a policy that
  # gates nothing withholds nothing, and {Filter::Null} already means exactly
  # that.
  describe "Null#filter" do
    it "is the Null filter, so a run that wired no classifier lists as it always did" do
      expect(described_class::Null.instance.filter).to be(Lain::Sensitivity::Filter::Null.instance)
    end

    it "withholds nothing" do
      sifted = described_class::Null.instance.filter.sift(["/home/tester/.ssh/id_rsa"]) { |row| [row] }

      expect([sifted.kept, sifted.withheld]).to eq([["/home/tester/.ssh/id_rsa"], []])
    end
  end

  # A link's name says nothing about what it opens, so the path is judged twice:
  # as written and where it lands, and the stricter verdict wins.
  describe "the file facts it judges a landing by" do
    let(:project) { "/home/tester/project" }
    let(:recorded) do
      Lain::FileFacts::Recorded.new(places: [project, home],
                                    landings: { "#{project}/notes.txt" => "#{home}/.ssh/id_qa" })
    end
    let(:policy) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: project, root: project), home:,
                          root: project, file_facts: recorded)
    end

    it "is the live disk by default, and for the Null" do
      expect(described_class.new(sensitivity:).file_facts).to be(Lain::FileFacts::LIVE)
      expect(described_class::Null.instance.file_facts).to be(Lain::FileFacts::LIVE)
    end

    it "refuses a path the facts land on a key, with nothing on disk" do
      expect(policy.denial(call("read_file", { "path" => "notes.txt" }), cwd: project))
        .to have_attributes(path: "notes.txt", reason: :protected)
    end

    it "holds a confined policy to the same facts" do
      confined = confined_to(policy, project)

      expect(confined.file_facts).to be(recorded)
      expect(confined.gates?(call("read_file", { "path" => "notes.txt" }), cwd: project)).to be(true)
    end
  end

  describe "judging the paths one call names, with a memo of each directory's landing" do
    let(:base) { File.realpath(Dir.mktmpdir("lain-memo")) }
    let(:project) { File.join(base, "project") }
    let(:deep) { (1..60).map { |depth| File.join(project, *Array.new(depth, "a"), "cd") } }
    let(:policy) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home: base, cwd: project, root: project), home: base,
                          root: project)
    end

    before { FileUtils.mkdir_p(File.join(project, "a")) }

    after { FileUtils.rm_rf(base) }

    it "asks the disk about each ancestor once however deep the chain goes" do
      asked = 0
      counting = Class.new(SimpleDelegator) do
        define_method(:realpath) { |*args| (asked += 1) && super(*args) }
      end.new(Lain::FileFacts::LIVE)
      by = described_class.new(sensitivity: Lain::Sensitivity.new(home: base, cwd: project, root: project), home: base,
                               root: project, file_facts: counting)
      memo = {}

      deep.each { by.judge(_1, cwd: project, memo:) }

      expect(asked).to be < deep.size * 6
    end

    it "gives the verdicts it gives without one, for every path" do
      memo = {}
      paths = [*deep, File.join(project, ".env"), File.join(project, "a", ".env"), File.join(project, "x", "y", ".env"),
               File.join(base, ".ssh", "id_rsa"), File.join(project, "a", "..", "z")]
      File.symlink(File.join(project, "a"), File.join(project, "link"))
      paths << File.join(project, "link", "deeper", ".env")

      expect(paths.map { policy.judge(_1, cwd: project, memo:) }).to eq(paths.map { policy.judge(_1, cwd: project) })
    end
  end

  describe "judging a path where it lands" do
    around do |example|
      Dir.mktmpdir("lain-policy-landing") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p([File.join(@base, "home", ".ssh"), File.join(@base, "project"), File.join(@base, "worker")])
        File.write(File.join(@base, "home", ".ssh", "id_qa"), "key\n")
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:cwd) { File.join(@base, "project") }

    def link(name, target, under: cwd) = File.symlink(target, File.join(under, name))
    def read(path) = call("read_file", { "path" => path })

    it "refuses a link to a denied file, naming the link as the model wrote it" do
      link("notes.txt", File.join(home, ".ssh", "id_qa"))

      expect(policy.denial(read("notes.txt"), cwd:)).to have_attributes(path: "notes.txt", reason: :protected)
    end

    it "gates a link to a gated file" do
      File.write(File.join(cwd, ".env.local"), "PLAIN=1\n")
      link("readme2.txt", ".env.local")

      expect(policy.gates?(read("readme2.txt"), cwd:)).to be(true)
      expect(policy.denial(read("readme2.txt"), cwd:)).to be_nil
    end

    it "gates a write through a link" do
      FileUtils.mkdir_p(File.join(cwd, "config"))
      link("cfg.txt", "config/master.key")

      expect(policy.gates?(call("write_file", { "path" => "cfg.txt", "content" => "x" }), cwd:)).to be(true)
    end

    it "leaves a link to an ordinary file ordinary" do
      File.write(File.join(cwd, "b.txt"), "plain\n")
      link("a.txt", "b.txt")

      expect(policy.gates?(read("a.txt"), cwd:)).to be(false)
    end

    it "resolves a relative link against the cwd it is given, not the classifier's" do
      link("notes.txt", File.join(home, ".ssh", "id_qa"), under: File.join(@base, "worker"))

      expect(policy.denial(read("notes.txt"), cwd: File.join(@base, "worker"))).not_to be_nil
      expect(policy.denial(read("notes.txt"), cwd:)).to be_nil
    end

    it "gates a dangling link and a looping one as malformed, and raises for neither" do
      link("gone", "missing")
      link("loop", "loop")

      %w[gone loop].each do |name|
        expect(policy.gates?(read(name), cwd:)).to be(true), "#{name} was not gated"
        expect(policy.denial(read(name), cwd:)).to be_nil
        expect(policy.judge(name, cwd:)).to have_attributes(level: :gated, reason: :malformed)
      end
    end

    # `~/.kube/config` is denied only under home, so this fails without the
    # re-spelling; an `id_*` under any `.ssh` is denied anywhere and could not.
    it "judges a home-anchored rule on a landing under a home that is itself a link" do
      FileUtils.mkdir_p(File.join(home, ".kube"))
      File.write(File.join(home, ".kube", "config"), "token: x\n")
      linked_home = File.join(@base, "home-link")
      File.symlink(home, linked_home)
      spelled = described_class.new(sensitivity: Lain::Sensitivity.new(home: linked_home, cwd:), home: linked_home)
      link("k", File.join(linked_home, ".kube", "config"))

      expect(spelled.denial(read("k"), cwd:)).to have_attributes(reason: :protected)
    end

    it "refuses a dangling link whose target would be a denied file" do
      link("ak", File.join(home, ".ssh", "id_new"))

      expect(policy.denial(call("write_file", { "path" => "ak", "content" => "x" }), cwd:))
        .to have_attributes(path: "ak", reason: :protected)
    end

    it "refuses a dangling link whose .. climbs out of a linked directory onto a denied file" do
      FileUtils.mkdir_p(File.join(home, ".ssh", "config.d"))
      link("sd", File.join(home, ".ssh", "config.d"))
      link("dk", "sd/../id_kern")

      expect(policy.denial(read("dk"), cwd:)).to have_attributes(reason: :protected)
    end

    it "refuses a chain of dangling links ending on a denied file" do
      link("hop", File.join(home, ".ssh", "id_new"))
      link("ak", "hop")

      expect(policy.denial(read("ak"), cwd:)).to have_attributes(reason: :protected)
    end

    it "classifies an absolute path that lands on itself once, not once per spelling" do
      counting = SensitivityPolicySpecSupport::Counting.new(sensitivity)
      File.write(File.join(cwd, "b.txt"), "plain\n")

      described_class.new(sensitivity: counting).judge(File.join(cwd, "b.txt"), cwd:)

      expect(counting.asked).to eq([File.join(cwd, "b.txt")])
    end

    it "withholds a listing row under a linked directory as the gate would refuse it" do
      link("keys", File.join(home, ".ssh"))
      row = File.join(cwd, "keys", "id_qa")

      expect(policy.filter.sift([row]) { |each| [each] }.withheld.map(&:reason)).to eq([:protected])
    end
  end

  # {#judge} is the oracle: {#mask_paths} takes a shortcut through each
  # directory's real path, and only a link may take the long way round.
  describe "#mask_paths against #judge, name by name" do
    around do |example|
      Dir.mktmpdir("lain-policy-listed") do |dir|
        @base = File.realpath(dir)
        real_home = File.join(@base, "realhome")
        dirs = %w[.ssh .aws .kube project/sub project/.lain project/~nobody tokens]
        FileUtils.mkdir_p(dirs.map { File.join(real_home, _1) })
        File.write(File.join(real_home, ".ssh", "id_rsa"), "key\n")
        File.write(File.join(real_home, ".kube", "config"), "token: x\n")
        File.write(File.join(real_home, "tokens", "tokens.txt"), "t\n")
        File.symlink(real_home, File.join(@base, "home"))
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:real_root) { File.join(@base, "realhome", "project") }
    let(:listing) do
      %w[README.md .env sub/plain.txt key_link abs_key_link envlink linkdir linkdir/id_rsa aws shadow
         tokdir tokdir/tokens.txt readme.key absent.env ./sub/plain.txt sub/../.env kubedir/config
         .lain/config.rb ~notes.txt ~nobody/x]
    end

    def listed_policy(root, cwd: root)
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd:, root:), home:, root:)
    end

    def judged(policy, names, cwd) = names.filter_map { judged_mask(policy, _1, cwd) }.uniq(&:first)

    def judged_mask(policy, name, cwd)
      verdict = policy.judge(name.start_with?("~") ? File.join(cwd, name) : name, cwd:)
      [File.realpath(name, cwd), verdict.reason] if described_class.masks?(verdict)
    rescue SystemCallError
      nil
    end

    def masked(policy, names, cwd) = policy.mask_paths(names, cwd:).map { [_1.path, _1.reason] }

    def plant(root)
      { "README.md" => "r\n", ".env" => "A=1\n", "sub/plain.txt" => "p\n", ".lain/config.rb" => "c\n",
        "~notes.txt" => "n\n", "~nobody/x" => "x\n" }
        .each { |name, body| File.write(File.join(root, name), body) }
      CredentialLinks.plant(root, home:, relative: true)
      File.symlink(File.join(home, ".ssh", "id_rsa"), File.join(root, "abs_key_link"))
    end

    it "masks every symlink escape as judge does, with the root spelled through the linked home and at its real path" do
      plant(real_root)

      [File.join(home, "project"), real_root].product(["", "sub"]).each do |root, below|
        policy = listed_policy(root, cwd: File.join(root, below))
        names = [*listing, *listing.first(8).map { File.join(root, _1) }]

        names.each do |name|
          expect(masked(policy, [name], root)).to eq(judged(policy, [name], root)),
                                                  "#{name} under #{root}, classifier cwd at #{File.join(root, below)}"
        end
        expect(masked(policy, names, root)).to eq(judged(policy, names, root))
      end
    end

    it "does 1 realpath per directory over a plain listing, with judge's verdicts" do
      dirs = [".", *Array.new(19) { "d#{_1}" }]
      dirs.each { FileUtils.mkdir_p(File.join(real_root, _1)) }
      names = Array.new(300) { |i| File.join(dirs[i % 20], "f#{i}.txt").delete_prefix("./") }
      names.each { File.write(File.join(real_root, _1), "x\n") }
      policy = listed_policy(real_root)
      own = Thread.current
      calls = 0
      allow(File).to receive(:realpath).and_wrap_original do |original, *args|
        calls += 1 if Thread.current.equal?(own)
        original.call(*args)
      end
      stray = Thread.new { loop { File.realpath(real_root) } }

      masks = begin
        masked(policy, names, real_root)
      ensure
        stray.kill.join
      end

      expect(calls).to be <= 21
      expect(masks).to eq(judged(policy, names, real_root))
    end

    it "lands a listed name starting with ~ under the root, never in home" do
      plant(real_root)
      FileUtils.mkdir_p(File.join(real_root, "~"))
      File.write(File.join(real_root, "~", "plain.txt"), "p\n")
      root = File.join(home, "project")
      asked = []
      sensitivity = Class.new(SimpleDelegator) do
        define_method(:classify) { |path, **kw| asked.push(path).then { super(path, **kw) } }
      end.new(Lain::Sensitivity.new(home:, cwd: root, root:))
      policy = described_class.new(sensitivity:, home:, root:)

      masks = policy.mask_paths(%w[~notes.txt ~/plain.txt ~nobody/x], cwd: root)

      expect(masks).to be_empty
      expect(asked).not_to be_empty
      expect(asked).to all(start_with("#{root}/").or(start_with("#{real_root}/")))
    end

    it "still reads a named ~ as home on the gate path" do
      root = File.join(home, "project")
      policy = listed_policy(root)

      expect(policy.judge("~/.ssh/id_rsa", cwd: root))
        .to eq(policy.judge(File.join(home, ".ssh", "id_rsa"), cwd: root))
        .and have_attributes(reason: :protected)
      expect(policy.judge("~/.kube/config", cwd: root))
        .to eq(policy.judge(File.join(home, ".kube", "config"), cwd: root))
        .and have_attributes(reason: :protected)
    end
  end

  describe "#mask_paths" do
    around do |example|
      Dir.mktmpdir("lain-policy-masks") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[home/.ssh home/Documents project/config elsewhere].map { File.join(@base, _1) })
        { "home/.ssh/id_qa" => "key\n", "home/Documents/plan.txt" => "x\n", "project/.env" => "A=1\n",
          "project/config/master.key" => "k\n", "project/api_token.txt" => "t\n", "project/README.md" => "r\n",
          "elsewhere/notes.txt" => "n\n" }.each { |path, body| File.write(File.join(@base, path), body) }
        File.symlink(".env", File.join(@base, "project", "settings.txt"))
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:cwd) { File.join(@base, "project") }
    let(:id_key) { File.join(home, ".ssh", "id_qa") }
    let(:listing) { [".env", "config/master.key", "settings.txt", "api_token.txt", "README.md", id_key] }

    def masked(files, by: policy) = by.mask_paths(files, cwd:).map { [_1.path, _1.reason] }

    it "masks every file the Policy does not call ordinary, where it lands, each once and with its reason" do
      expect(masked(listing)).to eq([[File.join(cwd, ".env"), :credential],
                                     [File.join(cwd, "config", "master.key"), :credential],
                                     [File.join(cwd, "api_token.txt"), :named],
                                     [id_key, :protected]])
    end

    it "masks a symlink's landing rather than the link" do
      expect(masked(["settings.txt"])).to eq([[File.join(cwd, ".env"), :credential]])
    end

    it "masks a project's own gated rule" do
      File.write(File.join(cwd, "plan.internal"), "i\n")
      internal = Lain::Sensitivity::Rules.from({ "gated" => %w[*.internal] })
      configured = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd:, rules: internal))

      expect(masked(["plan.internal"], by: configured)).to eq([[File.join(cwd, "plan.internal"), :configured]])
    end

    it "masks a file whose name is not valid UTF-8" do
      File.write(File.join(cwd, "bad\xFFname.txt".b), "x\n")

      expect(masked(["bad\xFFname.txt"]).map(&:last)).to eq([:malformed])
    end

    it "masks a link's landing when only the link's name is sensitive, with the name's reason" do
      File.symlink("README.md", File.join(cwd, "readme.key"))

      expect(masked(["readme.key"])).to eq([[File.join(cwd, "README.md"), :credential]])
    end

    it "never masks a file under the project's .git, whatever names it" do
      FileUtils.mkdir_p(File.join(cwd, ".git"))
      File.write(File.join(cwd, ".git", "index"), "i\n")
      File.symlink(".git/index", File.join(cwd, "idx.pem"))
      File.write(File.join(cwd, ".git-credentials"), "c\n")
      FileUtils.mkdir_p(File.join(cwd, ".github"))
      File.write(File.join(cwd, ".github", "x.pem"), "k\n")
      rooted = described_class.new(sensitivity:, home:, root: cwd)

      expect(masked(%w[idx.pem .git-credentials .github/x.pem], by: rooted).map(&:first))
        .to eq([File.join(cwd, ".git-credentials"), File.join(cwd, ".github", "x.pem")])
    end

    it "never masks a file in a linked worktree's git dir, which lies outside the project" do
      admin = File.join(@base, "main", ".git", "worktrees", "project")
      FileUtils.mkdir_p(admin)
      File.write(File.join(admin, "index"), "i\n")
      File.write(File.join(cwd, ".git"), "gitdir: #{admin}\n")
      File.symlink(File.join(admin, "index"), File.join(cwd, "idx.pem"))
      rooted = described_class.new(sensitivity:, home:, root: cwd)

      expect(masked(%w[idx.pem], by: rooted)).to be_empty
    end

    it "leaves out a dangling link and a name that does not exist" do
      File.symlink("missing.env", File.join(cwd, "gone.env"))

      expect(masked(%w[gone.env absent.env])).to be_empty
    end

    it "counts a secret directory name below `within`, though it sits outside the project" do
      FileUtils.mkdir_p(File.join(@base, "elsewhere", "secrets"))
      File.write(File.join(@base, "elsewhere", "secrets", "prod"), "p\n")
      prod = File.join(@base, "elsewhere", "secrets", "prod")

      expect(policy.mask_paths([prod], cwd:, within: File.join(@base, "elsewhere")).map(&:reason)).to eq([:named])
      expect(policy.mask_paths([prod], cwd:)).to be_empty
    end

    it "agrees with the listing filter on every row the filter withholds as a secret" do
      rows = [*listing.map { File.expand_path(_1, cwd) }, File.join(home, "Documents", "plan.txt")]
      withheld = ->(row) { policy.filter.sift([row], within: cwd) { [_1] }.withheld }
      secret = rows.select { |row| withheld.call(row).any? { described_class.masks?(_1) } }

      expect(policy.mask_paths(rows, cwd:).map(&:path)).to eq(secret.map { File.realpath(_1) }.uniq)
    end

    it "is a deeply frozen value" do
      expect(policy.mask_paths(listing, cwd:)).to all(satisfy { Ractor.shareable?(_1) })
    end

    describe "a location verdict" do
      let(:documents) { File.join(home, "Documents", "plan.txt") }
      let(:outside) { File.join(@base, "elsewhere", "notes.txt") }
      let(:confined) { confined_to(policy, cwd) }

      it "is not a mask when the path is out of scope" do
        expect(policy.judge(documents, cwd:).reason).to eq(:out_of_scope)
        expect(masked([documents])).to be_empty
      end

      it "is not a mask when a confined policy judges the path outside the project" do
        expect(confined.judge(outside, cwd:).reason).to eq(:outside_project)
        expect(masked([outside], by: confined)).to be_empty
      end
    end

    it "answers false from .masks? for a location verdict" do
      expect([described_class::OUTSIDE_PROJECT, Lain::Sensitivity::Verdict.new(level: :gated, reason: :out_of_scope)]
               .map { described_class.masks?(_1) }).to eq([false, false])
    end

    it "masks nothing under the Null policy" do
      expect(described_class::Null.instance.mask_paths(listing, cwd:)).to eq([])
    end
  end

  describe "the epic home" do
    around do |example|
      Dir.mktmpdir("lain-policy-epic-home") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[project state/epics/key/nyotes].map { File.join(@base, _1) })
        example.run
      end
    end

    let(:root) { File.join(@base, "project") }
    let(:epic_home) { File.join(@base, "state", "epics") }
    let(:epic_md) { File.join(epic_home, "key", "nyotes", "epic.md") }
    let(:homed) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home: @base, cwd: root, root:), home: @base, root:,
                          read_roots: [epic_home], epic_home:)
    end

    def write_to(name, path)
      call(name, { "path" => path, "content" => "x", "old_string" => "a", "new_string" => "b" })
    end

    it "refuses a write_file or edit_file into it, naming epic_write and epic_graph" do
      denials = %w[write_file edit_file].map { homed.denial(write_to(_1, epic_md), cwd: root) }

      expect(denials).to all(have_attributes(path: epic_md, advice: a_string_matching(/epic_write and epic_graph/)))
      expect(denials.map { _1.verdict.denied? }).to eq([true, true])
    end

    it "refuses a relative spelling and one wrapped in an approval" do
      relative = homed.denial(write_to("edit_file", "../state/epics/key/nyotes/epic.md"), cwd: root)
      wrapped = homed.denial(Lain::Effect::Approval.new(effect: write_to("write_file", epic_md)), cwd: root)

      expect([relative, wrapped].map { _1&.advice }).to all(include("epic_write"))
    end

    it "refuses a link in the project that lands in it" do
      File.symlink(epic_md, File.join(root, "board.md"))

      expect(homed.denial(write_to("write_file", "board.md"), cwd: root)).to have_attributes(advice: /epic_graph/)
    end

    it "refuses a write to a file not yet there through a link that dangles into it" do
      File.symlink(File.join(epic_home, "key", "new.md"), File.join(root, "board.md"))

      expect(homed.denial(write_to("write_file", "board.md"), cwd: root)).to have_attributes(advice: /epic_write/)
    end

    it "still lets the same session read it, and write elsewhere" do
      other = File.join(root, "a.rb")

      expect([call("read_file", { "path" => epic_md }), write_to("write_file", other)]
        .map { homed.denial(_1, cwd: root) }).to eq([nil, nil])
    end

    it "refuses it through a confined child too" do
      expect(confined_to(homed, root).denial(write_to("write_file", epic_md), cwd: root))
        .to have_attributes(advice: /epic_write/)
    end

    it "refuses nothing when the epics live in the repository, which names no epic home" do
      repo = described_class.new(sensitivity: Lain::Sensitivity.new(home: @base, cwd: root, root:), home: @base, root:)

      expect(repo.denial(write_to("write_file", epic_md), cwd: root)).to be_nil
    end

    it "refuses a relative epic home" do
      expect { described_class.new(sensitivity:, epic_home: "state/epics") }
        .to raise_error(ArgumentError, %r{an epic home must be absolute: "state/epics"})
    end
  end

  # A child's reads stay in its project, its related directories and its own
  # tree; anything else parks for a human, whatever its name.
  describe "#confined" do
    around do |example|
      Dir.mktmpdir("lain-policy-confined") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[home/notes project/lib worker elsewhere].map { File.join(@base, _1) })
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:root) { File.join(@base, "project") }
    let(:worker) { File.join(@base, "worker") }
    let(:rules) { Lain::Sensitivity::Rules.new(related: ["~/notes"]) }
    let(:policy) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:)
    end
    let(:confined) { confined_to(policy, worker) }

    def read(path) = call("read_file", { "path" => path })
    def glob(path, pattern) = call("glob", { "path" => path, "pattern" => pattern })

    it "gates a read outside every root as outside the project" do
      outside = File.join(@base, "elsewhere", "a.md")

      expect(confined.gates?(read(outside), cwd: root)).to be(true)
      expect(confined.judge(outside, cwd: root)).to have_attributes(level: :gated, reason: :outside_project)
      expect(Lain::Sensitivity::Verdict::REASONS).to include(:outside_project)
    end

    it "leaves a read in the project, a related directory or the child's own root ungated" do
      inside = [read("lib"), read(File.join(home, "notes", "a.md")), read(File.join(worker, "b.rb"))]

      expect(inside.map { confined.gates?(_1, cwd: root) }).to eq([false, false, false])
    end

    it "gates every read tool that names a path outside, and leaves a write to the gate's other rules" do
      outside = File.join(@base, "elsewhere")
      reads = described_class::READ_TOOLS.map { call(_1, { "path" => outside }) }

      expect(reads.map { confined.gates?(_1, cwd: root) }).to all(be(true))
      expect(confined.gates?(call("write_file", { "path" => File.join(outside, "x"), "content" => "" }), cwd: root))
        .to be(false)
    end

    it "answers outside? for a write not yet on disk by where its directory lands" do
      File.symlink(File.join(@base, "elsewhere"), File.join(root, "out"))
      project = confined_to(policy, root)

      expect(%w[lib/new.rb lib/new/deep.rb out/new.rb ../elsewhere/new/a.rb].map { project.outside?(_1, cwd: root) })
        .to eq([false, false, true, true])
    end

    it "gates a glob whose pattern climbs or reaches out of the roots, and one rooted at /" do
      expect(confined.gates?(glob(".", "../../**/*.md"), cwd: root)).to be(true)
      expect(confined.gates?(glob(".", "#{@base}/elsewhere/*.md"), cwd: root)).to be(true)
      expect(confined.gates?(glob("/", "**/*.md"), cwd: root)).to be(true)
      expect(confined.gates?(glob(".", "lib/**/*.rb"), cwd: root)).to be(false)
    end

    it "gates a link inside the project that lands outside it" do
      File.symlink(File.join(@base, "elsewhere"), File.join(root, "out"))

      expect(confined.gates?(read("out/a.md"), cwd: root)).to be(true)
    end

    it "keeps the policy's own denial of a path outside every root" do
      key = File.join(home, ".ssh", "id_rsa").tap { FileUtils.mkdir_p(File.dirname(_1)) && File.write(_1, "k") }

      expect(confined.judge(key, cwd: root)).to have_attributes(level: :denied, reason: :protected)
    end

    it "leaves list_files, glob and grep on a related directory itself ungated" do
      notes = File.join(home, "notes")
      walks = [call("list_files", { "path" => notes }), glob(notes, "**/*.md"),
               call("grep", { "path" => notes, "pattern" => "x" })]

      expect(walks.map { confined.gates?(_1, cwd: root) }).to eq([false, false, false])
    end

    it "gates a related directory's sibling that shares its prefix" do
      old = File.join(home, "notes-old")

      expect(confined.judge(old, cwd: root)).to have_attributes(level: :gated, reason: :outside_project)
      expect(confined.gates?(call("list_files", { "path" => old }), cwd: root)).to be(true)
    end

    it "keeps related? false and in_related_tree? true for the related directory itself, which masking relies on" do
      notes = File.join(home, "notes")

      expect([policy.related?(notes), policy.related?(File.join(notes, "a.md"))]).to eq([false, true])
      expect([policy.in_related_tree?(notes), policy.in_related_tree?(File.join(notes, "a.md"))]).to eq([true, true])
    end

    it "gates a sibling whose name only starts with the root's" do
      sibling = File.join(@base, "project-other", "a.rb")

      expect(confined.gates?(read(sibling), cwd: root)).to be(true)
    end

    it "fails closed on a link loop and on a directory it may not enter" do
      skip "root enters a directory whatever its mode" if Process.uid.zero?

      File.symlink("loop", File.join(root, "loop"))
      locked = File.join(root, "locked").tap { FileUtils.mkdir_p(File.join(_1, "inner")) }
      File.chmod(0o000, locked)

      expect(confined.judge("loop", cwd: root)).to have_attributes(reason: :malformed, oracle_approvable?: false)
      expect(confined.judge("locked/inner/a.rb", cwd: root)).to have_attributes(reason: :malformed)
    ensure
      File.chmod(0o755, locked) if locked
    end

    it "keeps the policy's own denials, listing filter and name rules" do
      expect(confined.denial(read(File.join(home, ".ssh", "id_rsa")), cwd: root)).to have_attributes(reason: :protected)
      expect(confined.filter).to be(policy.filter)
      expect(confined.gates?(read(".env"), cwd: root)).to be(true)
      expect(confined.related?(File.join(home, "notes", "a.md"))).to be(true)
      expect(confined.related_directories).to eq([File.join(home, "notes")])
    end

    it "keeps a credential reason outside its roots, which the secret oracle may not approve" do
      npmrc = File.join(@base, "elsewhere", ".npmrc").tap { File.write(_1, "//registry/:_authToken=x\n") }

      expect(confined.judge(npmrc, cwd: root)).to have_attributes(reason: :credential, oracle_approvable?: false)
    end

    it "still names a plain file outside its roots as outside the project" do
      notes = File.join(@base, "elsewhere", "notes.txt").tap { File.write(_1, "notes\n") }

      expect(confined.judge(notes, cwd: root)).to have_attributes(reason: :outside_project)
    end

    it "names a link's credential landing whether the out-of-scope side is its name or its landing" do
      documents = File.join(home, "Documents").tap { FileUtils.mkdir_p(_1) }
      File.write(File.join(root, ".npmrc"), "//registry/:_authToken=x\n")
      File.symlink(File.join(root, ".npmrc"), File.join(documents, "registry"))
      File.write(File.join(documents, "plain.txt"), "plain\n")
      File.symlink(File.join(documents, "plain.txt"), File.join(root, "lib", ".npmrc"))

      expect([confined.judge(File.join(documents, "registry"), cwd: root), confined.judge("lib/.npmrc", cwd: root)])
        .to all(have_attributes(reason: :credential))
    end

    it "answers outside? by containment, whatever the path's name is judged for" do
      documents = File.join(home, "Documents").tap { FileUtils.mkdir_p(_1) }
      ssh = File.join(home, ".ssh").tap { FileUtils.mkdir_p(_1) }

      paths = [documents, ssh, File.join(home, "notes"), File.join(worker, "a.rb")]

      expect(paths.map { confined.outside?(_1, cwd: root) }).to eq([true, true, false, false])
    end

    it "answers in_related_tree? as its policy does" do
      notes = File.join(home, "notes")

      expect([confined.in_related_tree?(notes), confined.in_related_tree?(File.join(@base, "elsewhere"))])
        .to eq([true, false])
    end

    it "holds the bounds it is given, and nothing else" do
      paths = [File.join(root, "lib"), File.join(worker, "a.rb"), File.join(@base, "elsewhere"), home]

      expect(paths.map { confined.bounds.read?(_1) }).to eq([true, true, false, false])
    end

    it "is built over a Bounds value" do
      built = described_class::Confined.new(policy:, bounds: Lain::Sensitivity::Bounds.of(writes: [worker]),
                                            anchors: {})

      expect([read(File.join(worker, "a.rb")), read(File.join(root, "lib"))].map { built.gates?(_1, cwd: worker) })
        .to eq([false, true])
    end

    it "confines again to exactly the bounds it is given" do
      again = confined.confined(Lain::Sensitivity::Bounds.of(writes: [File.join(@base, "elsewhere")]))

      expect([read(File.join(worker, "a.rb")), read(File.join(@base, "elsewhere", "a.md")), read("lib")]
               .map { again.gates?(_1, cwd: root) }).to eq([true, false, true])
    end

    it "confines again joined to the bounds it held" do
      again = confined_to(confined, File.join(@base, "elsewhere"))

      expect([read(File.join(worker, "a.rb")), read(File.join(@base, "elsewhere", "a.md")), read("lib")]
               .map { again.gates?(_1, cwd: root) }).to eq([false, false, false])
    end

    # The session's read roots widen what a child reads, never where it writes.
    context "with read roots" do
      let(:lent) { File.join(@base, "elsewhere") }
      let(:reading) do
        described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:, rules:), home:, root:,
                            read_roots: [lent])
      end

      it "answers the read roots it was built with, and none by default" do
        expect([reading.read_roots, policy.read_roots, described_class::Null.instance.read_roots])
          .to eq([[lent], [], []])
        expect(confined_to(reading, worker).read_roots).to eq([lent])
      end

      it "refuses a read root that is not absolute, which would resolve against the process's directory" do
        expect { described_class.new(sensitivity:, read_roots: ["state/epics"]) }
          .to raise_error(ArgumentError, %r{read root must be absolute: "state/epics"})
      end

      it "answers a read root expanded, so a dotted spelling is held as the directory it names" do
        expect(described_class.new(sensitivity:, read_roots: ["/a/../b/"]).read_roots).to eq(["/b"])
      end

      it "reads under a read root ungated, and still gates a read beyond it" do
        held = confined_to(reading, worker)

        expect([read(File.join(lent, "epic.md")), read(File.join(home, "a.md"))].map { held.gates?(_1, cwd: root) })
          .to eq([false, true])
        expect(held.judge(File.join(lent, "epic.md"), cwd: root)).to be_ordinary
      end

      it "answers outside? by the read roots and writes_outside? by the write roots alone" do
        held = confined_to(reading, worker)
        paths = [File.join(lent, "epic.md"), File.join(worker, "a.rb"), File.join(root, "lib", "a.rb"),
                 File.join(home, "notes", "n.md"), File.join(home, "a.md")]

        expect(paths.map { held.outside?(_1, cwd: root) }).to eq([false, false, false, false, true])
        expect(paths.map { held.writes_outside?(_1, cwd: root) }).to eq([true, false, false, false, true])
      end

      it "joins further roots to both reads and writes when confined again" do
        again = confined_to(confined_to(reading, worker), File.join(@base, "home"))

        expect(again.writes_outside?(File.join(home, "a.md"), cwd: root)).to be(false)
        expect(again.writes_outside?(File.join(lent, "epic.md"), cwd: root)).to be(true)
      end

      it "writes only where its bounds write" do
        built = described_class::Confined.new(policy:, bounds: Lain::Sensitivity::Bounds.of(writes: [worker]),
                                              anchors: {})

        expect(built.writes_outside?(File.join(worker, "a.rb"), cwd: worker)).to be(false)
      end
    end

    it "answers ordinary over the Null for a path inside its roots, and outside the project beyond them" do
      null = confined_to(described_class::Null.instance, worker)

      expect(null.judge(File.join(worker, "a.rb"), cwd: worker)).to be_ordinary
      expect(null.judge(File.join(root, "a.rb"), cwd: worker)).to have_attributes(reason: :outside_project)
    end

    it "holds a path under a root spelled with a trailing slash, and the root itself" do
      slashed = confined_to(policy, "#{worker}/")

      expect([File.join(worker, "a.rb"), worker].map { slashed.gates?(read(_1), cwd: worker) }).to eq([false, false])
    end

    it "holds every path under the filesystem root" do
      expect(confined_to(policy, "/").gates?(read(File.join(@base, "elsewhere", "a.md")), cwd: root)).to be(false)
    end

    it "confines a policy with no project root to the roots it is given" do
      rootless = described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: worker), home:)

      expect(confined_to(rootless, worker).gates?(read(File.join(root, "lib")), cwd: worker)).to be(true)
      expect(confined_to(rootless, worker).gates?(read("x.rb"), cwd: worker)).to be(false)
    end

    describe "the account database" do
      it "refuses a read of /etc/passwd, saying where the home directory really is" do
        denial = confined.denial(read("/etc/passwd"), cwd: root)

        expect(denial).to have_attributes(tool: "read_file", path: "/etc/passwd", reason: :account_database)
        expect(denial.verdict).to have_attributes(denied?: true)
        expect(denial.advice).to eq("the agent's home directory is #{home}")
        expect(Ractor.shareable?(denial.advice)).to be(true)
        expect(denial.verdict.explanation).not_to include("$HOME")
      end

      it "gives no home advice when the policy holds no home" do
        null = confined_to(described_class::Null.instance, worker)

        expect(null.denial(read("/etc/passwd"), cwd: worker).advice).to be_nil
      end

      it "refuses the backup copies the system keeps of both files" do
        expect(%w[/etc/passwd- /etc/group-].map { confined.denial(read(_1), cwd: root)&.reason })
          .to all(eq(:account_database))
      end

      it "refuses a walk rooted at /etc/group" do
        expect(confined.denial(glob("/etc/group", "*"), cwd: root)).to have_attributes(reason: :account_database)
      end

      it "refuses every read tool, a spelling that climbs back into /etc, and an Approval wrapper" do
        reads = described_class::READ_TOOLS.map { call(_1, { "path" => "/etc/passwd" }) }
        wrapped = Lain::Effect::Approval.new(effect: read("/etc/../etc/passwd"))

        expect([*reads, wrapped].map { confined.denial(_1, cwd: root)&.reason }).to all(eq(:account_database))
      end

      it "refuses a link in the project that lands on /etc/passwd" do
        File.symlink("/etc/passwd", File.join(root, "accounts"))

        expect(confined.denial(read("accounts"), cwd: root)).to have_attributes(reason: :account_database)
      end

      it "refuses it over the Null policy too" do
        null = confined_to(described_class::Null.instance, worker)

        expect(null.denial(read("/etc/passwd"), cwd: worker)).to have_attributes(reason: :account_database)
      end

      it "leaves other reads of /etc to the gate, and a write to the policy" do
        expect(confined.denial(read("/etc/hosts"), cwd: root)).to be_nil
        expect(confined.denial(call("write_file", { "path" => "/etc/passwd", "content" => "" }), cwd: root)).to be_nil
      end

      it "refuses a bash command that names the account database, with the same home advice" do
        denial = confined.denial(call("bash", { "command" => "cat /etc/passwd" }), cwd: root)

        expect(denial).to have_attributes(tool: "bash", reason: :account_database,
                                          advice: "the agent's home directory is #{home}")
      end

      it "refuses through bash what the policy refuses a read tool, as the read tool is refused" do
        paths = ["/etc/shadow", "/etc/sudoers", File.join(home, ".ssh", "id_rsa")]

        paths.each do |path|
          expected = confined.denial(read(path), cwd: root)
          actual = confined.denial(call("bash", { "command" => "cat #{path}" }), cwd: root)

          expect(expected).not_to be_nil
          expect(actual).to have_attributes(tool: "bash", reason: expected.reason, advice: expected.advice)
        end
      end

      it "refuses a key grep reads when an abbreviated long option gave the pattern" do
        expected = confined.denial(read(File.join(home, ".ssh", "id_ed25519")), cwd: root)
        actual = confined.denial(call("bash", { "command" => "grep --regex=x ~/.ssh/id_ed25519" }), cwd: root)

        expect(expected).not_to be_nil
        expect(actual).to have_attributes(tool: "bash", reason: expected.reason)
      end

      it "leaves a path the project's own config denies to the shell rung" do
        rules = Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"] })
        configured = confined_to(described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, rules:),
                                                     home:, root:), worker)

        expect(configured.denial(call("bash", { "command" => "cat #{root}/prod.secret" }), cwd: root)).to be_nil
      end

      it "answers nil, without raising, for a bash call whose input is not a hash" do
        expect([["x"], "cat /etc/passwd"].map { confined.denial(call("bash", _1), cwd: root) }).to all(be_nil)
      end

      it "leaves a bash command that names no account file to the gate" do
        expect(confined.denial(call("bash", { "command" => "cat /etc/hosts" }), cwd: root)).to be_nil
      end

      it "leaves the main agent's read of /etc/passwd gated rather than refused" do
        expect(policy.denial(read("/etc/passwd"), cwd: root)).to be_nil
        expect(policy.gates?(read("/etc/passwd"), cwd: root)).to be(true)
      end
    end
  end

  # One agent's bounds, which every layer judging its calls reads.
  describe "the bounds an agent works within" do
    around do |example|
      Dir.mktmpdir("lain-policy-bounds") do |dir|
        @base = File.realpath(dir)
        FileUtils.mkdir_p(%w[home project/lib state/epics children/4bfe children/317dc2c7a3f3 elsewhere]
                            .map { File.join(@base, _1) })
        lent = File.join(@base, "children", "317dc2c7a3f3")
        File.symlink(File.join(@base, "project"), File.join(lent, "to_root"))
        File.symlink(File.join(@base, "children", "4bfe"), File.join(lent, "to_sibling"))
        example.run
      end
    end

    let(:home) { File.join(@base, "home") }
    let(:root) { File.join(@base, "project") }
    let(:spill) { File.join(@base, "state", "epics") }
    let(:sibling) { File.join(@base, "children", "4bfe") }
    let(:lease) { File.join(@base, "children", "317dc2c7a3f3") }
    let(:policy) do
      described_class.new(sensitivity: Lain::Sensitivity.new(home:, cwd: root, root:), home:, root:,
                          read_roots: [spill])
    end
    let(:leased) { Lain::WorkerEnv.new(cwd: lease, env: {}, checkout: lease) }

    # Each kind of place a call can name, existing or not yet written.
    def fixture_paths
      %w[project/lib/a.rb project state/epics/epic.md children/317dc2c7a3f3/README.md
         children/317dc2c7a3f3/new/dir/x.rb children/317dc2c7a3f3 children/4bfe/Cargo.toml elsewhere/notes.md
         home/a.md children/317dc2c7a3f3-other/a.rb children/317dc2c7a3f3/to_root/a.rb
         children/317dc2c7a3f3/to_sibling/a.rb children/317dc2c7a3f3/../4bfe/a.rb
         children/317dc2c7a3f3/sub/../b.rb children/4bfe/ children/317dc2c7a3f3/].map { File.join(@base, _1) } << @base
    end

    # Bounds hold landings, so each layer is compared with them over where the path really lands.
    def landed(path) = Lain::Landing.of(path, cwd: lease).first

    describe "#bounds" do
      it "reads the project and the read roots, writes the project, and runs the project's build output" do
        bounds = policy.bounds

        expect([File.join(root, "a.rb"), File.join(spill, "x"), File.join(home, "a")].map { bounds.read?(_1) })
          .to eq([true, true, false])
        expect([File.join(root, "a.rb"), File.join(spill, "x")].map { bounds.write?(_1) }).to eq([true, false])
        expect(bounds.exec?(File.join(root, "target", "debug", "deps", "x-1f2e"))).to be(true)
      end

      it "holds nothing on the Null" do
        expect(described_class::Null.instance.bounds).to eq(Lain::Sensitivity::Bounds::NONE)
      end
    end

    describe ".bounds_for" do
      it "lends a leased worker its own checkout to write, and the session's reads, and no sibling's" do
        bounds = described_class.bounds_for(policy, leased)

        expect([File.join(lease, "a.rb"), File.join(root, "a.rb"), File.join(spill, "x"),
                File.join(sibling, "a.rb")].map { bounds.read?(_1) }).to eq([true, true, true, false])
        expect([File.join(lease, "a.rb"), File.join(root, "a.rb")].map { bounds.write?(_1) }).to eq([true, false])
      end

      it "writes where an unleased worker stands, beside the project" do
        here = Lain::WorkerEnv.new(cwd: File.join(@base, "elsewhere"), env: {})
        bounds = described_class.bounds_for(policy, here)

        expect([File.join(@base, "elsewhere", "a"), File.join(root, "a")].map { bounds.write?(_1) })
          .to eq([true, true])
      end

      it "runs the project's build output from a leased worker, and none of the checkout's own" do
        bounds = described_class.bounds_for(policy, leased)

        expect([root, lease].map { bounds.exec?(File.join(_1, "target", "debug", "x")) }).to eq([true, false])
      end

      it "answers the bounds the worker's environment carries, narrower than its own" do
        narrow = Lain::Sensitivity::Bounds.of(reads: [lease], writes: [File.join(lease, "lib")])
        bounds = described_class.bounds_for(policy, leased.with(bounds: narrow))

        expect(bounds).to eq(narrow)
        expect([File.join(root, "a.rb"), File.join(lease, "a.rb")].map { bounds.read?(_1) }).to eq([false, true])
        expect(bounds.write?(File.join(lease, "a.rb"))).to be(false)
      end

      it "answers the bounds the worker's environment carries, and no wider" do
        wide = Lain::Sensitivity::Bounds.of(reads: [root, sibling], writes: [lease, sibling])
        bounds = described_class.bounds_for(policy, leased.with(bounds: wide))

        expect(bounds).to eq(wide)
        expect(bounds.read?(File.join(spill, "x"))).to be(false)
      end
    end

    it "answers a confined policy's reads as its bounds do, for every path in the fixture set" do
      bounds = described_class.bounds_for(policy, leased)
      confined = policy.confined(bounds)

      expect(fixture_paths.map { !confined.outside?(_1, cwd: lease) })
        .to eq(fixture_paths.map { bounds.read?(landed(_1)) })
    end

    describe "writes" do
      let(:bounds) { described_class.bounds_for(policy, leased) }
      let(:scope) { Lain::Session::Confined.new(worker_env: leased.with(bounds:), reminder: "") }
      let(:guard) do
        Lain::Middleware::ConfineToScope.new(scope: Data.define(:current).new(current: scope),
                                             wording: Lain::Middleware::ConfineToScope::LEASE)
      end

      def let_through?(name, input)
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)
        env = { effect:, tool: nil, context: Lain::Session.new(worker_env: leased) }
        !guard.call(env) { _1.merge(result: Lain::Tool::Result.ok("ran")) }.fetch(:result).is_error
      end

      it "agree across the confined policy, the session's scope and its write and cd guard" do
        wanted = fixture_paths.map { bounds.write?(landed(_1)) }
        confined = policy.confined(bounds)

        expect(fixture_paths.map { !confined.writes_outside?(_1, cwd: lease) }).to eq(wanted)
        expect(fixture_paths.map { scope.holds?(_1) }).to eq(wanted)
        expect(fixture_paths.map { let_through?("write_file", { "path" => _1, "content" => "x" }) }).to eq(wanted)
        expect(fixture_paths.map { let_through?("bash", { "command" => "ls", "cwd" => _1 }) }).to eq(wanted)
      end
    end

    it "is built once, through Bounds, wherever lib/ holds an agent's directories" do
      sites = Dir[File.expand_path("../../../lib/**/*.rb", __dir__)].select { File.read(_1).include?("Roots.of(") }

      expect(sites.map { File.basename(_1) }).to eq(["policy.rb"])
      expect(File.read(sites.first).scan("Roots.of(").size).to eq(1)
    end
  end
end

RSpec.describe "the sensitivity policy contract" do
  let(:contract_sensitivity) do
    Lain::Sensitivity.new(home: "/home/tester", cwd: "/home/tester/project", rules: Lain::Sensitivity::Rules.empty)
  end

  context "with Policy" do
    include_examples "a sensitivity policy", lacks: %i[policy outside? writes_outside?],
                                             policy_factory: -> { Lain::Sensitivity::Policy.new(sensitivity: contract_sensitivity) }
  end

  context "with Confined" do
    include_examples "a sensitivity policy",
                     own: %i[policy outside? writes_outside?],
                     policy_factory: lambda {
                       Lain::Sensitivity::Policy.new(sensitivity: contract_sensitivity)
                                                .confined(Lain::Sensitivity::Bounds.of(writes: [Dir.pwd]))
                     }
  end

  context "with Null" do
    include_examples "a sensitivity policy", swallows: true,
                                             lacks: %i[policy outside? writes_outside?],
                                             policy_factory: -> { Lain::Sensitivity::Policy::Null.instance }
  end
end
