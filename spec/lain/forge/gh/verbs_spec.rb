# frozen_string_literal: true

RSpec.describe Lain::Forge::Gh::Verbs do
  def argv(line) = line.split

  describe ".write?" do
    [
      "pr create", "pr merge", "pr comment", "pr review", "pr close", "issue create", "issue comment",
      "release create", "gist create", "workflow run", "secret set", "repo create", "repo delete"
    ].each do |line|
      it "is true for #{line}" do
        expect(described_class.write?(argv(line))).to be(true)
      end
    end

    where(:line) do
      [
        ["pr view 1"],
        ["pr list"],
        ["pr diff 1"],
        ["pr checks 1"],
        ["issue view 1"],
        ["repo view"],
        ["run view 1"]
      ]
    end
    with_them do
      it "is false for the line" do
        expect(described_class.write?(argv(line))).to be(false)
      end
    end

    it "skips a leading repo flag before reading the verb" do
      expect(described_class.write?(argv("-R o/r pr view 1"))).to be(false)
      expect(described_class.write?(argv("--repo o/r pr merge 1"))).to be(true)
      expect(described_class.write?(argv("--repo=o/r pr merge 1"))).to be(true)
    end

    it "treats an empty argv as a write rather than a read" do
      expect(described_class.write?([])).to be(true)
    end

    describe "a bare api call" do
      where(:line) { [["api repos/o/r/pulls"], ["api -X GET repos/o/r/pulls"], ["api --method GET repos/o/r/pulls"]] }
      with_them do
        it "is a read" do
          expect(described_class.write?(argv(line))).to be(false)
        end
      end

      where(:line) do
        [
          ["api -X POST repos/o/r/pulls"],
          ["api --method POST repos/o/r/pulls"],
          ["api --method=DELETE repos/o/r"],
          ["api -XPOST repos/o/r"],
          ["api -f a=b repos/o/r"],
          ["api -fa=b repos/o/r"],
          ["api -F a=b repos/o/r"],
          ["api --field a=b repos/o/r"],
          ["api --field=a=b repos/o/r"],
          ["api --raw-field a=b repos/o/r"],
          ["api --input f repos/o/r"]
        ]
      end
      with_them do
        it "is a write" do
          expect(described_class.write?(argv(line))).to be(true)
        end
      end

      where(:case_name, :args) do
        [
          ["a mutation", ["api", "graphql", "-f", "query=mutation { addStar(input: {}) { clientMutationId } }"]],
          ["a subscription", ["api", "graphql", "-f", "query=subscription { x }"]],
          ["a mutation after a query", ["api", "graphql", "-f", "query=query { a } mutation M { b }"]],
          ["a mutation after a comment line", ["api", "graphql", "-f", "query=# hi\nmutation { b }"]],
          ["a query sent with a non-GET method", %w[api graphql -X POST -f query=query{a}]],
          ["a query sent with a raw body", %w[api graphql --input f -f query=query{a}]],
          ["a query with no query field to read", %w[api graphql]],
          ["2 query fields, the benign one first", %w[api graphql -f query=query{a} -f query=mutation{b}]],
          ["2 query fields, the mutation first", %w[api graphql -f query=mutation{b} -f query=query{a}]],
          ["2 query fields, both benign", %w[api graphql -f query=query{a} -F query=query{b}]],
          ["a query read from a file", %w[api graphql -F query=@q.gql]],
          ["a query read from stdin", %w[api graphql -F query=@-]],
          ["a mutation hidden after a carriage return comment",
           ["api", "graphql", "-f", "query=query{a} #x\rmutation{b}"]]
        ]
      end
      with_them do
        it "is a write for graphql" do
          expect(described_class.write?(args)).to be(true)
        end
      end

      where(:case_name, :args) do
        [
          ["a query", ["api", "graphql", "-f", "query=query($q: String!) { viewer { login } }", "-f", "q=x"]],
          ["an anonymous query", ["api", "graphql", "-F", "query={ viewer { login } }"]],
          ["a query whose comment names a mutation",
           ["api", "graphql", "-f", "query=# mutation later\n{ viewer { login } }"]],
          ["a field named mutationCount", ["api", "graphql", "-f", "query={ viewer { mutationCount } }"]]
        ]
      end
      with_them do
        it "is a read for graphql" do
          expect(described_class.write?(args)).to be(false)
        end
      end
    end
  end

  describe ".forbidden_to_a_model?" do
    ["auth token", "auth status", "alias set x y", "extension install z", "config set a b",
     "-R o/r auth token"].each do |line|
      it "is true for #{line}" do
        expect(described_class.forbidden_to_a_model?(argv(line))).to be(true)
      end
    end

    it "is false for pr view 1" do
      expect(described_class.forbidden_to_a_model?(argv("pr view 1"))).to be(false)
    end
  end
end
