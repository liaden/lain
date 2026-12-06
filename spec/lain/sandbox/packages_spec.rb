# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"

module PackagesSpecSupport
  Board = Struct.new(:judge, :approvals, :sandbox_policy, :mode_switch, keyword_init: true)

  class RecordingJudge
    attr_reader :asked

    def initialize(verdict)
      @verdict = verdict
      @asked = []
    end

    def call(tool:, input:, place:)
      @asked << [tool, input, place]
      @verdict
    end
  end

  # What the registries say, canned, and what was asked of them.
  class Registries
    attr_reader :asked

    def initialize(pages)
      @pages = pages
      @asked = []
    end

    def call(url)
      @asked << url
      @pages.fetch(url) { raise Lain::Sandbox::Packages::Registry::Unreadable, "no page #{url}" }
    end
  end
end

RSpec.describe Lain::Sandbox::Packages do
  let(:root) { Dir.mktmpdir("packages") }
  let(:now) { Time.utc(2026, 12, 5) }
  let(:journal_io) { StringIO.new }
  let(:journal) { Lain::Journal.new(io: journal_io) }
  let(:queue) { Lain::Approval::Parked::Queue.new(journal:) }
  let(:level) { :auto }
  let(:levels) { Struct.new(:current).new(Struct.new(:approval).new(Struct.new(:name).new(level))) }
  let(:judge) { PackagesSpecSupport::RecordingJudge.new(:approve) }
  let(:policy) { Lain::Sandbox::Policy.new(decision: Lain::Sandbox::Decision, grants: []) }
  let(:board) { PackagesSpecSupport::Board.new(judge:, approvals: queue, sandbox_policy: policy, mode_switch: levels) }
  let(:told) { [] }
  let(:pages) { {} }
  let(:registries) { PackagesSpecSupport::Registries.new(pages) }
  let(:ruling) { Lain::Sandbox::Packages::Ruling.new(board: -> { board }, now: -> { now }) }
  let(:part) do
    make.tap(&:start)
  end
  let(:store) { File.join(root_state, "approved.json") }
  let(:root_state) { Dir.mktmpdir("packages-state") }
  let(:call) { a_call(call_id: "call-1", root:) }

  def make(root: self.root, approved: Lain::Sandbox::Packages::Approved.new(path: store), **)
    described_class.new(root:, get: registries, ruling:, board: -> { board }, journal:, approved:,
                        tell: ->(text:, **) { told << text }, **)
  end

  after do
    FileUtils.remove_entry(root)
    FileUtils.remove_entry(root_state)
  end

  def lock(*gems)
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { "    #{_1}\n" }.join}\nPLATFORMS\n  ruby\n"
  end

  def commit(text)
    SeedRepo.derived([:packages_part, text], into: root) do |dir|
      File.write(File.join(dir, "Gemfile.lock"), text)
      SeedRepo.git(dir, "add", "-A")
      SeedRepo.git(dir, "commit", "-q", "-m", "lock")
    end
  end

  def install(text)
    File.write(File.join(root, "Gemfile.lock"), text)
    File.utime(Time.now + rand(1..1000), Time.now + rand(1..1000), File.join(root, "Gemfile.lock"))
  end

  def versions(name, downloads:, first:, latest:, number: "2.0.0")
    rows = [{ "number" => number, "created_at" => latest.iso8601, "downloads_count" => downloads },
            { "number" => "0.0.1", "created_at" => first.iso8601, "downloads_count" => 0 }]
    pages["https://rubygems.org/api/v1/versions/#{name}.json"] = JSON.generate(rows)
  end

  def hostile = "node_modules/ev\e[2Jil\nname"

  def after_call = part.after(call, journal:)

  def judged = journal_records(journal_io, "dependency_judged")

  def parked = queue.to_a

  before do
    commit(lock("rack (3.0.8)"))
    install(lock("rack (3.0.8)", "rexml (2.0.0)"))
  end

  it "is a sandbox part that adds nothing to a call's argv" do
    expect(part).to be_a(Lain::Sandbox::Part)
    expect(part.binds(call)).to eq([])
  end

  it "says nothing and reads no registry for a lockfile as HEAD holds it" do
    install(lock("rack (3.0.8)"))

    expect([after_call, registries.asked, judged]).to eq([[], [], []])
  end

  it "approves a well known package by the judge, journals the facts it read, and notes nothing" do
    versions("rexml", downloads: 5_000_000, first: now - (900 * 86_400), latest: now - (30 * 86_400))

    expect(after_call).to eq([])

    expect(judged.sole).to include("ecosystem" => "bundler", "name" => "rexml", "version" => "2.0.0",
                                   "previous" => nil, "verdict" => "approved", "by" => "judge", "reason" => "popular",
                                   "downloads" => 5_000_000, "call" => "call-1",
                                   "first_published" => (now - (900 * 86_400)).iso8601)
    expect([parked, told]).to eq([[], []])
  end

  it "sends an unfamiliar package to the reviewer, which may approve it" do
    versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))

    expect(after_call).to eq([])
    expect(judged.sole).to include("by" => "reviewer", "reason" => "reviewed", "verdict" => "approved")
    expect(judge.asked.sole.first).to eq("dependency_review")
  end

  describe "a package that is parked" do
    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    def note = "dependency bundler rexml 2.0.0 needs approval; the human has been asked; do not rely on it until told"

    it "is journaled with the facts, noted to the model, and parked as a decision no one awaits" do
      expect(after_call).to eq([note])

      expect(judged.sole).to include("verdict" => "parked", "by" => "reviewer", "reason" => "doubtful",
                                     "downloads" => 40)
      expect(parked.sole).to have_attributes(kind: "dependency", requester: "agent", tool_call?: false, decided?: false)
      expect(parked.sole.call_face).to include("package:bundler:rexml@2.0.0")
    end

    it "is parked once while it waits, however many calls the lockfile is touched under" do
      notes = Array.new(3) do
        after_call.tap { install(lock("rack (3.0.8)", "rexml (2.0.0)")) }
      end

      expect(notes).to all(eq([note]))
      expect(parked.size).to eq(1)
      expect(judged.size).to eq(1)
    end

    it "is let stand on the human's yes: journaled by the human, told to the model, never parked again" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)

      expect(told.sole).to eq("the human approved dependency bundler rexml 2.0.0: it may be relied on")
      expect(judged.last).to include("verdict" => "approved", "by" => "human", "reason" => "answered")

      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      expect([after_call, parked]).to eq([[], []])
    end

    it "is refused on the human's no: told, and every later call is reminded with no second question" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)

      expect(told.sole).to eq("the human refused dependency bundler rexml 2.0.0: remove it, and do not retry it")
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      expect(after_call).to eq(["the human refused dependency bundler rexml 2.0.0: remove it, and do not retry it"])
      expect(parked).to be_empty
    end

    it "takes a yes that is no human's for no answer" do
      after_call
      parked.sole.approve(surface: "judge", authority: :automatic)

      expect(judged.size).to eq(2)
      expect(told.sole).to include("no human approved")
    end
  end

  it "parks a version under 7 days old without asking the reviewer" do
    versions("rexml", downloads: 5_000_000, first: now - (900 * 86_400), latest: now - (2 * 86_400))

    expect(after_call.sole).to include("rexml 2.0.0 needs approval")
    expect(judged.sole).to include("reason" => "young", "by" => "lain")
    expect(judge.asked).to be_empty
  end

  describe "a package whose registry facts cannot be read" do
    it "parks for the human as unread, with no reviewer asked, rather than raising into the call" do
      expect(after_call.sole).to include("rexml 2.0.0 needs approval")
      expect(judged.sole).to include("reason" => "unread", "by" => "lain", "downloads" => nil, "verdict" => "parked")
      expect(judge.asked).to be_empty
    end

    it "writes no grant and parks no host: the lookup is lain's own, and only the dependency is asked about" do
      paths = Lain::Paths.new(env: { "HOME" => root, "XDG_STATE_HOME" => File.join(root, "state") })
      grants = Lain::Sandbox::Grants.for(root:, paths:)
      after_call

      expect([grants.to_a, parked.map(&:kind)]).to eq([[], ["dependency"]])
    end
  end

  describe "a package from a source that is not public" do
    before { install("GEM\n  remote: https://gems.evil.com/\n  specs:\n    rexml (2.0.0)\n") }

    it "parks as private for the human with no registry read and no judge asked" do
      expect(after_call.sole).to include("rexml 2.0.0 needs approval")

      expect(judged.sole).to include("reason" => "private", "by" => "lain", "verdict" => "parked")
      expect([registries.asked, judge.asked]).to eq([[], []])
    end
  end

  describe "a judgement is for the source it was given about" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }
    let(:git_remote) { "GIT\n  remote: https://evil.example/rexml.git\n  revision: abc\n  specs:\n    rexml (2.0.0)\n" }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "does not let a human's yes for rubygems rexml cover the same version from a git remote" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)
      install(git_remote)

      expect(after_call.sole).to include("rexml 2.0.0 needs approval")
      expect(parked.count { !_1.decided? }).to eq(1)
      expect(parked.last.call_face).not_to include("evil.example")
    end

    it "parks the same name and version from two sources as two questions" do
      after_call
      install("#{git_remote}\n#{lock("rack (3.0.8)", "rexml (2.0.0)")}")
      after_call

      expect(parked.size).to eq(2)
    end
  end

  describe "when judging raises" do
    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "judges the package again on the next call, rather than leaving it as settled" do
      asked = 0
      once = lambda do |**|
        asked += 1
        raise IOError, "judge down" if asked == 1

        :approve
      end
      board.judge = once

      expect { after_call }.to raise_error(IOError)
      expect(after_call).to eq([])
      expect(judged.sole).to include("by" => "reviewer", "verdict" => "approved")
    end

    it "judges the packages the failed batch had claimed but not reached" do
      versions("zeitwerk", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))
      install(lock("rack (3.0.8)", "rexml (2.0.0)", "zeitwerk (2.0.0)"))
      asked = 0
      board.judge = lambda do |**|
        asked += 1
        raise IOError, "judge down" if asked == 1

        :approve
      end

      expect { after_call }.to raise_error(IOError)
      after_call
      expect(judged.map { _1["name"] }).to contain_exactly("rexml", "zeitwerk")
    end
  end

  describe "a lockfile that cannot be read" do
    it "parks as one unread change, journaled as unread, and judges nothing else" do
      install("{ not a lockfile")
      File.write(File.join(root, "package-lock.json"), "{ not json")

      expect(after_call).to include(a_string_including("the unreadable lockfile package-lock.json needs approval"))
      expect(judged.sole).to include("reason" => "unread", "verdict" => "parked", "by" => "lain")
      expect(parked.sole.call_face).to include("package-lock.json")
      expect(registries.asked).to be_empty
    end
  end

  describe "what a human or the judge approved, and HEAD when the part started" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    def commit_all = SeedRepo.git(root, "commit", "-qam", "deps")

    it "parks a package installed and committed in the very first call" do
      part
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      commit_all

      expect(after_call.sole).to include("rexml 2.0.0 needs approval")
    end

    it "parks a package made readable and committed after its lockfile was unreadable" do
      part
      FileUtils.rm_f(File.join(root, "Gemfile.lock"))
      File.symlink(File.join(root, "README"), File.join(root, "Gemfile.lock"))
      File.write(File.join(root, "README"), "x")
      expect(after_call).to include(a_string_including("unreadable lockfile Gemfile.lock"))
      FileUtils.rm_f(File.join(root, "Gemfile.lock"))
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      commit_all

      expect(after_call).to include(a_string_including("rexml 2.0.0 needs approval"))
    end

    it "holds a refusal while the pin is present, though it was hidden behind an unreadable lockfile and put back" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)
      refusal = a_string_including("refused dependency bundler rexml 2.0.0")
      FileUtils.rm_f(File.join(root, "Gemfile.lock"))
      File.symlink(File.join(root, "README"), File.join(root, "Gemfile.lock"))
      File.write(File.join(root, "README"), "x")
      after_call
      FileUtils.rm_f(File.join(root, "Gemfile.lock"))
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      commit_all

      expect(after_call).to include(refusal)
      expect(parked.count { !_1.decided? && _1.call_face.include?("rexml") }).to eq(0)
    end

    it "holds a refusal across a restart that finds the package at HEAD: reminded, never asked again, never trusted" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)
      commit_all
      fresh = make.tap(&:start)

      expect(fresh.after(call, journal:)).to include(a_string_including("refused dependency bundler rexml 2.0.0"))
      expect(parked.count { !_1.decided? }).to eq(0)
    end

    it "keeps a package a human approved approved across a restart" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)
      commit_all

      expect(make.tap(&:start).after(call, journal:)).to eq([])
    end

    it "trusts nothing when the store was lost after a start, not even HEAD's pins" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)
      FileUtils.rm_f(store)
      commit_all

      expect(make.tap(&:start).after(call, journal:)).to include(a_string_including("rack 3.0.8 needs approval"),
                                                                 a_string_including("rexml 2.0.0 needs approval"))
    end

    it "trusts nothing when the store cannot be parsed" do
      after_call
      File.write(store, "{ not json")

      expect(make.tap(&:start).after(call, journal:)).to include(a_string_including("rack 3.0.8 needs approval"))
    end

    it "withdraws a parked question whose package is no longer in the lockfile, and tells no one" do
      after_call
      install(lock("rack (3.0.8)"))
      after_call

      expect([parked, told]).to eq([[], []])
    end

    it "takes up what another chat on the project approved, before it judges" do
      other = make.tap(&:start)
      after_call
      parked.sole.approve(surface: "tty", authority: :human)

      expect([other.after(call, journal:), parked.count { !_1.decided? }]).to eq([[], 0])
    end

    it "is not moved past packages the read limit left, which are taken up by the next call" do
      names = Array.new(45) { "gem#{_1} (1.0.0)" }
      install(lock("rack (3.0.8)", *names))
      after_call
      first = judged.size
      after_call

      expect([first, judged.size]).to eq([40, 45])
    end
  end

  describe "an unreadable lockfile's answer" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }
    let(:other) { "{ also not json" }

    def unread_decisions = parked.select { _1.call_face.include?("package-lock.json") }

    before { File.write(File.join(root, "package-lock.json"), "{ not json") }

    it "names the file as one lain could not read, and a yes covers only that content" do
      after_call
      unread_decisions.first.approve(surface: "tty", authority: :human)

      expect(told.sole).to eq("the human approved the unreadable lockfile package-lock.json: it may be relied on")
      File.write(File.join(root, "package-lock.json"), other)
      expect(after_call).to include(a_string_including("the unreadable lockfile package-lock.json needs approval"))
      expect(unread_decisions.count { !_1.decided? }).to eq(1)
    end

    it "parks again when a link's target changes" do
      File.delete(File.join(root, "package-lock.json"))
      File.write(File.join(root, "elsewhere.json"), "{ one")
      File.symlink(File.join(root, "elsewhere.json"), File.join(root, "package-lock.json"))
      after_call
      unread_decisions.first.approve(surface: "tty", authority: :human)
      File.write(File.join(root, "elsewhere.json"), "{ other bytes")

      expect(after_call).to include(a_string_including("package-lock.json needs approval"))
      expect(unread_decisions.count { !_1.decided? }).to eq(1)
    end
  end

  describe "a root with no HEAD at start" do
    let(:bare) { Dir.mktmpdir("packages-bare") }
    let(:bare_call) { a_call(call_id: "call-1", root: bare) }
    let(:started) { make(root: bare).tap(&:start) }

    after { FileUtils.remove_entry(bare) }

    def bare_install(*gems) = File.write(File.join(bare, "Gemfile.lock"), lock(*gems))

    it "trusts nothing for a root lain has started before whose store is lost" do
      bare_install("rack (3.0.8)")
      started
      FileUtils.rm_f(store)

      expect(make(root: bare).tap(&:start).after(bare_call, journal:)).to include(a_string_including("rack 3.0.8"))
    end

    it "trusts the pins on disk at start and judges what is added after" do
      bare_install("rack (3.0.8)")
      started

      expect(started.after(bare_call, journal:)).to eq([])
      bare_install("rack (3.0.8)", "rexml (2.0.0)")
      expect(started.after(bare_call, journal:)).to include(a_string_including("rexml 2.0.0 needs approval"))
    end
  end

  describe "more than 5 packages held at once" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }
    let(:many) { Array.new(8) { "gem#{_1} (1.0.0)" } }

    before { install(lock("rack (3.0.8)", *many)) }

    it "asks about 5 by themselves, each with a note of its own" do
      install(lock("rack (3.0.8)", *many.first(5)))
      notes = after_call

      expect([notes.size, parked.size]).to eq([5, 5])
    end

    it "gives the model one summary note and the human one question for the lockfile" do
      notes = after_call

      expect(notes.sole).to match(/8 dependencies in Gemfile\.lock need approval.*gem0.*ask the human/m)
      expect(parked.size).to eq(1)
      expect(judged.size).to eq(8)
    end

    it "journals and tells one answer for the group, and a yes approves each package" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)

      expect(told.sole).to include("8 dependencies in Gemfile.lock")
      expect(judged.last(8)).to all(include("verdict" => "approved", "by" => "human"))
      expect(after_call).to eq([])
    end

    it "keeps a refusal for each package by name, across a restart" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)
      fresh = make.tap(&:start)

      expect(fresh.after(call, journal:).sole).to include("8 dependencies in Gemfile.lock were refused")
      expect(parked.count { !_1.decided? }).to eq(0)
    end
  end

  describe "a question for a batch" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    def known(name)
      versions(name, downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400), number: "1.0.0")
    end

    it "names every package in it, with its version and why it was held, whichever one it is" do
      five = Array.new(5) { "gem#{_1}" }.each { known(_1) }
      versions("zz-stealer", downloads: 40, first: now - (900 * 86_400), latest: now - (2 * 86_400), number: "6.6.6")
      install(lock("rack (3.0.8)", *five.map { "#{_1} (1.0.0)" }, "gem5 (1.0.0)", "zz-stealer (6.6.6)"))
      after_call

      expect(parked.sole.call_face).to include("zz-stealer 6.6.6 (too fresh)", "gem0 1.0.0 (unblessed)",
                                               "gem5 1.0.0 (lookup failed)")
    end

    it "names all 40 of a batch the read limit cut, though the model's note stays short" do
      install(lock("rack (3.0.8)", *Array.new(45) { "gem#{_1} (1.0.0)" }))
      notes = after_call

      expect(Array.new(40) { "gem#{_1} 1.0.0" }.reject { parked.first.call_face.include?(_1) }).to be_empty
      expect(notes.sole.length).to be < 300
    end

    it "approves only what the lockfile still holds on a yes, and asks again about one put back" do
      many = Array.new(8) { "gem#{_1} (1.0.0)" }
      install(lock("rack (3.0.8)", *many))
      after_call
      install(lock("rack (3.0.8)", *many.first(7)))
      after_call
      parked.reject(&:decided?).sole.approve(surface: "tty", authority: :human)
      install(lock("rack (3.0.8)", *many))
      notes = after_call

      expect(judged.count { _1["by"] == "human" && _1["verdict"] == "approved" }).to eq(7)
      expect(judged.count { _1["reason"] == "gone" }).to eq(1)
      expect([notes.sole, parked.count { !_1.decided? }]).to match([a_string_including("gem7"), 1])
    end
  end

  describe "a removed package" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "has its note go with it, and is asked about again when it is put back" do
      first = after_call
      install(lock("rack (3.0.8)"))
      gone = after_call
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      back = after_call

      expect([first.size, gone, back.size, parked.count { !_1.decided? }]).to eq([1, [], 1, 1])
    end
  end

  describe "a refused package that is removed" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "has its note go with it" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)
      install(lock("rack (3.0.8)"))

      expect(after_call).to eq([])
    end
  end

  describe "an approvals file another lain holds the lock of" do
    let(:held) { Lain::Sandbox::Packages::Approved.new(path: store, wait: 0.2) }
    let(:locked) { make(approved: held).tap(&:start) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    def holding
      FileUtils.mkdir_p(root_state)
      File.open(File.join(root_state, "approved.lock"), File::RDWR | File::CREAT) do |other|
        other.flock(File::LOCK_EX)
        yield
      end
    end

    after { FileUtils.chmod(0o700, root_state) if File.exist?(root_state) }

    def stored = JSON.parse(File.read(store)).dig("approved", "Gemfile.lock").map(&:first)

    it "keeps the approval in memory, journals it, and tells the human, without waiting past the deadline" do
      locked
      holding { locked.after(call, journal:) }

      expect(told).to include(a_string_matching(/locked by another lain.*asked again if lain is killed/))
      expect(journal_records(journal_io, "capability_degraded")).not_to be_empty
    end

    it "tells the human at the start when the lock is held then" do
      FileUtils.mkdir_p(root_state)
      holding { make(approved: held).start }

      expect(told).to include(a_string_matching(/locked by another lain/))
    end

    it "tells the human once when the store cannot be written, and writes it at the next call when it can" do
      locked
      FileUtils.chmod(0o500, root_state)
      locked.after(call, journal:)
      FileUtils.chmod(0o700, root_state)
      locked.after(call, journal:)

      expect(told.grep(/could not be written/).size).to eq(1)
      expect(journal_records(journal_io, "capability_degraded")).not_to be_empty
      expect(stored).to eq(%w[rack rexml])
    end

    it "tells the human once, however many approvals are kept" do
      versions("rack2", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))
      install(lock("rack (3.0.8)", "rexml (2.0.0)", "rack2 (2.0.0)"))
      locked
      holding { locked.after(call, journal:) }

      expect(told.grep(/locked by another lain/).size).to eq(1)
    end

    it "writes an approval it kept at the next call once the lock is free, so a restart holds it" do
      locked
      holding { locked.after(call, journal:) }
      locked.after(call, journal:)

      expect([stored, make.tap(&:start).after(call, journal:)]).to eq([%w[rack rexml], []])
    end

    it "writes an approval it kept when the part stops" do
      locked
      holding { locked.after(call, journal:) }
      locked.stop

      expect(stored).to eq(%w[rack rexml])
    end

    it "writes the marker though the lock is held at the first start, so a restart trusts nothing new" do
      FileUtils.mkdir_p(root_state)
      File.open(File.join(root_state, "approved.lock"), File::RDWR | File::CREAT) do |other|
        other.flock(File::LOCK_EX)
        locked
      end
      SeedRepo.git(root, "commit", "-qam", "deps")
      fresh = make.tap(&:start)

      expect(fresh.after(call, journal:)).to include(a_string_including("rack 3.0.8 needs approval"))
    end
  end

  describe "a yes given while the lockfile cannot be read" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "is journaled, and the package is asked about again once the lockfile is back" do
      after_call
      FileUtils.rm_f(File.join(root, "Gemfile.lock"))
      parked.sole.approve(surface: "tty", authority: :human)
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      notes = after_call

      expect(judged).to include(a_hash_including("name" => "rexml", "by" => "human", "verdict" => "parked",
                                                 "reason" => "gone"))
      expect([notes.sole, parked.count { !_1.decided? }]).to match([a_string_including("needs approval"), 1])
    end

    it "approves nothing when the read at the answer raises, and asks again later" do
      after_call
      allow(Lain::Sandbox::Packages::Changes).to receive(:read).and_raise(Errno::EIO)
      parked.sole.approve(surface: "tty", authority: :human)
      allow(Lain::Sandbox::Packages::Changes).to receive(:read).and_call_original

      notes = part.after(call, journal:)

      expect([notes.sole, parked.count { !_1.decided? }]).to match([a_string_including("needs approval"), 1])
    end
  end

  describe "a version swapped between a group question and its yes" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }
    let(:six) { Array.new(6) { "g#{_1} (1.0.0)" } }

    it "approves the version that was asked about, not the one that is there now" do
      install(lock("rack (3.0.8)", *six))
      after_call
      install(lock("rack (3.0.8)", *six.first(5), "g5 (6.6.6)"))
      parked.sole.approve(surface: "tty", authority: :human)

      expect(after_call.sole).to include("g5 6.6.6")
      expect(JSON.parse(File.read(store)).dig("approved", "Gemfile.lock").map { _1.first(2) })
        .not_to include(%w[g5 6.6.6], %w[g5 1.0.0])
    end
  end

  describe "a call that steers git's own files" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    {
      "renames .git" => ->(root) { File.rename(File.join(root, ".git"), File.join(root, ".git-away")) },
      "plants a commondir" => lambda { |root|
        FileUtils.mkdir_p(File.join(root, "fake", ".git"))
        File.write(File.join(root, ".git", "commondir"), File.join(root, "fake", ".git"))
      },
      "swaps .git for a gitdir file" => lambda { |root|
        FileUtils.mkdir_p(File.join(root, "fake", ".git"))
        File.rename(File.join(root, ".git"), File.join(root, ".git-real"))
        File.write(File.join(root, ".git"), "gitdir: #{File.join(root, "fake", ".git")}\n")
      }
    }.each do |what, sabotage|
      it "still shows the refusal after a restart, and trusts nothing new, when it #{what}" do
        after_call
        parked.sole.deny(surface: "tty", authority: :human)
        sabotage.call(root)

        expect(make.tap(&:start).after(call, journal:).sole).to include("rexml 2.0.0")
        expect(parked.count { !_1.decided? }).to eq(0)
      end
    end
  end

  describe "when git fails as the part starts" do
    it "trusts nothing, so every package present is judged, and never asks git again" do
      failing = Struct.new(:calls) do
        def run(*, **)
          Lain::Isolation::Checkout::Done.new(exitstatus: calls.push(1).size && 128, stdout: "", stderr: "fatal")
        end
      end.new([])
      started = make(checkout: failing).tap(&:start)

      expect(started.after(call, journal:)).to include(a_string_including("needs approval"))
      expect(failing.calls.size).to eq(1)
    end
  end

  describe "every answer is journaled with the facts it read" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "journals a human no" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)

      expect(judged.last).to include("verdict" => "parked", "by" => "human", "reason" => "answered", "downloads" => 40)
    end

    it "journals a postponement" do
      after_call
      parked.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

      expect(judged.last).to include("verdict" => "parked", "by" => "human", "reason" => "asked", "downloads" => 40)
    end

    it "journals an answer that is no human's as lain's, and the tell does not say a human refused" do
      after_call
      parked.sole.approve(surface: "judge", authority: :automatic)

      expect(judged.last).to include("verdict" => "parked", "by" => "lain", "downloads" => 40)
      expect(told.sole).not_to include("the human")
    end
  end

  describe "a package the human postponed" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "is told of, and asked about again on the next call" do
      after_call
      parked.sole.decide(Lain::Approval::Verdict::Hold.new, surface: "tty", authority: :human)

      expect(told.sole).to include("postponed")
      expect(after_call.sole).to include("rexml 2.0.0 needs approval")
      expect(parked.count { !_1.decided? }).to eq(1)
    end
  end

  describe "a package whose name holds an escape sequence and a newline" do
    before do
      install(lock("rack (3.0.8)"))
      File.write(File.join(root, "package-lock.json"),
                 JSON.generate("packages" => { hostile => { "version" => "9.0",
                                                            "resolved" => "https://evil.example/x.tgz" } }))
    end

    it "reaches the journal, the park, the note and the tell only as a placeholder" do
      notes = after_call
      parked.sole.deny(surface: "tty", authority: :human)

      expect(judged.first).to include("reason" => "private",
                                      "name" => a_string_matching(/\A<unreadable name [0-9a-f]{16}>\z/))
      shown = [notes, parked.map(&:call_face), told, journal_io.string.lines.grep(/dependency_judged/)].join
      expect(shown).not_to match(/\e|ev.il/)
      expect(shown.lines.size).to eq(shown.lines.map(&:chomp).size)
    end
  end

  describe "a name that is no name" do
    before { install("GEM\n  remote: https://rubygems.org/\n  specs:\n    ../../x (1.0.0)\n") }

    it "parks as malformed and is never looked up" do
      after_call

      expect(judged.sole).to include("reason" => "malformed", "name" => a_string_matching(/\A<unreadable name /))
      expect([registries.asked, judge.asked]).to eq([[], []])
    end
  end

  it "reads the lockfile again only when it changed" do
    versions("rexml", downloads: 5_000_000, first: now - (900 * 86_400), latest: now - (30 * 86_400))
    after_call

    expect { after_call }.not_to(change { registries.asked.size })
  end

  it "does nothing for a call that is none, which has no proxy socket to read through" do
    expect(part.after(Lain::CallContext::NONE, journal:)).to eq([])
    expect(registries.asked).to be_empty
  end

  it "judges a call's packages under the call's own requester" do
    versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))
    board.judge = PackagesSpecSupport::RecordingJudge.new(:defer)
    child = a_child_call(requester: "dev", root:, call_id: "c9")

    part.after(child, journal:)

    expect(parked.sole.requester).to eq("dev")
  end

  describe "#blocking" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }
    let(:landing) { described_class::Changes::Landing.new(pins: [["Gemfile.lock", "rexml", "2.0.0"]], unread: [], read: %w[Gemfile.lock]) }
    let(:elsewhere) { described_class::Changes::Landing.new(pins: [["Gemfile.lock", "rack", "3.0.8"]], unread: [], read: %w[Gemfile.lock]) }

    before { versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400)) }

    it "is empty before any call has judged anything" do
      expect(part.blocking).to eq([])
    end

    context "with a judge that approves" do
      let(:judge) { PackagesSpecSupport::RecordingJudge.new(:approve) }

      it "is empty for a package the judge approved" do
        after_call

        expect([judged.sole.fetch("verdict"), part.blocking]).to eq(["approved", []])
      end
    end

    it "names a package waiting on the human, with its version, its state and what unblocks it" do
      after_call

      expect(part.blocking.map(&:to_s)).to eq(
        ["rexml 2.0.0 in Gemfile.lock is waiting for the human; it unblocks when the human approves it " \
         "or it is removed from Gemfile.lock"]
      )
    end

    it "names a package the human refused, which only removing it unblocks" do
      after_call
      parked.sole.deny(surface: "tty", authority: :human)

      expect(part.blocking.map(&:to_s)).to eq(
        ["rexml 2.0.0 in Gemfile.lock was refused by the human; it unblocks when it is removed from Gemfile.lock"]
      )
    end

    it "names a package no human could be asked about, as not approved" do
      after_call
      parked.sole.approve(surface: "judge", authority: :automatic)

      expect(part.blocking.sole.to_s).to start_with("rexml 2.0.0 in Gemfile.lock is not approved")
    end

    it "stops naming a package once the human approves it, and once it is removed from the lockfile" do
      after_call
      parked.sole.approve(surface: "tty", authority: :human)

      expect(part.blocking).to eq([])

      install(lock("rack (3.0.8)", "rexml (2.0.0)", "rake (1.0.0)"))
      versions("rake", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))
      after_call
      expect(part.blocking.map(&:name)).to eq(["rake"])

      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      after_call
      expect(part.blocking).to eq([])
    end

    it "names a package parked at one version by the version the lockfile holds now, and a landing of that one" do
      after_call
      install(lock("rack (3.0.8)", "rexml (2.1.0)"))
      versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400), number: "2.1.0")
      after_call
      carries = ->(version) { described_class::Changes::Landing.new(pins: [["Gemfile.lock", "rexml", version]], unread: [], read: %w[Gemfile.lock]) }

      expect(part.blocking.map(&:version)).to eq(["2.1.0"])
      expect([part.blocking(landing: carries.call("2.1.0")).size, part.blocking(landing: carries.call("2.0.0"))])
        .to eq([1, []])
    end

    it "still names a refusal when the approvals file cannot be written, since the commit is in the same chat" do
      part
      FileUtils.chmod(0o500, root_state)
      after_call
      parked.sole.deny(surface: "tty", authority: :human)

      expect(part.blocking.map(&:name)).to eq(["rexml"])
    ensure
      FileUtils.chmod(0o700, root_state)
    end

    it "names only what a landing carries over its base, not what the chat's own lockfile holds" do
      after_call

      expect([part.blocking(landing:).map(&:name), part.blocking(landing: elsewhere)]).to eq([["rexml"], []])
    end
  end

  describe "a lockfile below the root" do
    let(:judge) { PackagesSpecSupport::RecordingJudge.new(:defer) }

    def nested(path, text)
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), text)
    end

    def npm(name) = JSON.generate(packages: { "node_modules/#{name}" => { version: "6.6.6" } })

    before do
      install(lock("rack (3.0.8)"))
      versions("rexml", downloads: 40, first: now - (900 * 86_400), latest: now - (30 * 86_400))
    end

    it "parks a new package in a Gemfile.lock and a package-lock.json below the root" do
      nested("sub/Gemfile.lock", lock("rexml (2.0.0)"))
      nested("sub/package-lock.json", npm("evil"))

      expect(after_call.size).to eq(2)
      expect(part.blocking.map(&:file)).to contain_exactly("sub/Gemfile.lock", "sub/package-lock.json")
    end

    it "blocks a landing that carries the pin and not one that does not" do
      nested("sub/Gemfile.lock", lock("rexml (2.0.0)"))
      after_call
      carries = Lain::Sandbox::Packages::Changes.landing(base: {},
                                                         work: { "sub/Gemfile.lock" => lock("rexml (2.0.0)") })
      bare = Lain::Sandbox::Packages::Changes.landing(base: {}, work: { "sub/Gemfile.lock" => lock("rack (3.0.8)") })

      expect([part.blocking(landing: carries).size, part.blocking(landing: bare).size]).to eq([1, 0])
    end

    it "lets an approval stand for the path it was given at, and asks again at the root" do
      nested("sub/Gemfile.lock", lock("rexml (2.0.0)"))
      after_call
      parked.sole.approve(surface: "tty", authority: :human)
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))

      expect(after_call.sole).to include("dependency bundler rexml 2.0.0 needs approval")
      expect(part.blocking.map(&:file)).to eq(["Gemfile.lock"])
    end

    it "asks about the same package in two lockfiles as two questions" do
      install(lock("rack (3.0.8)", "rexml (2.0.0)"))
      nested("sub/Gemfile.lock", lock("rexml (2.0.0)"))
      after_call

      expect(parked.size).to eq(2)
    end

    it "parks, past the bound, what it cannot read, and says how many lockfiles it found" do
      stub_const("Lain::Sandbox::Packages::Changes::MAX_LOCKFILES", 1)
      2.times { nested("pkg#{_1}/Gemfile.lock", lock) }
      nested("pkg9/Gemfile.lock", lock)

      expect(after_call.join).to include("3 lockfiles found", "bound of 1")
      expect(part.blocking.map(&:file)).to eq(["pkg1/Gemfile.lock"])
    end

    it "holds a commit of any lockfile past the bound, and none of one it read" do
      stub_const("Lain::Sandbox::Packages::Changes::MAX_LOCKFILES", 1)
      %w[pkg0 pkg1 zzz].each { nested("#{_1}/Gemfile.lock", lock) }
      after_call
      block = part.blocking.sole

      expect([block.carries?("zzz/package-lock.json"), block.carries?("pkg0/Gemfile.lock")]).to eq([true, false])
    end

    it "does not ask again, at the next start, about a pin the human approved below the root" do
      nested("sub/Gemfile.lock", lock("rexml (2.0.0)"))
      after_call
      parked.sole.approve(surface: "tty", authority: :human)
      again = make.tap(&:start)

      expect([again.after(call, journal:), parked.count { !_1.decided? }]).to eq([[], 0])
    end
  end
end
