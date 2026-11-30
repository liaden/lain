# frozen_string_literal: true

require "yaml"
require "pathname"

# `load`, not `require_relative`: the subject is the extensionless script bin/gitleaks-issuers.
load File.expand_path("../../../bin/gitleaks-issuers", __dir__)

RSpec.describe GitleaksIssuers do
  let(:root) { Pathname.new(File.expand_path("../../..", __dir__)) }
  let(:table) { YAML.safe_load_file(root / "lib/lain/issuer_rules.yml") }
  let(:rules) { table.fetch("rules") }
  let(:corpus) { YAML.safe_load_file(root / "spec/fixtures/sensitivity/issuer_corpus.yml") }

  # Files that hold a token-shaped value on purpose, each with the reason. A hit anywhere else is a
  # real credential or a rule too loose to enable.
  known_test_tokens = {}.freeze

  describe ".extract" do
    let(:toml) do
      <<~TOML
        [[rules]]
        id = "kept"
        keywords = ["zzkp_"]
        entropy = 3.0
        regex = '''zzkp_[a-z0-9]{20}'''
        [[rules]]
        id = "weak-prefix"
        keywords = ["pat"]
        regex = '''\\b(pat[a-z0-9]{14})\\b'''
        [[rules]]
        id = "covered"
        keywords = ["sk-ant"]
        regex = '''\\b(sk-ant-api03-[a-z0-9]{20})\\b'''
        [[rules]]
        id = "lookaround"
        keywords = ["zzla_"]
        regex = '''zzla_(?=[a-z])[a-z0-9]{20}'''
        [[rules]]
        id = "generic"
        keywords = ["acme"]
        regex = '''(?i)acme[a-z0-9]{32}'''
        [[rules]]
        id = "python-group"
        keywords = ["zzpy_"]
        regex = '''zzpy_(?P<body>[a-z0-9]{20})'''
      TOML
    end
    let(:found) { described_class.extract(toml) }

    it "keeps a rule that starts with a fixed prefix, with the entropy gitleaks gave it" do
      expect(found.fetch(:rules)).to eq(
        [{ "id" => "kept", "prefixes" => ["zzkp_"], "regex" => "zzkp_[a-z0-9]{20}", "entropy" => 3.0 }]
      )
    end

    it "lists what it drops with the reason, and ignores a rule with no fixed prefix" do
      expect(found.fetch(:skipped).to_h { [_1.fetch("id"), _1.fetch("reason")] }).to match(
        "weak-prefix" => /prefix.*shorter than 4/, "covered" => /existing shape/, "lookaround" => /lookaround/,
        "python-group" => /Python-style named group/
      )
    end
  end

  describe "issuer_rules.yml" do
    it "lists each kept rule as an id, prefixes and a regex" do
      expect(rules).not_to be_empty
      expect(rules).to all(include("id", "prefixes", "regex", "repo_hits"))
    end

    it "starts every regex with one of its prefixes, with no lookaround and no inline flag" do
      rules.each do |rule|
        literal = rule.fetch("regex").sub(/\A(?:\\b)?\(?(?:\?:)?/, "").delete("\\")
        expect(rule.fetch("prefixes").any? { literal.start_with?(_1) }).to be(true), rule.fetch("id")
        expect(rule.fetch("regex")).not_to match(/\(\?(?:[=!]|<[=!]|[imsx-]+[:)])/), rule.fetch("id")
      end
    end

    it "gives every kept regex a translation into the Rust dialect, and names the rest under skipped" do
      rules.each do |rule|
        shape = { rule.fetch("id") => Regexp.new(rule.fetch("regex")) }
        expect { Lain::Sensitivity::RustShapes.compile(shape) }.not_to raise_error
      end
      expect(table.fetch("skipped")).to all(include("id", "reason"))
    end

    it "has no rule that an existing shape already covers" do
      ids = rules.map { _1.fetch("id") }
      expect(ids).not_to include("github-pat", "anthropic-api-key", "openai-api-key")
    end
  end

  # lain reads these in its own workspace box, which masks every gated path as an empty file.
  describe "the files lib/ holds" do
    let(:held) { Dir.glob("lib/**/*", File::FNM_DOTMATCH, base: root.to_s).select { (root / _1).file? } }
    let(:classifier) { Lain::Sensitivity.new(home: "/home/tester", cwd: root.to_s) }

    it "are all ordinary to the built-in path classifier" do
      expect(held.map { File.extname(_1) }.uniq).to include(".yml", ".json", ".lua", ".toml", ".rb")
      expect(held.reject { classifier.classify((root / _1).to_s).ordinary? }).to eq([])
    end
  end

  describe "hits over the tree" do
    let(:hits) { described_class.scan(rules, described_class.files(root), root:) }

    it "lands only on files named as known test tokens" do
      stray = hits.flat_map { |id, paths| (paths - known_test_tokens.keys).map { "#{id}: #{_1}" } }
      expect(stray).to eq([])
    end

    it "is what the table records" do
      expect(rules.to_h { [_1.fetch("id"), _1.fetch("repo_hits")] }).to eq(
        rules.to_h { [_1.fetch("id"), hits.fetch(_1.fetch("id"), []).size] }
      )
    end
  end

  describe "issuer_corpus.yml" do
    let(:by_id) { rules.to_h { [_1.fetch("id"), Regexp.new(_1.fetch("regex"))] } }

    it "has one positive and one near-miss row for each kept rule" do
      expect(corpus.map { _1.fetch("id") }.sort).to eq(by_id.keys.sort)
      expect(corpus).to all(include("positive", "near_miss"))
    end

    it "matches each positive and not the near-miss through the rule's own regexp" do
      corpus.each do |row|
        regexp = by_id.fetch(row.fetch("id"))
        expect(regexp.match?(row.fetch("positive").join)).to be(true), "#{row["id"]} positive"
        expect(regexp.match?(row.fetch("near_miss").join)).to be(false), "#{row["id"]} near miss"
      end
    end
  end
end
