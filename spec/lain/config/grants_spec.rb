# frozen_string_literal: true

RSpec.describe Lain::Config::Grants do
  def table(**keys) = described_class.from(keys.transform_keys(&:to_s), path: "config.rb:3")

  def declared(hosts: [], devices: [], always_ask: [], project_grants: false)
    described_class.new(hosts:, devices:, always_ask:, project_grants:)
  end

  describe ".from" do
    it "reads the three lists and the switch, frozen" do
      grants = table(hosts: %w[crates.io], devices: %w[/dev/kvm], always_ask: %w[static.crates.io],
                     project_grants: true)

      expect([grants.hosts, grants.devices, grants.always_ask, grants.project_grants])
        .to eq([%w[crates.io], %w[/dev/kvm], %w[static.crates.io], true])
      expect(Ractor.shareable?(grants)).to be(true)
    end

    it "declares nothing, and refuses project grants, when the table is absent" do
      expect(described_class.from(nil, path: nil)).to eq(described_class.empty)
      expect(described_class.empty).to eq(declared)
    end

    it "refuses a typo naming the line, the key and the known keys" do
      expect { table(host: %w[a]) }
        .to raise_error(Lain::Config::Refusal, /config\.rb:3.*host.*hosts.*devices.*always_ask.*project_grants/m)
    end

    it "refuses a list that is not an array of non-blank strings" do
      expect { table(hosts: "crates.io") }.to raise_error(Lain::Config::Refusal, /hosts/)
      expect { table(devices: [3]) }.to raise_error(Lain::Config::Refusal, /devices/)
      expect { table(always_ask: [" "]) }.to raise_error(Lain::Config::Refusal, /always_ask/)
    end

    it "refuses a host with a wildcard, naming the row, since a host is granted by its whole name" do
      expect { table(hosts: %w[crates.io *.x.com]) }
        .to raise_error(Lain::Config::Refusal, /config\.rb:3.*hosts.*wildcard.*"\*\.x\.com"/m)
      expect { table(hosts: %w[*]) }.to raise_error(Lain::Config::Refusal, /"\*"/)
    end

    it "refuses a project_grants that is not true or false" do
      expect { table(project_grants: "off") }.to raise_error(Lain::Config::Refusal, /project_grants/)
    end

    it "keeps each name once" do
      expect(table(hosts: %w[a a b]).hosts).to eq(%w[a b])
    end
  end

  describe "#meet" do
    it "does not count a project's hosts or devices when the user file does not allow project grants" do
      user = declared(hosts: %w[crates.io])
      project = declared(hosts: %w[paste.example], devices: %w[/dev/kvm])

      expect(user.meet(project)).to eq(declared(hosts: %w[crates.io]))
    end

    it "counts a project's hosts and devices when the user file allows them" do
      user = declared(hosts: %w[crates.io], project_grants: true)
      project = declared(hosts: %w[paste.example], devices: %w[/dev/kvm])

      expect(user.meet(project)).to eq(declared(hosts: %w[crates.io paste.example], devices: %w[/dev/kvm],
                                                project_grants: true))
    end

    it "always counts a project's always_ask rows" do
      user = declared(hosts: %w[static.crates.io], always_ask: %w[a])
      project = declared(always_ask: %w[static.crates.io])

      expect(user.meet(project).always_ask).to eq(%w[a static.crates.io])
    end

    it "takes project_grants from the user file only, whatever the project says" do
      expect(declared.meet(declared(project_grants: true)).project_grants).to be(false)
    end
  end

  describe "#declared" do
    def row(kind, subject, source) = described_class::Row.new(kind:, subject:, source:)

    it "names the user file for its own rows and the project file for the ones the user file accepts" do
      user = declared(hosts: %w[crates.io], devices: %w[/dev/kvm], project_grants: true)
      project = declared(hosts: %w[paste.example crates.io])

      expect(user.declared(project)).to eq([row(:host, "crates.io", "user file"), row(:device, "/dev/kvm", "user file"),
                                            row(:host, "paste.example", "project file")])
    end

    it "leaves out a project's rows when the user file does not accept them" do
      expect(declared(hosts: %w[a]).declared(declared(hosts: %w[b])).map(&:subject)).to eq(%w[a])
    end
  end

  describe "the meet is lawful" do
    names = %w[a b].freeze
    subsets = (0..names.size).flat_map { |size| names.combination(size).to_a }
    population = subsets.product(subsets, subsets, [true, false]).map do |hosts, devices, always_ask, project_grants|
      described_class.new(hosts:, devices:, always_ask:, project_grants:)
    end
    pairs = population.product(population)

    # Fewer grants, more rows to ask about.
    at_or_below = lambda do |low, high|
      (low.hosts - high.hosts).empty? && (low.devices - high.devices).empty? &&
        (high.always_ask - low.always_ask).empty?
    end

    it "is at or below the user's for every pair that does not accept project grants" do
      declining = pairs.reject { |user, _| user.project_grants }

      expect(declining.find { |user, project| !at_or_below.call(user.meet(project), user) }).to be_nil
    end

    it "only ever adds what the user file accepted from the project, for every pair" do
      escaped = pairs.find do |user, project|
        met = user.meet(project)
        allowed = user.project_grants ? project : user
        (met.hosts - user.hosts - allowed.hosts).any? || (met.devices - user.devices - allowed.devices).any?
      end

      expect(escaped).to be_nil
    end

    it "never drops an always_ask row of either file" do
      expect(pairs.find { |user, project| (user.always_ask | project.always_ask) != user.meet(project).always_ask })
        .to be_nil
    end
  end
end
