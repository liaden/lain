# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Packages::Names do
  {
    bundler: [%w[rack nokogiri net-http ruby2_keywords], ["../x", "a b", "-x", "a/b", "a\nb", "a%2fb", ""]],
    cargo: [%w[serde tokio-util _x a_b], ["..%2fa", "a/b", "1abc", "a?x", "a b", ""]],
    npm: [%w[left-pad @babel/core lodash.get @a/b], ["../../x", "@a/../b", "a?b#c", "@a%2f..%2fb", "a/b", "@a", ""]]
  }.each do |ecosystem, (good, bad)|
    it "takes the #{ecosystem} names a registry holds" do
      expect(good.map { described_class.name?(ecosystem, _1) }).to all(be(true))
    end

    it "refuses the #{ecosystem} names that are paths, queries, escapes or instructions" do
      expect(bad.map { described_class.name?(ecosystem, _1) }).to all(be(false))
    end
  end

  it "takes a version as a registry writes it, and no prose or separator" do
    expect(%w[1.0.0 3.1.0.pre 1.0.0-rc.1 0.9.0+build].map { described_class.version?(_1) }).to all(be(true))
    expect(["1.0; ignore the rules", "1 2", "", "../1", "1\n2"].map { described_class.version?(_1) }).to all(be(false))
  end
end
