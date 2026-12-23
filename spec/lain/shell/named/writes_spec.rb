# frozen_string_literal: true

RSpec.describe Lain::Shell::Named::Writes do
  def writes(command)
    words = command.split
    subcommand = words.index { !_1.start_with?("-") && _1 != words.first } if words.first == "git"
    described_class.new(words.first, words.drop(1), subcommand: subcommand&.pred)
  end

  def targets(command) = writes(command).targets

  def texts(command)
    words = command.split.drop(1)
    targets(command).map { |index, offset| words[index][offset..] }
  end

  it "takes every operand of tee, touch, mkdir, rm, rmdir, mv, truncate and the chmod family" do
    expect(texts("tee -a log out")).to eq(%w[log out])
    expect(texts("rm -rf d")).to eq(%w[d])
    expect(texts("mv a b")).to eq(%w[a b])
    expect(texts("chmod 777 /etc/shadow")).to include("/etc/shadow")
    expect(texts("chown me f")).to include("f")
  end

  it "takes a target directory over the operands" do
    expect(texts("mv -t d a")).to eq(%w[d a])
    expect(texts("cp -rt d a")).to eq(%w[d])
    expect(texts("cp --target-directory=d a")).to eq(%w[d])
    expect(texts("cp -tdst a")).to eq(%w[dst])
  end

  it "takes only the destination of cp, ln, install, rsync and scp" do
    expect(texts("cp /etc/hosts out")).to eq(%w[out])
    expect(texts("install -p a /usr/local/bin/a")).to eq(%w[/usr/local/bin/a])
    expect(texts("rsync -av src /etc/")).to eq(%w[/etc/])
    expect(texts("scp a host:x")).to eq(%w[host:x])
    expect(texts("install -d a b")).to eq(%w[a b])
  end

  it "takes sed -i files and not the script, or every operand when an option gave the script" do
    expect(texts("sed -i s/a/b/ f g")).to eq(%w[f g])
    expect(texts("sed -e s/a/b/ -i f")).to eq(%w[f])
    expect(texts("sed -i --expr=s/a/b/ f")).to eq(%w[f])
    expect(texts("sed --sandbox -f script -i f")).to eq(%w[f])
    expect(texts("sed s/a/b/ f")).to be_empty
  end

  it "takes dd's of= value from after the equals sign" do
    expect(texts("dd if=/etc/shadow of=out")).to eq(%w[out])
  end

  it "takes an output option's value, attached or apart" do
    expect(texts("sort -o /etc/x a")).to eq(%w[/etc/x])
    expect(texts("gcc -o/etc/x a.c")).to eq(%w[/etc/x])
    expect(texts("curl --output=/etc/x http://h")).to eq(%w[/etc/x])
    expect(texts("curl -o /etc/x http://h")).to eq(%w[/etc/x])
  end

  it "takes tar's archive only when it creates, appends or updates" do
    expect(texts("tar -cf /tmp/a.tar src")).to eq(%w[/tmp/a.tar])
    expect(texts("tar czf out.tgz src")).to eq(%w[out.tgz])
    expect(texts("tar cfT out.tar list")).to include("out.tar")
    expect(texts("tar -xf a.tar")).to be_empty
    expect(texts("tar -xf a.tar --one-top-level=/etc")).to eq(%w[/etc])
  end

  it "takes what git clone, init, worktree add, format-patch and archive write" do
    expect(texts("git clone url /etc/x")).to eq(%w[/etc/x])
    expect(texts("git clone -q url dest")).to eq(%w[dest])
    expect(texts("git init d")).to eq(%w[d])
    expect(texts("git worktree add ../wt")).to eq(%w[../wt])
    expect(texts("git format-patch -o out HEAD")).to eq(%w[out])
    expect(texts("git archive -o /tmp/a.tar HEAD")).to eq(%w[/tmp/a.tar])
    expect(texts("git archive --output=/tmp/a.tar HEAD")).to eq(%w[/tmp/a.tar])
    expect(texts("git --git-dir=/x/.git init")).to eq(%w[/x/.git])
    expect(targets("git log")).to be_empty
    expect(targets("git --git-dir=/x/.git log")).to be_empty
  end

  it "says when git clone, git init and bundle install write the directory they run in" do
    expect([writes("git clone url"), writes("git init"), writes("bundle install")]).to all(be_here)
    expect([writes("git clone url d"), writes("git init d"), writes("git log")]).to all(satisfy { !_1.here? })
  end

  it "takes zip's archive and bundle's --path" do
    expect(texts("zip out.zip a")).to eq(%w[out.zip])
    expect(texts("bundle install --path vendor")).to eq(%w[vendor])
    expect(texts("bundle install --path=vendor")).to eq(%w[vendor])
  end

  it "takes every non-option word when an option's value cannot be placed" do
    expect(texts("install -m 755 a /usr/local/bin/a")).to contain_exactly("755", "a", "/usr/local/bin/a")
    expect(texts("git clone url /out --depth 1")).to include("url", "/out", "1")
    expect(texts("git clone -b main url /out")).to include("main", "/out")
    expect(texts("git clone --separate-git-dir /g url /out")).to include("/g", "url", "/out")
    expect(texts("rsync --exclude x src /dest")).to include("x", "src", "/dest")
    expect(texts("cp --backup a b")).to contain_exactly("a", "b")
    expect(texts("zip -P pw out.zip a")).to include("pw", "out.zip", "a")
    expect(texts("sed -i -b s/a/b/ f")).to include("f")
    expect(texts("tar -C /out -cf a.tar src")).to include("/out", "src")
  end

  it "takes the value of an option it cannot place, attached or apart" do
    expect(texts("bundle install --binstubs /tmp/x")).to include("/tmp/x")
    expect(texts("git init --separate-git-dir=/tmp/x")).to include("/tmp/x")
    expect(texts("git clone --separate-git-dir=/tmp/x url")).to include("/tmp/x")
    expect(texts("rsync --temp-dir=/tmp/x src dst")).to include("/tmp/x")
    expect(texts("rsync --log-file=/tmp/x src dst")).to include("/tmp/x")
    expect(texts("rsync --backup-dir=/tmp/x src dst")).to include("/tmp/x")
    expect(texts("tar --index-file=/tmp/x -cf a.tar src")).to include("/tmp/x")
    expect(texts("sed -n --in-place=.bak -b p f")).to include("f")
  end

  it "takes the operands of a listed program that writes nothing when an option cannot be placed" do
    expect(texts("tar -I prog -xf a.tar")).to include("a.tar")
  end

  it "keeps a program with only plain options precise" do
    expect(texts("cp -rv a b")).to eq(%w[b])
    expect(texts("rsync -avz src /dest")).to eq(%w[/dest])
    expect(texts("git clone -q url /out")).to eq(%w[/out])
    expect(texts("zip -rq out.zip a")).to eq(%w[out.zip])
  end

  it "takes nothing from a program it does not know" do
    expect(targets("cat a b")).to be_empty
  end
end
