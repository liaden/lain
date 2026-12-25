# frozen_string_literal: true

RSpec.describe Lain::Config::Roles do
  let(:path) { "/home/me/.config/lain/config.rb:3" }

  describe ".from" do
    it "names the roles that exist and the nearest one when a role is mistyped" do
      expect { described_class.from({ "reviewr_code" => { "model" => "x" } }, path:) }
        .to raise_error(Lain::Config::Refusal) { |e|
          expect(e.message).to match(/config\.rb:3.*roles` has no role "reviewr_code".*did you mean "reviewer_code"/m)
          expect(e.message).to include("dev", "issue_orchestrator")
          expect(e.message).not_to include("known keys")
        }
    end

    it "refuses a key a role does not take" do
      expect { described_class.from({ "reviewer_code" => { "max_tokens" => 1 } }, path:) }
        .to raise_error(Lain::Config::Refusal, /config\.rb:3.*max_tokens/m)
    end

    it "refuses a role whose value is not a table" do
      expect { described_class.from({ "reviewer_code" => "qwen3:32b" }, path:) }
        .to raise_error(Lain::Config::Refusal, /config\.rb:3/)
    end

    it "refuses a blank model" do
      expect { described_class.from({ "reviewer_code" => { "model" => " " } }, path:) }
        .to raise_error(Lain::Config::Refusal, /model must be a non-blank string/)
    end

    where(:role) { [["auto_approver"], ["court_clerk"], ["harness_improver"]] }
    with_them do
      it "refuses that role, whose spawn no configured model reaches" do
        expect { described_class.from({ role => { "model" => "x" } }, path:) }
          .to raise_error(Lain::Config::Refusal, /config\.rb:3.*#{role} does not take a configured model/m)
      end
    end

    it "says do not take when more than one role is refused" do
      table = { "auto_approver" => { "model" => "x" }, "court_clerk" => { "model" => "x" } }

      expect { described_class.from(table, path:) }
        .to raise_error(Lain::Config::Refusal, /auto_approver, court_clerk do not take a configured model/)
    end

    it "takes every other role the catalog holds" do
      table = (Lain::Role::Catalog.names.map(&:to_s) - described_class::UNHONOURED.map(&:to_s))
              .to_h { |role| [role, { "model" => "m" }] }

      expect { described_class.from(table, path:) }.not_to raise_error
    end
  end

  describe "#choice_for" do
    it "names the configured model and the file and role that chose it" do
      choice = described_class.from({ "reviewer_code" => { "model" => "qwen3:32b" } }, path:).choice_for(:reviewer_code)

      expect([choice.model, choice.declared_by])
        .to eq(["qwen3:32b", "/home/me/.config/lain/config.rb:3 roles reviewer_code"])
    end

    it "is the Null choice for a role with no model, so the run's own applies" do
      expect(described_class.empty.choice_for(:dev)).to be(Lain::Tools::Subagent::ModelChoice::Null)
    end
  end

  describe "#merge" do
    it "lets the other side win per role, each keeping the file that chose it" do
      user = described_class.from({ "dev" => { "model" => "a" }, "reviewer_code" => { "model" => "b" } }, path: "u:1")
      project = described_class.from({ "dev" => { "model" => "c" } }, path: "p:2")
      merged = user.merge(project)

      expect([merged.choice_for(:dev).declared_by, merged.choice_for(:reviewer_code).declared_by])
        .to eq(["p:2 roles dev", "u:1 roles reviewer_code"])
    end
  end
end
