# frozen_string_literal: true

RSpec.describe SeedRepo do
  # A forked child that leaves through `exit` runs the at_exit hooks it inherited.
  it "keeps the templates it built when a forked child exits normally" do
    built = described_class.at({ "README" => "forked-exit #{Process.pid}\n" })
    derived = described_class.send(:new_template, built)
    exit_normally_in_a_fork

    expect([built, derived].select { |dir| File.directory?(dir) }).to eq([built, derived])
  end

  # SystemExit would be swallowed as an example failure in the child, so end the child's run instead.
  def exit_normally_in_a_fork
    Process.wait(fork do
      $stdout.reopen(File::NULL)
      $stderr.reopen(File::NULL)
      RSpec.world.wants_to_quit = true
      exit 0
    end)
  end
end

RSpec.describe SeedRepo, ".into" do
  around { |example| Dir.mktmpdir { |dir| (@dir = dir) && example.run } }

  it "copies the seed into the directory with the files committed, on main" do
    described_class.into(@dir, "a.txt" => "a\n")

    branch = described_class.git(@dir, "branch", "--show-current").stdout.strip
    tracked = described_class.git(@dir, "ls-files").stdout.split
    clean = described_class.git(@dir, "status", "--porcelain").stdout

    expect([branch, tracked.sort, clean]).to eq(["main", %w[README a.txt], ""])
  end

  it "returns the directory it filled" do
    expect(described_class.into(@dir, {})).to eq(@dir)
  end
end

RSpec.describe SeedGit do
  include described_class

  around { |example| Dir.mktmpdir { |dir| (@dir = dir) && example.run } }

  it "answers git's stripped stdout in the directory" do
    SeedRepo.into(@dir, {})

    expect(seed_git(@dir, "log", "--format=%s")).to eq("seed")
  end

  it "feeds input on stdin" do
    SeedRepo.into(@dir, {})

    expect(seed_git(@dir, "hash-object", "--stdin", input: "x")).to match(/\A\h{40}\z/)
  end
end
