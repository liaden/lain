# frozen_string_literal: true

require "json"

RSpec.describe Lain::Sandbox::Packages::Registry do
  let(:pages) { {} }
  let(:asked) { [] }
  let(:get) do
    lambda do |url|
      asked << url
      pages.fetch(url) { raise Lain::Sandbox::Packages::Registry::Unreadable, "no page #{url}" }
    end
  end
  let(:registry) { described_class.new(get:) }

  def change(ecosystem, name, version)
    Lain::Sandbox::Packages::Changes::Change.new(ecosystem:, file: "Gemfile.lock", name:, version:, previous: nil)
  end

  it "reads a gem's downloads and dates from rubygems' versions list, on one request" do
    rows = [{ "number" => "3.1.0", "created_at" => "2024-03-01T10:00:00.000Z", "downloads_count" => 5_000_000 },
            { "number" => "0.1.0", "created_at" => "2008-02-03T00:00:00.000Z", "downloads_count" => 600_000 }]
    pages["https://rubygems.org/api/v1/versions/rack.json"] = JSON.generate(rows)

    expect(registry.facts(change(:bundler, "rack", "3.1.0"))).to eq(
      described_class::Facts.new(downloads: 5_600_000, first_published: Time.utc(2008, 2, 3),
                                 version_published: Time.utc(2024, 3, 1, 10))
    )
    expect(asked).to eq(["https://rubygems.org/api/v1/versions/rack.json"])
  end

  it "reads a crate's downloads and dates from crates.io" do
    pages["https://crates.io/api/v1/crates/serde"] = JSON.generate(
      "crate" => { "downloads" => 400_000_000, "created_at" => "2014-12-05T20:20:39.487502+00:00" },
      "versions" => [{ "num" => "1.0.200", "created_at" => "2024-04-14T10:00:00.000000+00:00" }]
    )

    expect(registry.facts(change(:cargo, "serde", "1.0.200")))
      .to have_attributes(downloads: 400_000_000, first_published: Time.utc(2014, 12, 5, 20, 20, 39, 487_502),
                          version_published: Time.utc(2024, 4, 14, 10))
  end

  it "reads a package's dates from the npm packument and its last year's downloads from the downloads api" do
    pages["https://registry.npmjs.org/@babel%2fcore"] = JSON.generate(
      "time" => { "created" => "2014-09-28T00:00:00.000Z", "7.1.0" => "2018-08-27T00:00:00.000Z" }
    )
    pages["https://api.npmjs.org/downloads/point/last-year/@babel/core"] = JSON.generate("downloads" => 900_000_000)

    expect(registry.facts(change(:npm, "@babel/core", "7.1.0")))
      .to have_attributes(downloads: 900_000_000, first_published: Time.utc(2014, 9, 28),
                          version_published: Time.utc(2018, 8, 27))
  end

  it "leaves a download figure a registry does not give unknown, never zero" do
    pages["https://registry.npmjs.org/new-thing"] =
      JSON.generate("time" => { "created" => "2026-01-01T00:00:00Z", "1.0.0" => "2026-01-01T00:00:00Z" })
    pages["https://api.npmjs.org/downloads/point/last-year/new-thing"] = JSON.generate("error" => "not found")

    expect(registry.facts(change(:npm, "new-thing", "1.0.0")).downloads).to be_nil
  end

  it "refuses to read a version the registry does not list, or a page that is no JSON" do
    crate = { "downloads" => 1, "created_at" => "2014-12-05T00:00:00Z" }
    pages["https://crates.io/api/v1/crates/serde"] = JSON.generate("crate" => crate, "versions" => [])
    pages["https://rubygems.org/api/v1/versions/rack.json"] = "<html>"

    expect { registry.facts(change(:cargo, "serde", "9.9.9")) }.to raise_error(described_class::Unreadable, /9\.9\.9/)
    expect { registry.facts(change(:bundler, "rack", "1")) }.to raise_error(described_class::Unreadable, /rack/)
  end

  [[:bundler, "../x"], [:cargo, "..%2f..%2fa"], [:cargo, "a/b?x"], [:npm, "../../downloads/point/last-year/lodash"],
   [:npm, "@a/../b"], [:npm, "a?b#c"], [:npm, "@a%2f..%2fb"]].each do |ecosystem, name|
    it "builds no request for the #{ecosystem} name #{name.inspect}, and raises Unreadable" do
      expect { registry.facts(change(ecosystem, name, "1")) }.to raise_error(described_class::Unreadable, /malformed/)
      expect(asked).to be_empty
    end
  end
end
