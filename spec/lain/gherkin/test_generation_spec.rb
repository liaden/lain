# frozen_string_literal: true

require "tmpdir"

# Approved Criteria -> the `gherkin-tests` skill scaffold, rendered and
# dispatched through a REAL {Lain::Skill::RoleSpawn} to `test_engineer` over a
# {Lain::Provider::Mock} -- the role_spawn_spec pattern, so this spec doubles
# as proof the shipped `gherkin-tests/skill.md` actually loads and renders.
#
# Tests go where the project's layout says: the prompt names the exact target
# path the layout mirrors from the subject, and afterwards the call reports
# whether the child created or changed that file and what the guard says of it.
RSpec.describe Lain::Gherkin::TestGeneration do
  let(:layout_mini) { File.expand_path("../../fixtures/projects/layout_mini", __dir__) }
  let(:store) { Lain::Dag::Factory.store }
  let(:parent) { Lain::Dag::Factory.timeline(store:) }
  let(:child_context) { Lain::Context.new(model: "child-model", max_tokens: 256) }
  let(:guard) { Lain::TestLayout::Guard.new(layout: Lain::Config.test_layout(root:, paths: Lain::Paths.new), root:) }
  let(:target) { "spec/unit/models/order_spec.rb" }

  # test_engineer's only-set (role/catalog.rb) -- the union it attenuates from
  # must hold every tool the role names.
  let(:union) do
    Lain::Toolset.new([
                        Lain::Tools::ReadFile.new, Lain::Tools::ListFiles.new, Lain::Tools::Glob.new,
                        Lain::Tools::Grep.new, Lain::Tools::EditFile.new, Lain::Tools::WriteFile.new,
                        Lain::Tools::TodoWrite.new, Lain::Tools::Bash.new
                      ])
  end
  let(:catalog) { Lain::Skill::Catalog.load }
  let(:renderer) { Lain::Skill::Renderer.new(catalog:, slots:) }
  let(:criteria) do
    Lain::Gherkin::Criteria.parse(<<~MD)
      ```gherkin
      Scenario: the widget renders
        Given a mounted widget
        When it renders
        Then the markup is present

      # rubric
      Scenario: the widget feels right
        Given a mounted widget
        Then a human judges the feel
      ```
    MD
  end

  let(:all_rubric_criteria) do
    Lain::Gherkin::Criteria.parse(<<~MD)
      ```gherkin
      # rubric
      Scenario: the widget feels right
        Given a mounted widget
        Then a human judges the feel
      ```
    MD
  end

  around do |example|
    Dir.mktmpdir do |root|
      FileUtils.cp_r(File.join(layout_mini, "."), root)
      trust_project(root)
      @root = root
      @slots = Lain::Prompt::Slots.load(root:)
      example.run
    end
  end

  attr_reader :slots, :root

  def mock(*responses) = Lain::Provider::Mock.new(responses:)

  def role_spawn(provider:)
    Lain::Skill::RoleSpawn.new(roles: Lain::Config::Roles.empty,
                               toolchain: Lain::Prompt::Toolchain::NONE, provider:,
                               context_factory: -> { child_context }, toolset: union, parent:, slots:,
                               tool_middleware: ToolRegistry::UNGUARDED)
  end

  def generation(spawn) = described_class.new(renderer:, role_spawn: spawn, guard:)

  def generate(spawn, with: criteria)
    generation(spawn).call(with, subject: "app/models/order.rb", level: "unit")
  end

  def prompt_of(provider) = provider.last_request.messages.first["content"].first["text"]

  def write(relative, body = "RSpec.describe Order do\nend\n")
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  # A child that writes files as it runs, standing in for a real one's tool calls.
  def child_writing(files)
    lambda do |_role, _mode, _prompt|
      files.each { |relative, body| write(relative, body) }
      Lain::Tool::Result.ok("done")
    end
  end

  it "spawns test_engineer fresh with the mechanical scenario, the layout's framework, and no rubric text" do
    provider = mock(text_response("wrote the spec"))

    generate(role_spawn(provider:))

    # fresh context mode: the child's first message IS the rendered prompt.
    expect(prompt_of(provider)).to include("the widget renders", "Given a mounted widget", "rspec")
    expect(prompt_of(provider)).not_to include("the widget feels right", "a human judges the feel")
    expect(provider.last_request.system.last["text"]).to start_with(slots.render_role(:test_engineer))
  end

  describe "the target path" do
    it "names spec/unit/models/order_spec.rb in the prompt, and reports it missing when the child wrote elsewhere" do
      provider = mock(text_response("wrote spec/models/order_spec.rb"))
      write("spec/models/order_spec.rb")

      record = generate(role_spawn(provider:))

      expect(prompt_of(provider)).to include(target, "app/models/order.rb")
      expect(record).to have_attributes(target:, missing?: true, generated?: false)
      expect(record.verdict.rule).to eq(:missing)
    end

    it "tells a cargo test engineer the tests go in a cfg(test) module inside the subject, not a mirrored file" do
      provider = mock(text_response("wrote the module"))
      cargo = Lain::TestLayout::Guard.new(layout: Lain::TestLayout.preset("cargo"), root:)

      described_class.new(renderer:, role_spawn: role_spawn(provider:), guard: cargo)
                     .call(criteria, subject: "src/meeting.rs", level: "unit")

      expect(prompt_of(provider)).to include("`#[cfg(test)]` module inside `src/meeting.rs`")
      expect(prompt_of(provider)).not_to include("the file this project's test layout mirrors")
    end

    it "tells a cargo test engineer an integration test goes in the named file of the subject's package" do
      provider = mock(text_response("wrote the test"))
      layout = Lain::TestLayout.from({ "preset" => "cargo", "source_roots" => %w[crates/store/src] }, path: nil)
      workspace = Lain::TestLayout::Guard.new(layout:, root:)

      record = described_class.new(renderer:, role_spawn: role_spawn(provider:), guard: workspace)
                              .call(criteria, subject: "crates/store/src/lib.rs", level: "integration",
                                              name: "store-crate")

      expect(record.target).to eq("crates/store/tests/store-crate.rs")
      expect(prompt_of(provider)).to include("`crates/store/tests/store-crate.rs`", "`crates/store/src/lib.rs`")
      expect(prompt_of(provider)).not_to include("mirrors")
    end

    it "refuses before spawning when the layout cannot place the subject's tests" do
      provider = mock(text_response("unused"))

      expect { generation(role_spawn(provider:)).call(criteria, subject: "lib/order.rb", level: "unit") }
        .to raise_error(Lain::TestLayout::Unplaceable, %r{lib/order\.rb})
      expect(provider.call_count).to eq(0)
    end
  end

  # Whether the child did the work is a comparison of the target before and
  # after the spawn, and whether the work is in the right place is the guard's.
  describe "what the child did to the target" do
    it "reads a target the child created, describing the subject, as generated" do
      record = generate(child_writing(target => "RSpec.describe Order do\nend\n"))

      expect(record).to have_attributes(created?: true, changed?: false, generated?: true)
      expect(record.verdict.rule).to eq(:mirrors)
    end

    # Test generation runs before the implementation, so a correctly placed
    # test for a class that does not exist yet is the expected outcome.
    it "counts a correctly placed test written before its class as generated" do
      record = generation(child_writing("spec/unit/models/refund_spec.rb" => "RSpec.describe Refund do\nend\n"))
               .call(criteria, subject: "app/models/refund.rb", level: "unit")

      expect(record).to have_attributes(created?: true, generated?: true)
      expect(record.verdict.rule).to eq(:no_source)
    end

    # The target is the generation's own declaration, so a new file inside an
    # existing module is not mistaken for a split sibling of the module's test.
    it "counts a test at its own target, describing the module the new file extends, as generated" do
      nested = "spec/unit/models/order/hello_spec.rb"
      record = generation(child_writing(nested => "RSpec.describe Order do\nend\n"))
               .call(criteria, subject: "app/models/order/hello.rb", level: "unit")

      expect(record).to have_attributes(target: nested, created?: true, generated?: true)
      expect(record.verdict.rule).to eq(:no_source)
    end

    it "does not count a target written with the wrong subject, and carries the guard's refusal" do
      record = generate(child_writing(target => "RSpec.describe OrderRecord do\nend\n"))

      expect(record).to have_attributes(created?: true, generated?: false)
      expect(record.verdict.rule).to eq(:elsewhere)
    end

    it "reads a pre-existing target the child left alone while writing a sibling as not generated" do
      write(target, "RSpec.describe Order do\n  it(\"old\") { }\nend\n")

      record = generate(child_writing("spec/unit/models/order_new_spec.rb" => "RSpec.describe Order do\nend\n"))

      expect(record).to have_attributes(created?: false, changed?: false, missing?: false, generated?: false)
    end

    it "reads a pre-existing target the child added to as changed and generated" do
      write(target, "RSpec.describe Order do\nend\n")

      record = generate(child_writing(target => "RSpec.describe Order do\n  it(\"totals\") { }\nend\n"))

      expect(record).to have_attributes(created?: false, changed?: true, generated?: true)
    end
  end

  it "returns a record wrapping the child's result, the criteria digest, and the rubric split" do
    record = generate(role_spawn(provider: mock(text_response("wrote the spec"))))

    expect(record.result).to be_ok
    expect(record.result.content).to eq("wrote the spec")
    expect(record.criteria_digest).to eq(criteria.digest)
    expect(record.rubric_scenarios.map(&:name)).to eq(["the widget feels right"])
    expect(record.rubric_scenarios.first).to be_a(Lain::Gherkin::Scenario)
  end

  it "is Ractor-shareable in every field it adds" do
    record = generate(child_writing(target => "RSpec.describe Order do\nend\n"))

    expect([record.criteria_digest, record.target, record.rubric_scenarios, record.before, record.after,
            record.verdict]).to all(be_deeply_frozen)
  end

  it "refuses naming the digest, spawning nothing, when every scenario is rubric-flagged" do
    provider = mock(text_response("unused"))

    expect { generate(role_spawn(provider:), with: all_rubric_criteria) }
      .to raise_error(Lain::Error, /#{Regexp.escape(all_rubric_criteria.digest)}/)
    expect(provider.call_count).to eq(0)
  end

  # What a stopped earlier test engineer left, in the shape the red step hands over: whoever reads the record
  # has already masked it, so this prompt quotes it as given.
  describe "a previous attempt's findings" do
    let(:findings) { Data.define(:stop, :last_text, :answered) }
    let(:asked) { Data.define(:question, :answer) }
    let(:probe) { "The toolchain probe found cargo 1.100.0; clippy-driver is not yet confirmed." }

    def prompted(previous, draft: nil, subject: "app/models/order.rb")
      provider = mock(text_response("wrote the spec"))
      generation(role_spawn(provider:)).call(criteria, subject:, level: "unit", previous:, draft:)
      prompt_of(provider)
    end

    def stopped(last_text: probe, answered: [asked.new(question: "Which toolchain?", answer: "The pinned one.")])
      findings.new(stop: "its run stopped (quota): weekly limit reached", last_text:, answered:)
    end

    def section(prompt) = prompt[/^## Your previous attempt\n.*\z/m]

    it "carries the previous attempt's stop, its last text, and the questions it asked with their answers" do
      expect(section(prompted(stopped))).to include("quota", "> #{probe}", "Which toolchain?", "The pinned one.")
    end

    it "says the last text is the earlier test engineer's own" do
      expect(section(prompted(stopped))).to include("the earlier test_engineer wrote")
    end

    it "cuts an oversize last text to a bound, and says the quote was cut" do
      text = section(prompted(stopped(last_text: "z" * 200_000)))

      expect(text.bytesize).to be < 10_000
      expect(text).to include("cut at #{described_class::MAX_QUOTE}")
    end

    it "keeps only the newest answered questions, and says how many it left out" do
      many = Array.new(described_class::MAX_ANSWERED + 3) { asked.new(question: "question #{_1}", answer: "a#{_1}") }
      text = section(prompted(stopped(answered: many)))

      expect(text).to include("question #{described_class::MAX_ANSWERED + 2}", "3 earlier")
      expect(text).not_to include("question 2\n")
    end

    it "cuts an oversize stop to a bound with a note, and caps the whole section" do
      many = Array.new(described_class::MAX_ANSWERED) { asked.new(question: "q" * 50_000, answer: "a" * 50_000) }
      stopped_at = findings.new(stop: "s" * 50_000, last_text: "z" * 200_000, answered: many)
      text = section(prompted(stopped_at))

      expect(text).to include("cut at #{described_class::MAX_LINE}",
                              "This section is cut at #{described_class::MAX_SECTION}")
      expect(text).not_to include("s" * (described_class::MAX_LINE + 1), "a" * (described_class::MAX_EXCHANGE + 1))
      expect(text.size).to be <= described_class::MAX_SECTION + 200
    end

    it "keeps the last text and the guidance when the questions push the section past its cap" do
      many = Array.new(described_class::MAX_ANSWERED) { asked.new(question: "q" * 50_000, answer: "a" * 50_000) }
      text = section(prompted(stopped(answered: many)))

      expect(text).to include("This section is cut at", "> #{probe}", "Use what it found")
    end

    it "adds nothing for a first attempt" do
      expect(prompted(nil)).not_to include("## Your previous attempt")
    end

    describe "an uncommitted draft the earlier attempt left at the target" do
      let(:draft) { "RSpec.describe Order do\n  # half done\nend\n" }

      before { skip("walks through /proc/self/fd, which this platform lacks") unless File.directory?("/proc/self/fd") }

      def left(bytes = draft) = ->(path) { bytes if path == target }

      it "puts the file at the target with the same bytes, and names it as the earlier attempt's, unreviewed" do
        text = section(prompted(stopped, draft: left))

        expect(File.read(File.join(root, target))).to eq(draft)
        expect(text).to include("An earlier test_engineer left `#{target}` uncommitted", "unreviewed")
      end

      it "carries a draft with no previous attempt record, and nothing without a reader" do
        text = section(prompted(nil, draft: left))
        expect(File.read(File.join(root, target))).to eq(draft)
        expect(text).to include("`#{target}`", "unreviewed")
        FileUtils.rm_f(File.join(root, target))

        prompted(stopped)
        expect(File).not_to exist(File.join(root, target))
      end

      it "asks only for the target" do
        asked = []
        prompted(stopped, draft: ->(path) { (asked << path) && nil })

        expect(asked).to eq([target])
      end

      it "leaves out a draft the layout guard refuses" do
        text = section(prompted(stopped, draft: left("this is not ruby (\n")))

        expect(File).not_to exist(File.join(root, target))
        expect(text).not_to include("unreviewed")
      end

      it "carries a draft for a class that does not exist yet, as a new test is written before its class" do
        text = section(prompted(stopped, draft: left("RSpec.describe Nope do\nend\n")))

        expect(File.read(File.join(root, target))).to eq("RSpec.describe Nope do\nend\n")
        expect(text).to include("unreviewed")
      end

      # The guard is frozen, so a spy stands in front of it and passes everything else through.
      def spying_on_check(&block)
        Class.new(SimpleDelegator) { define_method(:check, &block) }.new(guard)
      end

      def drafted_through(watching, bytes = draft)
        provider = mock(text_response("wrote the spec"))
        described_class.new(renderer:, role_spawn: role_spawn(provider:), guard: watching)
                       .call(criteria, subject: "app/models/order.rb", level: "unit", previous: stopped,
                                       draft: left(bytes))
        prompt_of(provider)
      end

      it "judges the draft as the declared target" do
        seen = []
        drafted_through(spying_on_check { |*args, **kw| (seen << kw) && guard.check(*args, **kw) })

        expect(seen.first).to eq(declared: target)
      end

      it "carries nothing, and does not raise, when the guard's check raises" do
        [SystemStackError, ArgumentError, NoMethodError].each do |error|
          text = section(drafted_through(spying_on_check { |*| raise error }))

          expect(File).not_to exist(File.join(root, target))
          expect(text).not_to include("unreviewed")
        end
      end

      it "carries nothing for a draft nested too deeply to read" do
        text = section(prompted(stopped, draft: left("RSpec.describe Order do\n#{"[" * 50_000}#{"]" * 50_000}\nend\n")))

        expect(File).not_to exist(File.join(root, target))
        expect(text).not_to include("unreviewed")
      end

      it "never overwrites a file already at the target, and says nothing of a draft" do
        write(target, "already here\n")
        text = section(prompted(stopped, draft: left))

        expect(File.read(File.join(root, target))).to eq("already here\n")
        expect(text).not_to include("unreviewed")
      end

      it "counts a draft the child left as it was as the child's work, and the guard still judges it" do
        provider = mock(text_response("looks right as it is"))
        record = generation(role_spawn(provider:)).call(criteria, subject: "app/models/order.rb", level: "unit",
                                                                  previous: stopped, draft: left)

        expect([record.created?, record.generated?, record.before]).to eq([true, true, nil])
      end

      it "names a target holding backticks in a fence with more of them than it holds" do
        name = "app/models/a``b.rb"
        text = section(prompted(stopped, draft: ->(_path) { "RSpec.describe Nope do\nend\n" }, subject: name))

        expect(text).to include("``` spec/unit/models/a``b_spec.rb ```")
      end

      it "names the target on one line, cut at a bound" do
        name = "app/models/#{"x" * 120}/#{"y" * 120}.rb"
        text = section(prompted(stopped, draft: ->(_path) { "RSpec.describe Nope do\nend\n" }, subject: name))

        expect(text).to include("(cut at #{described_class::MAX_LINE}")
      end
    end

    describe "a draft that could not be carried because the platform has no /proc/self/fd" do
      let(:unavailable) { ->(_path) { Lain::Isolation::Worktree::Draft::UNAVAILABLE } }

      it "tells the test engineer, in a sentence, that this platform could not check for an earlier draft" do
        text = section(prompted(stopped, draft: unavailable))

        expect(text).to include("could not check for an earlier test_engineer draft")
        expect(File).not_to exist(File.join(root, target))
      end

      it "tells it even when no attempt record was kept" do
        expect(section(prompted(nil,
                                draft: unavailable))).to include("could not check for an earlier test_engineer draft")
      end

      it "carries nothing, and says nothing, when the walk itself finds nothing to open its steps through" do
        stub_const("Lain::Isolation::Worktree::Draft::DESCRIPTORS", File.join(root, "no-such-descriptors"))
        text = section(prompted(stopped, draft: ->(path) { "RSpec.describe Order do\nend\n" if path == target }))

        expect(File).not_to exist(File.join(root, target))
        expect(text).not_to include("unreviewed")
      end
    end
  end
end
