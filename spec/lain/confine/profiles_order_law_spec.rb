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

  # The human rulings production builds: a parked y is rung surfaces, a remembered one rung auto, neither with a rule.
  def request(authority:, rung:, builds:, contained:)
    ruling = Lain::Approval::Escalation::Ruling.allow(rung:, because: "approved", authority:, builds:, contained:)
    Lain::Confine::Request.new(ruling:, executables: [], cwd: root, root:, tool_use_id: "toolu_1", grants: [])
  end

  def self.cases
    PropCheck::Generators.fixed_hash(
      human_rung: PropCheck::Generators.one_of(*%w[surfaces auto].map { PropCheck::Generators.constant(_1) }),
      rung: PropCheck::Generators.one_of(*[Lain::Approval::Judged::NAME, Lain::Approval::Escalation::Rules::NAME,
                                           Lain::Approval::Escalation::Bypass::NAME]
                                             .map { PropCheck::Generators.constant(_1) }),
      builds: PropCheck::Generators.boolean, contained: PropCheck::Generators.boolean,
      workspace: PropCheck::Generators.boolean
    )
  end

  generator = cases

  it "gives a human's allow a profile covering the automatic allow's, for every rung, build and workspace setting",
     :seam, aggregate_failures: false do
    forall(call: generator) do |call:|
      profiles = profiles_for(call[:workspace])
      shape = call.slice(:builds, :contained)
      automatic = profiles.for(request(authority: :automatic, rung: call[:rung], **shape))
      human = profiles.for(request(authority: :human, rung: call[:human_rung], **shape))

      expect(human.covers?(automatic)).to be(true), "#{call.inspect}: #{human.name} does not cover #{automatic.name}"
    end
  end
end
