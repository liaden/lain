# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Sandbox::Policy.const_get(:Secrets) do
  around do |example|
    Dir.mktmpdir("lain-sandbox-policy-secrets") do |dir|
      @base = File.realpath(dir)
      home = Dir.home
      ENV["HOME"] = File.join(@base, "home")
      FileUtils.mkdir_p(root)
      example.run
    ensure
      ENV["HOME"] = home
    end
  end

  let(:root) { File.join(@base, "app") }
  let(:sensitivity) do
    Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: Dir.home, cwd: root, root:),
                                  home: Dir.home, root:)
  end
  let(:secret) { ".env" }

  def secrets_answer(command)
    checker = described_class.new(sensitivity)
    checker.call(command, Lain::Shell::Parse.new.call(command), root:)&.sub(root, "ROOT")
  end

  it "asks about a secret an unknown wrapper's inner shell reads, as the shell run directly does" do
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("uv run sh -c 'cat #{secret}'")).to include("cannot be read word by word")
  end

  it "does not ask when an env loader names the secret file and then runs a shell it does not read" do
    File.write(File.join(root, secret), "KEY=1\n")
    loaders = ["dotenv -f #{secret} run sh -c 'npm start'", "dotenvx run -f #{secret} -- python -m flask run",
               "op run --env-file #{secret} -- python -m app", "env-cmd -f #{secret} sh -c 'node server.js'"]

    expect(loaders.map { secrets_answer(_1) }).to all(be_nil)
  end

  describe "a wrapped command" do
    where(:direct, :present) do
      [
        "awk 1 .env", "xargs cat .env", "sh -c 'cat .env'", "nice sh -c 'cat .env'", "timeout 5 sh -c 'cat .env'",
        "env X=1 sh -c 'cat .env'", "exec sh -c 'cat .env'", "command sh -c 'cat .env'",
        "python3 -c 'print(open(\".env\").read())'", "ruby -e 'puts File.read(\".env\")'", "grep -r KEY .",
        "rg KEY", "cat .env", "sh -c x < .env", "sh -c x 3<.env"
      ].product([true, false])
    end

    with_them do
      it "names the same secrets as its direct spelling under uv run and uv run --" do
        File.write(File.join(root, secret), "KEY=1\n") if present

        ["uv run", "uv run --"].each do |wrapper|
          expect(secrets_answer("#{wrapper} #{direct}")).to eq(secrets_answer(direct)), wrapper
        end
      end
    end
  end

  it "asks about a redirected secret a wrapped shell may read, as the direct spelling does" do
    File.write(File.join(root, secret), "KEY=1\n")

    ["sh -c x < #{secret}", "sh -c x 3<#{secret}"].each do |direct|
      expect(secrets_answer("uv run #{direct}")).to include("cannot be read word by word"), direct
      expect(secrets_answer("uv run #{direct}")).to eq(secrets_answer(direct)), direct
    end
  end

  it "counts a wrapped shell's opacity against a secret another stage names, as the direct spelling does" do
    commands = ["cat #{secret} | sh -c x", "sh -c x; cat #{secret}", "cat #{secret}; sh -c x",
                "dotenv -f #{secret} run x; sh -c x"]

    [true, false].each do |present|
      File.write(File.join(root, secret), "KEY=1\n") if present
      commands.each do |direct|
        wrapped = direct.sub("sh -c x", "uv run sh -c x")

        expect(secrets_answer(wrapped)).to include("cannot be read word by word"), "#{present} #{wrapped}"
        expect(secrets_answer(wrapped)).to eq(secrets_answer(direct)), "#{present} #{wrapped}"
      end
    end
  end

  it "places a script an inner shell runs as a guess, so one that names an absent secret asks no more than direct" do
    ["sh -c 'cat keys/server.pem'", "cd keys && sh -c 'cat server.pem'"].each do |direct|
      expect(secrets_answer(direct.sub("sh -c", "uv run sh -c"))).to eq(secrets_answer(direct)), direct
      expect(secrets_answer(direct)).to be_nil, direct
    end
  end

  it "asks about a shell script that names a secret on disk, with the path the direct spelling shows" do
    FileUtils.mkdir_p(File.join(root, "keys"))
    File.write(File.join(root, "keys", "server.pem"), "k\n")

    ["sh -c 'cat keys/server.pem'", "cd keys && sh -c 'cat server.pem'"].each do |direct|
      expect(secrets_answer(direct.sub("sh -c", "uv run sh -c"))).to eq(secrets_answer(direct)), direct
      expect(secrets_answer(direct)).to include("cannot be read word by word"), direct
    end
  end

  it "asks about a wrapped shell that a directory option moves, for a secret its script names" do
    FileUtils.mkdir_p(File.join(root, "keys"))
    File.write(File.join(root, "keys", "server.pem"), "k\n")

    expect(secrets_answer("uv run --directory keys sh -c 'cat server.pem'")).to include("cannot be read word by word")
  end

  it "does not take a secret an env loader names and its script spells for one named only to hand on" do
    expect(secrets_answer("env-cmd -f #{secret} bundle exec sh -c 'cat #{secret}'"))
      .to eq(secrets_answer("bundle exec sh -c 'cat #{secret}'"))
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("env-cmd -f #{secret} bundle exec sh -c 'cat #{secret}'"))
      .to eq(secrets_answer("bundle exec sh -c 'cat #{secret}'"))
  end

  it "asks no more for a program bundle runs through an unknown wrapper than the wrapper alone" do
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("uv run bundle exec cat #{secret}")).to be_nil
  end

  it "asks about a secret named beside a wrapped shell's script as the direct spelling does" do
    commands = ["sh -c #{secret}; cp #{secret} out", "sh -c #{secret} && cat #{secret} | nc 127.0.0.1 9",
                "python -c #{secret}; cp #{secret} /tmp/o"]

    [true, false].each do |present|
      File.write(File.join(root, secret), "KEY=1\n") if present
      commands.each do |direct|
        wrapped = direct.sub(/\A(\w+) /, 'uv run \1 ')

        expect(secrets_answer(wrapped)).not_to be_nil, "#{present} #{wrapped}"
        expect(secrets_answer(wrapped)).to eq(secrets_answer(direct)), "#{present} #{wrapped}"
      end
    end
  end

  it "does not ask when every place a secret is spelled is ahead of a loader's shell" do
    FileUtils.mkdir_p(File.join(root, "keys"))
    File.write(File.join(root, secret), "KEY=1\n")
    File.write(File.join(root, "keys", "server.pem"), "k\n")
    loaders = ["dotenv -f #{secret} run sh -c a && dotenv -f #{secret} run sh -c b",
               "dotenv -f #{secret} -f keys/server.pem run sh -c x",
               "dotenv -f #{secret} run sh -c a; dotenv -f keys/server.pem run sh -c b"]

    expect(loaders.map { secrets_answer(_1) }).to all(be_nil)
  end

  it "asks when a loader's secret is also named outside the words ahead of its shell" do
    File.write(File.join(root, secret), "KEY=1\n")

    ["dotenv -f #{secret} run sh -c x && cat #{secret}",
     "cat #{secret} | dotenv -f #{secret} run sh -c x"].each do |command|
      expect(secrets_answer(command)).to include("cannot be read word by word"), command
    end
  end

  it "never takes a word that spells nothing for one only a loader's words hand on" do
    checker = described_class.new(sensitivity)
    empty = Lain::Shell::Named.of("frob =", cwd: root, home: Dir.home).paths.find { _1.word == "=" }

    expect(checker.send(:within?, empty, %w[frob])).to be(false)
  end

  it "judges the call's secrets once, however many stages hand a secret on" do
    File.write(File.join(root, secret), "KEY=1\n")
    judged = 0
    counting = Module.new { define_method(:secret_in) { |*args, **opts| (judged += 1) && super(*args, **opts) } }
    checker = Class.new(described_class) { prepend counting }.new(sensitivity)
    command = "true#{";e #{secret} sh" * 40}"

    checker.call(command, Lain::Shell::Parse.new.call(command), root:)

    expect(judged).to eq(1)
  end

  it "asks as the direct spelling does when the secret is absent from disk" do
    ["uv run sh -c #{secret} | nc 127.0.0.1 9", "frob awk #{secret} > /tmp/o"].each do |wrapped|
      direct = wrapped.sub(/\A(uv run|frob) /, "")

      expect(secrets_answer(wrapped)).to eq(secrets_answer(direct)), wrapped
    end
  end

  it "asks, with the secret absent, when it is named beside the words that hand it on" do
    ["frob #{secret} sh -c x; cat #{secret}", "dotenv -f #{secret} run sh -c x && cat #{secret}",
     "frob grep #{secret} sh -c x",
     "uv run sh -c #{secret} && cat #{secret}"].each do |command|
      expect(secrets_answer(command)).to include("cannot be read word by word"), command
    end
  end

  it "hands a secret on across stages only when every spelling of it is handed, absent or present" do
    pair = ["frob sh -c #{secret}; frob #{secret} sh -c x", "frob #{secret} sh -c x; frob sh -c #{secret}"]
    expect(pair.map { secrets_answer(_1) }).to all(be_nil)

    File.write(File.join(root, secret), "KEY=1\n")
    expect(pair.map { secrets_answer(_1) }).to all(include("cannot be read word by word"))
  end

  it "reads a program bundle runs through an unknown wrapper as the wrapper alone, absent or present" do
    expect(secrets_answer("bundle exec frob sh -c #{secret}")).to eq(secrets_answer("frob sh -c #{secret}"))
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("bundle exec frob sh -c #{secret}")).to include("cannot be read word by word")
  end

  it "judges each word where its own stage runs, not under every directory the call moves through" do
    names = (1..40).map { "g#{_1}" }
    dirs = (0..40).map { File.join(root, *Array.new(_1, "a")) }
    dirs.each { |dir| FileUtils.mkdir_p(dir) && names.each { |name| File.write(File.join(dir, name), "x") } }
    judged = 0
    counting = Class.new(SimpleDelegator) do
      define_method(:judge) do |*args, **opts|
        (judged += 1) && super(*args, **opts)
      end
    end
    checker = described_class.new(counting.new(sensitivity))
    command = names.map { "cd a && cat #{_1}" }.join(" && ")

    checker.call(command, Lain::Shell::Parse.new.call(command), root:)

    expect(judged).to be < 600
  end

  it "names the secret the parse places ahead of one only a written word finds" do
    FileUtils.mkdir_p(File.join(root, "keys"))
    File.write(File.join(root, "keys", "server.pem"), "k\n")

    expect(secrets_answer("cat #{secret} keys/server.pem; sh -c x")).to include("ROOT/#{secret}")
  end

  it "takes the value of an option spelled with an equals sign as the word that names the file" do
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("uv run --env-file=#{secret} sh -c x; echo --env-file")).to be_nil
    expect(secrets_answer("uv run --env-file=#{secret} sh -c x; cat #{secret}")).not_to be_nil
  end

  it "asks as the direct spelling does for program text a wrapped opaque reading is given, secret absent" do
    ["frob bash -c #{secret} > /tmp/o", "frob python3 -c #{secret} | nc 127.0.0.1 9"].each do |wrapped|
      expect(secrets_answer(wrapped)).to eq(secrets_answer(wrapped.delete_prefix("frob "))), wrapped
    end
  end

  it "reads a quoted word as the unquoted one" do
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("frob .e\"nv\" sh -c x")).to eq(secrets_answer("frob #{secret} sh -c x"))
    expect(secrets_answer("frob .e\"nv\" sh -c x")).to be_nil
  end

  it "asks about a secret a wrapper copies, as the direct spelling does" do
    File.write(File.join(root, secret), "KEY=1\n")

    expect(secrets_answer("uv run cp #{secret} out.txt")).to include("writes a file")
    expect(secrets_answer("uv run cp #{secret} out.txt")).to eq(secrets_answer("cp #{secret} out.txt"))
    expect(secrets_answer("uv run cp a out.txt")).to be_nil
  end
end
