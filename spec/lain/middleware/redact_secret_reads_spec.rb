# frozen_string_literal: true

require "fileutils"
require "openssl"
require "stringio"
require "tmpdir"

# A surface whose own rendering blows up mid-park: `adjudicate` unwinds and
# never returns, so neither the approval branch nor the masking branch runs.
# Kept out of the RSpec block (Lint/ConstantDefinitionInBlock), the shape
# `ApprovalSpecSupport` already uses.
module RedactSpecSupport
  # `outstanding:` is accepted and discarded, but cannot be renamed to the
  # unused-argument underscore: it is a KEYWORD, so the name is the duck.
  class RaisingQueue
    def adjudicate(_effect, _context, outstanding: nil) # rubocop:disable Lint/UnusedMethodArgument
      raise IOError, "surface died"
    end
  end

  # A journal that refuses one kind of entry and keeps everything else, so the
  # failure record a refused write degrades into can be read back.
  class RefusingJournal
    def initialize(entries, refuses:)
      @entries = entries
      @refuses = refuses
    end

    def <<(entry)
      raise IOError, "journal closed" if entry.is_a?(@refuses)

      @entries << entry
    end
  end

  # A queue that RETURNS -- so a guard gated on `adjudicate` having returned
  # would call the read decided -- but whose settled pending cannot answer.
  # This is the case that separates "the call came back" from "a verdict was
  # reached", and only the second is safe to skip the mask on.
  class BrokenVerdict
    def adjudicate(_effect, _context, outstanding: nil) # rubocop:disable Lint/UnusedMethodArgument
      Object.new.tap { |verdict| def verdict.approved? = raise(NoMethodError, "not a pending") }
    end
  end
end

# The read side of the secret boundary: unreleased regions are masked out of a
# `read_file` result on the way OUT of the tool phase, so bytes nobody agreed to
# send never exist above the middleware -- never in an Event, never in a digest,
# never in the prompt-cache prefix.
#
# Almost every example drives the REAL {Lain::Tools::ReadFile} as the downstream
# app, over a real file, against a real Session, Ledger and Queue. That is not
# thoroughness for its own sake: the read-set claims below ("a masked read does
# not satisfy the edit contract") are only true if ReadFile's own
# `record_read` -- which runs BELOW this middleware and records a COMPLETE read
# -- is accounted for. A spec that drove a bare session with no ReadFile under
# it would go green while production stayed broken, which is exactly the shape
# this chunk keeps finding.
RSpec.describe Lain::Middleware::RedactSecretReads, :seam do
  subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:) }

  let(:identity) { Lain::Sensitivity::Secrets::Identity.new(pairs: []) }

  # Literal, never sliced from the detector's own tables: a fixture built out of
  # the constant it is meant to pin cannot fail when that constant is wrong.
  let(:api_key) { "sk-ant-api03-QZ9vK2mR7xT4wL8nB3jH6yD1sA5fG0pE" }
  let(:one_secret) { "API_KEY=#{api_key}\n" }
  let(:dotenv) do
    "API_KEY=#{api_key}\n" \
      "DATABASE_PASSWORD=hunter2SecretValue\n" \
      "SESSION_SECRET=correct-horse-battery-staple\n"
  end
  let(:ordinary) { "x = 1\nDEBUG = true\nNote: this is important\n" }

  let(:dir) { @dir }
  let(:ledger) { Lain::Sensitivity::Ledger.new }
  let(:journal_io) { StringIO.new }
  let(:queue_journal) { Lain::Journal.new(io: journal_io) }
  # 0.1s, so "a surface that never answers" costs the suite a tenth of a second
  # rather than the queue's five-minute human window. 0.01 flaked about 1 run
  # in 50 under a loaded box; this buys ten times the margin for the same
  # apparent speed, since the whole file spends well under a second here.
  let(:queue) { Lain::Approval::Parked::Queue.new(journal: queue_journal, timeout: 0.1) }
  let(:journal) { [] }
  let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: {})) }
  # The downstream app IS the real tool, so its `record_read` lands below this
  # middleware exactly as it does in a live dispatch.
  let(:asked_call) { a_call }

  around do |example|
    Dir.mktmpdir { |made| @dir = made and example.run }
  end

  def write(name, content)
    File.join(dir, name).tap { |path| File.write(path, content) }
  end

  def effect(path, name: "read_file", tool_use_id: "tu_1")
    Lain::Effect::ToolCall.new(tool_use_id:, name:, input: { "path" => path })
  end

  # Through a real Stack, so the Env wrapping production does is exercised
  # rather than a bare Hash that happens to answer the same messages.
  def stack = Lain::Middleware::Stack.new([middleware])

  def dispatch(effect, subject_stack: stack, tool: Lain::Tools::ReadFile.new, call: asked_call)
    Lain::CallContext.within(call) do
      subject_stack.call({ effect:, context: session, call_context: call }) do |inner|
        invocation = Lain::Tool::Invocation.new(tool_use_id: inner.fetch(:effect).tool_use_id,
                                                context: inner.fetch(:context))
        inner.merge(result: tool.call(inner.fetch(:effect).input, invocation))
      end
    end
  end

  # A read whose pending a sibling fiber answers, or -- with no block -- one
  # nobody ever answers, which the queue's window denies.
  def read(path, tool_use_id: "tu_1", &answer)
    Sync do |task|
      run = task.async { dispatch(effect(path, tool_use_id:)) }
      answer&.call(queue)
      run.wait
    end
  end

  def approve(queue) = queue.dequeue.approve(surface: "spec")

  def source_masks(kind) = journal.grep(Lain::Telemetry::SourceMasked).select { _1.kind == kind }

  def redactions = source_masks(:file)

  def memory_masks = source_masks(:memory)

  def releases = journal.grep(Lain::Telemetry::ReadReleased)

  def decisions = journal_records(journal_io, "answer")

  def parks = journal_records(journal_io, "park")

  shared_context "with a chat's guard stack" do
    let(:chronicle) do
      instance_double(Lain::CLI::Chronicle, record_journal: queue_journal,
                                            instrumentation: Lain::Agent::Instrumentation.new(journal: queue_journal))
    end
    let(:toolset) { Lain::Toolset.new([Lain::Tools::ReadFile.new]) }

    def board
      paths = Lain::Paths.new(env: { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "state") })
      project = Lain::Project.new(root: dir, cwd: dir, kind: :project, detected_by: :git)
      Lain::CLI::Wiring::BoardBuild.for(
        human: Lain::CLI::Human.new(kind: :terminal),
        chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "m", toolset:, project:, paths:,
        verdict: Lain::CLI::Wiring::BoardBuild.shell_verdict(project:, paths: Lain::Paths.new)
      ).bind_session(session)
    end
  end

  describe "masking what nobody has released" do
    it "removes the region's bytes and stands a placeholder in their place" do
      path = write("notes.txt", one_secret)

      content = read(path).fetch(:result).content

      expect(content).not_to include(api_key)
      expect(content).to include("<redacted:1>")
    end

    it "keeps the surrounding structure, so a masked dotenv is still legible as one" do
      path = write(".env", dotenv)

      content = read(path).fetch(:result).content

      expect(content).to include("API_KEY=", "DATABASE_PASSWORD=", "SESSION_SECRET=")
      expect(content).not_to include(api_key, "hunter2SecretValue", "correct-horse-battery-staple")
    end

    # The ordinal is what makes three masked regions three DISTINCT
    # placeholders. It is not the region's length: a length would disclose how
    # long the secret is, which is a fact about the secret.
    it "numbers each masked region so the model can tell them apart" do
      path = write(".env", dotenv)

      content = read(path).fetch(:result).content

      expect(content).to include("<redacted:1>", "<redacted:2>", "<redacted:3>")
    end

    # The format and the walk that applies it belong to the region model, not to
    # this middleware: a survey's projection masks the same bytes the same way,
    # and a second copy of either is how the two arms drift on what a masked
    # region looks like. The literals above stay literal on purpose -- they are
    # what would catch a change to the shared rendering.
    it "renders the region model's own placeholder, with no second copy of the format here" do
      path = write("notes.txt", one_secret)

      content = read(path).fetch(:result).content

      expect(content).to include(format(Lain::Sensitivity::Regions::PLACEHOLDER, 1))
      expect(described_class.const_defined?(:PLACEHOLDER, false)).to be(false)
    end

    # The entropy detector reaches each full 64-character line of a key, and not
    # a short last one, so a mask built from those runs leaked the tail of half
    # the 3072-bit keys `openssl genrsa` writes (PKCS#8, whose last line is 24
    # characters). A real key, chosen so its last line is one the entropy
    # detector alone does not see -- the precondition is asserted, so this
    # cannot pass on a key that never exercised the gap.
    it "masks every line of an RSA key between BEGIN and END" do
      pem = Enumerator.produce { OpenSSL::PKey::RSA.generate(3072).private_to_pem }.lazy.take(24)
                      .find { |candidate| Lain::Sensitivity::Regions.detect(candidate.lines[-2]).empty? }
      expect(pem).to be_a(String)
      body = pem.lines[1..-2].map(&:chomp)
      path = write("deploy.pem", pem)

      content = read(path).fetch(:result).content

      expect(body.select { |line| content.include?(line) }).to be_empty
    end

    # read_file refuses a UTF-16 file behind a byte order mark as not text, so what reaches masking is
    # UTF-16 with none, which reads as valid UTF-8.
    [Encoding::UTF_16LE, Encoding::UTF_16BE].each do |order|
      it "masks a credential in #{order} with no byte order mark" do
        path = File.join(dir, "settings.txt").tap { File.binwrite(_1, one_secret.encode(order)) }

        content = read(path).fetch(:result).content

        expect(content.b).not_to include(api_key.encode(order).b)
        expect(content.b).to start_with("API_KEY=<redacted:1>\n".encode(order).b)
      end
    end

    it "leaves a file with no regions byte-identical, and parks nothing" do
      path = write("plain.rb", ordinary)

      content = read(path).fetch(:result).content

      expect(content).to eq(ordinary)
      expect(queue.to_a).to be_empty
    end

    # A blob read from a ref is a file's bytes under the path the call names, so it parks as read_file does.
    it "masks a git_show blob nobody released, after asking for it" do
      blob = ->(_input, _invocation) { Lain::Tool::Result.ok(one_secret) }
      shown = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "git_show",
                                         input: { "ref" => "main", "path" => "settings.txt" })

      content = Sync { dispatch(shown, tool: blob) }.fetch(:result).content

      expect(content).not_to include(api_key)
      expect(parks.size).to eq(1)
    end
  end

  # A whole-file unmask grant on a command is consent to read the file contained with its masks lifted, never a
  # release of its regions to the model, so a read_file it covers is masked without asking.
  describe "a file a human's unmask grant on a command released whole" do
    let(:file) { write("whisper.h", dotenv) }
    let(:containment) do
      Lain::Confine::Sandbox::Containment::Deferred.new(unmasks: ->(_root) { [file] }) do
        Lain::Confine::Sandbox::Containment::ABLE
      end
    end
    let(:queue) { Lain::Approval::Parked::Queue.new(journal: queue_journal, timeout: 0.1, containment:) }

    # A contained run of the command that failed on the file it typed, so the retry's row names the unmask grant.
    def failed_contained(call, context)
      queue.ran_contained(call.tool_use_id, requester: Lain::Approval::Parked::Queue.identity_for.name,
                                            tool: call.name, input: call.input, cwd: Lain::Session.cwd_of(context))
      queue.contained_failed(call.tool_use_id)
    end

    def grep_context(command)
      parsed = Lain::Shell::Parse.new.call(command)
      named = Lain::Shell::Named.from(parsed, cwd: dir, home: File.join(dir, "home"))
      scan = Lain::Approval::Disclosure::Scanner.new(Lain::Sensitivity.new(home: File.join(dir, "home"), cwd: dir))
      held = Lain::Approval::Disclosure.of(named, cwd: dir, scan:)
      SimpleDelegator.new(session).tap { |context| context.define_singleton_method(:disclosure) { held } }
    end

    # Through the board's asking rung, which writes the release into the ledger as the human answers.
    def answered_unmask(command, requester: nil)
      asking = Lain::Approval::Escalation::Releasing.new(Lain::Approval::Escalation::Surfaces.new(queue), ledger:)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_g", name: "bash", input: { "command" => command })
      Sync do |task|
        run = task.async do
          Lain::CallContext.within(requester ? a_child_call(requester:) : a_call) do
            context = grep_context(command)
            failed_contained(call, context)
            asking.call(call, context)
          end
        end
        task.with_timeout(1) { queue.dequeue }
            .decide(Lain::Approval::Verdict::Approve.new, surface: "spec", authority: :human)
        run.wait
      end
    end

    it "does not ask again, and keeps every region masked" do
      answered_unmask("grep -n API #{File.basename(file)}")

      content = read(file).fetch(:result).content

      expect(parks.size).to eq(1)
      expect(content).not_to include(api_key)
      expect(content).to include("<redacted:1>", described_class::Trailer::REASONS.fetch(:released))
    end

    def read_as(requester)
      Sync { dispatch(effect(file), call: a_child_call(requester:)) }.fetch(:result).content
    end

    it "is checked under the reading child's name, not the main chat's" do
      answered_unmask("grep -n API #{File.basename(file)}")

      read_as("researcher")

      expect(parks.size).to eq(2)
    end

    it "covers a child's read of a file released to that child" do
      answered_unmask("grep -n API #{File.basename(file)}", requester: "researcher")

      content = read_as("researcher")

      expect(parks.size).to eq(1)
      expect(content).to include(described_class::Trailer::REASONS.fetch(:released))
    end

    it "leaves another requester asked after the releasing one read the file" do
      answered_unmask("grep -n API #{File.basename(file)}")
      read(file)

      read_as("researcher")

      expect(parks.size).to eq(2)
    end

    it "asks again for another requester" do
      answered_unmask("grep -n API #{File.basename(file)}", requester: "researcher")

      read(file)

      expect(parks.size).to eq(2)
    end

    it "asks again once the file changed" do
      answered_unmask("grep -n API #{File.basename(file)}")
      File.write(file, "#{dotenv}EXTRA=1\n")

      read(file)

      expect(parks.size).to eq(2)
    end

    it "asks again for a file too large to have been scanned whole" do
      big = write("big.h", dotenv.ljust(Lain::Approval::Disclosure::Scanner::CAP + 1, "x"))
      ledger.release_files([[big, Lain::Canonical.digest_bytes(File.binread(big))]], authority: :human,
                                                                                     requester: "agent")

      read(big)

      expect(parks.size).to eq(1)
    end

    it "asks again for a git_show blob of the file" do
      answered_unmask("grep -n API #{File.basename(file)}")
      blob = ->(_input, _invocation) { Lain::Tool::Result.ok(dotenv) }
      shown = Lain::Effect::ToolCall.new(tool_use_id: "tu_b", name: "git_show",
                                         input: { "ref" => "main", "path" => file })

      Sync { dispatch(shown, tool: blob) }

      expect(parks.size).to eq(2)
    end
  end

  # A ref's blob of a file is ruled on under its own key, so no ruling on it reaches the file, and what the
  # records name is the file a human knows.
  describe "a git_show blob of a file" do
    let(:file) { write("settings.txt", one_secret) }

    def shown(path, content: one_secret, tool_use_id: "tu_1", &answer)
      blob = ->(_input, _invocation) { Lain::Tool::Result.ok(content) }
      call = Lain::Effect::ToolCall.new(tool_use_id:, name: "git_show", input: { "ref" => "main", "path" => path })
      Sync do |task|
        run = task.async { dispatch(call, tool: blob) }
        answer&.call(queue)
        run.wait
      end
    end

    it "is masked again without asking once declined, while a read_file of the file still asks" do
      shown(file) { |q| q.dequeue.deny(surface: "spec") }
      again = shown(file, tool_use_id: "tu_2").fetch(:result).content

      expect(again).not_to include(api_key)
      expect(parks.size).to eq(1)
      read(file, tool_use_id: "tu_3")
      expect(parks.size).to eq(2)
      expect(redactions.map(&:key).uniq).to eq([file])
    end

    it "says it timed out on its next read, while a read_file of the file still asks" do
      shown(file)
      again = shown(file, tool_use_id: "tu_2").fetch(:result).content

      expect(again).to include(described_class::Trailer::REASONS.fetch(:timed_out))
      expect(parks.size).to eq(1)
      read(file, tool_use_id: "tu_3")
      expect(parks.size).to eq(2)
    end

    it "releases the blob and not the file, and its record names the file" do
      content = shown(file) { approve(queue) }.fetch(:result).content

      expect(content).to eq(one_secret)
      expect(releases.map(&:path)).to eq([file])
      read(file, tool_use_id: "tu_2")
      expect(parks.size).to eq(2)
    end

    context "when a value lain knows is all it holds" do
      subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, secrets:) }

      let(:secrets) do
        Lain::Sensitivity::Secrets::Source.new(child_env:, history: Lain::Sensitivity::HistoryLiterals::Null)
      end
      let(:child_env) do
        Lain::Exec::ChildEnv.new(pass: %w[DATABASE_URL], env: { "DATABASE_URL" => "postgres://app:hunter2xyz@db/app" })
      end

      it "journals the blob's mask and the file's apart" do
        known = write("deploy.txt", "pw=hunter2xyz\n")
        shown(known, content: "pw=hunter2xyz\n")
        read(known, tool_use_id: "tu_2")

        expect(redactions.map(&:key)).to eq([known, known])
      end
    end
  end

  describe "the release path" do
    it "returns the whole file when the pending is approved" do
      path = write("notes.txt", one_secret)

      content = read(path) { |q| approve(q) }.fetch(:result).content

      expect(content).to eq(one_secret)
    end

    it "releases the approved regions to the ledger" do
      path = write("notes.txt", one_secret)
      digest = Lain::Sensitivity::Regions.detect(one_secret).first.digest

      read(path) { |q| approve(q) }

      expect(ledger.released?(path, digest)).to be(true)
    end

    # The other half of "an unreleased region renders as a placeholder": a
    # RELEASED one renders as its real bytes, in the same file, in the same
    # read. That is what makes partial approval fall out of the design rather
    # than needing a mechanism, and it is the only shape that can tell masking
    # the unreleased regions from masking every region found.
    it "shows a released region's real bytes beside the masked ones" do
      path = write(".env", dotenv)
      ledger.release(path, [Lain::Sensitivity::Regions.detect(dotenv)[1]])

      content = read(path).fetch(:result).content

      expect(content).to include("hunter2SecretValue")
      expect(content).not_to include(api_key, "correct-horse-battery-staple")
      expect(content).to include("<redacted:1>", "<redacted:2>")
    end

    it "needs no pending at all once every region is released" do
      path = write("notes.txt", one_secret)
      read(path) { |q| approve(q) }

      second = read(path, tool_use_id: "tu_2")

      expect(second.fetch(:result).content).to eq(one_secret)
      expect(queue.to_a).to be_empty
    end

    # `withheld_in` hands the ledger `complete: true`, and that literal is a
    # CLAIM this middleware makes about its own scan: it refuses content it
    # could not fully read, and sets no size cap, so anything reaching the
    # ledger really was seen whole.
    #
    # The claim is what licenses the RECONCILE inside `outstanding` -- dropping
    # the releases for regions the file no longer holds. Say `false` and the
    # returned value is identical, every existing example stays green, and the
    # only difference is that a release outlives the bytes it was granted for:
    # approve a secret, let the file stop holding it, and the approval is still
    # sitting there when those exact bytes come back. Delete-then-restore is the
    # shape, and it sends the secret with nobody asked.
    #
    # `Sensitivity::Ledger`'s own spec covers what `complete:` MEANS. This is
    # the call site that decides which value it gets, and nothing pinned it.
    it "lets a release die with the bytes it was granted for" do
      path = write("notes.txt", one_secret)
      digest = Lain::Sensitivity::Regions.detect(one_secret).first.digest
      read(path) { |q| approve(q) }

      # The file stops holding that secret. This read is what reconciles.
      File.write(path, "DATABASE_PASSWORD=hunter2SecretValue\n")
      read(path, tool_use_id: "tu_2")

      expect(ledger.released?(path, digest)).to be(false)
    end

    it "so the same secret restored later is asked about again, not sent" do
      path = write("notes.txt", one_secret)
      read(path) { |q| approve(q) }
      File.write(path, "DATABASE_PASSWORD=hunter2SecretValue\n")
      read(path, tool_use_id: "tu_2")

      File.write(path, one_secret)
      content = read(path, tool_use_id: "tu_3").fetch(:result).content

      expect(content).not_to include(api_key)
      expect(content).to include("<redacted:1>")
    end

    # Fail-closed, inherited from the queue rather than reimplemented here.
    it "falls toward masking when nobody ever answers" do
      path = write("notes.txt", one_secret)

      content = read(path).fetch(:result).content

      expect(content).not_to include(api_key)
      expect(ledger.released?(path, Lain::Sensitivity::Regions.detect(one_secret).first.digest)).to be(false)
    end

    it "masks on a denial, and releases nothing" do
      path = write("notes.txt", one_secret)

      content = read(path) { |q| q.dequeue.deny(surface: "spec") }.fetch(:result).content

      expect(content).not_to include(api_key)
      expect(ledger).to be_empty
    end
  end

  describe "the edit contract a masked read must not satisfy" do
    let(:edit) { Lain::Tools::EditFile.new }

    def edit_call(path)
      edit.call({ "path" => path, "old_string" => "x = 1", "new_string" => "x = 2" },
                Lain::Tool::Invocation.new(tool_use_id: "tu_e", context: session))
    end

    # The content is what a model that saw the masked projection would send
    # back: the placeholder, not the secret.
    def write_call(path)
      Lain::Tools::WriteFile.new.call({ "path" => path, "content" => "API_KEY=<redacted:1>\n" },
                                      Lain::Tool::Invocation.new(tool_use_id: "tu_w", context: session))
    end

    it "refuses an edit after a masked read, naming the masking rather than a read that happened" do
      path = write("notes.txt", "x = 1\n#{one_secret}")
      read(path)

      expect { edit_call(path) }
        .to raise_error(Lain::Tool::ContractViolation, /read only in part/)
    end

    it "still reports the file as read, so the refusal is not the never-read one" do
      path = write("notes.txt", "x = 1\n#{one_secret}")
      read(path)

      expect(session.read?(path)).to be(false)
      expect(session.partially_read?(path)).to be(true)
    end

    it "allows the edit when every region was released during the read" do
      path = write("notes.txt", "x = 1\n#{one_secret}")
      read(path) { |q| approve(q) }

      expect { edit_call(path) }.not_to raise_error
      expect(session.read?(path)).to be(true)
    end

    # Worse than the edit case and for a different reason: a write replaces the
    # WHOLE file with what the model holds, and what the model holds is the
    # projection. So the secret is not clobbered by other bytes, it is replaced
    # on disk by the literal string `<redacted:1>` and gone.
    it "refuses a write_file over a masked file, which would replace the secret with its placeholder" do
      path = write("notes.txt", one_secret)
      read(path)

      expect { write_call(path) }.to raise_error(Lain::Tool::ContractViolation, /read only in part/)
      expect(File.read(path)).to eq(one_secret)
    end

    it "allows the write once every region was released during the read" do
      path = write("notes.txt", one_secret)
      read(path) { |q| approve(q) }

      expect { write_call(path) }.not_to raise_error
    end

    # write_file's contract is narrower than edit_file's -- it lets a CREATE
    # through over a nonexistent path -- and the masked guard must not close
    # that, which it cannot: a path that was read is a path that exists.
    it "still lets a create through over a path nothing has read" do
      expect { write_call(File.join(dir, "brand_new.txt")) }.not_to raise_error
    end

    it "leaves an ordinary file's complete read exactly as it was" do
      path = write("plain.rb", ordinary)
      read(path)

      expect(session.read?(path)).to be(true)
      expect(session.partially_read?(path)).to be(false)
    end
  end

  describe "what it journals" do
    let(:three) do
      "ALPHA_TOKEN=#{api_key}\n" \
        "BETA_TOKEN=ghp_ZK1mQ8vR3xT5wL9nB2jH7yD4sA6fG0pEqW1z\n" \
        "GAMMA_TOKEN=AKIAIOSFODNN7EXAMPLE\n"
    end

    it "records one SourceMasked carrying how many were found and how many were already released" do
      path = write(".env", three)
      regions = Lain::Sensitivity::Regions.detect(three)
      ledger.release(path, [regions.first])

      read(path)

      expect(redactions).to contain_exactly(
        an_object_having_attributes(key: path, regions: 3, released: 1, tool_use_id: "tu_1")
      )
    end

    describe "a read through a link" do
      let(:real) { write(".env", "API_KEY=#{api_key}\nDATABASE_PASSWORD=hunter2SecretValue\n") }
      let(:link) { File.join(dir, "plan.md").tap { File.symlink(real, _1) } }

      it "journals the mask under where the link leads, so a fold of it reads the same live and resumed" do
        read(link)

        expect(redactions.map(&:key)).to eq([File.realpath(real)])
      end

      it "journals the release under where the link leads" do
        read(link) { |q| approve(q) }

        expect(releases.map(&:path)).to eq([File.realpath(real)])
      end
    end

    it "names the detector arms of the regions it masked, in region order" do
      path = write("notes.txt",
                   "token: ghp_ZK1mQ8vR3xT5wL9nB2jH7yD4sA6fG0pEqW1z\nsalt Xk3mQ9vR2tY7wP4nL8bZc5dF1gH6jS0a\n")

      read(path)

      expect(redactions).to contain_exactly(have_attributes(arms: %w[prefix entropy]))
    end

    # One line per state transition, not per call -- `Session#record_read`'s own
    # rule, which this seam has to match. A line per read would make a masked
    # file journal ten times over a read/edit loop where an unmasked one
    # journals once, i.e. noisiest exactly where the loop is.
    it "records one line however often a loop re-reads the same masked file" do
      path = write("notes.txt", one_secret)

      3.times { |n| read(path, tool_use_id: "tu_#{n}") }

      expect(redactions.length).to eq(1)
    end

    it "records again once the file grows a region nobody has ruled on" do
      path = write("notes.txt", one_secret)
      read(path)
      File.write(path, "#{one_secret}DATABASE_PASSWORD=hunter2SecretValue\n")

      read(path, tool_use_id: "tu_2")

      expect(redactions.length).to eq(2)
    end

    it "records nothing when nothing was masked" do
      read(write("plain.rb", ordinary))

      expect(redactions).to be_empty
    end

    # An approved read withheld nothing, so there is no redaction to record. What
    # says a secret was sent is its own record: the approval's decision names no
    # file and no count, and a `source_masked` would resume the file as masked.
    it "records a release rather than a redaction when the human approved the whole file" do
      read(write("notes.txt", one_secret)) { |q| approve(q) }

      expect(redactions).to be_empty
      expect(releases.length).to eq(1)
    end

    it "records a human's release with its count, its file and the call it answered" do
      path = write(".env", "API_KEY=#{api_key}\nDATABASE_PASSWORD=hunter2SecretValue\n")

      read(path, tool_use_id: "tu_env") { |q| approve(q) }

      expect(releases).to contain_exactly(
        an_object_having_attributes(path:, regions: 2, tool_use_id: "tu_env", requester: "agent", surface: "spec")
      )
    end

    # The count is what THIS read released, from the snapshot it parked on: a
    # region released before the read was not this read's to send.
    it "counts only the regions this read released, not those released before it" do
      path = write(".env", three)
      ledger.release(path, [Lain::Sensitivity::Regions.detect(three).first])

      read(path) { |q| approve(q) }

      expect(releases).to contain_exactly(an_object_having_attributes(regions: 2))
    end

    it "records no release when the human refused" do
      read(write("notes.txt", one_secret)) { |q| q.dequeue.deny(surface: "spec") }

      expect(releases).to be_empty
    end

    it "keeps the released bytes out of the release record" do
      read(write("notes.txt", one_secret)) { |q| approve(q) }

      expect(releases.map(&:to_journal).to_s).not_to include(api_key)
    end

    # Evidence must not cost the read it describes: the release has happened,
    # so a journal that refuses the write still hands the model its file. Nor
    # may the loss be silent, since the secret went out: it degrades into the
    # journal's own failure record, naming what it stood in for.
    it "returns the released file and records the failure when the journal refuses the release" do
      path = write("notes.txt", one_secret)
      refusing = RedactSpecSupport::RefusingJournal.new(journal, refuses: Lain::Telemetry::ReadReleased)
      subject_stack = Lain::Middleware::Stack.new([described_class.new(identity:, ledger:, queue:, journal: refusing)])

      carried = Sync do |task|
        run = task.async { dispatch(effect(path), subject_stack:) }
        approve(queue)
        run.wait
      end

      expect(carried.fetch(:result).content).to eq(one_secret)
      expect(journal).to contain_exactly(
        a_hash_including("type" => "journal_error", "entry_class" => "Lain::Telemetry::ReadReleased",
                         "error" => "IOError: journal closed")
      )
    end

    # `Effect::ToolCall` coerces a missing id to "", which the record refuses.
    it "returns the released file and records the failure when the release record cannot be built" do
      path = write("notes.txt", one_secret)

      content = read(path, tool_use_id: "") { |q| approve(q) }.fetch(:result).content

      expect(content).to eq(one_secret)
      expect(releases).to be_empty
      expect(journal).to contain_exactly(
        a_hash_including("type" => "journal_error", "entry_class" => "Lain::Telemetry::ReadReleased",
                         "error" => /\AArgumentError: tool_use_id must name the released call/)
      )
    end

    it "keeps the released bytes out of the failure record" do
      read(write("notes.txt", one_secret), tool_use_id: "") { |q| approve(q) }

      expect(journal.to_s).not_to include(api_key)
    end

    # The record describes ONE read. `unreleased` is snapshotted before the
    # park and the ledger moves during it -- `ReadFile` is parallel_safe?, so a
    # sibling read of the same file can be approved while this one waits. A
    # `released` re-asked of the ledger afterwards reports what the RUN believes
    # now, not what this read sent, and lands a false count inside the guard
    # meant to keep it honest.
    it "counts what THIS read rendered, not what a sibling released while it waited" do
      path = write("notes.txt", one_secret)

      Sync do |task|
        denied = task.async { dispatch(effect(path, tool_use_id: "tu_denied")) }
        approved = task.async { dispatch(effect(path, tool_use_id: "tu_approved")) }
        queue.dequeue.deny(surface: "spec")
        queue.dequeue.approve(surface: "spec")
        [denied, approved].each(&:wait)
      end

      # The denied read masked its one region and sent nothing, so it released
      # NONE of what it found -- whatever the approving sibling did next.
      expect(redactions).to contain_exactly(
        an_object_having_attributes(tool_use_id: "tu_denied", regions: 1, released: 0)
      )
    end

    it "keeps the masked bytes out of the journal entirely" do
      read(write("notes.txt", one_secret))

      expect(redactions.map(&:to_journal).to_s).not_to include(api_key)
      expect(journal_io.string).not_to include(api_key)
    end
  end

  # One queue serves the whole fleet, so the CALL names who is asking, through
  # the context, exactly as a child's gate does. A read guard that never named
  # the child left every child's release reading as the parent's own.
  describe "a release asked for a child" do
    let(:asked_call) { a_child_call(requester: "researcher") }

    it "names the child on the park and the release, and the park on the decision" do
      read(write("notes.txt", one_secret)) { |q| approve(q) }

      expect(parks).to contain_exactly(a_hash_including("subject" => a_hash_including("requester" => "researcher",
                                                                                      "tool_use_id" => "tu_1")))
      expect(decisions).to contain_exactly(a_hash_including("park_id" => parks.first["park_id"]))
      expect(releases).to contain_exactly(an_object_having_attributes(requester: "researcher"))
    end

    # A gated file is asked about twice for one call: at the path gate, then at
    # the release. So a call's id is not unique to one park, and each answer
    # names the park it closes.
    it "parks twice under one call's id behind a path gate, and each decision follows its own park" do
      sensitivity = Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: "/home/nobody", cwd: dir))
      gate = Lain::Middleware::Gate.new(policy: asking_ladder(queue), sensitivity:, denial: "denied %<name>s")
      gated = Lain::Middleware::Stack.new([middleware, gate])
      env = { effect: effect(write(".env", one_secret), tool_use_id: "tu_env"), tool: Lain::Tools::ReadFile.new,
              context: session }

      Sync do |task|
        run = task.async do
          gated.call(env) do |inner|
            invocation = Lain::Tool::Invocation.new(tool_use_id: "tu_env", context: inner.fetch(:context))
            inner.merge(result: Lain::Tools::ReadFile.new.call(inner.fetch(:effect).input, invocation))
          end
        end
        2.times { approve(queue) }
        run.wait
      end

      approvals = Lain::Journal.records(journal_io.string.lines).select { %w[park answer].include?(_1["type"]) }.to_a
      expect(approvals.map { |record| record["type"] }).to eq(%w[park answer park answer])
      expect(approvals.map { |record| record["park_id"] }.uniq.size).to eq(2)
      expect(releases).to contain_exactly(an_object_having_attributes(tool_use_id: "tu_env", surface: "spec"))
    end

    # The context is wrapped, never replaced: the read-set the mask lands on is
    # still the reading worker's own session.
    it "still records a refused child's mask on the reading session" do
      path = write("notes.txt", one_secret)

      read(path) { |q| q.dequeue.deny(surface: "spec") }

      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
    end
  end

  describe "what it leaves alone" do
    it "passes an unguarded tool's result through untouched" do
      path = write("notes.txt", one_secret)
      carried = dispatch(effect(path, name: "list_files"),
                         tool: Lain::Tools::ReadFile.new)

      expect(carried.fetch(:result).content).to eq(one_secret)
      expect(queue.to_a).to be_empty
    end

    it "passes a digest listing through raw, with no release asked" do
      sums = "87a760f0e59750fc3c04a887a562c415784bdd55fd442b604230dea3587eb2ce  downloads/ami.zip\n" \
             "fa39a630d203fd86c87d4a1f5d1e88a4  downloads/ami.zip\n"
      path = write("SHA256SUMS", sums)

      expect(read(path).fetch(:result).content).to eq(sums)
      expect(parks).to be_empty
    end

    # The failing path is SECRET-SHAPED on purpose. A failed read carries a
    # message, not file bytes -- but the message quotes the path, so a
    # middleware that scanned error results would detect a region in its own
    # refusal, park a pending over a file that does not exist, and hand back a
    # masked `Tool::Result.ok` in place of the error. The model would read
    # "success" for a read that failed.
    it "passes an error result through untouched, since a failed read taught the model nothing" do
      carried = Sync { dispatch(effect(File.join(dir, "#{api_key}.txt"))) }

      expect(carried.fetch(:result)).to be_error
      expect(queue.to_a).to be_empty
      expect(redactions).to be_empty
    end
  end

  # `Tool::Result#content` is a String or an Array of provider content blocks.
  # `read_file` only ever produces a String today, so the Array arm is decided
  # deliberately rather than left to a `to_s` that would corrupt a legitimate
  # result: every block whose text this can read is masked, and a result holding
  # any block it CANNOT read is refused outright rather than forwarded.
  #
  # There is no partial-detection arm left. An earlier edition masked what it
  # understood, passed the rest through, and told the ledger the detection was
  # INCOMPLETE -- which is fail-open, since the part it passed through is the
  # part that would carry the secret out. Refusing instead is what lets
  # `withheld_in` tell the ledger `complete: true` truthfully.
  describe "a result carrying content blocks rather than a String" do
    let(:blocks) { [{ "type" => "text", "text" => one_secret }, { "type" => "text", "text" => "tail\n" }] }

    def block_dispatch(path, content = blocks)
      Sync do
        stack.call({ effect: effect(path), context: session }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok(content))
        end
      end
    end

    it "masks each text block and leaves the shape of the result alone" do
      content = block_dispatch(write("notes.txt", one_secret)).fetch(:result).content

      expect(content.first["text"]).to include("<redacted:1>")
      expect(content.first["text"]).not_to include(api_key)
      expect(content[1]).to eq(blocks.last)
      expect(blocks.first["text"]).to eq(one_secret)
    end

    # Every spelling of "this block is text". Each of these was silently
    # UNSCANNED before, and an unscanned result has no regions, and a result
    # with no regions takes the early return -- so the secret went to the model
    # unmasked with nobody asked. Fail-open, in the class whose job is the
    # opposite.
    [["a bare String element", ->(secret) { [secret] }],
     ["a Symbol text key", ->(secret) { [{ type: "text", text: secret }] }]].each do |(shape, build)|
      it "masks text arriving as #{shape}" do
        content = block_dispatch(write("notes.txt", one_secret), build.call(one_secret)).fetch(:result).content

        expect(content.to_s).not_to include(api_key)
        expect(content.to_s).to include("<redacted:1>")
      end
    end

    # A block this cannot read cannot be vouched for, so the result is withheld
    # rather than passed through with the unreadable part intact. Loud and
    # inconvenient on purpose: whoever first returns image blocks from a guarded
    # tool has to decide what masking means for them.
    it "refuses a result carrying a block it cannot scan, rather than sending it" do
      image = [{ "type" => "text", "text" => one_secret },
               { "type" => "image", "source" => { "data" => "iVBORw0KGgo=" } }]

      result = block_dispatch(write("notes.txt", one_secret), image).fetch(:result)

      expect(result).to be_error
      expect(result.content).to include("cannot scan")
      expect(result.content).not_to include(api_key)
    end

    # `Ledger#outstanding` RECONCILES -- it drops the releases for regions the
    # file no longer holds -- and that is sound only over a scan that saw
    # everything. A refused result saw nothing it could vouch for, so the ledger
    # must not be asked at all: asking would forget a release for a region
    # nobody looked at, and re-prompt for an already-approved secret forever.
    # The refusal therefore has to come BEFORE the ledger call, which is an
    # ordering no assertion about the returned Result can see.
    #
    # The unseen region is a real one detected from other bytes, not a fake
    # digest: the claim is about what the ledger does with a release it holds,
    # and a digest no detector ever produced could not be reconciled away by any
    # implementation.
    it "never reconciles the ledger off a view it refused" do
      path = write("notes.txt", one_secret)
      elsewhere = Lain::Sensitivity::Regions.detect("DATABASE_PASSWORD=hunter2SecretValue\n").first
      ledger.release(path, [elsewhere])
      unscannable = [{ "type" => "image", "source" => { "data" => "iVBORw0KGgo=" } }]

      block_dispatch(path, unscannable)

      expect(ledger.released?(path, elsewhere.digest)).to be(true)
    end
  end

  # Every abnormal exit from the await. ReadFile recorded a COMPLETE read below
  # this middleware before the park began, and the masked set has no removal, so
  # a path that leaves here without a verdict is editable forever -- the control
  # failing OPEN, which is the one direction it exists to prevent. No bytes
  # leak on any of these; the read-set is what breaks.
  describe "an await that never produces a verdict" do
    let(:edit) { Lain::Tools::EditFile.new }
    let(:raising_queue) { RedactSpecSupport::RaisingQueue.new }

    def edit_call(path)
      edit.call({ "path" => path, "old_string" => "x = 1", "new_string" => "x = 2" },
                Lain::Tool::Invocation.new(tool_use_id: "tu_e", context: session))
    end

    it "records the mask when the surface raises out of the await" do
      path = write("notes.txt", "x = 1\n#{one_secret}")
      raising = described_class.new(identity:, ledger:, queue: raising_queue, journal:)

      Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([raising])) }

      expect(session.read?(path)).to be(false)
      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
      expect { edit_call(path) }.to raise_error(Lain::Tool::ContractViolation, /read only in part/)
    end

    # `Async::Stop` is not a StandardError, so no rescue anywhere sees it --
    # only the `ensure` does. This is the Ctrl-C path: the requester is stopped
    # while parked and the pending is abandoned.
    it "records the mask when the parked fiber is stopped outright" do
      path = write("notes.txt", "x = 1\n#{one_secret}")

      Sync do |task|
        run = task.async { dispatch(effect(path)) }
        # Let the read reach the park before stopping it.
        task.sleep(0.02)
        run.stop
        run.wait
      rescue Async::Stop
        nil
      end

      expect(session.read?(path)).to be(false)
      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
    end

    # The mask must be gated on a VERDICT, not on `adjudicate` having returned.
    # A guard written the easier way -- set the flag as soon as the call comes
    # back -- passes every other example in this group and fails open here.
    it "records the mask when the call returns but the verdict cannot be read" do
      path = write("notes.txt", "x = 1\n#{one_secret}")
      broken = described_class.new(identity:, ledger:, queue: RedactSpecSupport::BrokenVerdict.new, journal:)

      Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([broken])) }

      expect(session.read?(path)).to be(false)
      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
      expect { edit_call(path) }.to raise_error(Lain::Tool::ContractViolation, /read only in part/)
    end

    it "answers an error result rather than escaping into the ToolRunner" do
      path = write("notes.txt", one_secret)
      raising = described_class.new(identity:, ledger:, queue: raising_queue, journal:)

      carried = Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([raising])) }

      expect(carried.fetch(:result)).to be_error
      expect(carried.fetch(:result).content).to include("could not be checked")
    end

    # A raise escaping here leaves the turn with a tool_use no tool_result
    # answers, which wedges the state machine at awaiting_tools. The bytes must
    # not come back either: a read this class could not finish checking is one
    # whose secrets it cannot vouch for.
    it "never hands back the unchecked bytes when it fails" do
      path = write("notes.txt", one_secret)
      raising = described_class.new(identity:, ledger:, queue: raising_queue, journal:)

      carried = Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([raising])) }

      expect(carried.fetch(:result).content).not_to include(api_key)
    end
  end

  # Re-asking cannot produce a different answer without a human doing something
  # the model cannot prompt for, and each re-ask costs another full timeout
  # window. Left unremembered, a model told to re-read a denied file turns one
  # refusal into an unbounded series of five-minute stalls.
  describe "a decision it has already been given" do
    it "parks only once for the same unreleased regions, however often the file is read" do
      path = write("notes.txt", one_secret)

      3.times { |n| read(path, tool_use_id: "tu_#{n}") { |q| q.dequeue.deny(surface: "spec") if n.zero? } }

      expect(decisions.length).to eq(1)
    end

    it "still masks on every one of those reads" do
      path = write("notes.txt", one_secret)
      read(path) { |q| q.dequeue.deny(surface: "spec") }

      content = read(path, tool_use_id: "tu_2").fetch(:result).content

      expect(content).not_to include(api_key)
      expect(content).to include("<redacted:1>")
    end

    # A timeout is a decline for the queue's own reason -- an unattended gate
    # refuses -- so it must not be re-asked either.
    it "treats an unanswered window as an answer, not as a question still open" do
      path = write("notes.txt", one_secret)

      2.times { |n| read(path, tool_use_id: "tu_#{n}") }

      expect(decisions.length).to eq(1)
    end

    it "masks a child stack's read of the same file without a new prompt" do
      path = write("notes.txt", one_secret)
      read(path) { |q| q.dequeue.deny(surface: "spec") }
      child = described_class.new(identity:, ledger:, queue:, journal:)

      content = dispatch(effect(path, tool_use_id: "tu_2"), subject_stack: Lain::Middleware::Stack.new([child]),
                                                            call: a_child_call(requester: "kid"))
                .fetch(:result).content

      expect([decisions.length, content]).to match([1, include("<redacted:1>")])
    end

    # Keyed by (path, digest), not by digest -- {Sensitivity::Ledger}'s own
    # rule, for its own reason. The identical bytes in two files are not the
    # same secret, so a "no" about one must not silently answer for the other:
    # that would mask the second file's regions without anyone ever being shown
    # the question, which is the same one-decision-travels failure the ledger
    # keys by path to prevent.
    it "does not let a decline at one path answer for the same bytes at another" do
      denied = write("denied.env", one_secret)
      other = write("other.env", one_secret)
      read(denied) { |q| q.dequeue.deny(surface: "spec") }

      read(other, tool_use_id: "tu_2") { |q| q.dequeue.deny(surface: "spec") }

      expect(decisions.length).to eq(2)
    end

    # A region nobody has been asked about yet is a NEW question, even at a path
    # where an earlier one was denied.
    it "asks again when the file grows a region nobody has ruled on" do
      path = write("notes.txt", one_secret)
      read(path) { |q| q.dequeue.deny(surface: "spec") }
      File.write(path, "#{one_secret}DATABASE_PASSWORD=hunter2SecretValue\n")

      read(path, tool_use_id: "tu_2") { |q| q.dequeue.deny(surface: "spec") }

      expect(decisions.length).to eq(2)
    end
  end

  describe "the trailer on a masked read" do
    it "says what was withheld, that the file is readable, and to tell the user which file" do
      path = write("notes.txt", one_secret)

      content = read(path) { |q| q.dequeue.deny(surface: "spec") }.fetch(:result).content

      expect(content).to end_with(
        "1 region is masked as <redacted:1>. The file is readable; " \
        "the release was declined. Tell the user which file you need unmasked."
      )
    end

    # Scenario: a postponed call does not invite a retry
    it "says a held release was postponed and waits for a human, and asks about the file again on the next read" do
      path = write("notes.txt", one_secret)
      hold = Lain::Approval::Verdict::Hold.new(note: "after lunch")

      content = read(path) { |q| q.dequeue.decide(hold, surface: "spec", authority: :human) }.fetch(:result).content
      read(path, tool_use_id: "tu_2") { |q| q.dequeue.deny(surface: "spec") }

      expect(content).to include("1 region is masked as <redacted:1>", "postponed", "the release waits for a human",
                                 "Tell the user which file you need unmasked.")
      expect(content).not_to include("declined", "asks again", "do not send it again")
      expect(decisions.length).to eq(2)
    end

    it "counts every withheld region" do
      path = write(".env", dotenv)

      content = read(path) { |q| q.dequeue.deny(surface: "spec") }.fetch(:result).content

      expect(content).to include("3 regions are masked as <redacted:1> to <redacted:3>.")
    end

    it "says a lapsed release timed out rather than was declined, and that a human may still release it" do
      path = write("notes.txt", one_secret)

      content = read(path).fetch(:result).content

      expect(content).to include("the release timed out", "a human may still release", "the release waits for a human",
                                 "Tell the user which file you need unmasked.")
      expect(content).not_to include("declined", "do not send it again")
    end

    it "keeps saying so on a later read, which is not asked again" do
      path = write("notes.txt", one_secret)
      read(path)

      content = read(path, tool_use_id: "tu_2").fetch(:result).content

      expect(content).to include("the release timed out")
    end

    it "does not say the human declined when the directory is simply related" do
      classifier = Lain::Sensitivity.new(home: dir, cwd: dir,
                                         rules: Lain::Sensitivity::Rules.from({ "related" => ["~/pitchcraft"] }))
      path = File.join(dir, "pitchcraft", "notes.md").tap do |made|
        FileUtils.mkdir_p(File.dirname(made))
        File.write(made, one_secret)
      end
      related = described_class.new(identity:, ledger:, queue:, journal:, related: classifier)

      content = dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([related])).fetch(:result).content

      expect(content).to include("masked as <redacted:1>", "lies under a related directory", "never released")
      expect(content).not_to include("declined")
      expect(content).not_to include("Tell the user which file you need unmasked")
    end

    it "adds a text block to a result that arrived as blocks" do
      blocks = [{ "type" => "text", "text" => one_secret }]
      path = write("notes.txt", one_secret)

      content = Sync do
        stack.call({ effect: effect(path), context: session }) do |inner|
          inner.merge(result: Lain::Tool::Result.ok(blocks))
        end
      end.fetch(:result).content

      expect(content.last).to include("type" => "text", "text" => include("masked as <redacted:1>"))
    end
  end

  # A real classifier over a real `sensitivity related:` table, with the
  # tmpdir as home, so the entry is written the way a config writes it.
  describe "a read under a related directory" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, related: classifier) }

    let(:classifier) do
      Lain::Sensitivity.new(home: dir, cwd: dir,
                            rules: Lain::Sensitivity::Rules.from({ "related" => ["~/pitchcraft"] }))
    end

    def write_under(name, content)
      File.join(dir, name).tap do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content)
      end
    end

    it "masks every flagged region without parking an approval" do
      path = write_under("pitchcraft/notes.md", one_secret)

      content = read(path).fetch(:result).content

      expect(parks).to be_empty
      expect(content).not_to include(api_key)
      expect(content).to include("<redacted:1>")
    end

    it "calls the file readable and never claims it is inside the project" do
      path = write_under("pitchcraft/notes.md", one_secret)

      content = read(path).fetch(:result).content

      expect(content).to include("The file is readable;")
      expect(content).not_to include("inside the project")
    end

    it "journals the read as redacted with nothing released" do
      path = write_under("pitchcraft/notes.md", one_secret)

      read(path)

      expect(redactions).to contain_exactly(an_object_having_attributes(key: path, regions: 1, released: 0))
      expect(releases).to be_empty
    end

    it "masks a later read of the same file again without asking, and journals it once" do
      path = write_under("pitchcraft/notes.md", one_secret)
      read(path)

      content = read(path, tool_use_id: "tu_2").fetch(:result).content

      expect(content).to include("<redacted:1>")
      expect(parks).to be_empty
      expect(redactions.length).to eq(1)
    end

    it "keeps the related trailer on a later read, never saying the release was declined" do
      path = write_under("pitchcraft/notes.md", one_secret)
      read(path)

      content = read(path, tool_use_id: "tu_2").fetch(:result).content

      expect(content).to include("lies under a related directory")
      expect(content).not_to include("declined", "Tell the user which file you need unmasked")
    end

    it "records the masked read, so an edit over it is refused" do
      path = write_under("pitchcraft/notes.md", one_secret)

      read(path)

      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
    end

    it "still parks an approval for a read outside every related directory" do
      path = write_under("other/notes.md", one_secret)

      read(path) { |q| approve(q) }

      expect(parks.length).to eq(1)
      expect(read(path, tool_use_id: "tu_2").fetch(:result).content).to include(api_key)
    end
  end

  # The policy the board wires, over a real classifier, so the checksums category
  # reaches the mask the way it does in a chat.
  describe "a lockfile the policy calls checksums" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, related: policy) }

    let(:policy) { Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: dir, cwd: dir)) }
    let(:aws_key) { "AKIAZ7QW3RT5YU8IOP2L" }
    let(:url_token) { "t0k3nV4lu3x9" }

    def hex(seed) = OpenSSL::Digest.hexdigest("SHA256", seed)
    def integrity(seed) = "sha512-#{[OpenSSL::Digest.digest("SHA512", seed)].pack("m0")}"

    def gemfile_lock
      checksums = (1..110).map { |n| "  gem#{n} (1.0.#{n}) sha256=#{hex("gem#{n}")}\n" }
      "GEM\n  remote: https://rubygems.org/\n\nCHECKSUMS\n#{checksums.join}\nBUNDLED WITH\n   2.6.2\n"
    end

    def partial(path, offset:, limit:)
      Sync do |task|
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                          input: { "path" => path, "offset" => offset, "limit" => limit })
        task.async { dispatch(call) }.wait
      end
    end

    it "delivers 30 lines of a Gemfile.lock whole, with no release asked and no mask recorded" do
      path = write("Gemfile.lock", gemfile_lock)

      content = partial(path, offset: 10, limit: 30).fetch(:result).content

      expect(content).to include(hex("gem20")).and include(hex("gem30"))
      expect(content).not_to include("redacted")
      expect(parks).to be_empty
      expect(redactions).to be_empty
    end

    it "masks a hinted token in a yarn.lock and parks on it, and leaves the integrity hashes" do
      path = write("yarn.lock", "a@^1.0.0:\n  version \"1.0.0\"\n  integrity #{integrity("a")}\n  " \
                                "token: #{aws_key}\n  integrity #{integrity("b")}\n")

      content = read(path).fetch(:result).content

      expect(content).not_to include(aws_key)
      expect(content).to include("<redacted:1>", integrity("a"), integrity("b"))
      expect(content).not_to include("<redacted:2>")
      expect(parks.size).to eq(1)
    end

    it "masks a credential in a package-lock.json URL and parks on it, and leaves the integrity hash" do
      path = write("package-lock.json", <<~JSON)
        {
          "node_modules/a": {
            "resolved": "https://user:#{url_token}@registry.example/a/-/a-1.0.0.tgz",
            "integrity": "#{integrity("a")}"
          }
        }
      JSON

      content = read(path).fetch(:result).content

      expect(content).not_to include(url_token)
      expect(content).to include("<redacted:1>", integrity("a"))
      expect(content).not_to include("<redacted:2>")
      expect(parks.size).to eq(1)
    end

    # Scenario: a lockfile printed by bash is shown
    it "shows a package-lock.json bash prints, its integrity lines unmasked" do
      entries = %w[a b c].map { |name| %(    "node_modules/#{name}": { "integrity": "#{integrity(name)}" }) }
      write("package-lock.json", "{\n  \"packages\": {\n#{entries.join(",\n")}\n  }\n}\n")
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash",
                                        input: { "command" => "cat package-lock.json" })

      content = Sync { dispatch(call, tool: Lain::Tools::Bash.new) }.fetch(:result).content

      expect(content).to include(integrity("a"), integrity("b"), integrity("c"))
      expect(content).not_to include("redacted")
    end

    it "still masks an uppercase 64-hex value in a file the policy does not call checksums" do
      # Uppercase, because lowercase hex of a digest's width with no hint reads as a digest.
      path = write("notes.txt", "build #{hex("notes").upcase}\n")

      content = read(path).fetch(:result).content

      expect(content).not_to include(hex("notes").upcase)
      expect(parks.size).to eq(1)
    end

    it "leaves a lockfile hash in a grep row, and masks a hinted token in the same row" do
      write("Cargo.lock", "checksum = \"#{hex("serde")}\" token: #{aws_key}\nchecksum = \"#{hex("rand")}\"\n")

      content = Sync do
        dispatch(Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                            input: { "pattern" => "checksum", "path" => "Cargo.lock" }),
                 tool: Lain::Tools::Grep.new).fetch(:result).content
      end

      expect(content).to include(hex("serde"), hex("rand"), "token: <redacted:1>")
      expect(content).not_to include(aws_key)
    end

    describe "a value a checksum key does not name" do
      let(:hinted) do
        { "json token" => ->(v) { "    \"token\": \"#{v}\"," }, "yaml _authToken" => ->(v) { "  _authToken: #{v}" },
          "yaml session" => ->(v) { "  session: #{v}" }, "json api_key" => ->(v) { "  \"api_key\": \"#{v}\"" },
          "yaml private_key" => ->(v) { "  private_key: #{v}" },
          "npmrc _authToken" => ->(v) { "//registry.example/:_authToken=#{v}" },
          "yarn v1 token" => ->(v) { "  token \"#{v}\"" } }
      end
      let(:values) { hinted.keys.to_h { [_1, hex(_1)] } }
      let(:planted) do
        "a@^1.0.0:\n  integrity #{integrity("a")}\n#{hinted.map do |label, line|
          line.call(values[label])
        end.join("\n")}\n"
      end

      it "is masked in a read_file of the lockfile, and the integrity hash is not" do
        content = read(write("yarn.lock", planted)).fetch(:result).content

        expect(values.values.select { content.include?(_1) }).to be_empty
        expect(content).to include(integrity("a"))
      end

      it "is masked in a grep row of the lockfile" do
        write("yarn.lock", planted)

        content = Sync do
          dispatch(Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                              input: { "pattern" => ".", "path" => "yarn.lock" }),
                   tool: Lain::Tools::Grep.new).fetch(:result).content
        end

        expect(values.values.select { content.include?(_1) }).to be_empty
        expect(content).to include(integrity("a"))
      end
    end

    it "keeps an old yarn.lock's sha1 integrity, and masks the same shape under another key" do
      kept = "sha1-#{[OpenSSL::Digest.digest("SHA1", "kept")].pack("m0")}"
      pasted = "sha1-#{[OpenSSL::Digest.digest("SHA1", "pasted")].pack("m0")}"

      content = read(write("yarn.lock", "a@^1.0.0:\n  integrity #{kept}\n  note #{pasted}\n")).fetch(:result).content

      expect(content).to include(kept)
      expect(content).not_to include(pasted)
    end

    describe "a real lockfile" do
      let(:repository) { File.expand_path("../../..", __dir__) }
      let(:lockfiles) do
        { "Gemfile.lock" => File.read(File.join(repository, "Gemfile.lock")),
          "Cargo.lock" => File.read(File.join(repository, "Cargo.lock")),
          "package-lock.json" => <<~JSON,
            {
              "packages": {
                "node_modules/a": {
                  "version": "1.0.0",
                  "resolved": "https://registry.npmjs.org/a/-/a-1.0.0.tgz",
                  "integrity": "#{integrity("a")}"
                }
              }
            }
          JSON
          "go.sum" => "golang.org/x/text v0.3.0 h1:#{[OpenSSL::Digest.digest("SHA256", "text")].pack("m0")}\n" \
                      "golang.org/x/text v0.3.0/go.mod h1:#{[OpenSSL::Digest.digest("SHA256", "mod")].pack("m0")}\n" }
      end

      # In windows, since a real lockfile is over read_file's byte ceiling.
      def windows(path, lines)
        (1..lines).step(250).map { partial(path, offset: _1, limit: 250).fetch(:result) }
      end

      it "reads whole, with no release asked" do
        results = lockfiles.to_h { |name, body| [name, windows(write(name, body), body.lines.size)] }

        expect(results.values.flatten).to all(have_attributes(is_error: false))
        expect(results.select { |_, read| read.any? { _1.content.include?("redacted") } }.keys).to be_empty
        expect(parks).to be_empty
      end
    end

    describe "a read by a worker whose checkout names the directory a secret" do
      let(:policy) do
        root = File.join(dir, "project")
        Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: dir, cwd: root, root:))
      end
      let(:other) { File.join(dir, "other") }
      let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: other, env: {})) }

      it "keeps the entropy arm, as the gate keeps the file gated" do
        FileUtils.mkdir_p(File.join(other, "secrets"))
        # Uppercase, so the digest shape is not what decides; the checksum field rule is.
        value = hex("serde").upcase
        path = File.join(other, "secrets", "Cargo.lock").tap { File.write(_1, "checksum = \"#{value}\"\n") }

        content = read(path).fetch(:result).content

        expect(content).not_to include(value)
        expect(parks.size).to eq(1)
      end
    end

    describe "through a chat's guard stack" do
      include_context "with a chat's guard stack"

      it "reads a Gemfile.lock's checksums unmasked" do
        body = File.read(File.expand_path("../../../Gemfile.lock", __dir__))
        path = write("Gemfile.lock", body)
        layers = Lain::CLI::ToolGuard.stack(chronicle, board).to_a
        input = { "path" => path, "offset" => body.lines.index { _1.include?("sha256=") } + 1, "limit" => 100 }

        result = Sync do |task|
          task.with_timeout(10) do
            dispatch_call("read_file", input, toolset:, layers:, context: session)
          end
        end

        expect(result).not_to be_error
        expect(result.content).to include(body.lines.grep(/sha256=/).first.strip)
        expect(result.content).not_to include("redacted")
      end
    end
  end

  describe "a read through a chat's guard stack" do
    include_context "with a chat's guard stack"

    let(:aws_key) { "AKIAZ7QW3RT5YU8IOP2L" }

    it "masks an AWS key, found by the Rust scanner over the read's bytes" do
      scanner = Lain::Sensitivity::Regions::RustScanner.default
      allow(scanner).to receive(:scan).and_call_original
      path = write("notes.txt", "deploy with #{aws_key} today\n")
      layers = Lain::CLI::ToolGuard.stack(chronicle, board).to_a

      result = Sync do |task|
        task.with_timeout(10) { dispatch_call("read_file", { "path" => path }, toolset:, layers:, context: session) }
      end

      expect(result.content).not_to include(aws_key)
      expect(result.content).to include("<redacted:1>")
      expect(scanner).to have_received(:scan).with(a_string_including(aws_key)).at_least(:once)
    end
  end

  describe "its collaborators" do
    it "refuses to be built without a ledger, because a second ledger releases in silence" do
      expect { described_class.new(identity:, queue:, journal:) }.to raise_error(ArgumentError, /ledger/)
    end

    it "refuses to be built without a queue, so a forgotten one cannot become silent approval" do
      expect { described_class.new(identity:, ledger:, journal:) }.to raise_error(ArgumentError, /queue/)
    end

    # `nil` is not a missing keyword, and nil is exactly what
    # `Switchboard#approvals` carries in an unattended run -- so without these the
    # "no default means no silent approval" argument rests on nobody ever
    # passing the value the wiring actually holds.
    it "refuses a nil ledger, which a missing-keyword check never sees" do
      expect { described_class.new(identity:, ledger: nil, queue:, journal:) }.to raise_error(ArgumentError, /ledger/)
    end

    it "refuses a nil queue for the same reason" do
      expect { described_class.new(identity:, ledger:, queue: nil, journal:) }.to raise_error(ArgumentError, /queue/)
    end

    # An unattended run wires no queue at all (Switchboard#approvals is nil), so
    # nobody can release a region, and the gate of the same run denies.
    it "masks the file under the unqueued stand-in an unattended run wires" do
      path = write("notes.txt", one_secret)
      unqueued = described_class.new(identity:, ledger:, queue: described_class::Unqueued.instance, journal:)

      content = Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([unqueued])) }
                .fetch(:result).content

      expect(content).to include("<redacted:1>").and include("no human is attached to this run to release it")
      expect(content).not_to include(api_key)
      expect(releases).to be_empty
    end

    it "masks a second read under the stand-in for the same reason" do
      path = write("notes.txt", one_secret)
      unqueued = described_class.new(identity:, ledger:, queue: described_class::Unqueued.instance, journal:)
      read = -> { Sync { dispatch(effect(path), subject_stack: Lain::Middleware::Stack.new([unqueued])) } }

      read.call
      content = read.call.fetch(:result).content

      expect(content).to include("no human is attached")
      expect(content).not_to include("declined")
      expect(journal.grep(Lain::Telemetry::SourceMasked).length).to eq(1)
    end
  end

  describe "a grep or ast_search result" do
    let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }
    let(:settings) { File.join(dir, "config", "settings.yml") }

    before do
      FileUtils.mkdir_p(File.dirname(settings))
      File.write(settings, "name: app\n  token: #{token}\n")
    end

    def search(input, name: "grep", tool: Lain::Tools::Grep.new, tool_use_id: "tu_grep")
      Sync do
        dispatch(Lain::Effect::ToolCall.new(tool_use_id:, name:, input:), tool:).fetch(:result).content
      end
    end

    def grep(path, **) = search({ "pattern" => "ghp_", "path" => path }, **)

    def rows(content) = content.lines(chomp: true)

    def searches = journal.grep(Lain::Telemetry::SearchRedacted)

    describe "the file facts it tells a searched directory from a file by" do
      def masked_under(facts)
        masking = described_class.new(identity:, ledger:, queue:, journal:, file_facts: facts)
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/p", env: {}))
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                            input: { "pattern" => "ghp_", "path" => "config" })
        Sync do
          Lain::Middleware::Stack.new([masking]).call(effect:, context:) do |inner|
            inner.merge(result: Lain::Tool::Result.ok("settings.yml:2:  token: #{token}"))
          end
        end
        searches.map(&:path)
      end

      it "asks the live disk by default" do
        expect(middleware.file_facts).to be(Lain::FileFacts::LIVE)
      end

      it "keys a row by the label the facts say is a file, with nothing on disk" do
        allow(File).to receive(:file?).and_raise("live File.file?")
        facts = Lain::FileFacts::Recorded.new(places: ["/p", "/p/config"],
                                              landings: { "/p/config/odd:1/x.yml" => "/p/config/odd:1/x.yml" })
        masking = described_class.new(identity:, ledger:, queue:, journal:, file_facts: facts)
        context = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/p", env: {}))
        effect = Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                            input: { "pattern" => "ghp_", "path" => "config" })
        Sync do
          Lain::Middleware::Stack.new([masking]).call(effect:, context:) do |inner|
            inner.merge(result: Lain::Tool::Result.ok("odd:1/x.yml:3:  token: #{token}"))
          end
        end

        expect(searches.map(&:path)).to eq(["/p/config/odd:1/x.yml"])
      end

      it "reads a row under the searched directory only when the facts say it is one, with nothing on disk" do
        allow(File).to receive(:directory?).and_raise("live File.directory?")

        expect(masked_under(Lain::FileFacts::Recorded.new(places: ["/p", "/p/config"])))
          .to eq(["/p/config/settings.yml"])
      end
    end

    it "masks a token in an ordinary file in its row" do
      content = grep("config")

      expect(rows(content).first).to eq("settings.yml:2:  token: <redacted:1>")
      expect(content).not_to include(token)
    end

    it "ends the result with a line saying how many rows were masked and how to ask for release" do
      trailer = rows(grep("config")).last

      expect(trailer).to include("1 row was masked", "read_file on a file may ask")
      expect(trailer).to include("multi-line secret")
    end

    describe "rows already holding a placeholder" do
      before { File.write(settings, "name: app\n  token: <redacted:1>\n  other_token: #{token}\n") }

      it "numbers a fresh mask past it and says how many were already redacted" do
        content = search({ "pattern" => "token", "path" => "config" })

        expect(rows(content).first(2)).to eq(["settings.yml:2:  token: <redacted:1>",
                                              "settings.yml:3:  other_token: <redacted:2>"])
        expect(rows(content).last).to start_with("1 row was masked, 1 already redacted:")
      end
    end

    it "parks nothing" do
      grep("config")

      expect(parks).to be_empty
    end

    it "leaves read_file able to ask for the region it masked" do
      grep("config")

      read(settings, tool_use_id: "tu_2") { |q| approve(q) }

      expect(parks.length).to eq(1)
    end

    it "carries a region released through read_file as written, and keeps the release" do
      read(settings) { |q| approve(q) }

      content = grep("config")
      later = read(settings, tool_use_id: "tu_3").fetch(:result).content

      expect(rows(content)).to eq(["settings.yml:2:  token: #{token}"])
      expect(later).to include(token)
      expect(parks.length).to eq(1)
    end

    it "keeps a denied region masked, and asks nobody again" do
      read(settings) { |q| q.dequeue.deny(surface: "spec") }

      content = grep("config")

      expect(rows(content).first).to eq("settings.yml:2:  token: <redacted:1>")
      expect(parks.length).to eq(1)
    end

    it "keys a single-file grep on the model's spelling, the entry read_file uses" do
      digest = Lain::Sensitivity::Regions.detect(token).first.digest
      ledger.release(settings, [Lain::Sensitivity::Regions.detect(token).first])

      content = grep("config/settings.yml")

      expect(ledger.released?(settings, digest)).to be(true)
      expect(rows(content)).to eq(["config/settings.yml:2:  token: #{token}"])
    end

    it "masks a single-file grep nobody released" do
      expect(rows(grep("config/settings.yml")).first).to eq("config/settings.yml:2:  token: <redacted:1>")
    end

    # The row carries the token twice, in the matched line and in the
    # capture, and ordinals count per result in row order.
    it "masks an ast_search capture carrying a secret" do
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib", "conf.rb"), "TOKEN = \"#{token}\"\n")

      content = search({ "pattern" => "TOKEN = $VALUE", "language" => "ruby", "path" => "lib/conf.rb" },
                       name: "ast_search", tool: Lain::Tools::AstSearch.new)

      expect(rows(content).first).to eq('lib/conf.rb:1:TOKEN = "<redacted:1>" {VALUE="\"<redacted:2>\""}')
      expect(content).not_to include(token)
    end

    it "journals a search row under where a linked directory leads" do
      File.symlink(File.dirname(settings), File.join(dir, "linked"))

      grep("linked")

      expect(searches.map(&:path)).to eq([File.realpath(settings)])
    end

    it "journals a masked file as search_redacted once, however often it is searched" do
      2.times { |n| grep("config", tool_use_id: "tu_#{n}") }

      expect(searches).to contain_exactly(an_object_having_attributes(path: settings, regions: 1, released: 0))
      expect(redactions).to be_empty
    end

    # A key-only shape is found by its key, which the capture does not repeat,
    # so the capture is masked by the bytes the line's region holds.
    it "masks an ast_search capture holding a secret found only by its key" do
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib", "conf.rb"), "PASSWORD = \"Zx9!qLm2Vb7#rT4w\"\n")

      content = search({ "pattern" => "PASSWORD = $V", "language" => "ruby", "path" => "lib/conf.rb" },
                       name: "ast_search", tool: Lain::Tools::AstSearch.new)

      expect(content).not_to include("Zx9!qLm2Vb7#rT4w")
      expect(rows(content).first).to eq('lib/conf.rb:1:PASSWORD = "<redacted:1>" {V="\\"<redacted:2>\\""}')
    end

    it "masks the escaped spelling of a secret the capture quotes" do
      FileUtils.mkdir_p(File.join(dir, "lib"))
      File.write(File.join(dir, "lib", "conf.rb"), "PASSWORD = 'Zx9\"qLm2Vb7\\rT4w'\n")

      content = search({ "pattern" => "PASSWORD = $V", "language" => "ruby", "path" => "lib/conf.rb" },
                       name: "ast_search", tool: Lain::Tools::AstSearch.new)

      expect(content).not_to include("Zx9", "rT4w")
    end

    it "keeps every release of a file when the rows show only some of its regions" do
      File.write(settings, "  token: #{token}\n  password: Zx9qLm2Vb7rT4wKp\n")
      read(settings) { |q| approve(q) }

      search({ "pattern" => "ghp_", "path" => "config" })
      read(settings, tool_use_id: "tu_3")

      expect(parks.length).to eq(1)
    end

    it "keys a row on the file it names when the matched text holds a label separator" do
      File.write(settings, "url http://h:8443:x token: #{token}\n")

      content = grep("config")

      expect(rows(content).first).to eq("settings.yml:1:url http://h:8443:x token: <redacted:1>")
      expect(searches.map(&:path)).to eq([settings])
    end

    it "keys a row on a file whose name holds a line-number field" do
      odd = File.join(dir, "config", "a:1:b.yml")
      File.write(odd, "  token: #{token}\n")
      File.write(settings, "name: app\n")

      content = grep("config")

      expect(rows(content).first).to eq("a:1:b.yml:1:  token: <redacted:1>")
      expect(searches.map(&:path)).to eq([odd])
    end

    it "numbers the placeholders across rows" do
      second = "ghp_QQQQaB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1"
      third = "ghp_RRRRaB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1"
      File.write(settings, "  token: #{token}\n  a: #{second} b: #{third}\n")

      content = grep("config")

      expect(rows(content).take(2))
        .to eq(["settings.yml:1:  token: <redacted:1>", "settings.yml:2:  a: <redacted:2> b: <redacted:3>"])
    end

    it "counts only the rows it masked" do
      File.write(settings, "  token: #{token}\nghp_ is a prefix\n")

      expect(rows(grep("config")).last).to start_with("1 row was masked")
    end

    it "journals no second record for a file a denied read already masked" do
      read(settings) { |q| q.dequeue.deny(surface: "spec") }

      grep("config")

      expect(redactions.length).to eq(1)
      expect(searches).to be_empty
    end

    it "journals how many of the file's regions in the rows were released" do
      File.write(settings, "  token: #{token}\n  password: Zx9qLm2Vb7rT4wKp\n")
      ledger.release(settings, [Lain::Sensitivity::Regions.detect(token).first])

      search({ "pattern" => "token|password", "path" => "config" })

      expect(searches).to contain_exactly(an_object_having_attributes(path: settings, regions: 2, released: 1))
    end

    # A short value recurs in ordinary words, so masking its every occurrence
    # would spell it back out by where the placeholders fall.
    it "masks a 1-character netrc password where it was found, and nowhere else" do
      File.write(settings, "machine example.com login joel password a\n")

      content = search({ "pattern" => "machine", "path" => "config" })

      expect(rows(content).first).to eq("settings.yml:1:machine example.com login joel password <redacted:1>")
    end

    it "masks a secret that contains another region as 1 placeholder" do
      File.write(settings, "token: #{token}\nsecret: Qz7w#{token}TAILzQ8w\n")

      content = grep("config")

      expect(rows(content).take(2)).to eq(["settings.yml:1:token: <redacted:1>", "settings.yml:2:secret: <redacted:2>"])
    end

    it "masks a line-anchored shape in a row" do
      File.write(settings, "account default\npassword Zx9qLm2Vb7rT4wKp\n")

      content = search({ "pattern" => "password", "path" => "config" })

      expect(rows(content).first).to eq("settings.yml:2:password <redacted:1>")
    end

    it "masks a non-ASCII secret in a row" do
      File.write(settings, "password: \"Zx9ü!qLm2Vb7#rT4w\"\n")

      Sync do
        result = dispatch(Lain::Effect::ToolCall.new(tool_use_id: "tu_g", name: "grep",
                                                     input: { "pattern" => "password", "path" => "config" }),
                          tool: Lain::Tools::Grep.new).fetch(:result)

        expect(result).not_to be_error
        expect(rows(result.content).first).to eq('settings.yml:1:password: "<redacted:1>"')
      end
    end

    it "leaves a result with no regions byte-identical" do
      File.write(settings, "name: app\n")

      expect(search({ "pattern" => "name", "path" => "config" })).to eq("settings.yml:1:name: app")
    end

    describe "under a related directory" do
      subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, related: classifier) }

      let(:classifier) do
        Lain::Sensitivity.new(home: dir, cwd: dir,
                              rules: Lain::Sensitivity::Rules.from({ "related" => ["~/pitchcraft"] }))
      end

      it "masks a netrc password field" do
        FileUtils.mkdir_p(File.join(dir, "pitchcraft"))
        File.write(File.join(dir, "pitchcraft", "hosts"), "machine example.com login joel password Zx9!qLm2Vb7#rT4w\n")

        content = search({ "pattern" => "machine", "path" => "pitchcraft" })

        expect(rows(content).first).to eq("hosts:1:machine example.com login joel password <redacted:1>")
        expect(parks).to be_empty
      end
    end
  end

  # A command's output has no file to key a release on, so its regions are
  # masked on every call, whoever approved it, and nothing parks.
  describe "a bash result" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, secrets:) }

    let(:secrets) { Lain::Sensitivity::Secrets::Source.new(child_env:, history: Lain::Sensitivity::HistoryLiterals::Null) }
    let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }
    let(:environment) { {} }
    let(:child_env) { Lain::Exec::ChildEnv.new(env: environment) }

    def bash(command = nil, tool: Lain::Tools::Bash.new)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => command })
      Sync { dispatch(call, tool:) }.fetch(:result)
    end

    it "masks a token printed with no final newline when stderr follows" do
      result = bash("printf #{token}; echo oops >&2")

      expect(result.content).to include("--- stdout ---\n<redacted:1>\n--- stderr ---\noops\n")
      expect(result.content).not_to include(token)
    end

    context "when a lease sits under a state home whose path holds a non-word segment" do
      subject(:middleware) { described_class.new(ledger:, queue:, journal:, secrets:, identity:, known_paths:) }

      let(:paths) do
        Lain::Paths.new(env: { "HOME" => "/home/alice", "XDG_STATE_HOME" => "/home/alice/MyProj/state",
                               "XDG_RUNTIME_DIR" => "/run/user/1000" })
      end
      let(:known_paths) { Lain::Sensitivity::KnownPaths.of(paths) }
      let(:root) { "/home/alice/MyProj/state/lain/worktrees" }
      let(:lease) { "#{root}/3f9a1c7e5b20/9d41e07a6c83" }
      let(:aws) { "AKIAIOSFODNN7EXAMPLE" }
      let(:tail) { "Xk9mP2qR7vL4nT8wZ3bY" }

      def printing(text) = bash(tool: ->(_input, _invocation) { Lain::Tool::Result.ok(text) }).content

      it "masks the lease path when the session knows no paths" do
        plain = described_class.new(ledger:, queue:, journal:, secrets:, identity:)
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => "pwd" })
        out = Sync do
          Lain::Middleware::Stack.new([plain]).call({ effect: call, context: session }) do |inner|
            inner.merge(result: Lain::Tool::Result.ok("cd #{lease} && ls\n"))
          end
        end

        expect(out.fetch(:result).content).to include("<redacted:")
      end

      it "shows the lease path the session owns" do
        expect(printing("cd #{lease} && ls\n")).to eq("cd #{lease} && ls\n")
      end

      # Each tail is 20 characters, under the entropy arm's 24, so it is shown alone and masked
      # only as part of the run that the known path would otherwise have cut away.
      it "masks a tail glued straight onto the lease root" do
        expect(printing("#{root}#{tail}\n")).to include("<redacted:")
      end

      it "masks a tail joined to the lease root by a plus, since base64 holds one" do
        expect(printing("#{root}+#{tail}\n")).to include("<redacted:")
      end

      it "masks a lease root that another word runs into from before" do
        expect(printing("other#{root}/#{tail}\n")).to include("<redacted:")
      end

      it "still masks a secret on the same line after the lease path" do
        expect(printing("#{lease} #{aws}\n")).not_to include(aws)
      end

      it "still masks a path that differs from a known one by a character" do
        expect(printing("cd #{lease.sub("worktrees", "worktreez")} && ls\n")).to include("<redacted:")
      end

      it "still masks a known path's hex ids under another prefix" do
        shown = printing("cd /home/alice/MyProj2/state/lain/worktrees/3f9a1c7e5b20/9d41e07a6c83 && ls\n")

        expect(shown).to include("<redacted:")
      end

      it "shows a researcher's kept checkout under the same state home" do
        kept = "#{paths.state_home}/research/3f9a1c7e5b20/worktrees/9d41e07a6c83"

        expect(printing("cd #{kept} && ls\n")).to eq("cd #{kept} && ls\n")
      end
    end

    context "with an identity" do
      subject(:middleware) { described_class.new(ledger:, queue:, journal:, secrets:, identity:) }

      let(:identity) do
        Lain::Sensitivity::Secrets::Identity.current(env: { "HOME" => "/h", "USER" => "alice" }, git: ->(_) {},
                                                     hostname: "wonder")
      end

      it "aliases the account name inside a longer word in the output" do
        content = bash("echo svc_alice_7").content

        expect(content).to include("svc_<lain:user>_7")
        expect(content).not_to include("svc_alice_7")
      end

      it "leaves a read_file result's longer word intact" do
        tool = ->(_input, _invocation) { Lain::Tool::Result.ok("svc_alice_7") }
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_rf", name: "read_file", input: { "path" => "/x/a.txt" })

        expect(Sync { dispatch(call, tool:) }.fetch(:result).content).to include("svc_alice_7")
      end
    end

    # Scenario: the trailer names the release route
    it "masks a token in the output, says so in a trailer, and parks nothing" do
      result = bash("echo #{token}")

      expect(result).to have_attributes(is_error: false)
      expect(result.content).to include("--- stdout ---\n<redacted:1>\n")
      expect(result.content.lines.last).to include("1 region was masked")
      expect(result.content.lines.last).to include("read_file", "/release")
      expect(result.content.lines.last).not_to match(/approves? a command|respell/)
      expect(result.content).not_to include(token)
      expect(queue.to_a).to be_empty
    end

    it "masks a token a failed command's report quotes, and keeps it failed" do
      result = bash(tool: ->(_input, _invocation) { Lain::Tool::Result.error("command timed out after 1s: #{token}") })

      expect(result).to have_attributes(is_error: true)
      expect(result.content).to start_with("command timed out after 1s: <redacted:1>")
    end

    it "keeps a held result held when it masks the output" do
      result = bash(tool: ->(_input, _invocation) { Lain::Tool::Result.held("waiting: #{token}") })

      expect(result).to have_attributes(content: start_with("waiting: <redacted:1>"), ends_turn: true)
    end

    it "keeps a held result held when the check itself fails" do
      allow(Lain::Sensitivity::TextMask).to receive(:new).and_raise(IOError, "mask died")
      result = bash(tool: ->(_input, _invocation) { Lain::Tool::Result.held("waiting: #{token}") })

      expect(result).to have_attributes(error?: true, ends_turn: true)
    end

    describe "a UTF-16LE file it prints" do
      let(:aws) { "AKIAQZ7R2M4X9TBL3KWE" }

      def cat(bytes) = bash("cat #{File.join(dir, "keys.txt").tap { File.binwrite(_1, bytes) }}")

      it "masks a key in one with no byte order mark" do
        content = cat("AWS=#{aws}\n".encode(Encoding::UTF_16LE)).content

        expect(content.b).not_to include(aws.encode(Encoding::UTF_16LE).b)
        expect(content.b).to include("AWS=<redacted:1>\n".encode(Encoding::UTF_16LE).b)
      end

      it "lets no key text through from one behind a byte order mark" do
        content = cat("\uFEFFAWS=#{aws}\n".encode(Encoding::UTF_16LE)).content

        expect(content.b).not_to include(aws.encode(Encoding::UTF_16LE).b)
      end
    end

    describe "a session secret no pattern matches" do
      let(:value) { "abc123lowentropyvalue" }
      let(:environment) { { "OLLAMA_API_KEY" => value } }

      it "masks the value of a secret-named variable" do
        expect(Lain::Sensitivity::Regions.detect("#{value}\n")).to be_empty

        result = bash("echo #{value}")

        expect(result.content).to include("--- stdout ---\n<redacted:1>\n")
        expect(result.content).not_to include(value)
      end
    end

    describe "a value a gitignored sensitive file holds" do
      subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, secrets:) }

      let(:secrets) { Lain::Sensitivity::Secrets::Source.new(child_env:, history:) }

      let(:history) { Lain::Sensitivity::HistoryLiterals.new(root: dir, policy:) }
      let(:policy) do
        Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: File.join(dir, "home"), cwd: dir,
                                                                         rules: Lain::Sensitivity::Rules.empty,
                                                                         root: dir),
                                      root: dir)
      end

      before do
        SeedRepo.git(dir, "init", "-q")
        write(".gitignore", ".env.local\n")
        write(".env.local", "GREETING=correct horse battery\n")
      end

      it "masks it, though no detector shape names it" do
        expect(Lain::Sensitivity::Regions.detect("GREETING=correct horse battery\n")).to be_empty

        result = bash("echo 'GREETING=correct horse battery'")

        expect(result.content).to include("--- stdout ---\nGREETING=<redacted:1>\n")
        expect(result.content).not_to include("correct horse battery")
      end
    end

    it "says so, and journals nothing, when the output holds only placeholders" do
      result = bash("echo '<redacted:1>'")

      expect(result.content.lines.last).to include("0 regions were masked", "1 already redacted")
      expect(journal.grep(Lain::Telemetry::CommandRedacted)).to be_empty
    end

    it "masks a Stripe key a git patch adds, low entropy as it is" do
      patch = <<~PATCH
        diff --git a/.env b/.env
        --- a/.env
        +++ b/.env
        @@ -1 +1,2 @@
         DATABASE_HOST=db.internal
        +STRIPE_KEY=#{%w[sk_live_ aaaabbbbccccddddeeeeffff].join}
      PATCH
      result = bash(tool: ->(_input, _invocation) { Lain::Tool::Result.ok(patch) })

      expect(result.content).to include("+STRIPE_KEY=<redacted:1>\n")
      expect(result.content).not_to include("sk_live_")
    end

    it "counts every region in the trailer" do
      result = bash("echo #{token}; echo #{token.reverse}")

      expect(result.content).to include("<redacted:1>\n<redacted:2>\n")
      expect(result.content.lines.last).to include("2 regions were masked")
    end

    describe "a secret-named value the call's worker lends" do
      let(:value) { "lowentropy-lent-1" }
      let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: { "DEPLOY_TOKEN" => value })) }

      it "masks it, though the process environment does not hold it" do
        result = bash("printenv DEPLOY_TOKEN")

        expect(result.content).to include("--- stdout ---\n<redacted:1>\n")
        expect(result.content).not_to include(value)
      end
    end

    describe "the live display built over the same launch environment" do
      let(:value) { "lowentropy-lent-2" }
      let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: { "LENT_TOKEN" => value })) }
      let(:channel) { RecordingChannel.new }
      let(:live) { Lain::Effect::Handler::Live.new(channel:, display: Lain::Sensitivity::Display.new(secrets:)) }

      def run_live(command)
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => command })
        Sync do
          stack.call({ effect: call, context: session }) do |inner|
            inner.merge(result: live.call(inner.merge(tool: Lain::Tools::Bash.new)))
          end
        end.fetch(:result)
      end

      it "masks a value lent to the call's context on the live channel as on the result" do
        result = run_live("printenv LENT_TOKEN")
        shown = channel.events.map(&:bytes).join

        expect([shown, result.content]).to all(include("<redacted:1>"))
        expect([shown, result.content]).to all(satisfy { |text| !text.include?(value) })
      end
    end

    describe "a call with no session" do
      let(:session) { nil }

      it "masks what the process environment names" do
        expect(bash("echo #{token}").content).to include("--- stdout ---\n<redacted:1>\n")
      end
    end

    describe "a short secret-named value" do
      let(:environment) { { "DEBUG_TOKEN" => "1", "USE_SECRET" => "true", "SHORT_TOKEN" => "seven77" } }

      it "is not a mask" do
        expect(bash("echo 1 true seven77").content)
          .to eq("exit status: 0\n--- stdout ---\n1 true seven77\n--- stderr ---\n")
      end
    end

    describe "a long value under a name that is not secret-shaped" do
      let(:environment) { { "DEPLOY_REGION" => "eu-west-1-zone" } }

      it "is not a mask" do
        expect(bash("echo eu-west-1-zone").content)
          .to eq("exit status: 0\n--- stdout ---\neu-west-1-zone\n--- stderr ---\n")
      end
    end

    describe "an environment that cannot be read" do
      let(:environment) { Object.new.tap { |env| def env.to_h = raise(IOError, "environ unreadable") } }

      it "withholds the result with a reason, never the raw bytes" do
        result = bash("echo #{token}")

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include("bash could not be checked", "nothing was returned")
        expect(result.content).not_to include(token)
        expect(journal.grep(Lain::Telemetry::CommandRedacted)).to be_empty
      end
    end

    it "leaves clean output byte-identical, with no trailer" do
      expect(bash("echo hello").content).to eq("exit status: 0\n--- stdout ---\nhello\n--- stderr ---\n")
    end

    describe "what it journals" do
      let(:aws_key) { "AKIAIOSFODNN7EXAMPLE" }
      let(:password) { "hunter2xyz" }
      let(:child_env) do
        Lain::Exec::ChildEnv.new(pass: %w[DATABASE_URL],
                                 env: { "DATABASE_URL" => "postgres://app:#{password}@db.local/app" })
      end

      def commands = journal.grep(Lain::Telemetry::CommandRedacted)

      it "writes 1 command_redacted record counting the masked regions" do
        bash("echo #{aws_key}; echo #{password}")

        expect(commands).to contain_exactly(have_attributes(tool_use_id: "tu_bash", regions: 2))
      end

      it "names the detector arms of what it masked, in region order, once each" do
        bash("echo #{aws_key}; echo Xk3mQ9vR2tY7wP4nL8bZc5dF1gH6jS0a; echo #{aws_key.succ}")

        expect(commands).to contain_exactly(have_attributes(arms: %w[prefix entropy]))
      end

      it "writes nothing for a result with nothing to mask" do
        bash("echo hello")

        expect(commands).to be_empty
      end

      it "never serializes the masked bytes" do
        bash("echo #{aws_key}; echo #{password}")

        expect(commands.map(&:to_journal).to_json).not_to include(aws_key, password)
      end
    end
  end

  describe "a value lain knows as a secret, read by read_file or grep" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, secrets:) }

    let(:secrets) { Lain::Sensitivity::Secrets::Source.new(child_env:, history: Lain::Sensitivity::HistoryLiterals::Null) }
    let(:password) { "hunter2xyz" }
    let(:child_env) do
      Lain::Exec::ChildEnv.new(pass: %w[DATABASE_URL],
                               env: { "DATABASE_URL" => "postgres://app:#{password}@db.local/app" })
    end

    def grep(pattern)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                        input: { "pattern" => pattern, "path" => dir })
      Sync { dispatch(call, tool: Lain::Tools::Grep.new) }.fetch(:result).content
    end

    it "masks a passed value no detector shape names, and parks nothing" do
      expect(Lain::Sensitivity::Regions.detect("pw=#{password}\n")).to be_empty
      path = write("deploy.txt", "pw=#{password}\n")

      content = read(path).fetch(:result).content

      expect(content).to start_with("pw=<redacted:1>\n")
      expect(content).not_to include(password)
      expect(queue.to_a).to be_empty
    end

    it "masks it in a grep row" do
      write("deploy.txt", "pw=#{password}\n")

      content = grep("pw=")

      expect(content).to include("deploy.txt:1:pw=<redacted:1>")
      expect(content).not_to include(password)
      expect(content.lines.last).to include("A multi-line secret lain does not already hold")
    end

    it "journals a row only a known value masked under where a linked directory leads" do
      real = write("deploy.txt", "pw=#{password}\n")
      File.symlink(dir, File.join(File.dirname(dir), "#{File.basename(dir)}-link"))
      linked = File.join(File.dirname(dir), "#{File.basename(dir)}-link")

      Sync do
        dispatch(Lain::Effect::ToolCall.new(tool_use_id: "tu_grep", name: "grep",
                                            input: { "pattern" => "pw=", "path" => linked }), tool: Lain::Tools::Grep.new)
      end

      expect(journal.grep(Lain::Telemetry::SearchRedacted).map(&:path)).to eq([File.realpath(real)])
    ensure
      FileUtils.rm_f(linked)
    end

    describe "a number or a path a variable holds" do
      let(:child_env) do
        Lain::Exec::ChildEnv.new(env: { "DB_PASSWORD" => "48213907", "SSH_AUTH_SOCK" => "/run/user/1000/agent.sock" })
      end

      before do
        write("run.sh", "mysql --password 48213907 app\nsock=/run/user/1000/agent.sock\n{\"pass\": 48213907}\n")
      end

      it "masks a number under a secret name in a read, and shows a path under an ordinary one" do
        content = read(File.join(dir, "run.sh")).fetch(:result).content

        expect(content).to start_with("mysql --password <redacted:1> app\nsock=/run/user/1000/agent.sock\n")
        expect(content).not_to include("48213907")
      end

      it "masks the number in a grep row" do
        expect(grep("pass")).not_to include("48213907")
      end
    end

    describe "a token the call's worker lends" do
      let(:token) { "lowentropy-lent-gh" }
      let(:session) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: dir, env: { "GH_TOKEN" => token })) }

      it "masks it in a read" do
        expect(Lain::Sensitivity::Regions.detect("deploy as #{token}\n")).to be_empty
        path = write("notes.txt", "deploy as #{token}\n")

        content = read(path).fetch(:result).content

        expect(content).to start_with("deploy as <redacted:1>\n")
        expect(content).not_to include(token)
      end
    end

    it "keeps it masked when the human released the file's detected regions" do
      path = write("deploy.txt", "#{one_secret}pw=#{password}\n")

      content = read(path) { approve(queue) }.fetch(:result).content

      expect(content).to include(api_key)
      expect(content).not_to include(password)
    end

    it "shows it inside a region the human released in that read, and masks it everywhere else" do
      path = write("deploy.txt", "DATABASE_URL=postgres://app:#{password}@db.local/app\npw=#{password}\n")

      content = read(path) { approve(queue) }.fetch(:result).content

      expect(content).to start_with("DATABASE_URL=postgres://app:#{password}@db.local/app\npw=<redacted:1>\n")
      expect(content.scan(password).length).to eq(1)
    end

    it "masks it again in a later read of the released file" do
      path = write("deploy.txt", "DATABASE_URL=postgres://app:#{password}@db.local/app\n")
      read(path) { approve(queue) }

      content = read(path, tool_use_id: "tu_2").fetch(:result).content

      expect(content).to start_with("DATABASE_URL=postgres://app:<redacted:1>@db.local/app\n")
    end

    it "keeps a file masked by it from satisfying the edit contract" do
      path = write("deploy.txt", "pw=#{password}\n")
      read(path)

      expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(true)
    end

    it "never journals it" do
      path = write("deploy.txt", "#{one_secret}pw=#{password}\n")
      read(path) { approve(queue) }
      grep("pw=")

      expect(journal.map { _1.respond_to?(:to_journal) ? _1.to_journal : _1 }.to_json).not_to include(password)
      expect(journal_io.string).not_to include(password)
    end

    describe "what a known value's mask journals" do
      it "journals a file it alone masks once, however often it is read" do
        path = write("deploy.txt", "pw=#{password}\n")
        other = write("other.txt", "pw=#{password}\n")
        read(path)
        read(path, tool_use_id: "tu_2")
        read(other, tool_use_id: "tu_3")

        expect(redactions.map(&:key)).to eq([path, other])
        expect(redactions.first).to have_attributes(regions: 1, released: 0)
      end

      it "counts a released region and the known value it did not cover, and never more released than found" do
        path = write("deploy.txt", "DATABASE_URL=postgres://app:#{password}@db.local/app\npw=#{password}\n")
        read(path) { approve(queue) }

        expect(redactions).to contain_exactly(have_attributes(regions: 2, released: 1))
      end

      it "counts a known value inside an unreleased region once" do
        path = write("deploy.txt", "DATABASE_URL=postgres://app:#{password}@db.local/app\n")
        read(path)

        expect(redactions).to contain_exactly(have_attributes(regions: 1, released: 0))
      end
    end

    describe "a value of several lines" do
      let(:private_key) do
        '"private_key": "-----BEGIN PRIVATE KEY-----\\n' \
          'MIIBVgIBADANBgkqhkiG9w0BAQEFAASCAUAwggE8AgEAAkEAwJ5pZr3q8yZ4o4FQ\\n-----END PRIVATE KEY-----\\n",'
      end
      let(:service_account) do
        "{\n  \"type\": \"service_account\",\n  \"project_id\": \"my-project\",\n  #{private_key}\n  " \
          "\"universe_domain\": \"googleapis.com\"\n}\n"
      end
      let(:kubeconfig) do
        "apiVersion: v1\nkind: Config\nusers:\n- name: default\n  token: Zq8xV2nL4tR7yW1kP9mB3cJ6hD0sF5gA\n"
      end
      let(:child_env) do
        Lain::Exec::ChildEnv.new(env: { "GOOGLE_CREDENTIALS" => service_account, "KUBE_CREDENTIALS" => kubeconfig })
      end

      before { write("sa.json", service_account) }

      it "masks its private key line in a windowed read" do
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                          input: { "path" => File.join(dir, "sa.json"), "offset" => 4, "limit" => 1 })

        content = Sync { dispatch(call) }.fetch(:result).content

        expect(content).to include("<redacted:1>")
        expect(content).not_to include("MIIBVgIBADANBgkq")
      end

      it "masks its private key line in a grep row" do
        expect(grep("private_key")).not_to include("MIIBVgIBADANBgkq")
      end

      it "masks a line of it that carries a secret alone, in a file holding only that line" do
        path = write("token.yml", "  token: Zq8xV2nL4tR7yW1kP9mB3cJ6hD0sF5gA\n")

        expect(read(path).fetch(:result).content).not_to include("Zq8xV2nL4tR7yW1kP9mB3cJ6hD0sF5gA")
      end

      it "shows the boilerplate lines it shares with another file, which stays editable" do
        path = write("provider.json",
                     "{\n  \"type\": \"service_account\",\n  \"universe_domain\": \"googleapis.com\"\n}\n")
        config = write("config.yaml", "apiVersion: v1\nkind: Config\nusers:\n- name: default\n")

        expect([read(path), read(config, tool_use_id: "tu_2")].map { _1.fetch(:result).content })
          .to eq([File.read(path), File.read(config)])
        expect(session.withheld?(Lain::Session::Withheld::Source.file(path))).to be(false)
      end
    end

    it "tells the model a known value is never released, not that a release waits" do
      path = write("deploy.txt", "pw=#{password}\n")

      content = read(path).fetch(:result).content

      expect(content.lines.last).to include(described_class::Trailer::REASONS.fetch(:known))
    end

    it "names the detector arms of the regions a search masked" do
      write("keys.txt", "token: ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5\n")

      grep("token")

      expect(journal.grep(Lain::Telemetry::SearchRedacted)).to contain_exactly(have_attributes(arms: ["prefix"]))
    end

    it "journals a search masked only by a known value once per file" do
      write("deploy.txt", "pw=#{password}\n")
      2.times { grep("pw=") }

      expect(journal.grep(Lain::Telemetry::SearchRedacted))
        .to contain_exactly(have_attributes(path: File.join(dir, "deploy.txt"), regions: 1, released: 0))
    end

    it "names the arms of the regions each searched file showed, released or not" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      released = write("released.txt", "token: #{token}\npw=#{password} again #{password}\n")
      held = write("held.txt", "token: #{token}\npw=#{password}\n")
      ledger.release(released, Lain::Sensitivity::Regions.detect(File.read(released)), authority: :human)

      grep("token|pw=")

      expect(journal.grep(Lain::Telemetry::SearchRedacted).map { [_1.path, _1.arms] })
        .to contain_exactly([released, ["prefix"]], [held, ["prefix"]])
    end

    it "journals a known value's slots beside a released region, and once for a file with unreleased ones" do
      token = "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5"
      released = write("released.txt", "token: #{token}\npw=#{password} again #{password}\n")
      held = write("held.txt", "token: #{token}\npw=#{password}\n")
      ledger.release(released, Lain::Sensitivity::Regions.detect(File.read(released)), authority: :human)

      grep("token|pw=")

      expect(journal.grep(Lain::Telemetry::SearchRedacted).map { [_1.path, _1.regions, _1.released] })
        .to contain_exactly([released, 3, 1], [held, 1, 0])
    end

    describe "a value of several lines whose secret line is bare hex" do
      let(:hex) { "3f2a1b0c9d8e7f6a5b4c3d2e1f0a9b8c7d6e5f4a" }
      let(:child_env) { Lain::Exec::ChildEnv.new(env: { "APP_SECRET" => "header line\n#{hex}\nfooter line\n" }) }

      before { write("app.txt", "intro\n#{hex}\noutro\n") }

      it "masks that line in a windowed read" do
        call = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                          input: { "path" => File.join(dir, "app.txt"), "offset" => 2, "limit" => 1 })

        expect(Sync { dispatch(call) }.fetch(:result).content).not_to include(hex)
      end

      it "masks that line in a grep row" do
        expect(grep(hex[0, 12])).not_to include(hex)
      end
    end

    describe "a value of several lines, one of them released" do
      let(:child_env) do
        Lain::Exec::ChildEnv.new(env: { "APP_SECRET" => "API_KEY=#{api_key}\nnote: lowentropy-lent-xx\n" })
      end

      it "shows only the line the released region overlaps" do
        path = write("app.env", "API_KEY=#{api_key}\nnote: lowentropy-lent-xx\n")

        content = read(path) { approve(queue) }.fetch(:result).content

        expect(content).to include(api_key)
        expect(content).not_to include("lowentropy-lent-xx")
      end
    end

    describe "a value of several lines in a file with CRLF line ends" do
      let(:child_env) do
        Lain::Exec::ChildEnv.new(env: { "APP_SECRET" => "first-line-secret-aa\nsecond-line-secret-bb" })
      end

      it "masks it in a full read" do
        path = write("crlf.txt", "head\r\nfirst-line-secret-aa\r\nsecond-line-secret-bb\r\ntail\r\n")

        expect(read(path).fetch(:result).content).not_to include("first-line-secret-aa", "second-line-secret-bb")
      end
    end

    it "adds no trailer to a search that matched nothing, whose report quotes a known value" do
      write("deploy.txt", "nothing here\n")

      content = grep(password)

      expect(content).not_to include("rows were masked")
      expect(content).to include("no matches")
    end

    describe "a value the project's history holds" do
      let(:secrets) { Lain::Sensitivity::Secrets::Source.new(child_env: Lain::Exec::ChildEnv.new(env: {}), history:) }
      let(:history) { Lain::Sensitivity::HistoryLiterals.new(root: dir, policy:) }
      let(:policy) do
        Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: File.join(dir, "home"), cwd: dir,
                                                                         root: dir),
                                      root: dir)
      end
      let(:key) { "kJ8fQ2mZ4vX7pL0aB3nR6yT9uW1cE5dG8hK2jM4qS7vY0zA3" }

      before { SeedRepo.git(dir, "init", "-q") }

      { "a connection URL" => ->(key) { "DATABASE_URL=postgres://app:#{key}@db.internal:5432/app\n" },
        "an assignment with a trailing comment" => ->(key) { "API_KEY=#{key} # prod\n" },
        "a JSON line" => ->(key) { "{\"api_key\": \"#{key}\"}\n" } }.each do |form, body|
        it "shows #{form} whole once a human releases the region inside it" do
          path = write(".env", body.call(key))

          content = read(path) { approve(queue) }.fetch(:result).content

          expect(content).to start_with(body.call(key))
        end
      end

      describe "beside ordinary config in an untracked .env" do
        let(:db_password) { "lowentropy-pass-1" }

        before do
          write(".env", "RAILS_ENV=development\nDB_HOST=localhost\nDB_PASSWORD=#{db_password}\n")
          FileUtils.mkdir_p(File.join(dir, "config"))
        end

        it "shows the ordinary values in another file, which stays editable" do
          path = File.join(dir, "config", "database.yml")
          File.write(path, "development:\n  host: localhost\n")
          read(path)

          edited = Lain::Tools::EditFile.new.call({ "path" => path, "old_string" => "localhost", "new_string" => "db" },
                                                  Lain::Tool::Invocation.new(tool_use_id: "tu_e", context: session))

          expect(read(path, tool_use_id: "tu_2").fetch(:result).content).to start_with("development:\n  host: db\n")
          expect(edited).not_to be_error
        end

        it "still masks the secret-named value in another file" do
          expect(Lain::Sensitivity::Regions.detect("pool_note: #{db_password}\n")).to be_empty
          path = write("notes.txt", "pool_note: #{db_password}\n")

          expect(read(path).fetch(:result).content).to start_with("pool_note: <redacted:1>\n")
        end
      end
    end
  end

  describe "a result a scan could not finish" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, secrets:) }

    let(:secrets) { Lain::Sensitivity::Secrets::Source.new(child_env:, history: Lain::Sensitivity::HistoryLiterals::Null) }
    let(:child_env) { Lain::Exec::ChildEnv.new(env: {}) }
    # A 1.2 MB run of `github_pat_` overflows fancy-regex's backtracking stack at any limit.
    let(:runaway) { "github_pat_" * 110_000 }
    let(:output) { Lain::Tool::Result.ok("one\n#{runaway}\ntwo\n#{runaway}\nthree\n") }
    let(:tool) { Struct.new(:result) { def call(_input, _invocation) = result }.new(output) }

    def over_masked = journal.grep(Lain::Telemetry::OverMasked)

    def run(name, input)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_over", name:, input:)
      Sync { dispatch(call, tool:) }.fetch(:result)
    end

    it "journals one over_masked record naming the tool, the shape and the span count, and no bytes" do
      run("bash", { "command" => "cat big" })

      expect(over_masked).to contain_exactly(have_attributes(tool: "bash", shape: "github token", spans: 2,
                                                             arms: ["over_masked"]))
      expect(over_masked.map(&:to_journal).to_json).not_to include("github_pat_")
    end

    it "journals a masked memory item the same way" do
      run("memory_read", { "id" => "note" })

      expect(over_masked).to contain_exactly(have_attributes(tool: "memory_read", shape: "github token", spans: 2))
    end

    it "journals a masked read_file the same way" do
      path = write("big.txt", "x\n")
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_over", name: "read_file", input: { "path" => path })

      Sync { dispatch(call, tool:) }

      expect(over_masked).to contain_exactly(have_attributes(tool: "read_file", shape: "github token", spans: 2))
    end

    it "journals a masked grep row the same way" do
      settings = write("settings.yml", "name: app\n")
      rows = Lain::Tool::Result.ok("#{settings}:1:#{runaway}\n#{settings}:2:#{runaway}\n")
      rowed = Struct.new(:result) { def call(_input, _invocation) = result }.new(rows)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_over", name: "grep",
                                        input: { "pattern" => "x", "path" => dir })

      Sync { dispatch(call, tool: rowed) }

      expect(over_masked).to contain_exactly(have_attributes(tool: "grep", shape: "github token", spans: 2))
    end

    it "writes nothing for a result that masks a plain match" do
      bash = Lain::Effect::ToolCall.new(tool_use_id: "tu_plain", name: "bash", input: { "command" => "echo" })
      plain = Struct.new(:result) do
        def call(_input, _invocation)
          result
        end
      end.new(Lain::Tool::Result.ok("AKIAIOSFODNN7EXAMPLE\n"))

      Sync { dispatch(bash, tool: plain) }

      expect(over_masked).to be_empty
    end

    it "still returns the masked result when the journal refuses the record" do
      refusing = RedactSpecSupport::RefusingJournal.new(journal, refuses: Lain::Telemetry::OverMasked)
      middleware = described_class.new(identity:, ledger:, queue:, journal: refusing, secrets:)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_over", name: "bash", input: { "command" => "cat big" })

      result = Sync { dispatch(call, subject_stack: Lain::Middleware::Stack.new([middleware]), tool:) }.fetch(:result)

      expect(result.content).not_to include("github_pat_")
      expect(journal.to_a.map { _1["type"] if _1.is_a?(Hash) }).to include("journal_error")
    end
  end

  describe "a memory_read result" do
    let(:credential) { "deploy notes\nDB_PASSWORD=hunter2pass\n" }

    def stored(body) = Lain::Memory::Index.empty.write(Lain::Memory::Item.new(id: "note", description: "d", body:))

    def recall(body)
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_mem", name: "memory_read", input: { "id" => "note" })
      Sync { dispatch(call, tool: Lain::Tools::MemoryRead.new(index: stored(body))) }.fetch(:result)
    end

    it "masks a stored credential, keeps the author line, says it cannot be released, and parks nothing" do
      result = recall(credential)

      expect(result).to have_attributes(is_error: false)
      expect(result.content).to start_with("author: chat\ndeploy notes\nDB_PASSWORD=<redacted:1>\n")
      expect(result.content.lines.last)
        .to eq("1 region was masked in this memory item; a memory item cannot be released.")
      expect(result.content).not_to include("hunter2pass")
      expect(queue.to_a).to be_empty
    end

    it "names the detector arms of what it masked in the SourceMasked it journals" do
      recall("deploy token ghp_ZK1mQ8vR3xT5wL9nB2jH7yD4sA6fG0pEqW1z\n")

      expect(source_masks(:memory)).to contain_exactly(have_attributes(key: "note", arms: ["prefix"]))
    end

    it "returns a clean body byte for byte" do
      clean = "the build uses rake pspec"

      expect(recall(clean)).to eq(Lain::Tool::Result.ok("author: chat\n#{clean}"))
    end

    # A known false positive, accepted: a word under a hinted name is masked as
    # bash output masks it. A detector that narrows it turns this red on purpose.
    it "masks a substantial value under a name holding a credential word, as bash output does" do
      expect(recall("token_label = abc123def").content).to start_with("author: chat\ntoken_label = <redacted:1>")
    end

    it "masks a number under a name that names a password" do
      expect(recall("PASSWORD=12345678").content).to start_with("author: chat\nPASSWORD=<redacted:1>")
    end

    it "delivers a number under a name holding a credential word unmasked" do
      expect(recall("token_count = 123456")).to eq(Lain::Tool::Result.ok("author: chat\ntoken_count = 123456"))
    end

    it "leaves a whole lineage digest unmasked, as lain's own content address" do
      digest = "blake3:#{OpenSSL::Digest::SHA256.hexdigest("a spawn")}"

      expect(recall("Lineage spawn: #{digest}")).to eq(Lain::Tool::Result.ok("author: chat\nLineage spawn: #{digest}"))
    end

    it "masks credentials on both sides of a lineage digest with 1 numbering across the pieces" do
      digest = "blake3:#{OpenSSL::Digest::SHA256.hexdigest("a spawn")}"

      expect(recall("API_KEY=#{api_key}\nspawn #{digest}\nDB_PASSWORD=hunter2pass\n").content)
        .to start_with("author: chat\nAPI_KEY=<redacted:1>\nspawn #{digest}\nDB_PASSWORD=<redacted:2>\n")
    end

    it "masks a 65-character hex token that only borrows the digest prefix" do
      forged = "blake3:#{OpenSSL::Digest::SHA256.hexdigest("x")}a"

      expect(recall("cite #{forged}").content).to start_with("author: chat\ncite blake3:<redacted:1>")
    end

    it "remembers on the session which item was read masked, and only that one" do
      recall(credential)

      expect(session.withheld?(Lain::Session::Withheld::Source.memory("note"))).to be(true)
      expect(session.withheld?(Lain::Session::Withheld::Source.memory("other"))).to be(false)
    end

    it "does not record a clean read as masked" do
      recall("the build uses rake pspec")

      expect(session.withheld?(Lain::Session::Withheld::Source.memory("note"))).to be(false)
      expect(memory_masks).to be_empty
    end

    it "journals the masked read by memory id and count, never the bytes" do
      recall(credential)

      expect(memory_masks)
        .to contain_exactly(have_attributes(tool_use_id: "tu_mem", key: "note", regions: 1, released: 0))
    end

    describe "a body quoting a masked read" do
      let(:quoting) { "deploy notes\nDB_PASSWORD=<redacted:1>\n" }

      it "reads back honestly: nothing newly masked, 1 already redacted" do
        result = recall(quoting)

        expect(result.content).to start_with("author: chat\n#{quoting}")
        expect(result.content.lines.last)
          .to eq("0 regions were masked in this memory item, 1 already redacted; a memory item cannot be released.")
      end

      it "records no masked read and journals nothing" do
        recall(quoting)

        expect(session.withheld?(Lain::Session::Withheld::Source.memory("note"))).to be(false)
        expect(memory_masks).to be_empty
      end

      it "numbers a new secret after the placeholder and says both counts" do
        result = recall("#{quoting}API_KEY=#{api_key}\n")

        expect(result.content).to include("API_KEY=<redacted:2>\n")
        expect(result.content.lines.last)
          .to eq("1 region was masked in this memory item, 1 already redacted; a memory item cannot be released.")
        expect(memory_masks)
          .to contain_exactly(have_attributes(regions: 1))
      end
    end

    describe "through a chat's guard stack" do
      let(:chronicle) do
        instance_double(Lain::CLI::Chronicle, record_journal: queue_journal,
                                              instrumentation: Lain::Agent::Instrumentation.new(journal: queue_journal))
      end
      let(:recorder) { Lain::Memory::Recorder.new(index: stored(credential)) }
      let(:toolset) do
        Lain::Toolset.new([Lain::Tools::MemoryRead.new(index: recorder),
                           Lain::Tools::MemoryWrite.new(recorder:, author: Lain::Memory::Author.chat)])
      end

      def board
        paths = Lain::Paths.new(env: { "HOME" => dir, "XDG_STATE_HOME" => File.join(dir, "state") })
        project = Lain::Project.new(root: dir, cwd: dir, kind: :project, detected_by: :git)
        Lain::CLI::Wiring::BoardBuild.for(
          human: Lain::CLI::Human.new(kind: :terminal),
          chronicle:, options: {}, judge: Lain::CLI::Switchboard::DEFERRING, model: "m", toolset:, project:, paths:,
          verdict: Lain::CLI::Wiring::BoardBuild.shell_verdict(project:, paths: Lain::Paths.new)
        ).bind_session(session)
      end

      def recall_in_chat
        layers = Lain::CLI::ToolGuard.stack(chronicle, board).to_a
        dispatch_call("memory_read", { "id" => "note" }, toolset:, layers:, context: session)
      end

      it "masks the stored credential for a fresh chat's model" do
        result = Sync { |task| task.with_timeout(10) { recall_in_chat } }

        expect(result.content).to start_with("author: chat\ndeploy notes\nDB_PASSWORD=<redacted:1>\n")
        expect(result.content).not_to include("hunter2pass")
      end

      it "refuses a write carrying a placeholder even when the item was never read masked" do
        layers = Lain::CLI::ToolGuard.stack(chronicle, board).to_a
        input = { "id" => "other", "description" => "d", "body" => "DB_PASSWORD=<redacted:1>\n" }
        result = Sync do |task|
          task.with_timeout(10) do
            dispatch_call("memory_write", input, toolset:, layers:, context: session)
          end
        end

        expect(result).to have_attributes(is_error: true)
        expect(result.content).to include("a redaction placeholder is not a fact")
      end

      it "refuses to rewrite the item from that read, with no placeholder in the new body" do
        layers = Lain::CLI::ToolGuard.stack(chronicle, board).to_a
        input = { "id" => "note", "description" => "d", "body" => "deploy notes\nDB_PASSWORD=\n" }
        result = Sync do |task|
          task.with_timeout(10) { recall_in_chat }
          dispatch_call("memory_write", input, toolset:, layers:, context: session)
        end

        expect(result).to have_attributes(is_error: true, content: /read masked this session/)
        expect(recorder.fetch("note").body).to eq(credential)
      end
    end
  end

  describe "a bash read the gate ruled on" do
    subject(:middleware) { described_class.new(identity:, ledger:, queue:, journal:, file_facts:) }

    let(:file_facts) { Lain::FileFacts::LIVE }
    let(:config) { File.join(dir, ".lain", "config.rb") }
    let(:token) { "ghp_aB3dE5gH7jK9mN1pQ3sT5vX7zA9cE1gI3kM5" }
    let(:deploy) { File.join(dir, "deploy.conf") }

    before do
      FileUtils.mkdir_p(File.dirname(config))
      File.write(config, one_secret)
    end

    def ruling(authority) = Lain::Approval::Escalation::Ruling.allow(rung: "asking", because: "spec", authority:)

    # Production's order: the parse above this layer, the automatic-output
    # layer below it, and the gate's ruling handed to the context it was given.
    # A nil authority is a call no ladder ruled on.
    def ruled_stack(authority)
      ruled = authority && ruling(authority)
      gate = Lain::Middleware::Inline.new(proc do |env, &down|
        env.fetch(:context).ruled(ruled) if ruled
        down.call(env)
      end)
      automatic = Lain::Middleware::WithholdAutomaticOutput
      parser = Lain::Middleware::ParsedCommand.new(scan: Lain::Approval::Disclosure::Unscanned)
      Lain::Middleware::Stack.new([parser, middleware, automatic.new(bar: automatic::Bar.new), gate])
    end

    def bash(command, authority:, stack: ruled_stack(authority))
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => command })
      Sync { dispatch(call, subject_stack: stack, tool: Lain::Tools::Bash.new) }.fetch(:result)
    end

    it "does not journal a released over-masked region as over-masked when another region masks" do
      runaway = "github_pat_" * 110_000
      ledger.release(config, Lain::Sensitivity::Regions.detect(runaway), authority: :human)
      shown = Struct.new(:result) { def call(_input, _invocation) = result }
                    .new(Lain::Tool::Result.ok("#{runaway}\nAKIAIOSFODNN7EXAMPLE\n"))
      call = Lain::Effect::ToolCall.new(tool_use_id: "tu_bash", name: "bash", input: { "command" => "cat #{config}" })

      Sync { dispatch(call, subject_stack: ruled_stack(nil), tool: shown) }

      expect(journal.grep(Lain::Telemetry::CommandRedacted)).to contain_exactly(have_attributes(regions: 1))
      expect(journal.grep(Lain::Telemetry::OverMasked)).to be_empty
    end

    # Scenario: a human-approved cat of a secret file shows masks
    it "masks both of a file's regions in a human-approved cat, and journals no release" do
      write("deploy.conf", "API_KEY=#{api_key}\nGITHUB_TOKEN=#{token}\n")

      result = bash("cat deploy.conf", authority: :human)

      expect(result.content).to include("<redacted:1>", "<redacted:2>")
      expect(result.content).not_to include(api_key)
      expect(result.content).not_to include(token)
      expect([releases, ledger.released(deploy), ledger.released_digests.to_a]).to eq([[], [], []])
    end

    it "releases nothing on a judged approve" do
      result = bash("cat .lain/config.rb", authority: :automatic)

      expect(result.content).not_to include(api_key)
      expect([releases, ledger.released(config)]).to eq([[], []])
    end

    # Scenario: a value read_file released still shows in a later cat
    it "shows the one region read_file released in a later cat, and masks the other" do
      write("deploy.conf", "API_KEY=#{api_key}\n")
      read(deploy) { _1.dequeue.approve(surface: "spec", authority: :human) }
      File.write(deploy, "API_KEY=#{api_key}\nGITHUB_TOKEN=#{token}\n")

      result = bash("cat deploy.conf", authority: :human)

      expect(result.content).to include(api_key, "GITHUB_TOKEN=<redacted:")
      expect(result.content).not_to include(token)
    end

    it "scans no named file's bytes, even under a human's approval" do
      allow(Lain::Sensitivity::Regions).to receive(:detect).and_call_original

      bash("wc -c .lain/config.rb", authority: :human)

      expect(Lain::Sensitivity::Regions).not_to have_received(:detect).with(one_secret)
    end

    describe "with nothing released" do
      let(:file_facts) { instance_double(Lain::FileFacts::Live) }

      it "asks the file facts nothing about the paths a command names" do
        allow(file_facts).to receive(:file?)

        bash("cat .lain/config.rb", authority: :human)

        expect(file_facts).not_to have_received(:file?)
      end
    end

    it "still parks a later read_file of a file a human-approved cat printed" do
      bash("cat .lain/config.rb", authority: :human)

      expect(read(config).fetch(:result).content).not_to include(api_key)
      expect(parks.length).to eq(1)
    end
  end

  describe "the absolute-path contract the ledger enforces" do
    it "resolves a relative path against the reading worker's cwd, never the process's" do
      write("notes.txt", one_secret)
      absolute = File.join(dir, "notes.txt")
      digest = Lain::Sensitivity::Regions.detect(one_secret).first.digest

      Sync do |task|
        run = task.async { dispatch(effect("notes.txt")) }
        approve(queue)
        run.wait
      end

      expect(ledger.released?(absolute, digest)).to be(true)
    end
  end
end
