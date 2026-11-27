# frozen_string_literal: true

require "fileutils"
require "shellwords"
require "tmpdir"
require_relative "spec_cleanup"

# `commit`, `merge`, `fetch` and `receive-pack` each fork a detached `git maintenance run --auto`
# that outlives the example and writes under a repo its tmpdir teardown is deleting.
# NOSYSTEM: a distro /etc/gitconfig would otherwise still reach fixtures.
module IsolatedGitConfig
  CONTENT = "[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n"
  DIR = Dir.mktmpdir("lain-git-config-")
  FILE = File.join(DIR, "gitconfig")
  File.write(FILE, CONTENT)
  ENV["GIT_CONFIG_GLOBAL"] = FILE
  ENV["GIT_CONFIG_NOSYSTEM"] = "1"
  SpecCleanup.remove_at_exit(DIR)

  # @param path_for_marker [String] a file every global hook creates, so its absence proves none ran
  # @yield with the hostile file in `GIT_CONFIG_GLOBAL`
  def self.hostile(path_for_marker:)
    prior = ENV.fetch("GIT_CONFIG_GLOBAL", nil)
    dir = Dir.mktmpdir("lain-hostile-git-config-")
    hooks = File.join(dir, "hooks")
    FileUtils.mkdir_p(hooks)
    hook_script(File.join(hooks, "pre-commit"), "touch #{Shellwords.escape(path_for_marker)}")
    hook_script(File.join(dir, "gpg"), "exit 1")
    File.write(File.join(dir, "gitconfig"), hostile_content(hooks, File.join(dir, "gpg")))
    ENV["GIT_CONFIG_GLOBAL"] = File.join(dir, "gitconfig")
    yield
  ensure
    ENV["GIT_CONFIG_GLOBAL"] = prior
    FileUtils.remove_entry(dir, true) if dir
  end

  def self.hook_script(path, body)
    File.write(path, "#!/bin/sh\n#{body}\n")
    FileUtils.chmod(0o755, path)
  end

  def self.hostile_content(hooks, gpg)
    "#{CONTENT}[core]\n\thooksPath = #{hooks}\n[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = #{gpg}\n" \
      "[user]\n\tname = Hostile Global\n\temail = hostile@example.test\n[merge]\n\tff = false\n" \
      "[rebase]\n\tautoStash = true\n"
  end
  private_class_method :hook_script, :hostile_content
end
