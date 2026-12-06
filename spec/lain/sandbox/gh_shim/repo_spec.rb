# frozen_string_literal: true

RSpec.describe Lain::Sandbox::GhShim::Repo do
  let(:reads) { [] }
  let(:answers) { { "config" => "git@github.com:octo/app.git\n", "symbolic-ref" => "feature\n" } }
  let(:checkout) do
    Struct.new(:reads, :answers) do
      def out(*git, error:)
        reads << git
        answers.fetch(git.first) { raise error, "no #{git.first}" }
      end
    end.new(reads, answers)
  end
  let(:repo) { described_class.new(root: "/work", host: "github.com", checkout:) }

  it "reads only the origin url and the branch, through the checkout it is given" do
    repo.argv(%w[pr create --title t])

    expect(reads).to eq([%w[config --get remote.origin.url], %w[symbolic-ref --short HEAD]])
  end

  it "reads the branch for a pull request alone" do
    repo.argv(%w[pr list])

    expect(reads.map(&:first)).to eq(%w[config])
  end

  it "reads no git at all when the model names the repository, and the command needs no head" do
    repo.argv(%w[pr view 12 -R a/b])

    expect(reads).to be_empty
  end

  it "refuses a remote it cannot read, or that is on another host" do
    answers["config"] = "https://evil.example/octo/app.git\n"
    expect { repo.argv(%w[pr list]) }.to raise_error(described_class::Unresolved, /origin remote on github.com/)

    answers.delete("config")
    expect { repo.argv(%w[pr list]) }.to raise_error(described_class::Unresolved, /no config/)
  end

  it "refuses a head that is not the checkout's branch, and accepts it in each spelling" do
    %w[--head=feature -Hfeature].each { expect(repo.argv(["pr", "create", _1])).to include("--head", "feature") }
    expect { repo.argv(%w[pr create --head other]) }.to raise_error(described_class::Unresolved, /other/)
  end

  it "reads through a sealed git by default, which runs no program the repository names" do
    expect(described_class.new(root: "/work", host: "github.com").checkout).to be_a(Lain::Isolation::SealedGit)
  end

  it "refuses a branch that is not a plain branch name, so no flag or word rides in on a planted HEAD" do
    odd = ["--repo=evil.example/o/r", "-x", "a b;$(id)", "x..y", "a.lock", "a//b", "a/", ".hidden/", "a\nb"]
    [*odd, ""].each do |name|
      answers["symbolic-ref"] = "#{name}\n"

      expect { repo.argv(%w[pr create --title t]) }.to raise_error(described_class::Unresolved, /branch/), name.inspect
    end
  end

  it "takes an ordinary branch with slashes, dots and dashes" do
    answers["symbolic-ref"] = "feature/sub-x_1.2\n"

    expect(repo.argv(%w[pr create --title t])).to include("--head", "feature/sub-x_1.2")
  end

  describe "a pull request named by no target" do
    it "gets the checkout's branch as its target, as a pull request created gets it as its head" do
      expect(repo.argv(%w[pr view])).to eq(%w[pr view -R octo/app feature])
      expect(repo.argv(%w[pr checks])).to eq(%w[pr checks -R octo/app feature])
      expect(repo.argv(%w[pr diff --name-only])).to eq(%w[pr diff -R octo/app feature --name-only])
      expect(repo.argv(%w[pr view --json title])).to eq(%w[pr view -R octo/app feature --json title])
    end

    it "keeps a target it was given, and reads no branch for it" do
      expect(repo.argv(%w[pr view 12])).to eq(%w[pr view -R octo/app 12])
      expect(reads.map(&:first)).to eq(%w[config])
    end

    it "refuses the branch of a checkout whose HEAD is not a plain branch" do
      answers["symbolic-ref"] = "-x\n"

      expect { repo.argv(%w[pr view]) }.to raise_error(described_class::Unresolved, /branch/)
    end
  end

  describe "a url as the target" do
    it "is the pull request or issue of the resolved repository, and goes to gh as its number" do
      expect(repo.argv(%w[pr view https://github.com/octo/app/pull/12])).to eq(%w[pr view -R octo/app 12])
      expect(repo.argv(%w[issue view https://github.com/octo/app/issues/3#issuecomment-1]))
        .to eq(%w[issue view -R octo/app 3])
      expect(repo.argv(%w[pr view https://github.com/other/thing/pull/4 -R other/thing]))
        .to eq(%w[pr view -R other/thing 4])
    end

    it "is refused for any other repository, host, scheme or path, naming the url" do
      %w[https://github.com/other/thing/pull/12 https://evil.example/octo/app/pull/12
         http://github.com/octo/app/pull/12 https://github.com/octo/app/blob/main/x https://github.com/octo/app
         https://github.com.evil.example/octo/app/pull/1].each do |url|
        expect { repo.argv(["pr", "view", url]) }.to raise_error(described_class::Unresolved, /url/), url
      end
    end

    it "is free text where it is the value of a flag" do
      expect(repo.argv(["pr", "comment", "12", "--body", "see https://evil.example/x"]))
        .to eq(["pr", "comment", "-R", "octo/app", "12", "--body", "see https://evil.example/x"])
    end
  end

  it "leaves no userinfo or query of the remote in the message when it refuses it" do
    answers["config"] = "https://user:s3cret@evil.example/o/r.git?token=abc123#frag\n"

    expect { repo.argv(%w[pr list]) }.to raise_error(described_class::Unresolved) { |e|
      expect(e.message).to include("evil.example/o/r.git").and(satisfy { !_1.match?(/user|s3cret|abc123|frag/) })
    }
  end
end
