# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::PureListing do
  let(:trust) { instance_double(described_class::Trust, trusted?: true) }

  def pure?(command, trust: self.trust) = described_class.match?(Lain::Shell::Parse.new.call(command), trust:)

  def refuses(commands) = commands.each { |command| expect(pure?(command)).to be(false), command }

  it "is true for calls made only of ls and echo joined by ; && || or a newline" do
    ["ls a", "ls -la a b", "ls a; ls b && ls c || ls d", "ls a\nls b", "ls a 2>/dev/null", "ls a 2>&1",
     "ls ~/a *.rb", "ls a; echo done", "echo done; ls a", "echo *.rb; ls a", "echo 'a b'"].each do |command|
      expect(pure?(command)).to be(true), command
    end
  end

  it "is false for stat and find, whose options can print a file's bytes" do
    refuses(["stat a", "stat -c %n a", "find . -name x", "find '-files0-from' f", "find \"-files0-from\" f",
             "find -files0-from f", "find *", "ls a; stat b"])
  end

  it "is false for a call with a pipe, a background job, a group, a compound or a function" do
    refuses(["ls a | cat", "ls a &", "{ ls a; }", "(ls a)", "if true; then ls a; fi", "ls() { cat; }; ls a",
             "while true; do ls a; done", "ls a |& cat"])
  end

  it "is false for a call with any other command, assignment or builtin" do
    refuses(["cat a", "ls a; cat b", "X=1 ls a", "hash -p /bin/cat ls; ls a", "trap 'cat a' EXIT; ls a",
             "alias ls=cat; ls a", "ln -sf /bin/cat bin/ls; ls a", "printf -v 'a[$(cat x)]' x; ls a", "env ls a",
             "test -v 'a[$(cat x)]'; ls a", "enable -n echo; echo a", "echo() { cat a; }; echo a", "ls a <<< x"])
  end

  it "is false when the program word is quoted, a path or a glob" do
    refuses(["'ls' a", "\"ls\" a", "bin/ls a", "./ls a", "/bin/ls a", "l? a", "l's' a", "'echo' a", "/bin/echo a"])
  end

  it "is false for any redirect but stderr to the null device or into stdout" do
    refuses(["ls a > o", "ls a >> o", "ls a 2>o", "ls a 2>&1 >o", "ls a >o 2>&1", "ls a 1>&2", "ls a 2>&3",
             "ls a 2>/dev/null x", "ls a 1<&2", "ls a 1<o", "ls a 1<&2 2>/dev/null", "ls a > /dev/null", "ls a &> o",
             "ls a 2>/dev/null >o",
             "echo x > a; ls a"])
  end

  it "is false for a word that expands, splits or is quoted in an ls" do
    refuses(["ls $x", "ls `x`", "ls <(x)", "ls >(x)", "ls {a,b}", "ls \"$x\"", "ls a$(b)", "ls ${x:-a}",
             "ls 'a'\"b\"", "ls 'a b'", "ls \"a\"", "ls a\\ b", "echo $(cat a); ls a", "echo `cat a`",
             "echo \"$(cat a)\"", "echo $x"])
  end

  it "is false for a command that does not parse or is empty" do
    refuses(["ls 'a", ""])
  end

  it "is false when ls is not trusted" do
    distrust = instance_double(described_class::Trust, trusted?: false)

    expect(pure?("ls a; echo b", trust: distrust)).to be(false)
    expect(pure?("echo b", trust: distrust)).to be(true)
  end

  describe Lain::Shell::PureListing::Trust do
    around do |example|
      Dir.mktmpdir("lain-pure-listing") do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    def worker_env(env) = Lain::WorkerEnv.new(cwd: @dir, env:)

    def host_resolver
      Lain::Shell::Executable::Resolver.new(root: "/project", fresh: Lain::Shell::Executable::Resolver::NeverFresh)
    end

    def trusted?(env, resolver: host_resolver)
      described_class.new(resolver:, worker_env: worker_env(env)).trusted?("ls")
    end

    def answering(**members)
      found = Lain::Shell::Executable.new(name: "ls", resolved: "/usr/bin/ls", realpath: "/usr/bin/ls", chain: [],
                                          shadowed: [], anomalies: [], klass: :system, fresh: false, run_files: [],
                                          wrappers: [], **members)
      instance_double(Lain::Shell::Executable::Resolver, for: instance_double(Lain::Shell::Executable::Resolver::Bound,
                                                                              call: [found]))
    end

    def plant(name, mode: 0o755)
      FileUtils.mkdir_p(File.join(@dir, "bin"))
      File.write(File.join(@dir, "bin", name), "#!/bin/sh\n", perm: mode)
    end

    it "trusts the system's own binary, found through the resolver it is given" do
      expect(trusted?({ "PATH" => "/usr/bin:/bin" })).to be(true)
    end

    it "trusts a hit the injected resolver answers, as a docker image's resolver does" do
      expect(trusted?({ "PATH" => "/opt/image/bin" }, resolver: answering)).to be(true)
    end

    it "trusts none whose class is not the system's, alone" do
      plant("ls")

      expect(trusted?({ "PATH" => "#{@dir}/bin" })).to be(false)
    end

    it "trusts none that another PATH entry shadows, or that a wrapper ran, or that an earlier hit skipped" do
      env = { "PATH" => "/usr/bin" }

      expect(trusted?(env, resolver: answering(shadowed: ["/bin/ls"]))).to be(false)
      expect(trusted?(env, resolver: answering(wrappers: [Lain::Shell::Executable.unresolved("nice")]))).to be(false)
      expect(trusted?(env, resolver: answering(skipped: ["/home/u/bin/ls"]))).to be(false)
    end

    it "trusts none that a user directory shadows, or that a non-executable earlier ls skips" do
      plant("ls")
      expect(trusted?({ "PATH" => "/usr/bin:#{@dir}/bin" })).to be(false)

      plant("ls", mode: 0o644)
      expect(trusted?({ "PATH" => "#{@dir}/bin:/usr/bin" })).to be(false)
    end

    it "trusts none when the environment can change what runs" do
      [{ "PATH" => ":/usr/bin" }, { "PATH" => "bin:/usr/bin" }, { "PATH" => "/usr/bin", "LD_PRELOAD" => "/x.so" },
       { "PATH" => "/usr/bin", "BASH_FUNC_ls%%" => "() { cat; }" }].each do |env|
        expect(trusted?(env)).to be(false), env.inspect
      end
    end

    it "trusts the system's ls when a writable directory earlier on PATH holds no ls" do
      FileUtils.mkdir_p(File.join(@dir, "empty"))

      expect(trusted?({ "PATH" => "#{@dir}/empty:/usr/bin" })).to be(true)
    end

    it "trusts none when a writable directory earlier on PATH holds an ls, which then runs first" do
      plant("ls")

      expect(trusted?({ "PATH" => "#{@dir}/bin:/usr/bin" })).to be(false)
    end

    it "trusts none it cannot find" do
      expect(trusted?({ "PATH" => "#{@dir}/nowhere" })).to be(false)
    end

    it "trusts none under the resolver a run without one is given" do
      expect(trusted?({ "PATH" => "/usr/bin" }, resolver: Lain::Shell::Executable::Resolver::NULL)).to be(false)
    end
  end
end
