# frozen_string_literal: true

# The stages a call leaves running past its end, read from its parse alone.
RSpec.describe Lain::Shell::Lingering do
  def of(command) = described_class.of(Lain::Shell::Parse.new.call(command))

  it "names the list a `&` puts in the background, from the separator before it" do
    { "rails s &" => ["rails s"], "a && b &" => ["a && b"], "ls; sleep 9 &" => ["sleep 9"], "a & b &" => %w[a b],
      "(cp a b) >/dev/null 2>&1 &" => ["(cp a b) >/dev/null 2>&1"], "a & disown" => ["a"] }.each do |command, stages|
      expect(of(command)).to eq(stages), command
    end
  end

  # A `;` inside a compound separates its own commands, not the list the `&` backgrounds.
  it "names a whole compound a `&` puts in the background" do
    { "{ a; b; } &" => ["{ a; b; }"], "ls; if a; then b; fi &" => ["if a; then b; fi"],
      "while a; do b; done &" => ["while a; do b; done"], "until a; do b; done &" => ["until a; do b; done"],
      "{ a; b & }" => ["b"] }.each do |command, stages|
      expect(of(command)).to eq(stages), command
    end
  end

  # dash, the `sh` of Debian and Ubuntu, reads `cmd &>f` as `cmd &` then `>f`.
  it "names a stage whose `&>` a POSIX sh reads as a background `&`" do
    expect(of("sleep 9 &>/dev/null")).to eq(["sleep 9"])
    expect(of("sleep 9 &>>log; ls")).to eq(["sleep 9"])
    expect(of("sleep 9 >/dev/null 2>&1")).to eq([])
  end

  it "names a compound whose `&>` a POSIX sh reads as a background `&`" do
    { "{ a; b; } &>/dev/null" => ["{ a; b; }"], "( a; b ) &>>log" => ["( a; b )"],
      "ls; while a; do b; done &>/dev/null" => ["while a; do b; done"] }.each do |command, stages|
      expect(of(command)).to eq(stages), command
    end
  end

  it "names each lingering stage once, in the order it was written" do
    expect(of("tmux new -d x &")).to eq(["tmux new -d x"])
    expect(of("tmux new -d x; sleep 9 &")).to eq(["tmux new -d x", "sleep 9"])
    expect(of("x; y;&")).to eq(["x; y;"])
  end

  it "names the whole span before a `&` whose list it cannot place" do
    expect(of("x=$(sleep 1 &)")).not_to be_empty
    expect(of("a; & b")).to eq(["a;"])
    expect(of("&")).to eq([])
  end

  # tmux and screen are read the other way round: only a call made of commands known to read alone waits.
  it "names any tmux or screen call but one of read-only commands" do
    ["tmux", "tmux new x", "tmux new -d x", "tmux next", "tmux list-s", "tmux run x", "tmux splitp x",
     "tmux split-pane x", "tmux if-shell -b true x", "tmux if -b true x", "tmux pipe-pane cat", "tmux pipep x",
     "tmux -c 'sleep 9 &'", "tmux -vc x ls", "tmux -vL ls splitw x", 'tmux ls \\; neww x',
     "tmux display -p '#(sleep 9 &)'", "tmux ls -F '#(x)'", "tmux display -b x", "tmux capture-pane -b x",
     "tmux start-server", 'tmux has -t x\\; neww y', "screen -r", "screen -D -m x",
     "screen -dm x", "screen", "screen -ls -dm x", "screen -ls a b", "screen -ls -r"]
      .each do |command|
      expect(of(command)).to eq([command]), command
    end
  end

  it "reads each word as the shell does before matching it, and names one it cannot read" do
    ["'tmux' new -d x", 't""mux new -d x', "'screen' -dm x", '"daemonize" x', "tmux 'new' -d x", "tmux ls 'x;'",
     "$T ls", "tmux $C", "setsid $F x"].each do |command|
      expect(of(command)).to eq([command]), command
    end
    expect(of("'tmux' 'ls'")).to eq([])
    expect(of("ca\0rgo &&  tm\0ux")).to eq(["ca\0rgo", "tm\0ux"])
  end

  it "names a program that puts itself in the background" do
    ["systemd-run x",
     "systemd-run --user --unit u x", "setsid -f x", "setsid --fork x", "daemonize /bin/x", "/usr/bin/tmux new -d x",
     "start-stop-daemon -S -b -x /bin/x", "start-stop-daemon --start --background --exec /bin/x",
     "start-stop-daemon -Sb -x /bin/x", "dtach -n /tmp/s x", "dtach -c /tmp/s x", "abduco -n s x", "abduco -c s x",
     "daemon -- x"].each do |command|
      expect(of(command)).to eq([command]), command
    end
    expect(of("ls && tmux new -d x")).to eq(["tmux new -d x"])
  end

  it "names nothing for a call that waits for every stage" do
    ["a && b; c | d", "echo 'a & b'", "tmux ls", "tmux has -t x", "tmux display -p '#S'", "tmux -L new ls",
     "tmux -vL sock list-windows", 'tmux lsw \\; has-session -t x', "tmux show-options -g", "tmux capturep -p",
     "tmux list-keys", "tmux list-commands", "tmux server-info", "tmux info", "screen -ls", "screen -list",
     "screen -v", "systemd-run --scope x",
     "systemd-run --wait x", "systemd-run --pipe x", "systemd-run -P x", "setsid x", "setsid -w x",
     "start-stop-daemon -S -x /bin/x", "start-stop-daemon -K -b -x /bin/x", "dtach -a /tmp/s", "abduco -a s"]
      .each do |command|
      expect(of(command)).to eq([]), command
    end
  end
end
