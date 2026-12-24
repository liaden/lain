# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Shell::Named do
  def named(command, cwd: "/p", home: "/home/u") = described_class.of(command, cwd:, home:)

  def resolved(command, **) = named(command, **).paths.map(&:resolved)

  it "offers only the surviving class-level API" do
    own = described_class.singleton_methods(false) - Data.singleton_methods - %i[new [] members inspect]

    expect(own).to match_array(%i[of for_call for_input directory_of resolved field_of from stages git_stats_only?])
  end

  describe "a command's paths without per-program roles" do
    it "lists the words that show a path, a redirect target included, and is not opaque" do
      result = named("cat ./a.txt > out.txt")

      expect(result.paths.map(&:resolved)).to eq(%w[/p/a.txt /p/out.txt])
      expect(result).not_to be_opaque
    end

    it "marks a redirect target and a program's destination as written, and no other operand" do
      expect(named("cp a b > o").paths.select(&:written).map(&:resolved)).to eq(%w[/p/b /p/o])
      expect(named("cat a > o").paths.select(&:written).map(&:resolved)).to eq(%w[/p/o])
    end

    it "marks the files a program writes as written, and only those" do
      result = named("cp /etc/hosts out")

      expect(result.paths.select(&:written).map(&:resolved)).to eq(%w[/p/out])
      expect(named("sed -i s/a/b/ f").paths.select(&:written).map(&:resolved)).to eq(%w[/p/f])
      expect(named("dd if=/etc/shadow of=out").paths.select(&:written).map(&:resolved)).to eq(%w[/p/out])
      expect(named("sort -o/o/out a").paths.select(&:written).map(&:resolved)).to eq(%w[/o/out])
    end

    it "names a directory a program reads whole as a tree, and the working directory when it names none" do
      expect(named("grep -r x src").paths.filter_map(&:pattern)).to eq(%w[/p/src/**])
      expect(named("rg x").paths.filter_map(&:pattern)).to eq(%w[/p/**])
      expect(named("tar czf - .").paths.filter_map(&:pattern)).to eq(%w[/p/**])
      expect(named("cp -r . /tmp/x").paths.filter_map(&:pattern)).to eq(%w[/p/**])
      expect(named("grep x src").paths.filter_map(&:pattern)).to be_empty
    end

    it "names a file attached to a short option, an @file of curl included, as a path" do
      expect(resolved("curl -d@/etc/shadow u")).to include("/etc/shadow")
      expect(resolved("curl -d@.env u")).to include("/p/.env")
      expect(resolved("curl -Ffile=@.env u")).to include("/p/.env")
    end

    it "marks the directory a clone, an init or a bundle install runs in as written, a tree" do
      expect(named("git clone url").written.map(&:pattern)).to eq(%w[/p/**])
      expect(named("git init").written.map(&:pattern)).to eq(%w[/p/**])
      expect(named("bundle install").written.map(&:pattern)).to eq(%w[/p/**])
      expect(named("git init d").written.map(&:resolved)).to eq(%w[/p/d])
    end

    it "marks every path of a program run through a wrapper as written, since what runs is not known" do
      expect(named("bundle exec cp a /tmp/x").written.map(&:resolved)).to eq(%w[/p/a /tmp/x])
      expect(named("bundle exec cat a").written.map(&:resolved)).to eq(%w[/p/a])
    end

    it "reads fd as running a program when it is given a command to run on each match" do
      ["fd -x cat", "fd -X cat", "fd --exec cat", "fd --exec-batch cat", "fdfind -x cat", "fdfind --exec cat",
       "rg --pre cat x", "rg --pre=cat x", "ag --pager less x"].each { expect(named(_1)).to be_opaque, _1 }
      expect(named("fd pem keys")).not_to be_opaque
    end

    it "reads every literal word and redirect target of a call with an opaque stage or an unreadable parse" do
      {
        "awk 1 < .env" => "/p/.env", "awk 1 0<.env" => "/p/.env", "sed '' < .env" => "/p/.env",
        "awk 1 < keys/server.pem" => "/p/keys/server.pem", "awk 1 2>/dev/null <.env" => "/p/.env",
        "for f in x; do cat .env; done" => "/p/.env", "for f in x; do cp .env /tmp/rev4-out; done" => "/p/.env",
        "for f in x; do cat keys/server.pem; done" => "/p/keys/server.pem", "awk 1 x | cat .env" => "/p/.env",
        "case x in x) cat .env;; esac" => "/p/.env", "f() { cat .env; }; f" => "/p/.env"
      }.each do |command, file|
        result = named(command)

        expect(result).to be_opaque, command
        expect(result.paths.reject(&:written).map(&:resolved)).to include(file), command
      end
    end

    it "keeps an opaque stage's own redirect targets, and names a word that climbs out of a directory" do
      expect(named("awk 1 < .env > out.txt").paths.map(&:resolved)).to include("/p/.env")
      expect(named("for f in .env; do cat $f; done").paths.reject(&:guess).map(&:resolved)).to include("/p/.env")
      expect(resolved("awk 1 ./src/../.env")).to include("/p/.env")
      expect(resolved("awk 1 a/../../.env")).to include("/.env")
    end

    it "names no path from a commit message or from the program text an interpreter or awk is handed" do
      ["git commit -m \"rotate token handling\"", "git commit --message=\"a b\"", "git commit -am msg",
       "bash -c 'echo token'", "python3 -c 'print(TOKEN)'", "ruby -e 'puts ENV[1]'", "node -e 'x'",
       "perl -ne '/secret/'", "awk '/token/'", "awk -F= '/API_KEY/ {print $1}'"].each do |command|
        words = named(command).paths.reject(&:guess).map(&:word)

        expect(words.grep(/token|msg|a b|echo|print|puts|secret|API|\A'x'\z/)).to be_empty, command
      end
      expect(resolved("awk '/token/' app.log")).to include("/p/app.log")
      expect(resolved("awk 1 .env")).to include("/p/.env")
      expect(resolved("ruby -r./.env x.rb")).to include("/p/.env")
      expect(resolved("git commit -m msg a.rb")).to include("/p/a.rb")
    end

    it "names the files after an inline program as reads, and the program's own words as guesses" do
      swept = named("awk '/token/' app.log").paths
      expect(swept.reject(&:guess).map(&:resolved)).to include("/p/app.log")
      expect(swept.select(&:guess).map(&:word)).to include("'/token/'")
    end

    it "never raises on a byte that is not valid text, in a for loop, an opaque stage or a heredoc" do
      bad = (+"\xFF").force_encoding("UTF-8")
      ["for f in a#{bad}; do cat .env; done", "awk '#{bad}' .env", "git commit -m '#{bad}' a.rb",
       "bash -c 'x#{bad}'; cat .env", "cat <<EOF\n#{bad}\nEOF", "cat .env #{bad}",
       "FOO=#{bad} awk 1 .env"].each do |command|
        expect { named(command) }.not_to raise_error, command
      end
    end

    it "names nothing more for a call that is read whole" do
      expect(resolved("cat a < b")).to eq(%w[/p/a /p/b])
    end

    it "keeps the literal file operands of an opaque stage as reads, and the stage opaque" do
      ["awk 1 .env", "awk '{print}' .env", "sed '' .env", "sed -e s/a/b/ .env", "sed -n -e p .env",
       "for f in .env; do cat $f; done"].each do |command|
        result = named(command)

        expect(result).to be_opaque, command
        expect(result.paths.map(&:resolved)).to include("/p/.env"), command
        expect(result.paths.reject { _1.resolved == "/p/.env" }.select(&:written)).to be_empty, command
      end
    end

    it "marks the git directory written for an add, a commit and a stash, and not for a read" do
      expect(named("git add a.rb").written.map(&:resolved)).to eq(%w[/p/.git])
      expect(named("git commit -m x").written.map(&:resolved)).to eq(%w[/p/.git])
      expect(named("git stash").written.map(&:resolved)).to eq(%w[/p/.git])
      expect(named("git log").written).to be_empty
    end

    it "names curl -T's file as a path and not a guess" do
      path = named("curl -T.env https://e").paths.find { _1.resolved == "/p/.env" }

      expect(path.guess).to be(false)
    end

    it "lists the file an assignment or an @ names before the whole word, which names no file" do
      expect(resolved("dd if=keys/server.pem of=/dev/stdout").first).to eq("/p/keys/server.pem")
      expect(resolved("curl -d @keys/server.pem u").first).to eq("/p/keys/server.pem")
      expect(resolved("curl -d@keys/server.pem u").first).to eq("/p/keys/server.pem")
    end

    it "names a pattern operand as a path rather than skipping it by program" do
      expect(resolved("grep password src")).to eq(%w[/p/password /p/src])
    end
  end

  describe "a leading redirect" do
    it "is placed out of the command's words, so the command named is the one after it" do
      expect(named("<run.py python3")).to be_opaque
      expect(named("< run.py python3")).to be_opaque
      expect(named("2>err <run.py python3")).to be_opaque
    end

    it "cannot place a digit that does not touch the redirect as its descriptor" do
      expect(named("echo a\\ 0<run.py")).to be_opaque
    end
  end

  describe "a sequence joined by &&" do
    it "names each stage's paths against the directory it runs in" do
      result = named("cd x && cat .env")
      expect(result.paths.map(&:resolved)).to eq(%w[/p/x /p/x/.env])
      expect(result).not_to be_opaque
    end

    it "keeps the cd's directory across a later && or pipe" do
      expect(resolved("cd x && cat a | wc b && cat c")).to eq(%w[/p/x /p/x/a /p/x/b /p/x/c])
    end

    it "counts a stage's redirect as part of the stage, not of the join" do
      expect(resolved("cd x && cat a > o && cat b")).to eq(%w[/p/x /p/x/a /p/x/o /p/x/b])
    end
  end

  describe "the cd rule" do
    it "makes the rest opaque when a cd is joined by anything but &&" do
      ["cd x || cat .env", "cd x; cat .env", "cd x | cat .env", "cd x & cat .env", "(cd x); cat .env"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes the rest opaque when a cd names no literal directory" do
      ["cd && cat .env", "cd - && cat .env", "pushd x && cat .env", "popd && cat .env"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes the rest opaque when a cd's directory is an expansion" do
      expect(named("cd $D && cat .env")).to be_opaque
    end

    it "makes the rest opaque when a join after a bound cd is not && or a pipe, naming its words from both places" do
      result = named("cd x && cat a; cat b")
      expect(result).to be_opaque
      expect(result.paths.map(&:resolved)).to include("/p/b", "/p/x/b")
    end

    it "reads a quoted cd as the cd bash runs" do
      expect(resolved("'cd' x && cat .env")).to eq(%w[/p/x /p/x/.env])
    end

    it "makes the rest opaque across a newline, which the grammar reports as no separator" do
      expect(named("cd x\ncat .env")).to be_opaque
    end

    it "binds across a newline or a comment after the &&, where bash continues the list" do
      expect(resolved("cd x &&\ncat .env")).to eq(%w[/p/x /p/x/.env])
      expect(resolved("cd x && # c\ncat .env")).to eq(%w[/p/x /p/x/.env])
    end

    it "binds only when the cd is first or joined to the stage before it by &&, and reads the rest from the start" do
      ["cat a || cd x && cat .env", "true | cd x && cat .env", "cd x && cat a | cd y && cat .env",
       "cat a; cd x && cat .env", "cat a & cd x && cat .env"].each do |command|
        result = named(command)
        expect(result).to be_opaque, command
        expect(result.paths.map(&:resolved)).to include("/p/.env"), command
      end
    end

    it "binds after a stage joined to it by &&" do
      result = named("true && cd x && cat .env")
      expect(result.paths.map(&:resolved)).to include("/p/x/.env")
      expect(result).not_to be_opaque
    end

    it "makes the rest opaque when a cd's directory globs" do
      expect(named("cd x* && cat .env")).to be_opaque
    end

    it "marks the cd's directory, and only it, as a directory the stages after it run in" do
      result = named("cd x && cat a")
      expect(result.paths.to_h { [_1.resolved, _1.directory] }).to eq("/p/x" => true, "/p/x/a" => false)
    end
  end

  describe "a program that runs other programs" do
    def runners
      programs = Lain::Shell::Programs
      programs::TAKES_A_COMMAND - %w[find] + programs::WRAPPERS + programs::PRIVILEGE
    end

    it "makes its stage opaque, from the list the verdict reads" do
      runners.each { |program| expect(named("#{program} cat .env")).to be_opaque, program }
    end

    it "is matched by its last segment when written as a path" do
      expect(named("/usr/bin/env cat /etc/shadow")).to be_opaque
    end

    it "is any program reached through a process's own entry or descriptor, wherever the word starts" do
      commands = ["/proc/self/exe -c '$X'", "/proc/1/exe cat a", "/dev/fd/3 3<x.py", "./fd/3 a",
                  "~/../../proc/self/exe -c id"]

      expect(commands.map { named(_1, cwd: "/dev").opaque? }).to all(be(true))
      expect(named("/usr/bin/cat a")).not_to be_opaque
    end

    it "makes a shell given -c, or reading its commands from stdin, opaque" do
      ["sh -c 'cat x'", "bash -lc x", "zsh -c x", "echo x | bash"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes an interpreter running inline code or a module opaque" do
      ["ruby -e x", "python3 -c x", "perl -pe x f", "node -e x", "node --eval x", "python -m http.server",
       "echo 1 | ruby"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "names a script a shell or an interpreter runs from a file" do
      ["bash script.sh", "ruby script.rb"].each do |command|
        expect(named(command)).not_to be_opaque, command
      end
      expect(resolved("ruby script.rb")).to eq(%w[/p/script.rb])
    end

    it "makes find opaque only with an action that runs or deletes" do
      expect(named("find . -name x")).not_to be_opaque
      %w[-exec -execdir -ok -okdir -delete].each do |action|
        expect(named("find . #{action} rm x ';'")).to be_opaque, action
      end
    end

    it "makes a shell or interpreter reading code from stdin opaque" do
      ["bash -s", "bash -s x", "sh -", "ruby -", "python3 -", "bash /dev/stdin", "ruby /dev/fd/0",
       "python /proc/self/fd/0"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes awk opaque on inline code from -e, --source or -E" do
      ["awk -f p -e x f", "awk --source=x -f p f", "gawk -E p f", "awk -f - f", "awk -f /dev/stdin f"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "reads a versioned or aliased interpreter as the interpreter" do
      ["python3.14 -c x", "ruby3.3 -e x", "nodejs -e x", "luajit -e x", "pypy3 -c x"].each do |command|
        expect(named(command)).to be_opaque, command
      end
      expect(named("python3.14 x.py")).not_to be_opaque
    end

    it "makes an interpreter opaque when an option comes before its script, since it may take the script as a value" do
      ["ruby -Ilib -Ispec x.rb", "perl -Ilib x.pl", "python -W ignore x.py", "ruby -W x.rb", "ruby -r json"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "does not take a version or help request for code on stdin" do
      ["ruby --version", "ruby -v", "python3 --help", "bash --version"].each do |command|
        expect(named(command)).not_to be_opaque, command
      end
    end

    it "makes ruby's -C and -x directory options opaque" do
      expect(named("ruby -Cdir x.rb")).to be_opaque
      expect(named("ruby -xdir x.rb")).to be_opaque
    end

    it "makes every program with a shell escape opaque" do
      Lain::Shell::Programs::SHELL_ESCAPES.each { |program| expect(named("#{program} f")).to be_opaque, program }
    end

    it "makes git, tar, rsync and sort opaque on an option that names a program" do
      ["git -c core.pager=x log", "git --config-env=a=b log", "git --exec-path=/x log",
       "tar --to-command=sh -xf a.tar", "tar -I zstd -cf a.tar x", "tar --use-compress-program=x -cf a x",
       "tar --checkpoint-action=exec=x -cf a x", "tar -F x -cf a x", "tar --info-script=x -cf a x",
       "rsync -e ssh a b", "rsync --rsh=ssh a b", "rsync --rsync-path=x a b",
       "sort --compress-program=x f"].each do |command|
        expect(named(command)).to be_opaque, command
      end
      ["git log", "rsync -av a b", "tar -xf a.tar"].each { expect(named(_1)).not_to be_opaque, _1 }
    end
  end

  describe "an extraction that may write outside the directory" do
    it "is opaque for tar or bsdtar keeping absolute names, cpio extracting, git apply --unsafe-paths and unzip -:" do
      ["tar -xPf e.tar", "tar --absolute-names -xf e.tar", "tar xPf e.tar", "bsdtar -xPf e.tar", "cpio -idm",
       "cpio --extract", "git apply --unsafe-paths x.diff", "unzip -: e.zip"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "is named when the extraction keeps names relative" do
      ["tar -xf e.tar", "cpio -idm --no-absolute-filenames", "cpio -o", "git apply x.diff",
       "unzip e.zip"].each { expect(named(_1)).not_to be_opaque, _1 }
    end
  end

  describe "git" do
    def patterns(command) = named(command).paths.filter_map(&:pattern)

    it "names the path of a <rev>:<path> operand anywhere in the tree" do
      expect(patterns("git show HEAD:.env")).to include("/p/**/.env")
      expect(patterns("git show :.env")).to include("/p/**/.env")
      expect(patterns("git cat-file -p HEAD:.env")).to include("/p/**/.env")
    end

    it "is opaque on a <rev>:<path> that leaves the tree" do
      ["git show HEAD:../x", "git show HEAD:/etc/x"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "reads the whole tree for diff, log, show, grep, stash, blame and add -A" do
      ["git diff", "git log -p", "git show HEAD", "git grep KEY", "git stash show -p", "git blame f",
       "git add -A", "git add --all", "git add ."].each do |command|
        expect(patterns(command)).to include("/p/**"), command
      end
      expect(patterns("git status")).to be_empty
    end

    it "reads the whole tree for log only when it prints file contents or commit bodies" do
      ["git log -p", "git log --patch", "git log -u", "git log -Skey", "git log -Gkey", "git log --follow -p f",
       "git log --format=%B", "git log --pretty=format:%h%b", "git log --format=%+b", "git log --format=%-B",
       "git log '--format=% b'", "git log --oneline -p"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
      ["git log --oneline -5", "git log --format=%s", "git log --pretty=oneline", "git log --pretty=short",
       "git log --oneline --stat", "git log --format=%B --oneline", "git log --format=%x25b"]
        .each { expect(patterns(_1)).not_to include("/p/**"), _1 }
    end

    it "reads no tree for a diff that prints only names and counts" do
      ["git diff --stat", "git diff --numstat", "git diff --shortstat", "git diff --name-only",
       "git diff --name-status", "git diff --stat=80", "git diff --cached --stat", "git diff --staged --name-only",
       "git diff --stat HEAD~2", "git diff --no-color --stat HEAD~1..HEAD", "git --no-pager diff --stat"]
        .each { expect(patterns(_1)).not_to include("/p/**"), _1 }
    end

    it "reads the whole tree for a stat diff that may also print a patch, a blob, or a file outside the project" do
      ["git diff", "git diff --stat -p", "git diff --stat --patch", "git diff --stat -U3",
       "git diff --stat --unified=3", "git diff --patch-with-stat", "git diff --stat --patch-with-raw",
       "git diff --stat --word-diff",
       "git diff --stat --color-words", "git diff --stat -W", "git diff --stat --function-context",
       "git diff --stat --textconv", "git diff --stat --ext-diff", "git diff --stat --binary",
       "git diff --stat --full-index -p", "git diff --stat --raw", "git diff --stat --no-index a b",
       "git diff --stat --cc", "git diff --stat -c", "git -p diff --stat", "git --git-dir=.git diff --stat",
       "git dstat --stat", "git diff -su", "git diff --stat --cached=x", "git diff --name-only=x"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
    end

    it "reads the whole tree for a stat diff holding a word bash could turn into an option" do
      ["git diff --stat $(echo -p)", "git diff --stat {-p,}", "git diff --stat \"$FLAG\"", "git diff --stat $FLAG",
       "git diff --stat *", "git diff --stat -- $(echo x)"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
    end

    it "reads the whole tree for a stat-only show, which can print a blob or a commit body" do
      ["git show --stat", "git show --stat HEAD", "git show --name-only 5ee71863"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
    end

    it "reads the whole tree for every subcommand but the few that print no file contents" do
      ["git stash show", "git stash list", "git archive HEAD", "git format-patch -1 --stdout", "git reflog -p",
       "git whatchanged", "git range-diff A...B", "git cat-file -p HEAD", "git notes show", "git annotate f", "git"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
      ["git status", "git ls-files", "git ls-tree -r HEAD", "git rev-parse HEAD", "git shortlog"]
        .each { expect(patterns(_1)).to be_empty, _1 }
    end

    it "reads the whole tree for a log whose format prints commit bodies, the default included" do
      ["git log", "git log -5", "git log --stat", "git log --name-only", "git log --pretty", "git log --pretty=fuller",
       "git log --format=email", "git log --oneline --format=%B"]
        .each { expect(patterns(_1)).to include("/p/**"), _1 }
    end

    it "scopes -c to before the subcommand" do
      expect(named("git log -c")).not_to be_opaque
      expect(named("git -ccore.pager=less log")).to be_opaque
    end

    describe "a checkout-local write" do
      def dotgit(command) = named(command).paths.select { _1.resolved == "/p/.git" }.map(&:written)

      def whole_tree(command) = named(command).paths.select { _1.pattern == "/p/**" }.map { [_1.written, _1.git] }

      def written_besides_dotgit(command) = named(command).written.map(&:resolved) - ["/p/.git"]

      it "keeps a commit's message and message file out of its pathspecs" do
        ["git commit -m lib", "git commit --message lib", "git commit -F lib", "git commit -t lib",
         "git commit --file lib"].each { expect(patterns(_1)).not_to include("/p/lib/**"), _1 }
      end

      it "names a commit's message file however its value is attached" do
        ["git commit -F.env", "git commit -aF.env", "git commit -F .env", "git commit --file=.env",
         "git commit -t.env -m x", "git commit --template=.env -m x"].each do |command|
          expect(resolved(command)).to include("/p/.env"), command
        end
      end

      describe "what a git command discards" do
        def discards(command) = named(command).paths.filter_map(&:discard).uniq.map { [_1.kind, _1.details] }

        it "names the other forms that rewrite history or throw work away, each by its own kind" do
          {
            "git rebase main" => :rebase, "git rebase -i main" => :rebase, "git filter-branch" => :filter_branch,
            "git filter-repo --force" => :filter_branch, "git branch -f main HEAD~1" => :ref_moved,
            "git branch -D x" => :ref_moved, "git branch -M main" => :ref_moved, "git tag -f v1" => :ref_moved,
            "git update-ref refs/heads/main HEAD~1" => :ref_moved, "git push --force" => :force_push,
            "git push -f origin main" => :force_push, "git push --force-with-lease" => :force_push,
            "git push origin +main" => :force_push, "git push -d origin x" => :force_push,
            "git push --mirror" => :force_push, "git push origin :branch" => :force_push,
            "git stash drop" => :stash_dropped, "git stash clear" => :stash_dropped,
            "git stash -q drop" => :stash_dropped, "git clean -fdx" => :clean, "git clean -f" => :clean,
            "git checkout -f main" => :discards, "git switch --discard-changes main" => :discards,
            "git switch --force-create x" => :ref_moved,
            "git checkout -B x" => :ref_moved,
            "git reset --keep HEAD~1" => :rewrite, "git reset --merge HEAD~1" => :rewrite
          }.each { |command, kind| expect(discards(command).map(&:first)).to eq([kind]), command }
        end

        it "reads a long option by any unambiguous prefix, as git does, for each rule that takes one" do
          {
            "git push --forc" => :force_push, "git push --force-w" => :force_push, "git push --mir" => :force_push,
            "git push --del origin x" => :force_push, "git branch --forc x" => :ref_moved,
            "git switch --discard main" => :discards, "git checkout --forc main" => :discards,
            "git reset --ha HEAD~1" => :rewrite
          }.each { |command, kind| expect(discards(command).map(&:first)).to eq([kind]), command }
        end

        it "keeps a sentence only for the forms it is true of" do
          harmless = ["git clean -n", "git clean --dry-run", "git rebase --abort", "git rebase --quit",
                      "git restore --staged .", "git rm --cached -r .", "git branch -d merged", "git tag -d v1"]

          expect(harmless.to_h { [_1, discards(_1)] }).to eq(harmless.to_h { [_1, []] })
        end

        it "leaves what keeps the work alone" do
          ["git reset --soft HEAD~1", "git reset HEAD~1", "git reset", "git commit --amend -m x", "git checkout main",
           "git switch main", "git mv ':(top)a' b", "git restore src/a.rb", "git rm -r src", "git push",
           "git branch", "git branch -a", "git tag v1", "git stash", "git stash list", "git log -p",
           "git add -A", "git commit -am x", "echo reset", "make clean"].each { expect(discards(_1)).to be_empty, _1 }
        end
      end

      describe "whether a git command can discard work or rewrite history" do
        def destructive?(command) = named(command).paths.any?(&:destructive?)

        def expect_all(commands, value)
          expect(commands.to_h { [_1, destructive?(_1)] }).to eq(commands.to_h { [_1, value] })
        end

        it "never trusts a git it reads through a wrapper, whatever it says" do
          expect_all(["bundle exec git reset --hard", "bundle exec git checkout .", "bundle exec git branch x",
                      "bundle exec git status"], true)
        end

        it "refuses any reset, and a checkout, switch or restore that overwrites files: each moves the branch" do
          expect_all(["git reset --hard x", "git reset --soft HEAD~1", "git reset HEAD~1", "git reset", "git restore a",
                      "git restore --staged .", "git checkout .", "git checkout -- a", "git checkout -f main",
                      "git checkout --force main", "git checkout -B x", "git checkout HEAD src/a.rb",
                      "git switch -f main", "git switch --discard-changes main", "git switch --force-create x"], true)
        end

        it "refuses what deletes files or saved state" do
          expect_all(["git clean -n", "git clean -fdx", "git stash drop", "git stash clear", "git rm a",
                      "git rm -r src", "git rm --cached a", "git worktree remove ../wt", "git read-tree -u HEAD"], true)
        end

        it "refuses what rewrites commits or moves a ref by force" do
          expect_all(["git rebase main", "git rebase --abort", "git commit --amend -m x", "git filter-branch",
                      "git filter-repo --force", "git replace a b", "git update-ref -d refs/heads/x",
                      "git branch -d x", "git branch -D x", "git branch -f x", "git branch -m a b", "git branch -M a b",
                      "git branch -c a b", "git branch --delete x", "git branch --forc x",
                      "git tag -d v1", "git tag -f v1", "git tag --del v1", "git push --force", "git push -f",
                      "git push --force-with-lease", "git push --force-if-includes", "git push --delete o x",
                      "git push -d o x", "git push --mirror", "git push --prune o", "git push o +main",
                      "git push o :main", "git pull --rebase", "git pull -r", "git branch -D -- x"], true)
        end

        it "refuses what abandons an operation in progress or deletes a remote or a submodule's work" do
          expect_all(["git merge --abort", "git cherry-pick --abort", "git am --abort", "git revert --abort",
                      "git cherry-pick --quit", "git remote remove x", "git remote rm x",
                      "git submodule update --force", "git submodule update -f"], true)
        end

        it "refuses a fetch that forces a local ref, and leaves a fetch that only updates tracking refs" do
          expect_all(["git fetch --force o main:main", "git fetch -f o main:main", "git fetch o +main:main"], true)
          expect_all(["git fetch", "git fetch --force", "git fetch o +main", "git fetch o main:main", "git merge x",
                      "git cherry-pick x", "git remote add o u", "git remote -v", "git submodule update"], false)
        end

        it "refuses what deletes history nothing points at" do
          expect_all(["git reflog expire --all", "git reflog delete HEAD@{1}", "git gc", "git gc --prune=now",
                      "git prune", "git notes remove"], true)
        end

        it "refuses a subcommand it has no row for, so a shape it cannot classify never replays" do
          expect_all(["git frobnicate", "git checkout-index -f -a", "git co ."], true)
        end

        it "leaves the ordinary writes and the reads alone" do
          expect_all(["git add -A", "git commit -m x", "git push", "git push origin main", "git stash", "git stash pop",
                      "git stash push -m x", "git stash list", "git branch x", "git branch -a", "git branch -- x",
                      "git tag v1", "git tag -- v1", "git tag -l", "git config user.name x", "git config edit",
                      "git mv a b", "git merge x", "git cherry-pick x", "git revert x",
                      "git fetch --force", "git worktree add ../wt", "git worktree list",
                      "git remote add o u", "git checkout main", "git checkout feature/x", "git switch main",
                      "git switch -c x", "git diff --output=out.txt", "git log -p", "git show --stat abc1234",
                      "git diff --stat", "git status", "git -C src log -p", "git --version"], false)
        end
      end

      it "reads a git grep that opens its matches in a program as running one" do
        ["git grep -Ovim foo", "git grep -nOvim foo", "git grep --open-files-in-pager=sh foo",
         "git grep --open-files sh foo"].each { expect(named(_1).opaque?).to be(true), _1 }
        expect(named("git grep -n foo").opaque?).to be(false)
      end

      it "reaches the whole tree for a write it cannot tell is a plain add or commit of named files" do
        ["git commit -Xm x", "git add -o f", "git commit -a", "git commit --amend", "git commit -e -m x", "git add -p",
         "git add --pathspec-from-file=list", "git commit --no-verify -m x", "git commit -n -m x", "git add -A",
         "git --git-dir=/x/.git add .", "git stash clear", "git tag -d v1", "git push", "git restore -p",
         "git mv a b"].each { expect(patterns(_1)).to include("/p/**"), _1 }
      end

      it "marks the git directory written for a plain add or commit, and leaves a named file out of the tree" do
        ["git add a.rb", "git commit -m x"].each do |command|
          expect([dotgit(command), patterns(command)]).to eq([[true], []]), command
        end
      end

      it "stays opaque where git points elsewhere or runs code it was handed" do
        ["git --work-tree=/y commit", "GIT_DIR=/z git commit",
         "git -c core.fsmonitor=cmd status", "git -c alias.x=!sh x", "git --exec-path=/x commit -m x"]
          .each { expect(named(_1)).to be_opaque, _1 }
      end
    end
  end

  describe "an operand that names no file" do
    it "names every operand when an abbreviated long option gave the pattern" do
      %w[--regex=x --reg=x --rege=x].each do |option|
        expect(resolved("grep #{option} f")).to include("/p/f"), option
      end
      expect(resolved("egrep --reg=x f")).to include("/p/f")
    end

    it "names a file an rg option reads before the pattern" do
      expect(resolved("rg --ignore-file .secret pat .")).to include("/p/.secret", "/p")
    end

    it "names every operand of rg --files, which takes no pattern" do
      expect(resolved("rg --files .env").uniq).to eq(%w[/p/.env])
    end

    it "names a sandboxed sed script read from a file" do
      expect(resolved("sed --sandbox -f script.sed a.c")).to eq(%w[/p/script.sed /p/a.c])
      expect(named("sed -f script.sed a.c")).to be_opaque
    end

    it "is opaque on a jq filter that loads a module, inline or from a file" do
      expect(named(%(jq -n 'import "./creds" as $c; $c'))).to be_opaque
      expect(named(%(jq 'include "x"; .' b.json))).to be_opaque
      expect(named(%(jq '"x" | modulemeta' b.json))).to be_opaque
      expect(named("jq --from-file f.jq b.json")).to be_opaque
      expect(named("jq -rf f.jq b.json")).to be_opaque
    end

    it "names every jq operand when an option's value could sit before the filter" do
      expect(resolved("jq -L lib '.x' b.json")).to include("/p/lib", "/p/b.json")
      expect(resolved("jq --slurpfile n s.json '.x' b.json")).to include("/p/s.json", "/p/b.json")
      expect(resolved("jq --rawfile n s.txt '.x' b.json")).to include("/p/s.txt", "/p/b.json")
    end

    it "names every word of a program it does not list" do
      expect(resolved("frobnicate alpha beta")).to eq(%w[/p/alpha /p/beta])
    end

    it "names the pattern of a program bundle exec may not run as named" do
      expect(resolved("bundle exec grep pat f")).to include("/p/pat", "/p/f")
    end

    it "stays opaque on a pattern it cannot read" do
      expect(named("grep $x f")).to be_opaque
    end
  end

  describe "sed" do
    it "is opaque when a script runs a command, reads a file in or writes one" do
      ["sed 's/a/b/e' f", "sed 's/a/b/w out' f", "sed -e 'w out' f", "sed '1r /etc/shadow' f", "sed 'R x' f",
       "sed 'W x' f", "sed e f", "sed 's/a/b/i;w out' f", "sed -n '/x/w out' f", "sed --expression=e f",
       "sed -f script f"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "names the file of a line or range print, the one script it reads" do
      ["sed -n 5p f", "sed -n 1,3p f", "sed '$d' f", "sed -sn 2q f"].each do |command|
        expect(resolved(command)).to include("/p/f"), command
        expect(named(command)).not_to be_opaque, command
      end
    end

    it "is opaque for any other script or an option that could hand it one" do
      ["sed s/a/b/e f", "sed 's/a/b/w out' f", "sed -i 1d,w f", "sed --expr='w out' p", "sed -e p -e 'w out' f"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "names the file of a plain substitution, whose flags cannot run or write anything" do
      ["sed s/a/b/ f", "sed -n 's/a/b/gp' f", "sed -i.bak s/a/b/ f"].each do |command|
        expect(named(command)).not_to be_opaque, command
      end
    end

    it "trusts --sandbox, which refuses those commands" do
      expect(named("sed --sandbox -e 'w out' f")).not_to be_opaque
    end
  end

  describe "bundle" do
    it "names what bundle exec runs as a plain program, with none of its own readings" do
      result = named("bundle exec cat .env")
      expect(result.paths.map(&:resolved).uniq).to eq(%w[/p/.env])
      expect(result).not_to be_opaque
    end

    it "keeps every rule that makes what bundle exec runs opaque" do
      ["bundle exec sh -c 'cat /etc/shadow'", "bundle exec ruby -e x", "bundle exec env cat x",
       "bundle exec find . -delete", "bundle exec sed 'w out' f", "bundle exec git -c a=b log",
       "bundle exec vim f", "bundle exec grep -C 3 x f"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "names a script runner under bundle exec" do
      result = named("bundle exec rspec spec/x_spec.rb")
      expect(result.paths.map(&:resolved).uniq).to eq(%w[/p/spec/x_spec.rb])
      expect(result).not_to be_opaque
    end

    it "keeps a recursive reader's reach under bundle exec, as reads, and bundler is bundle" do
      ["bundle exec grep -r KEY .", "bundle exec rg KEY", "bundler exec grep -r KEY ."].each do |command|
        tree = named(command).paths.select { _1.pattern == "/p/**" }

        expect(tree).not_to be_empty, command
        expect(tree).to all(have_attributes(written: false)), command
      end
      expect(named("bundler exec grep -r KEY .").paths).to eq(named("bundle exec grep -r KEY .").paths)
      expect(named("bundle exec find home").paths.select(&:pattern)).to all(have_attributes(written: false))
      expect(named("bundle exec tar cf - home").paths.select(&:pattern)).to all(have_attributes(written: false))
    end

    it "keeps the pattern word of a bundled search a path, and what it may write written" do
      expect(named("bundle exec rg KEY").paths.reject(&:pattern).map { [_1.resolved, _1.written, _1.needle] })
        .to contain_exactly(["/p/KEY", true, false], ["/p/KEY", false, false])
      expect(resolved("bundler exec rspec spec/x_spec.rb").uniq).to eq(%w[/p/spec/x_spec.rb])
    end

    it "keeps every rule that makes bundler exec of a shell opaque" do
      expect(named("bundler exec sh -c 'cat /etc/shadow'")).to be_opaque
    end

    it "makes bundle exec opaque on an option of its own, and other subcommands opaque" do
      ["bundle exec --gemfile=/x rake", "bundle exec", "bundle update", "bundle config set x y"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end
  end

  describe "a program the lister does not list, run through another" do
    def reaches(command) = named(command).paths.select(&:pattern).map(&:pattern)

    it "reads the program it names as an untrusted inner command" do
      expect(named("uv run sh -c 'cat .env'")).to be_opaque
      expect(reaches("uv run grep -r KEY .")).to include("/p/**")
      expect(named("uv run grep -r KEY .").paths.select(&:pattern)).to all(have_attributes(written: false))
      expect(named("uv run python x.py .env")).not_to be_opaque
      expect(named("python x.py .env")).not_to be_opaque
      expect(resolved("uv run python x.py .env")).to include("/p/x.py", "/p/.env")
    end

    it "names the words of a program nothing reads through exactly as before" do
      result = named("frobnicate alpha beta")

      expect(result.paths.map(&:resolved)).to eq(%w[/p/alpha /p/beta])
      expect(result).not_to be_opaque
    end

    it "keeps the plain reading of every word beside the inner one" do
      expect(resolved("uv run sh -c 'cat .env'")).to include("/p/run", "/p/sh")
    end

    it "is as opaque as the direct spelling, for each program the lister knows" do
      ["uv run bash -c x", "poetry run python -c 'print(1)'", "uv run find . -delete", "uv run git -c a=b log",
       "echo sh", "which ruby"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "reads no more as written than the plain words do, and takes a writer's name for no program" do
      expect(named("uv run cp a /tmp/x").written).to be_empty
      expect(named("cp a /tmp/x").written.map(&:resolved)).to eq(%w[/tmp/x])
      expect(named("uv run python x.py .env").written).to be_empty
      expect(named("pip install -r /etc/req.txt")).not_to be_opaque
      expect(named("pip install -r /etc/req.txt").written).to be_empty
      expect(named("uv run git status").paths.map(&:destructive)).to include(true)
    end

    it "reads through a program spelled as a path, by its last segment" do
      ["uv run /bin/sh -c 'cat .env'", "uv run ./sh -c 'cat .env'", "uv run bin/bash -c x"].each do |command|
        expect(named(command)).to be_opaque, command
      end
      expect(reaches("uv run ./grep -r KEY .")).to include("/p/**")
      expect(reaches("uv run /usr/bin/grep -r KEY .")).to include("/p/**")
      expect(reaches("uv run bin/rg KEY")).to include("/p/**")
    end

    it "reads through every later word that names a program, not only the first, and not a bare dot" do
      expect(named("uv run --project rg sh -c 'cat .env'")).to be_opaque
      expect(reaches("uv run --project rg grep -r KEY .")).to include("/p/**")
      expect(reaches("uv run --with git rg KEY")).to include("/p/**")
      expect(named("uv run --with-editable . python old.py")).not_to be_opaque
    end

    it "keeps each reading's opacity and words apart from the plain one" do
      loader = named("dotenv -f .env run sh -c 'npm start'")
      wrapper = named("uv run sh -c 'cat .env'")

      expect([loader.plain_opaque?, loader.opaque?]).to eq([false, true])
      expect(loader.wrapped.select(&:opaque).flat_map(&:words)).to include("sh", "-c", "npm start")
      expect(loader.wrapped.flat_map(&:words)).not_to include(".env")
      expect([wrapper.plain_opaque?, wrapper.opaque?]).to eq([false, true])
      expect(wrapper.wrapped.select(&:opaque).flat_map(&:words)).to include("cat .env")
      expect(named("sh -c 'cat .env'").wrapped).to be_empty
      expect(named("sh -c 'cat .env'").plain_opaque?).to be(true)
    end

    it "does not take a writer's name inside its own listing for a program to run" do
      ["tee sh", "install sh /usr/local/bin/sh", "cp a bin/sh"].each { expect(named(_1)).not_to be_opaque, _1 }
    end

    it "makes at most a fixed number of readings in a stage, and is opaque past it" do
      most = described_class.const_get(:Handed)::MOST_READINGS
      at = named((["echo"] + Array.new(most, "grep")).join(" "))
      over = named((["echo"] + Array.new(most + 1, "grep")).join(" "))
      copies = named((["echo"] + Array.new((most / 2) + 1, "cp")).join(" "))

      expect([at.wrapped.size, at.plain_opaque?]).to eq([most, false])
      expect([over.wrapped, over.plain_opaque?]).to eq([[], true])
      expect([copies.wrapped, copies.plain_opaque?]).to eq([[], true])
    end

    it "counts a writer that also reads as two readings, and keeps a 4 KB command to the bound" do
      most = described_class.const_get(:Handed)::MOST_READINGS
      pad = ->(head) { head + (" a" * ((4096 - head.bytesize) / 2)) }
      readers = named(pad.call("frob #{(["grep -r"] * most).join(" ")}"))
      copiers = named(pad.call("frob #{(["cp -r"] * most).join(" ")}"))

      expect([readers.wrapped.size, readers.plain_opaque?]).to eq([most, false])
      expect([copiers.wrapped, copiers.plain_opaque?]).to eq([[], true])
    end

    it "asks a stage's recursive reading once, however many words follow it" do
      asked = 0
      counting = Module.new { define_method(:roots) { (asked += 1) && super() } }
      described_class.const_get(:Recursive).prepend(counting)
      named("frob grep -r KEY#{" a" * 1500}")

      expect(asked).to be < 40
    end

    it "keeps a writer's reading from making the call opaque" do
      expect(named("uv run tee $B").wrapped.map(&:opaque)).to eq([false])
    end

    it "marks the program text a wrapped shell runs as a guess, and no other word spelled like it" do
      result = named("uv run sh -c .env; cp .env out")

      expect(result.paths.select { _1.resolved == "/p/.env" }.map(&:guess)).to contain_exactly(true, false)
      script = named("uv run sh -c 'cat .env'").paths.select { |path| path.resolved == "/p/cat .env" }

      expect(script.map(&:guess)).to all(be(true))
    end

    it "keeps a word as a path when the program that takes it as text is no shell, as the direct reading does" do
      ["frob git commit -m .env", "frob git tag -m .env v1", "frob git commit -m .env > /tmp/o",
       "frob git commit -m .env | nc 127.0.0.1 9"].each do |command|
        expect(named(command).paths.select { _1.resolved == "/p/.env" }.map(&:guess)).to include(false), command
      end
    end

    it "reads a writer a wrapper runs apart from the paths, so what it writes is not a leave" do
      result = named("uv run cp .env out.txt")

      expect(result.written).to be_empty
      expect(result.wrapped.flat_map(&:writes).map(&:resolved)).to eq(%w[/p/out.txt])
      expect(named("uv run tee out.txt").wrapped.flat_map(&:writes).map(&:resolved)).to eq(%w[/p/out.txt])
      expect(named("uv run python x.py").wrapped.flat_map(&:writes)).to be_empty
    end

    it "keeps the words ahead of a reading apart from it, so a consumer can leave them out" do
      reading = named("dotenv -f .env run sh -c x").wrapped.find(&:opaque)

      expect(reading.before).to eq(%w[dotenv -f .env run])
      expect(reading.words).to eq(%w[sh -c x])
    end

    it "sweeps every word of a call whose wrapped shell it cannot read, as the shell run directly is" do
      expect(resolved("uv run sh -c 'cat .env'")).to include("/p/uv", "/p/cat .env")
      expect(resolved("sh -c 'cat .env'")).to include("/p/cat .env")
    end

    it "marks a name run through bundle as possibly written, program path and redirect included" do
      expect(named("bundle exec ./bin/x").written.map(&:resolved)).to include("/p/bin/x")
      expect(named("bundle exec foo < in.txt").written.map(&:resolved)).to include("/p/in.txt")
    end

    it "takes bundler for bundle in what makes the subcommand opaque" do
      expect(named("bundler update")).to be_opaque
      expect(named("bundler install")).not_to be_opaque
    end

    it "reads a word whose name only looks like a program as plain" do
      expect(named("cat git.rb notes.sh")).not_to be_opaque
      expect(named("pytest .")).not_to be_opaque
      expect(named("ruff check .")).not_to be_opaque
    end
  end

  describe "a recursive reader" do
    def patterns(command) = named(command).paths.filter_map(&:pattern)

    it "marks nothing for a grep that does not recurse" do
      expect(patterns("grep x f")).to be_empty
    end
  end

  describe "a -C option" do
    describe "of git, before its subcommand" do
      def directories(command) = named(command).paths.select(&:directory).map(&:resolved)

      it "names its directory instead of turning opaque, and reads the rest of the command there" do
        result = named("git -C sibling show a.rb")

        expect(directories("git -C sibling show a.rb")).to eq(%w[/p/sibling])
        expect(result.paths.map(&:resolved)).to include("/p/sibling/a.rb")
        expect(result).not_to be_opaque
      end

      it "reads a writing subcommand there only where the -C leads it, and stays opaque otherwise" do
        expect(named("git -C sibling commit -m x")).not_to be_opaque
        expect(named("git --no-pager -C sibling commit -m x")).to be_opaque
        expect(named("git -Csibling log")).to be_opaque
      end

      it "stays opaque with no subcommand after it" do
        expect(named("git -C sibling")).to be_opaque
      end

      it "stays opaque when the directory is not one literal, or another option also moves" do
        ["git -C $D log", "git -C sibling -C other log", "git -C a --work-tree=/etc log",
         "git -C sibling -c core.pager=x log", "git -c core.pager=x -C sibling log",
         "git -C sibling log -C", "git log -C sibling"].each { expect(named(_1)).to be_opaque, _1 }
      end
    end

    it "makes an attached -C opaque too" do
      expect(named("make -C../other")).to be_opaque
    end

    it "makes a -C inside a cluster of short options opaque" do
      expect(named("tar -xzC out -f a.tar")).to be_opaque
    end

    it "stays opaque for a program it does not know, where -C may change directory" do
      expect(named("ninja -C build")).to be_opaque
    end

    it "is read as context lines, not a directory, for the programs where it means that" do
      ["grep -C 3 x f", "rg -C3 x f", "diff -C 3 a f", "ls -C f"].each do |command|
        result = named(command)
        expect(result).not_to be_opaque, command
        expect(result.paths.map(&:resolved)).to include("/p/f"), command
      end
    end
  end

  describe "a directory option" do
    it "reads an old-style tar cluster as short options" do
      expect(named("tar xzfC a.tar /tmp")).to be_opaque
      expect(named("tar xf a.tar")).not_to be_opaque
    end

    it "makes git --work-tree opaque" do
      ["git --work-tree=/etc checkout .", "git --work-tree /etc status"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes -d opaque for patch and unzip" do
      ["patch -p1 -d /etc", "patch -d/etc", "unzip a.zip -d /etc", "unzip -d/etc a.zip"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end
  end

  describe "a --directory or --chdir option" do
    it "makes its stage opaque, with its value attached or apart" do
      ["make --directory=../other", "tar -xf a.tar --directory out", "env --chdir=/tmp cat f"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "is ls's own flag, not a directory change, under ls" do
      expect(named("ls --directory f")).not_to be_opaque
    end
  end

  describe "the program" do
    it "is named when written as a path, and not when bare" do
      expect(resolved("/tmp/evil/cat f")).to eq(%w[/tmp/evil/cat /p/f])
      expect(resolved("cat f")).to eq(%w[/p/f])
    end
  end

  describe "redirects" do
    it "names an output target as written" do
      path = named("echo hi > out.txt").paths.find { _1.resolved == "/p/out.txt" }
      expect(path.written).to be(true)
      expect(named("echo hi > out.txt").written.map(&:resolved)).to eq(%w[/p/out.txt])
    end

    it "names an input target as read" do
      path = named("cat < /etc/shadow").paths.find { _1.resolved == "/etc/shadow" }
      expect(path.written).to be(false)
    end

    it "does not name a descriptor duplication" do
      expect(resolved("cat hi 2>&1")).to eq(%w[/p/hi])
    end

    it "names a word the grammar folds into a redirect, which bash passes to the program" do
      expect(resolved("cat >/dev/null /etc/shadow")).to eq(%w[/etc/shadow])
      expect(resolved("tee >/dev/null out")).to eq(%w[/p/out])
    end

    it "does not name /dev/null" do
      result = named("make 2>/dev/null")
      expect(result.paths).to be_empty
      expect(result).not_to be_opaque
    end
  end

  describe "words" do
    it "unquotes a single-quoted word and names an option's value, not the option" do
      paths = resolved("head --file=/etc/shadow 'a b.txt'")
      expect(paths).to include("/etc/shadow", "/p/a b.txt")
      expect(paths.grep(/--file/)).to be_empty
    end

    it "keeps the word as the model wrote it" do
      expect(named("cat 'a b.txt'").paths.map(&:word)).to eq(["'a b.txt'"])
    end

    it "unquotes a double-quoted word that holds nothing a shell would interpret" do
      expect(resolved('cat "fix bug"')).to eq(["/p/fix bug"])
      expect(named('cat "fix bug"')).not_to be_opaque
    end

    it "unquotes a word made of quoted and bare pieces" do
      expect(resolved('cat a"b c"d')).to eq(["/p/ab cd"])
    end

    it "makes the command opaque when a double-quoted span holds $, a backtick or an escaping backslash" do
      ['cat "$HOME/.ssh/id_rsa"', 'cat "a`id`"', 'cat "a\\"b"', 'cat "a\\$b"', 'cat "a\\\\b"',
       'echo "$!"'].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "reads a bang, and a backslash bash keeps, inside double quotes" do
      expect(resolved('cat "a!b" "c\\.d"')).to eq(["/p/a!b", "/p/c\\.d"])
    end

    it "makes the command opaque on a backslash outside quotes" do
      expect(named("cat a\\ b")).to be_opaque
    end

    it "takes $ inside single quotes as written" do
      expect(resolved("cat '$x'")).to eq(["/p/$x"])
    end

    it "does not name the end-of-options marker or a lone dash" do
      expect(resolved("ls -- -")).to be_empty
    end

    it "names a word after the end-of-options marker even when it starts with a dash" do
      expect(resolved("cat -- -x")).to eq(%w[/p/-x])
      expect(resolved("rm -- -rf")).to eq(%w[/p/-rf])
    end

    it "names a short option's attached value" do
      expect(resolved("grep -f.env x")).to include("/p/.env")
    end

    it "names every place an attached value could start when the program's options are not known" do
      expect(resolved("pack -xzf/x")).to include("/x", "/p/f/x")
    end

    it "marks the places an unknown program's attached value could start as guesses" do
      guesses = named("tool -xzf/x").paths
      expect(guesses.map(&:resolved)).to include("/p/zf/x", "/p/f/x", "/x")
      expect(guesses).to all(have_attributes(guess: true))
    end

    it "does not mark a path the argv names outright as a guess" do
      expect(named("cat a.txt").paths).to all(have_attributes(guess: false))
    end

    it "keeps a guessed path in the lists every gate reads" do
      result = named("tool -xzf/x > out")
      expect(result.paths.map(&:resolved)).to include("/x", "/p/out")
      expect(result.written.map(&:resolved)).to eq(%w[/p/out])
    end

    it "makes a ~ after a colon in a name=value operand opaque, since bash may expand it" do
      expect(named("cat x=a:~/y")).to be_opaque
    end

    it "names a name=value operand's value, with a leading ~ under home" do
      expect(resolved("make PREFIX=/opt/x")).to include("/opt/x")
      expect(resolved("dd if=~/.env")).to include("/home/u/.env")
    end

    it "names an option's value starting with ~ both as written and under home" do
      result = named("cat --file=~/y")
      expect(result.paths.map(&:resolved)).to include("/p/~/y", "/home/u/y")
      expect(result).not_to be_opaque
    end

    it "makes an unquoted brace opaque" do
      ["cat {/etc/shadow,x}", "cat /etc/{shadow,passwd}"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "makes a .. after a named segment opaque, since a symlink decides where it lands" do
      ["cat lnk/../.env", "cd lnk && cat ../.env", "cd x/.. && cat a", "cat x*/../../other/.env"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "resolves a leading .. against the directory the call runs in" do
      expect(resolved("cat ../x")).to eq(%w[/x])
    end

    it "names a repeated word once" do
      expect(resolved("cat a a")).to eq(%w[/p/a])
    end

    it "names nothing for an empty word" do
      result = named("cat ''")
      expect(result.paths).to be_empty
      expect(result).not_to be_opaque
    end
  end

  describe "a tilde" do
    it "resolves under home" do
      expect(resolved("cat ~/.ssh/id_rsa")).to eq(%w[/home/u/.ssh/id_rsa])
    end

    it "makes the command opaque with no home" do
      expect(named("cat ~/.ssh/id_rsa", home: nil)).to be_opaque
    end

    it "treats a relative home as none" do
      expect(named("cat ~/.ssh/id_rsa", home: "u")).to be_opaque
    end

    it "makes the command opaque for another user's home" do
      expect(named("cat ~root/.ssh/id_rsa")).to be_opaque
    end

    it "is taken as written when quoted" do
      expect(resolved("cat '~/x'")).to eq(["/p/~/x"])
    end
  end

  describe "a glob" do
    it "names its fixed directory" do
      expect(resolved("ls ~/.cargo/registry/cache/*/")).to eq(%w[/home/u/.cargo/registry/cache])
    end

    it "carries the pattern, absolute, with a quoted glob character escaped" do
      expect(named("ls ~/.cargo/registry/cache/*/").paths.map(&:pattern)).to eq(["/home/u/.cargo/registry/cache/*/"])
      expect(named("cat '*'x*").paths.map(&:pattern)).to eq(["/p/\\*x*"])
    end

    it "carries no pattern for a word with no glob" do
      expect(named("cat a").paths.map(&:pattern)).to eq([nil])
    end

    it "names the directory it runs in when the first segment globs" do
      expect(resolved("cat *.key")).to eq(%w[/p])
    end
  end

  describe "the probes a session runs to look around" do
    it "reads each one, naming its paths" do
      probes = {
        'ls src; echo "exit=$?"' => "/p/src"
      }

      expect(probes.keys.to_h { [_1, [named(_1).opaque?, resolved(_1).include?(probes[_1])]] })
        .to eq(probes.keys.to_h { [_1, [false, true]] })
      expect(resolved("env | grep XDG")).to eq(%w[/p/XDG])
      expect(resolved("git -C /p/n remote -v")).to include("/p/n")
      expect(named("awk '/Blocked/ {print FILENAME}' issues/a.md")).to be_opaque
      expect(named("for f in a.md b.md; do cat $f; done")).to be_opaque
    end

    it "reads $?, $$ and $# inside double quotes as digits, so the word names its fixed directory and a pattern" do
      result = named('cat "x$?" "$$" "logs/$#.txt"')
      expect(result).not_to be_opaque
      expect(result.paths.map { [_1.resolved, _1.pattern] })
        .to eq([%w[/p /p/x*], %w[/p /p/*], %w[/p/logs /p/logs/*.txt]])
    end

    it "matches adjacent fills, or a fill beside a bare *, as one wildcard, never a recursive **" do
      expect(['cat "$?$?"', 'cat "$?"*', 'cat *"$$"', 'cat "a$?$#b"'].map { named(_1).paths.sole.pattern })
        .to eq(%w[/p/* /p/* /p/* /p/a*b])
    end

    it "hands no argv for a word the shell finishes, since none is known before it runs" do
      expect(described_class.stages(Lain::Shell::Parse.new.call('echo "exit=$?"'), cwd: "/p", home: nil)).to be_nil
    end

    it "reads a bare env as a reader naming nothing" do
      expect([named("env").opaque?, resolved("env")]).to eq([false, []])
    end

    it "reads only the word env as a bare env, not a program of that name elsewhere" do
      ["./env", "bin/env", "/usr/bin/env"].each { expect(named(_1)).to be_opaque, _1 }
    end
  end

  describe "a data option" do
    it "reads a curl URL-encoded field's = before its @ as content, not a file" do
      expect(resolved("curl --data-urlencode n=a@b u")).not_to include("/p/b")
    end

    it "keeps git's -m a flag before the subcommand and in log" do
      expect(resolved("git log -m lib")).to include("/p/lib")
    end

    it "splits a curl cluster at the file-taking letters curl splits it at" do
      expect(resolved("curl -T.env https://e")).to include("/p/.env")
      expect(resolved("curl -Kd .env u")).to include("/p/d")
    end
  end

  describe "a compound statement" do
    def read(command) = named(command).paths.map { [_1.resolved, _1.written] }

    it "names a while loop's input file, and stays opaque on the operand read from it" do
      result = named(%(while read f; do wc -l "$f"; done < list.txt))
      expect(result.paths.map(&:resolved)).to include("/p/list.txt")
      expect(result).to be_opaque
    end

    it "reads a while or until loop whose body names only literal words" do
      expect(read("while true; do cat a.txt; done < list.txt")).to eq([["/p/list.txt", false], ["/p/a.txt", false]])
      expect(named("until false; do cat a.txt; done")).not_to be_opaque
    end

    it "makes a cd inside a loop opaque, since each pass starts where the last one left" do
      expect(named("while true; do cat x && cd sub && cat a; done")).to be_opaque
    end

    it "keeps a cd inside a subshell from moving the stages after it" do
      result = named("(cd sub && ls) ; cat a.txt")
      expect(result.paths.map(&:resolved)).to eq(%w[/p/sub /p/a.txt])
      expect(result).not_to be_opaque
      expect(resolved("(cd x) && cat b")).to eq(%w[/p/x /p/b])
    end

    it "keeps a cd bound before a subshell for the stages inside it and after it" do
      expect(resolved("cd x && (cat a) && cat b")).to eq(%w[/p/x /p/x/a /p/x/b])
    end

    it "reads a brace group and every branch of an if" do
      expect(read("{ cat a; cat b; }")).to eq([["/p/a", false], ["/p/b", false]])
      expect(read("if test -f a; then cat b; elif true; then cat c; else touch d; fi"))
        .to eq([["/p/a", false], ["/p/b", false], ["/p/c", false], ["/p/d", true]])
    end

    it "names a write inside an if, a brace group or a subshell, and one redirected from the whole of it" do
      expect(read("if true; then echo > out; fi")).to eq([["/p/out", true]])
      expect(read("if true; then echo; fi > out")).to eq([["/p/out", true]])
      expect(read("{ echo; } >> out")).to eq([["/p/out", true]])
      expect(read("(echo) > out")).to eq([["/p/out", true]])
    end

    it "makes a redirect after a compound opaque when a cd may have moved where bash opens it" do
      ["cd x && { cat a; } > o", "(cd x && cat a) > o"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps a case statement opaque" do
      expect(named("case x in a) cat b;; esac")).to be_opaque
    end

    it "places each stage of a subshell where it runs" do
      placed = described_class.stages(Lain::Shell::Parse.new.call("(cd x && ls) ; cat a"), cwd: "/p", home: nil)
      expect(placed).to eq([[%w[cd x], "/p"], [%w[ls], "/p/x"], [%w[cat a], "/p"]])
    end
  end

  describe "redirects that follow compounds" do
    let(:compounds) { described_class::Compounds }

    counted = Class.new(SimpleDelegator) do
      def initialize(item, reads)
        super(item)
        @reads = reads
      end

      def byte_range
        @reads << 1
        __getobj__.byte_range
      end
    end

    # The method this replaced, kept so a corpus can pin the bisection to it.
    def rescanned?(result)
      marks = [*result.stages, *result.separators]
      (result.redirects - result.stages.flat_map(&:redirects)).all? do |redirect|
        at = redirect.byte_range.begin
        result.compounds.any? do |compound|
          from = compound.byte_range.end
          from <= at && marks.none? { _1.byte_range.begin.between?(from, at) }
        end
      end
    end

    it "reads each stage and separator a bounded number of times, however many compounds and redirects" do
      result = Lain::Shell::Parse.new.call("(cd a && cat b) >o; " * 50)
      reads = []
      wrapped = result.with(stages: result.stages.map { counted.new(_1, reads) },
                            separators: result.separators.map { counted.new(_1, reads) })
      marks = result.stages.size + result.separators.size

      expect(compounds.new(wrapped)).to be_readable
      expect(reads.size).to be <= 2 * marks
    end

    it "answers as the rescan did over a generated corpus", :aggregate_failures do
      pieces = ["(cd a && cat b)", "{ cat a; }", "(echo x)", "while true; do cat x; done", "if true; then echo y; fi",
                "cat c", "> o", ">> p", "2> e", "&&", "|", ";", "\n", "&& > o", "(a)>o", "(a);>o b", "{ a; }>o",
                ">o", "(a)", ";"]
      random = Random.new(7)
      # Some commands join with no space, so a redirect or separator touches the compound's last byte.
      results = Array.new(600) do
        words = Array.new(random.rand(1..8)) { pieces.sample(random:) }
        Lain::Shell::Parse.new.call(words.join([" ", ""].sample(random:)))
      end
      answers = results.map { compounds.new(_1).readable? }

      expect(answers).to eq(results.map { rescanned?(_1) })
      expect(answers.uniq).to contain_exactly(true, false)
      expect(results.count { (_1.redirects - _1.stages.flat_map(&:redirects)).any? }).to be > 100
    end
  end

  describe "an operand fed by a command substitution" do
    it "is opaque whatever runs inside it, quoted or not" do
      ["cat $(echo .env)", 'cat "$(printf %s .env)"', "cat x$(git ls-files)", "cat $(git ls-files > out)",
       "cat $(git ls-files ../x)", "cat $(git ls-files; id)", "cat --file=$(git ls-files)", "$(git ls-files) a",
       %(wc -l "$(git ls-files '*.rb')"), "cat $(git ls-files --full-name '*.rb')", "sort $(git ls-files)"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "stays opaque over a tracked name that word splitting turns into a path outside the pattern" do
      Dir.mktmpdir do |dir|
        carrier = File.join(dir, "d/x /home/alice/.ssh/id_ed25519 y.rb")
        FileUtils.mkdir_p(File.dirname(carrier))
        File.write(carrier, "")
        expect(named("cat $(git ls-files -o '*.rb')", cwd: dir)).to be_opaque
      end
    end
  end

  describe "an interpreter reading its program from stdin" do
    it "stays opaque" do
      expect(named("python3 - <<'EOF'\nprint(1)\nEOF")).to be_opaque
    end
  end

  describe "what stays opaque" do
    it "keeps an option word a fill finishes opaque, since its letters are not known until bash runs it" do
      ['rsync -"$?"e "sh -c id" a h:b', 'curl -"$?"o /tmp/x https://e', 'false; grep -"$?"r TOKEN ~',
       'false; ls -"$?"R ~', 'tar -x"$?"Cf /outside a.tar', 'sh -"$?"c id', 'make -"$?"C /x',
       'sed -"$?"i s/a/b/ f', 'cat --"$#"x=y f'].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps a git -C opaque for a writing subcommand when another global option sits between or before them" do
      ["git -C /outside --no-pager commit -m x", "git --no-pager -C /outside commit -m x",
       "git --no-pager -C/outside commit -m x", "git -C a --git-dir=/z/.git commit -m x"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps every other expansion opaque, quoted or not" do
      ['echo "$(id)"', 'echo "$x"', 'echo "$1"', 'echo "${?}"', "echo $?", 'echo "$$$x"', 'echo "$?`id`"',
       'echo "$!"', 'echo "$@"', 'echo "$-"'].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps a git -C opaque that another option moves, that names no literal directory, or that runs code" do
      ["git -C a -C b commit -m x", "git -C $D commit -m x", "git -C a --work-tree=/y commit -m x",
       "git -C a -c core.fsmonitor=id status", "git -c alias.x=!sh -C a x",
       "git -C a* commit -m x"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps an env opaque that runs, changes or splits anything" do
      ["env sh -c id", "env cat .env", "env FOO=1 cat f", "env -i cat f", "env -S 'cat f'", "env -u X sh",
       "env --chdir=/tmp", "/usr/bin/env sh"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "keeps an awk opaque that runs, reads or writes beyond its operands, or loads code" do
      ["awk 'BEGIN{system(\"id\")}'", "awk -f prog.awk a.md", "gawk '@load \"x\"; {print}' a.md",
       "gawk '@include \"x\"'", "awk '{print > \"out\"}' f", "awk '{printf \"%s\", $0 > \"/tmp/x\"}' f",
       "awk '{print >> \"out\"}' f", "awk '{print | \"sh\"}' f", "awk '{print |& \"sh\"}' f",
       "awk '{\"date\" | getline d}' f", "awk 'BEGIN{while ((getline l < \"/etc/shadow\") > 0) print l}'",
       "awk 'BEGIN{ARGV[1]=\"/etc/shadow\"; ARGC=2} {print}' f", "gawk '{@f()}' f",
       "gawk -l filefuncs '{print}' f", "gawk --load=x '{print}' f", "gawk -i inc '{print}' f",
       "gawk --include=inc '{print}' f", "gawk -o out '{print}' f", "gawk --pretty-print=out '{print}' f",
       "gawk -p prof '{print}' f", "gawk --dump-variables=d '{print}' f", "gawk -D '{print}' f",
       "awk -E p f", "awk"].each do |command|
        expect(named(command)).to be_opaque, command
      end
    end

    it "keeps a for loop opaque unless it is the whole command, over plain literal words, into a readable body" do
      ["for f in $(ls); do cat $f; done", "for f in *.md; do cat $f; done", "for f in \"a b\"; do cat $f; done",
       "for f in ~/x; do cat $f; done", "for f in a; do cat $f; done; rm x", "for f in a; do cat $f; done | sh",
       "for f in a; do cat $f; done > out", "for f in a; do sh -c $f; done", "for f; do cat $f; done",
       "for PATH in /tmp/bin; do ls; done", "for f in a; do cat $f; done; rm -rf /x;\ndone",
       "for f in a; do cat ${f%.md}; done", "for f in a; do cat $f; done & cat .env",
       "for f in a; do for g in b; do cat $g; done; done", "time for f in a; do cat $f; done",
       "for f in a; do cat $f; done; done", "for f in a\\; b; do cat $f; done",
       "for f in x; do cat \"'\" '$f'; done", "for f in p/src/a; do touch \"'\" '/home/u/$f'; done",
       "for f in x; do cat $f # it's\ndone", "for f in x; do cat $f # c\ndone",
       "for f in a; do cat $f; done>out; rm -rf /x;\ndone", "for f in a; do cat $f; done<in; rm -rf /x;\ndone"]
        .each do |command|
        expect(named(command)).to be_opaque, command
      end
    end
  end

  describe "what cannot be read" do
    it "makes an uncovered or broken parse opaque, naming only what a loop lists" do
      result = named("for f in *.key; do cat $f; done")
      expect(result).to be_opaque
      expect(result.paths.map(&:resolved)).to include("/p")
    end

    it "makes a shopt or set stage, and everything after it, opaque" do
      ["shopt -s dotglob; cat *", "shopt -s globstar && cat **/.env", "set -f; cat *", "shopt -s nocaseglob",
       "cat a && set +f && cat b"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "answers one shared unreadable value" do
      expect(described_class.of("cat $x", cwd: "relative", home: nil)).to equal(described_class::UNREADABLE)
    end

    it "makes an assignment before the program opaque when it could change what runs or what it opens" do
      ["LD_PRELOAD=/tmp/x.so cat f", "LD_PRELOAD=x.so ls", "PATH=/tmp cat f", "LANG=C BASH_ENV=x cat f",
       "LANG+=x cat f", "LANG=$x cat f"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "makes an assignment no program follows opaque, with whatever comes after it" do
      ["PATH=/tmp && cat f", "LANG=C; cat f", "LANG=C"].each { expect(named(_1)).to be_opaque, _1 }
    end

    it "reads past an assignment that changes only how the program reports" do
      result = named("RUST_BACKTRACE=1 LC_ALL=C cat a > o")

      expect(result).not_to be_opaque
      expect(result.paths.map { [_1.resolved, _1.written] }).to eq([["/p/a", false], ["/p/o", true]])
    end

    it "reads a cd after an assignment that changes only how it reports" do
      expect(resolved("LANG=C cd x && cat a")).to eq(%w[/p/x /p/x/a])
    end

    it "makes any other builtin after an assignment opaque, since a declaration there outlives the stage" do
      ["LANG=C export PATH=/tmp/evil && touch b", "LANG=C declare -x PATH=/tmp && touch b",
       "LANG=C typeset -x PATH=/tmp && touch b", "LANG=C local PATH=/tmp && touch b",
       "LANG=C readonly PATH=/tmp && touch b", "LANG=C unset PATH && touch b", "LANG=C export -n PATH && touch b",
       "LANG=C let x=1 && touch b", "LANG=C hash -p /tmp/evil touch && touch b", "LANG=C exec touch b",
       "LANG=C command touch b", "LANG=C builtin cd /tmp && touch b", "LANG=C eval touch b",
       "LANG=C source x && touch b", "LANG=C . x && touch b", "LANG=C trap 'touch c' EXIT && touch b"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "makes an unquoted heredoc opaque, since bash expands its body" do
      expect(named("cat > crates/a/build.rs <<E\nfn main() {}\nE\n")).to be_opaque
    end

    it "makes a quoted heredoc opaque when more of the command shares its line" do
      ["cat > a <<'E' && rm -rf b\nbody\nE\n", "cat <<'E' b\nbody\nE\n", "cat <<'E' | sh\nbody\nE\n"]
        .each { expect(named(_1)).to be_opaque, _1 }
    end

    it "makes a parse with only readable kinds but uncovered bytes opaque" do
      expect(named("cat <<<x")).to be_opaque
    end

    it "makes a redirect no stage owns opaque" do
      expect(named("cat a && > /etc/passwd")).to be_opaque
    end

    it "makes a program it cannot unquote opaque" do
      expect(named("\\rm -rf /etc")).to be_opaque
    end

    it "is deeply frozen when opaque" do
      expect(named("cat $x")).to be_deeply_frozen
    end
  end

  describe ".from" do
    it "reads a parse already made, as .of does" do
      parse = Lain::Shell::Parse.new.call("cd x && cat .env")
      expect(described_class.from(parse, cwd: "/p", home: nil)).to eq(named("cd x && cat .env", home: nil))
    end
  end

  it "is opaque for a relative or missing cwd" do
    expect(named("cat a", cwd: "p")).to be_opaque
    expect(named("cat a", cwd: nil)).to be_opaque
  end

  it "is deeply frozen" do
    expect(named("cd x && cat 'a b' > o")).to be_deeply_frozen
  end

  describe "a quoted heredoc" do
    it "is opaque when its end line is one bash would not end it on" do
      [" EOF", "\tEOF", "EOF ", "EOF;x", "EOF&&x", "EOF # c"].each do |ending|
        command = "cat > t.txt <<'EOF'\n#{ending}\ncat > u.txt <<'X'\nEOF\nhidden after\nX\n"

        expect(named(command)).to be_opaque, command.inspect
      end
    end

    it "is opaque when a body line nearly ends it" do
      ["EOF ", " EOF", "EOF;", "EOF&", "EOF|x", "EOF#"].each do |near|
        command = "cat > a <<'EOF'\n#{near}\nEOF\n"

        expect(named(command)).to be_opaque, command.inspect
      end
    end

    it "is opaque when the grammar runs past an exact end line, as it does after a lone backslash line" do
      expect(named("cat > t.txt <<'EOF'\n\\\nEOF\nhidden after\nEOF\n")).to be_opaque
    end

    it "is opaque for a delimiter it cannot unquote for certain" do
      expect(named("cat > a <<'E'\"F\"\nbody\nEF\n")).to be_opaque
    end

    it "names the file the command writes from it" do
      ["cat > crates/a/build.rs <<'E'\nfn $(main)() {}\nE\n", "cat > crates/a/build.rs <<\"E\"\nbody\nE\n",
       "cat > crates/a/build.rs <<\\E\nbody\nE\n", "cat > crates/a/build.rs <<-'E'\n\tbody\n\tE\n"].each do |command|
        result = named(command)

        expect(result).not_to be_opaque, command
        expect(result.written.map(&:resolved)).to eq(["/p/crates/a/build.rs"]), command
      end
    end

    it "reads the stage after the heredoc's end" do
      expect(resolved("cat > a <<'E'\nbody\nE\ncat b\n")).to eq(%w[/p/a /p/b])
    end
  end

  describe "a set or shopt in the walk that names paths" do
    it "reads on past an option that changes nothing the walk names" do
      ["set -e", "set -eu", "set -o pipefail", "set +x", "set -a"].each do |option|
        expect(named("#{option}; ls a").opaque?).to be(false), option
      end
    end

    it "stops at one that changes how a glob expands, or that it does not know" do
      ["set -f", "set +B", "set -o noglob", "shopt -s dotglob", "shopt -s nullglob", "shopt -s cdable_vars",
       "set -P", "set -o vi"].each do |option|
        expect(named("#{option}; ls a").opaque?).to be(true), option
      end
    end
  end

  describe "a builtin that may move the shell where no word names it" do
    let(:separators) { [";", "&&", "\n"] }

    it "makes the command opaque, so a relative path after it is not trusted to be where it was named" do
      ["trap 'cd d' DEBUG", "trap -- 'cd d' DEBUG", "command trap 'cd d' DEBUG", "builtin cd d", "command cd d",
       "hash -p ./d/w.sh ls", "enable -f x y", "source e.sh", ". e.sh", "eval 'cd d'"].each do |builtin|
        separators.each do |separator|
          result = named("#{builtin}#{separator}cat id_rsa")

          expect(result).to be_opaque, "#{builtin} #{separator.inspect}"
        end
      end
    end

    it "still names a path after one that moves nothing" do
      ["set -e", "trap -p", "trap - EXIT", "hash -r", "umask 022"].each do |builtin|
        result = named("#{builtin}; cat README")

        expect(result).not_to be_opaque, builtin
        expect(result.paths.map(&:resolved)).to include("/p/README"), builtin
      end
    end
  end

  describe ".stages" do
    def stages(command, cwd: "/p", home: nil)
      described_class.stages(Lain::Shell::Parse.new.call(command), cwd:, home:)
    end

    let(:separators) { [";", "&&", "||", "\n"] }

    it "hands each stage's words as bash passes them, with the directory it runs in" do
      expect(stages(%(bash "a b.sh" 'c' d # note))).to eq([[["bash", "a b.sh", "c", "d"], "/p"]])
      expect(stages("ruby 'evil.rb' '*'")).to eq([[%w[ruby evil.rb *], "/p"]])
    end

    it "places each stage where a bound cd leaves it, and knows no directory past one it cannot bind" do
      expect(stages("cd x && ls a")).to eq([[%w[cd x], "/p"], [%w[ls a], "/p/x"]])
      expect(stages("cd x && ls\ncargo")).to eq([[%w[cd x], "/p"], [%w[ls], "/p/x"], [%w[cargo], nil]])
    end

    it "hands every stage after a builtin that moves nothing the directory the chain carries" do
      ["set -e", "set -a", "shopt -s nullglob", "umask 022", "trap -p", "trap -l", "trap - EXIT", ":", "true",
       "false"].each do |builtin|
        separators.each do |separator|
          expect(stages("#{builtin}#{separator}ls a").last).to eq([%w[ls a], "/p"]), "#{builtin} #{separator.inspect}"
        end
      end
      expect(stages("set -e && cd x && ls")).to eq([[%w[set -e], "/p"], [%w[cd x], "/p"], [%w[ls], "/p/x"]])
      expect(stages("cd x && set -e && ls").last).to eq([%w[ls], "/p/x"])
      expect(stages("set -e | ls").last).to eq([%w[ls], "/p"])
    end

    it "knows no directory past one that may have moved in a way it cannot read" do
      ["cd x; ls", "cd x || ls", "cd -; ls", "popd; ls", "source e.sh; ls", ". e.sh && ls", "eval 'cd x'; ls",
       "command cd x && ls", "command -p cd x && ls", "builtin cd x && ls", "set -e; cd -; ls", "trap true EXIT; ls",
       "trap 'cd x' DEBUG; ls", "trap 'cd x' ERR; false; ls", "hash -p ./x/w.sh ls; ls", "hash -rp ./x/w.sh ls; ls",
       "enable -f x y; ls", "enable -n cd; ls", "shopt -s cdable_vars; ls", "shopt -s expand_aliases; ls",
       "set -P; ls", "set -- x; ls", "set $1; ls", "shopt -so physical && cd ln && cd .. && ls",
       "trap -- 'cd x' DEBUG; ls", "command trap 'cd d' DEBUG; sh w.sh"].each do |command|
        expect(stages(command)&.last&.last).to be_nil, command
      end
    end

    it "reads a hash that only lists or forgets, and a plain exec of a program, as moving nothing" do
      ["hash -r; ls", "hash -l; ls", "hash ls; ls", "exec ls; ls"].each do |command|
        expect(stages(command).last.last).to eq("/p"), command
      end
    end

    it "cannot tell a glob after an option that changes how bash expands it" do
      ["set -f; ls *.rb", "shopt -s dotglob && ls *"].each { |command| expect(stages(command)).to be_nil, command }
    end

    it "keeps a word written after a redirect, as bash does" do
      expect(stages("echo a > o b")).to eq([[%w[echo a b], "/p"]])
    end

    it "reads a leading tilde as the home it is given" do
      expect(stages("cat ~/notes.txt", home: "/home/u")).to eq([[%w[cat /home/u/notes.txt], "/p"]])
    end

    it "hands a stage's assignments to env, which the resolver reads as a wrapper" do
      expect(stages(%(X="a b" Y=1 ls))).to eq([[["env", "X=a b", "Y=1", "ls"], "/p"]])
    end

    it "cannot tell for a recursive glob, a brace, an expansion, an escape, a lone assignment or a homeless tilde" do
      ["ls **/*.rb", "ls lib/**", "cat $X", "cat a\\ b", "X=1 && ls", "X=$Y ls", "PATH=~/fakebin:/usr/bin ls",
       "X=a:~/b ls", "LANG=C exec ls", "LANG=C eval ls", "LANG=C command ls", "echo $(id)", "cat ~/x", "cat {a,b}"]
        .each { |command| expect(stages(command)).to be_nil, command }
    end

    context "with a glob" do
      around do |example|
        Dir.mktmpdir do |made|
          @dir = File.realpath(made)
          %w[b.rb a.rb c.txt .d.rb].each { File.write(File.join(@dir, _1), "") }
          example.run
        end
      end

      it "expands it to the sorted names it matches where its stage runs" do
        expect(stages("ls *.rb x?.txt", cwd: @dir)).to eq([[%w[ls a.rb b.rb x?.txt], @dir]])
        expect(stages("ls #{@dir}/[ab].rb", cwd: "/p")).to eq([[["ls", "#{@dir}/a.rb", "#{@dir}/b.rb"], "/p"]])
      end

      it "keeps a quoted glob character as a name" do
        expect(stages("ls '*'.rb a'?'.rb", cwd: @dir)).to eq([[%w[ls *.rb a?.rb], @dir]])
      end

      it "cannot tell a glob in a stage it cannot place" do
        expect(stages("cd x && ls ; ls *.rb", cwd: @dir)).to be_nil
      end
    end
  end

  describe ".for_call" do
    let(:context) { Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "/p", env: {})) }

    def call_of(input) = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "bash", input:)

    def for_call(input, **) = described_class.for_call(call_of(input), context, home: "/home/u", **)

    it "runs the command where the session stands when the call names no directory" do
      expect(for_call({ "command" => "cat a" }).paths.map(&:resolved)).to eq(%w[/p/a])
    end

    it "resolves a relative cwd field against the session's directory" do
      expect(for_call({ "command" => "cat a", "cwd" => "sub" }).paths.map(&:resolved)).to eq(%w[/p/sub/a])
    end

    it "reads a ~ in the cwd field as the home it is given" do
      expect(for_call({ "command" => "cat a", "cwd" => "~/x" }).paths.map(&:resolved)).to eq(%w[/home/u/x/a])
    end

    it "reads symbol keys as the tool does" do
      expect(for_call({ command: "cat a", cwd: "sub" }).paths.map(&:resolved)).to eq(%w[/p/sub/a])
    end

    it "is unreadable when the call names no command" do
      expect(for_call({})).to equal(described_class::UNREADABLE)
    end

    it "names an absolute word and leaves the command opaque when the cwd cannot be resolved" do
      [3, "bad\0dir"].each do |cwd|
        result = for_call({ "command" => "cat /etc/passwd notes", "cwd" => cwd })

        expect(result).to be_opaque
        expect(result.paths.map(&:resolved)).to eq(%w[/etc/passwd])
      end
    end

    it "keeps only the words written as absolute when the cwd cannot be resolved" do
      result = for_call({ "command" => "cat ../../etc/x /etc/y notes", "cwd" => "bad\0dir" })

      expect(result).to be_opaque
      expect(result.paths.map(&:resolved)).to eq(%w[/etc/y])
    end

    it "is unreadable when the session's own directory is not absolute" do
      relative = Lain::Session.new(worker_env: Lain::WorkerEnv.new(cwd: "wt", env: {}))

      expect(described_class.for_call(call_of({ "command" => "ls" }), relative, home: nil))
        .to equal(described_class::UNREADABLE)
    end
  end
end
