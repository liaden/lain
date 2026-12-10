# frozen_string_literal: true

# A fixture that builds a sandbox unit needs a runtime dir short enough for the unit's sockets, which a
# spec TMPDIR under the home is not; only those fixtures take one, so the rest keep the environment's own.
module ShortRuntimeDir
  def with_short_runtime_dir(&)
    socket_tmpdir("lain-run") { |dir| with_env("XDG_RUNTIME_DIR" => dir, &) }
  end

  # For a Paths built over an explicit env, which never reads the process's.
  def short_runtime_env = { "XDG_RUNTIME_DIR" => ENV.fetch("XDG_RUNTIME_DIR") }
end

RSpec.configure { |config| config.include ShortRuntimeDir }
