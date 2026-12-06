# frozen_string_literal: true

RSpec.describe Lain::Sandbox::GhShim::Allowlist do
  def kind(*words) = described_class.verdict(words).kind

  def why(*words) = described_class.verdict(words).reason

  it "reads these, by command and subcommand" do
    [%w[pr view 12], %w[pr list], %w[pr diff 3], %w[pr checks 3], %w[issue view 4], %w[issue list], %w[repo view],
     %w[run view 9], %w[run list]].each { expect(kind(*_1)).to eq(:read) }
  end

  it "writes these, by command and subcommand" do
    [%w[pr merge 12], %w[pr comment 1 --body hi], %w[pr create --title t], %w[issue comment 5 --body x],
     %w[issue close 5], %w[run rerun 9]].each { expect(kind(*_1)).to eq(:write) }
  end

  it "takes a repo flag before or after the words, when it names owner/repo" do
    [%w[-R o/r pr view 1], %w[pr view 1 -R o/r], %w[pr view 1 --repo o/r], %w[pr view 1 --repo=o/r],
     %w[pr view 1 -Ro/r]].each { expect(kind(*_1)).to eq(:read) }
  end

  it "refuses everything else, naming why, with no kind of read or write" do
    [%w[api graphql], %w[api repos/o/r], %w[extension list], %w[ext install x], %w[alias set a b], %w[auth token],
     %w[config get editor], %w[pr checkout 1], %w[pr unknownverb], %w[myext list], %w[co 1], %w[browse],
     %w[codespace ssh], %w[pr], []].each do |words|
      expect(kind(*words)).to eq(:refused)
      expect(why(*words)).to be_a(String).and(include("gh"))
    end
  end

  it "refuses a host in a flag or in a repo" do
    [%w[pr list -R ghe.host/o/r], %w[pr list --repo ghe.host/o/r], %w[pr list --repo=https://x/o/r],
     %w[pr list -R o], %w[pr list --hostname ghe.host], %w[pr list --hostname=ghe.host], %w[pr list -R]]
      .each { expect(kind(*_1)).to eq(:refused) }
  end

  it "refuses a field that reads a file, and the flags that open a window or a file" do
    [%w[pr comment 1 --body-file x], %w[pr comment 1 -F x], %w[pr create --template t], %w[pr view 1 --web],
     %w[pr view 1 -w], %w[pr comment 1 --editor], %w[issue create --title a -F body=@/etc/x]]
      .each { expect(kind(*_1)).to eq(:refused) }
  end

  it "takes a field whose text starts with @, since the flags that read files are barred by name" do
    [%w[issue create --body=@me], %w[pr list --author=@me], %w[pr list --assignee=@me], %w[pr list --author @me]]
      .each { expect(kind(*_1)).not_to eq(:refused), _1.join(" ") }
  end

  it "bars -t where it means --template, and takes it where it means --title" do
    [%w[pr view 1 -t x], %w[pr list --json number -t x], %w[run view 9 -t x]].each { expect(kind(*_1)).to eq(:refused) }
    [%w[pr create -t t -b b], %w[pr edit 12 -t new], %w[issue create -t t -b b], %w[issue edit 3 -t new]]
      .each { expect(kind(*_1)).to eq(:write), _1.join(" ") }
  end

  it "names the real reason of each barred flag, and says a file of the host only where it reads one" do
    {
      %w[pr comment 1 --body-file x] => "reads a file", %w[pr view 1 --jq .] => "filter", %w[pr view 1 -w] => "window",
      %w[pr list --hostname h] => "another host", %w[pr comment 1 --editor] => "editor",
      %w[pr checks 1 --watch] => "open", %w[pr view 1 --template x] => "template"
    }.each { |words, text| expect(why(*words)).to include(text), words.join(" ") }
    expect(why("pr", "view", "1", "--jq", ".")).not_to include("file")
    expect(why("pr", "list", "--hostname", "h")).not_to include("file")
  end

  it "refuses a repo whose owner or name is a dot path" do
    [%w[pr view 1 -R ../..], %w[pr view 1 -R ./x], %w[run rerun 5 -R o/..], %w[pr view 1 --repo=../x]]
      .each { expect(kind(*_1)).to eq(:refused), _1.join(" ") }
    expect(kind("pr", "view", "1", "-R", "o.r/x.y")).to eq(:read)
  end

  it "refuses an option where the command should be, so a flag cannot hide the verb" do
    expect(kind("--hostname", "x", "pr", "view")).to eq(:refused)
    expect(kind("-x", "pr", "view")).to eq(:refused)
  end

  it "refuses a filter or template on any command, since jq can print the child's whole environment" do
    [%w[pr view 12 --json number --jq $ENV.GH_TOKEN|explode], %w[pr list --json number -q env],
     %w[pr view 1 --template x], %w[pr view 1 -t x], %w[pr list --jq=.], %w[run view 9 --jq .]]
      .each { expect(kind(*_1)).to eq(:refused) }
  end

  it "refuses a flag hidden in a group of short flags, and the flag that reads a host file of json" do
    [%w[pr review 12 -cF /x], %w[pr create -dF /etc/passwd], %w[pr view 12 -cw], %w[pr create --recover /x.json],
     %w[pr create -dq .]].each { expect(kind(*_1)).to eq(:refused) }
  end

  it "takes a group of short flags that holds none barred" do
    expect(kind("pr", "create", "-df")).to eq(:write)
  end

  it "reads a short flag that takes a value as the flag and its value, not as a group" do
    [%w[pr create --title t -Hfeature], %w[pr create --title t -Bmain], %w[pr list -Lten], %w[pr list -ame],
     %w[pr create --title t -Hedit]].each { expect(kind(*_1)).not_to eq(:refused), _1.join(" ") }
    expect(kind("pr", "create", "-dHfeature")).to eq(:write)
    expect(kind("pr", "create", "-dFx")).to eq(:refused)
  end

  describe "the repo a repo view names" do
    it "refuses host/owner/repo naming a host other than the configured one, and a url" do
      expect(kind("repo", "view", "evil.example/o/r")).to eq(:refused)
      expect(why("repo", "view", "evil.example/o/r")).to include("evil.example")
      expect(described_class.verdict(%w[repo view github.com/o/r], host: "ghe.example").kind).to eq(:refused)
      expect(kind("repo", "view", "https://github.com/o/r")).to eq(:refused)
    end

    it "takes the configured host, and a plain owner/repo" do
      expect(described_class.verdict(%w[repo view github.com/o/r], host: "github.com").kind).to eq(:read)
      expect(described_class.verdict(%w[repo view ghe.example/o/r], host: "ghe.example").kind).to eq(:read)
      expect(kind("repo", "view", "o/r")).to eq(:read)
    end
  end

  it "leaves a url or a branch with slashes as the target of a pull request or an issue to the repo check" do
    ["https://github.com/o/r/pull/1", "feature/sub/x", "evil.example/o/r/pull/1"].each do |target|
      expect(kind("pr", "view", target)).to eq(:read)
      expect(kind("issue", "view", target)).to eq(:read)
    end
  end

  describe "a write on a pull request or an issue" do
    it "names its number right after the verb, so it never acts on the current branch" do
      [%w[pr merge --squash], %w[pr merge], %w[pr review --approve], %w[pr comment --body x 12],
       %w[issue close], %w[issue comment --body x], %w[run rerun], %w[pr edit --title x], %w[pr ready]].each do |words|
        expect(kind(*words)).to eq(:refused)
        expect(why(*words)).to include("number")
      end
    end

    it "takes the number as the next word, and a create that has none" do
      [%w[pr merge 12 --squash], %w[pr comment 12 --body x], %w[issue close 5], %w[run rerun 9],
       %w[pr merge 12 -R o/r], %w[-R o/r pr merge 12]].each { expect(kind(*_1)).to eq(:write) }
      [%w[pr create --title t --body b], %w[issue create --title x]].each { expect(kind(*_1)).to eq(:write) }
    end

    it "does not take a word that is not only digits for a number" do
      expect(kind("pr", "merge", "12abc")).to eq(:refused)
      expect(kind("pr", "merge", "../1")).to eq(:refused)
    end
  end

  it "refuses a repo view argument of 2 or more slashes whose first part is not exactly the pinned host" do
    %w[localhost/o/r github.com./o/r evil.example:443/o/r u@evil.example/o/r x@evil.ghe.com/o/r GITHUB.COM/o/r
       //evil.example/o/r /etc/passwd].each do |word|
      expect(kind("repo", "view", word)).to eq(:refused), word
    end
  end

  it "refuses --watch, which holds the call open past lain" do
    expect(kind("pr", "checks", "1", "--watch")).to eq(:refused)
    expect(kind("run", "view", "9", "--watch")).to eq(:refused)
  end

  describe "what runs git in the checkout, which a sandboxed gh never does" do
    it "refuses each, with a reason that says so" do
      {
        %w[pr merge 12 -d] => "local branch", %w[pr merge 12 --delete-branch] => "local branch",
        %w[pr close 12 -d] => "local branch", %w[pr create --fill] => "commits", %w[pr create -f] => "commits",
        %w[pr create --fill-first] => "commits", %w[pr checkout 12] => "not on the list",
        %w[pr status] => "not on the list"
      }.each { |words, text| expect(why(*words)).to include(text), words.join(" ") }
    end

    it "takes a pull request named by a number or a branch" do
      expect([kind("pr", "view", "12"), kind("pr", "view", "feature"), kind("pr", "diff", "-R", "o/r", "3")])
        .to eq(%i[read read read])
    end
  end

  describe "the slash rule" do
    it "holds only a repo view argument and a repo flag to the pinned host, and leaves free text alone" do
      [["pr", "comment", "12", "--body", "lib/lain/x.rb"], ["pr", "create", "--title", "src/lib/x.rb", "--body", "b"],
       ["issue", "comment", "3", "--body", "../../etc"], ["pr", "comment", "12", "--body", "see a/b/c now"],
       ["pr", "create", "--title", "fix a/b/c path", "--body", "https://github.com/octo/app/issues/1 fixed"],
       ["pr", "create", "--title", "t", "--body", "evil.example/o/r"], %w[pr list --label=a/b/c]]
        .each { |words| expect(kind(*words)).not_to eq(:refused), words.inspect }
    end

    it "refuses a repo flag and a repo view argument that name another host, in every spelling" do
      [%w[pr view 12 --repo=evil.example/o/r], %w[pr view 12 -Revil.example/o/r], %w[pr view 12 -R GITHUB.COM/o/r],
       %w[repo view evil.example/o/r]].each { |words| expect(kind(*words)).to eq(:refused), words.join(" ") }
    end

    it "says what it found and what it takes" do
      expect(why("repo", "view", "evil.example/o/r")).to include("evil.example/o/r", "2 slashes", "host/owner/repo")
    end
  end

  describe "splitting a repo and a head from the words" do
    it "takes the repo flags out, the last repo winning, in every spelling" do
      named, rest = described_class.repo_split(%w[pr view -R a/b 1 --repo=c/d -Re/f --json x])

      expect([named, rest]).to eq(["e/f", %w[pr view 1 --json x]])
    end

    it "takes a flag's values in each spelling" do
      values, rest = described_class.take_valued(%w[create --head a --head=b -Hc -H d --title t], %w[--head -H])

      expect([values, rest]).to eq([%w[a b c d], %w[create --title t]])
    end
  end
end
