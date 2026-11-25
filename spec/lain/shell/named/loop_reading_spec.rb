# frozen_string_literal: true

RSpec.describe Lain::Shell::Named::LoopReading do
  def named(command) = Lain::Shell::Named.of(command, cwd: "/p", home: "/home/u")

  describe "a 2nd variable the body assigns from the loop variable" do
    it "names each file the 2nd variable names" do
      result = named('for i in 1 2 3; do f=/p/logs/run$i.err; echo "== $f"; tail -5 "$f"; done')

      expect(result).not_to be_opaque
      expect(result.paths.map(&:resolved)).to eq(%w[/p/logs/run1.err /p/logs/run2.err /p/logs/run3.err])
    end

    it "reads each assignment in order, so a later one may build on an earlier one" do
      expect(named("for i in a b; do d=src/$i; f=${d}.rb\ncat $f; done").paths.map(&:resolved))
        .to eq(%w[/p/src/a.rb /p/src/b.rb])
    end

    it "reads an option letter that spells the 2nd variable's name as an option" do
      expect(named("for i in a b; do f=$i.log; tail -f $f; done").paths.map(&:resolved)).to eq(%w[/p/a.log /p/b.log])
    end

    it "names a write through the 2nd variable" do
      expect(named("for i in a b; do o=$i.out; sed -n 1p $i > $o; done").written.map(&:resolved))
        .to eq(%w[/p/a.out /p/b.out])
    end
  end

  describe "a word in the body that only spells a name" do
    it "reads a loop whose 1-letter name is also an option letter the body passes" do
      {
        "for i in a b; do grep -i line $i.txt; done" => %w[/p/a.txt /p/b.txt],
        "for f in a b; do tail -f $f; done" => %w[/p/a /p/b], "for d in a b; do ls -d $d; done" => %w[/p/a /p/b],
        "for n in a b; do head -n 5 $n; done" => %w[/p/a /p/b], "for s in a b; do sort -s $s; done" => %w[/p/a /p/b],
        "for e in a b; do grep -e x $e; done" => %w[/p/a /p/b], "for c in a b; do wc -c $c; done" => %w[/p/a /p/b],
        "for m in a b; do ls -m $m; done" => %w[/p/a /p/b], "for x in a b; do tar -x -f $x; done" => %w[/p/a /p/b],
        "for color in a b; do ls --color=auto $color; done" => %w[/p/a /p/b]
      }.each do |command, paths|
        expect(named(command)).not_to be_opaque, command
        expect(named(command).paths.map(&:resolved)).to include(*paths), command
      end
    end

    it "reads a loop whose name is also a plain word the body passes" do
      expect(named("for file in a b; do echo file; cat $file; done").paths.map(&:resolved)).to eq(%w[/p/a /p/b])
    end

    it "reads a builtin's name passed as an argument, which the walk refuses only where it runs" do
      expect(named("for i in a b; do find . -name $i; done")).not_to be_opaque
      expect(named("for i in a b; do grep -rn set $i; done").paths.map(&:resolved)).to eq(%w[/p/a /p/b])
    end
  end

  describe "a body it cannot prove" do
    it "stays opaque when the 2nd variable is built from a substitution" do
      expect(named("for i in 1 2; do f=$(ls /p | head -$i); cat $f; done")).to be_opaque
    end

    it "stays opaque for an assignment value bash would expand further or split" do
      ['for i in a; do f="$i x"; cat $f; done', "for i in a; do f=$i*; cat $f; done",
       "for i in a; do f=~/$i; cat $f; done", "for i in a; do f=`ls`; cat $f; done",
       "for i in a; do f=$g/$i; cat $f; done", "for i in a; do f=$((i+1)); cat $f; done",
       "for i in a; do f=time; $f cat $i; done", "for i in a; do f=done; $f; done"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "stays opaque when the 2nd variable is touched anywhere but its leading assignment" do
      ["for i in a b; do f=$i; [ -s $i ] && f=x; cat $f; done", "for i in a; do f=$i; read f; cat $f; done",
       "for i in a; do f=$i; f+=.rb; cat $f; done", "for i in a; do f=$i; cat ${f%.err}; done",
       "for i in a; do f=$i; cat ${f:-x}; done", "for i in a; do f=$i; unset f; cat $f; done",
       "for i in a; do f=$i; printf -v f %s x; cat $f; done", "for i in a; do f=$i; printf -vf %s x; cat $f; done",
       "for i in a; do cat $f; f=$i; done",
       "for i in a; do f=$i cat $f; done", "for i in a; do f=$i; declare f=x; cat $f; done"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "stays opaque for a body that changes how the loop variable or the passes are read" do
      ["for i in a b; do cat $i; break; done", "for i in a b; do cat $i; continue; done",
       "for i in a; do read x; cat $i; done", "for i in a; do i=b; cat $i; done",
       "for i in a; do printf -v i %s b; cat $i; done", "for i in a; do printf -vi %s b; cat $i; done",
       "for i in /p/a; do IFS=/; cat $i; done",
       "for i in a; do set -- x; cat $i; done", "for i in a; do cat <<EOF\n$i\nEOF\ndone",
       "for i in a; do eval cat $i; done", "for i in a; do source $i; done", "for i in a; do . $i; done",
       "for i in 1; do cat $((i+1)); done", "for i in 1; do cat ${i:0:1}; done",
       "for i in 1; do cat ${i/1/2}; done", "for i in time; do $i cat .env; done"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "leaves a 2nd variable unread when the body assigns it again later" do
      unrolled = described_class.unrolled(Lain::Shell::Parse.new.call("for i in a; do f=$i; cat $f; f=b; cat $f; done"))
      expect(unrolled.source).to eq("f=a; cat $f; f=b; cat $f")
    end

    it "does not unroll such a body at all" do
      expect(described_class.unrolled(Lain::Shell::Parse.new.call("for i in a b; do cat $i; break; done"))).to be_nil
    end
  end
end
