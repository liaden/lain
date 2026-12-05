# frozen_string_literal: true

# A model only ever sees placeholders for the person and the box, so the paths
# and text it writes into a tool call carry them back. The call must reach the
# tool with the real values.
RSpec.describe Lain::Middleware::RestoreIdentity do
  subject(:layer) { described_class.new(identity:) }

  let(:identity) do
    Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => "/home/alice", "USER" => "alice" },
                                                 git: ->(_) {}, hostname: "wonder")
  end

  def call(input, name: "read_file") = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name:, input:)

  def reached(effect)
    seen = nil
    layer.call({ effect:, context: nil }) { |env| (seen = env.fetch(:effect)) && env }
    seen
  end

  it "hands the tool the real path for a placeholder" do
    expect(reached(call({ "path" => "/home/<lain:user>/dev/app/README.md" })).input)
      .to eq({ "path" => "/home/alice/dev/app/README.md" })
  end

  it "restores file contents the model writes back" do
    effect = call({ "path" => "/home/<lain:user>/notes.txt", "content" => "notes live in /home/<lain:user>/notes\n" },
                  name: "write_file")

    expect(reached(effect).input["content"]).to eq("notes live in /home/alice/notes\n")
  end

  # An input is not only flat strings: a JSON content or an edit list nests
  # them, and every string leaf is restored wherever it sits.
  it "restores every string leaf of a nested input, and leaves other values alone" do
    input = { "edits" => [{ "old" => "<lain:user>@<lain:host>", "new" => "x" }], "limit" => 3,
              "deep" => { "on" => true } }

    expect(reached(call(input, name: "edit_file")).input)
      .to eq({ "edits" => [{ "old" => "alice@wonder", "new" => "x" }], "limit" => 3, "deep" => { "on" => true } })
  end

  it "restores the call inside an approval wrapper" do
    wrapped = Lain::Effect::Approval.new(effect: call({ "path" => "/home/<lain:user>/a" }))

    expect(reached(wrapped).effect.input).to eq({ "path" => "/home/alice/a" })
  end

  describe "the tools whose input cannot leave the box" do
    let(:local) do
      %i[ReadFile WriteFile EditFile Grep Glob ListFiles AstSearch AstDump FileSymbols TestPattern
         GitShow].map { Lain::Tools.const_get(_1).allocate.name }
    end

    it "are the real tools by their real names" do
      expect(described_class::LOCAL_TOOLS).to eq(local.to_set)
    end

    it "have every placeholder restored" do
      expect(local.map { reached(call({ "text" => "by <lain:user> on <lain:host>" }, name: _1)).input["text"] })
        .to all(eq("by alice on wonder"))
    end
  end

  it "leaves a bare placeholder in a command, and restores the home path beside it" do
    command = "curl -A 'probe (<lain:user>@local)' -o /home/<lain:user>/out https://example.test"

    expect(reached(call({ "command" => command }, name: "bash")).input["command"])
      .to eq("curl -A 'probe (<lain:user>@local)' -o /home/alice/out https://example.test")
  end

  it "restores only paths for every other tool, one it has never seen included" do
    others = %w[bash memory_write todo_write ask_human subagent send_message epic_write improvement_write beacon
                read_file2 READ_FILE]
    input = { "deep" => [{ "text" => "<lain:user> in /home/<lain:user>/dev" }] }

    expect(others.map { reached(call(input, name: _1)).input })
      .to all(eq({ "deep" => [{ "text" => "<lain:user> in /home/alice/dev" }] }))
  end

  describe "the tools whose input is a request" do
    let(:outbound) { %i[WebFetch WebSearch].map { Lain::Tools.const_get(_1).allocate.name } }

    it "are the real tools by their real names" do
      expect(described_class::OUTBOUND_TOOLS).to eq(outbound.to_set)
    end

    it "have nothing restored, wrapped in an approval or not" do
      effects = outbound.map { call({ "url" => "x.test", "q" => "/home/<lain:user>/a <lain:user>" }, name: _1) }
      wrapped = effects.map { Lain::Effect::Approval.new(effect: _1) }

      expect([effects, wrapped].flatten.map { reached(_1) }).to eq([effects, wrapped].flatten)
    end
  end

  it "restores an approval-wrapped call by the tool it wraps" do
    inner = %w[bash write_file].map { call({ "text" => "<lain:user>" }, name: _1) }
    wrapped = inner.map { Lain::Effect::Approval.new(effect: _1) }

    expect(wrapped.map { reached(_1).effect.input["text"] }).to eq(["<lain:user>", "alice"])
  end

  # A model that copies a restored path back drops the placeholder for the account name, so it
  # writes a home that exists only on the box it was shown a stand-in for.
  describe "a copied-back /home/lain/ path" do
    subject(:layer) { described_class.new(identity:, file_facts: facts) }

    let(:facts) { Lain::FileFacts::LIVE }
    let(:home) { Dir.mktmpdir("restore-home").tap { FileUtils.mkdir_p("#{_1}/dev") && FileUtils.touch("#{_1}/dev/x") } }
    let(:identity) do
      Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => home, "USER" => "alice" },
                                                   git: ->(_) {}, hostname: "wonder")
    end

    after { FileUtils.rm_rf(home) }

    it "is read from the real home when that path exists and /home/lain does not" do
      expect(reached(call({ "path" => "/home/lain/dev/x" })).input).to eq({ "path" => "#{home}/dev/x" })
    end

    it "is repaired inside an approval wrapper" do
      wrapped = Lain::Effect::Approval.new(effect: call({ "path" => "/home/lain/dev/x" }))

      expect(reached(wrapped).effect.input).to eq({ "path" => "#{home}/dev/x" })
    end

    it "is repaired for a write whose parent directory exists" do
      effect = call({ "path" => "/home/lain/dev/new.rb", "content" => "/home/lain/dev/x" }, name: "write_file")

      expect(reached(effect).input).to eq({ "path" => "#{home}/dev/new.rb", "content" => "/home/lain/dev/x" })
    end

    it "is left alone for a write whose parent directory is missing" do
      effect = call({ "path" => "/home/lain/nowhere/new.rb" }, name: "write_file")

      expect(reached(effect)).to equal(effect)
    end

    it "is left alone for a read of a path that does not exist under the real home" do
      effect = call({ "path" => "/home/lain/dev/missing" })

      expect(reached(effect)).to equal(effect)
    end

    it "is repaired in the working directory a bash call names" do
      effect = call({ "cwd" => "/home/lain/dev", "command" => "ls /home/lain/dev" }, name: "bash")

      expect(reached(effect).input).to eq({ "cwd" => "#{home}/dev", "command" => "ls /home/lain/dev" })
    end

    it "is repaired when the path is /home/lain itself" do
      expect(reached(call({ "path" => "/home/lain" }, name: "list_files")).input).to eq({ "path" => home })
    end

    it "is left alone when the account only starts with lain" do
      effect = call({ "path" => "/home/lainx/dev/x" })

      expect(reached(effect)).to equal(effect)
    end

    context "when /home/lain exists on the box" do
      let(:facts) { instance_double(Lain::FileFacts::Live, exist?: true) }

      it "reaches the tool unchanged" do
        effect = call({ "path" => "/home/lain/dev/x" })

        expect(reached(effect)).to equal(effect)
      end
    end
  end

  it "passes a call that names no placeholder through as the same object" do
    effect = call({ "path" => "/srv/app/a.rb" })

    expect(reached(effect)).to equal(effect)
  end
end
