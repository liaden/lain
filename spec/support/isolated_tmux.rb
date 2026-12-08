# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "tmpdir"
require_relative "spec_cleanup"

# tmux has no environment variable that skips the operator's config, and that config may run a
# plugin manager at every server start. A `tmux` ahead of the real one on PATH is the one seam
# that also covers lib's servers, specs' hand-run ones and the `tmux` a pane's own child runs.
# tmux loads every `-f` in order and /dev/null adds nothing, so a caller's own `-f` still loads.
# The wrapper also closes descriptors 3 to 9: `flock -s suite.lock <command>` leaves the lock open on
# one of them, and a server that outlived its run held that lock and queued every locked run behind it.
module IsolatedTmux
  REAL = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "tmux") }
            .find { |path| File.executable?(path) }

  if REAL
    DIR = Dir.mktmpdir("lain-spec-tmux-")
    script = <<~SH
      #!/bin/sh
      exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
      exec #{REAL.shellescape} -f /dev/null "$@"
    SH
    File.write(File.join(DIR, "tmux"), script, perm: 0o755)
    ENV["PATH"] = [DIR, ENV.fetch("PATH")].join(File::PATH_SEPARATOR)
    SpecCleanup.remove_at_exit(DIR)
  end
end
