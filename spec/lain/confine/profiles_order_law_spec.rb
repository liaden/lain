# frozen_string_literal: true

require "tmpdir"

# A human's allow is the authority a call escalates to, so it must never leave the call with less than the
# unparked tier would have given it.
RSpec.describe Lain::Confine::Profiles do
  around do |example|
    Dir.mktmpdir("lain-profiles-law") do |dir|
      @base = File.realpath(dir)
      FileUtils.mkdir_p([File.join(@base, "project"), File.join(@base, "tmp")])
      example.run
    end
  end

  let(:root) { File.join(@base, "project") }
  let(:home) { File.join(@base, "home") }
  let(:probe) { instance_double(Lain::Confine::Probe, supports?: true) }
  let(:masks) { Struct.new(:masks).new([]) }

  def profiles_for(workspace)
    described_class.new(masks:, probe:, home:, root:, workspace:, tmpdir: File.join(@base, "tmp"))
  end

  def request(authority:, rung:, builds:, composed:)
    ruling = Lain::Approval::Escalation::Ruling.allow(rung:, because: "approved", authority:, builds:,
                                                      rule: composed ? Lain::Approval::ComposedTerm.rule_name : nil)
    Lain::Confine::Request.new(ruling:, executables: [], cwd: root, root:, tool_use_id: "toolu_1", grants: [])
  end

  def self.cases
    rungs = [Lain::Approval::Judged::NAME, Lain::Approval::Escalation::Rules::NAME,
             Lain::Approval::Escalation::Bypass::NAME]
    PropCheck::Generators.fixed_hash(
      rung: PropCheck::Generators.one_of(*rungs.map { PropCheck::Generators.constant(_1) }),
      builds: PropCheck::Generators.boolean, composed: PropCheck::Generators.boolean,
      workspace: PropCheck::Generators.boolean
    )
  end

  generator = cases

  it "gives a human's allow a profile covering the automatic allow's, for every rung, build and workspace setting",
     :seam, aggregate_failures: false,
            pending: "a human y on a composed build call gets the reader profile, which does not cover the workspace " \
                     "tier an automatic allow gets" do
    forall(call: generator) do |call:|
      profiles = profiles_for(call[:workspace])
      shape = call.slice(:rung, :builds, :composed)
      automatic = profiles.for(request(authority: :automatic, **shape))
      human = profiles.for(request(authority: :human, **shape))

      expect(human.covers?(automatic)).to be(true), "#{shape.inspect}: #{human.name} does not cover #{automatic.name}"
    end
  end
end
