# frozen_string_literal: true

require "tmpdir"
require_relative "spec_cleanup"

# Every suite process gets its own XDG config and state homes, so no example reads the developer's ~/.config/lain
# (its config.rb runs in every project, so a suite that read it would pass or fail on what that file says) or writes
# into the real ~/.local/state (shadow stores, gc stamps, worktree roots and journals all resolve under it). A spec
# that needs a specific home still sets its own.
module IsolatedXdgHomes
  {
    "XDG_CONFIG_HOME" => "lain-config-home-",
    "XDG_STATE_HOME" => "lain-state-home-"
  }.each do |name, prefix|
    ENV[name] = Dir.mktmpdir(prefix).tap { SpecCleanup.remove_at_exit(_1) }
  end
end
