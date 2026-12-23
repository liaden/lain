# frozen_string_literal: true

RSpec.describe Lain::Shell::Named::Recursive do
  def read(command)
    words = command.split
    described_class.new(words.first, words.drop(1))
  end

  def roots(command) = read(command).roots.map { command.split.drop(1)[_1] }

  it "reads the directories a recursive grep names, and the working directory when it names none" do
    expect(roots("grep -r x .")).to eq(%w[.])
    expect(roots("grep -rn KEY src .")).to eq(%w[src .])
    expect(read("grep -r PASSWORD")).to be_cwd
    expect(read("grep -R x")).to be_cwd
    expect(read("grep x src")).not_to be_cwd
    expect(roots("grep x src")).to be_empty
  end

  it "reads every word as a possible root, and the working directory too, when an option takes a value" do
    ["grep -r -A 3 zz", "grep -r -e zz", "grep -r --include *.env zz", "grep -r -m 1 zz", "grep -r -f /dev/null",
     "rg -g *.env zz", "rg --hidden -e zz", "rg -t env zz", "rg zz -j 4", "rg --max-depth 3 zz",
     "cp -r --backup a b", "cp -r -S x a b"].each do |command|
      expect(read(command)).to be_cwd, command
      expect(roots(command)).to eq(command.split.drop(1).grep_v(/\A-/)), command
    end
  end

  it "reads below a grep told to recurse by its directories option, in any spelling" do
    ["grep -d recurse zz", "grep --directories=recurse zz", "grep --directories recurse zz", "grep -drecurse zz"]
      .each { expect(read(_1)).to be_cwd, _1 }
    expect(read("grep -d skip zz")).not_to be_cwd
  end

  it "reads below a grep whose directories option might say recurse, whatever it was cut to" do
    ["grep -d rec zz", "grep -sdrec zz", "grep --dir=rec zz", "grep --direct=recur zz", "grep -d r zz",
     "grep --directories rec zz", "grep -d"].each { expect(read(_1)).to be_cwd, _1 }
    ["grep -d read zz src", "grep -sdskip zz src", "grep --dir=skip zz src"].each { expect(read(_1)).not_to be_cwd, _1 }
  end

  it "keeps a search with only plain flags precise" do
    expect(read("grep -rn zz src")).not_to be_cwd
    expect(roots("grep -rniH zz src")).to eq(%w[src])
    expect(roots("rg -n -i zz src")).to eq(%w[src])
    expect(read("rg -uu zz")).to be_cwd
  end

  it "always reads below what rg, ag and ack name, and not what du, tree and fd list" do
    expect(read("rg x")).to be_cwd
    expect(roots("rg x src")).to eq(%w[src])
    expect(read("ag KEY")).to be_cwd
    expect(read("ack KEY")).to be_cwd
    ["du -sh", "tree a b", "fd pem keys"].each do |command|
      expect(read(command)).not_to be_cwd, command
      expect(roots(command)).to be_empty, command
    end
  end

  it "reads the roots find names before its expression, and the working directory when it names none" do
    expect(roots("find . -name x")).to eq(%w[.])
    expect(roots("find -L a b -type f")).to eq(%w[a b])
    expect(read("find -name x")).to be_cwd
    expect(read("find . -name x")).not_to be_cwd
  end

  it "reads what tar creates from, and not what it extracts" do
    expect(roots("tar czf - .")).to eq(%w[- .])
    expect(roots("tar -xf a.tar")).to be_empty
  end

  it "reads the sources of a recursive cp, rsync or scp, and the operands of zip -r and diff -r" do
    expect(roots("cp -r . /tmp/x")).to eq(%w[.])
    expect(roots("cp -a a b /tmp/x")).to eq(%w[a b])
    expect(roots("cp -rt d a")).to eq(%w[d a])
    expect(roots("cp a b")).to be_empty
    expect(roots("rsync -a . /tmp/y")).to eq(%w[.])
    expect(roots("scp -r a host:x")).to eq(%w[a])
    expect(roots("zip -r out.zip .")).to eq(%w[.])
    expect(roots("zip out.zip a")).to be_empty
    expect(roots("diff -r . /tmp")).to eq(%w[. /tmp])
  end

  it "reads nothing for a program it does not know" do
    expect(roots("cat a")).to be_empty
    expect(read("cat")).not_to be_cwd
  end
end
