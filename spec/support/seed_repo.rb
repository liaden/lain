# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "concurrent/map"
require_relative "spec_cleanup"

# A throwaway git repo to start an example from, built ONCE and copied after
# that.
#
# The specs that drive real git each rebuilt their seed per example: `git init`,
# two `config`s, an `add` and a `commit` -- five subprocesses producing a
# byte-identical directory every time. `worktree_handback_spec` alone paid that
# 72 times, and a git spawn on this machine costs ~5ms whatever it does, so the
# rebuild was pure overhead against work the example had not started yet.
# Measured: **27.1ms to build, 3.5ms to copy**.
#
# Copying is also more faithful than it sounds. A fresh `git init` repo has no
# absolute paths anywhere in `.git` -- config, HEAD and the loose refs are all
# relative -- so a copy IS the repo, not a reconstruction of one. Worktrees
# added during an example DO record absolute paths, which is exactly why the
# template is only ever the seed and never a repo an example has touched.
#
# Keyed by its seed files, because the callers want different ones and a shared
# template that quietly served the wrong contents would be a very confusing
# failure.
module SeedRepo
  # The same scrub the subjects use, so building the template is hermetic under
  # an ambient GIT_*-polluted env (a pre-commit hook) exactly as they are.
  SCRUB = Lain::GitEnv::SCRUB

  SEED = { "README" => "seed\n" }.freeze

  # The CONFIG half of that hermeticity, which the scrub cannot reach: these
  # arrive from ~/.gitconfig, not from the environment. A developer with
  # `commit.gpgsign = true` and no secret key gets `error: gpg failed to sign
  # the data` -- exit 128 -- from any spec that commits, on a tree with nothing
  # wrong with it. `core.hooksPath` is the same shape: it would run their hooks
  # inside a fixture.
  #
  # `maintenance.auto`/`gc.auto` are the same shape with a CONCURRENCY twist, and
  # they are why `worktree_handback_spec` was flaky for weeks. Every `git commit`
  # and `git merge` runs `git maintenance run --auto --detach`, which DAEMONIZES:
  # the synchronous call returns while a background process is still writing
  # under `.git/objects/` (`maintenance.lock` is the one seen by name). The
  # example then ends and `Dir.mktmpdir` tears the repo down on top of it --
  # `Errno::ENOENT` when a file vanishes between readdir and unlink,
  # `Errno::ENOTEMPTY` when one appears after the directory was drained.
  # Measured with a standalone reproducer, 400 merge-and-commit cycles each way:
  # 13 teardown failures unpinned on a quiet box, 101 on a loaded one, 0 pinned
  # in both sweeps -- the RATE is load-dependent, the mechanism is not. Pinning
  # spawns no background process at all, so there is nothing to race -- and
  # nothing to wait for either. (`MERGE_RR` and `rr-cache/` are NOT written by
  # that process: `git commit` creates them synchronously, measured. Only the
  # `objects/` writes are the race.)
  #
  # `rerere.enabled` arrives the same way and changes what git does to the INDEX:
  # with `rerere.autoupdate` a replayed resolution is staged, so a merge git has
  # already finished reports no unmerged paths. A spec about merge conflicts must
  # not inherit that from whoever is running it -- the one example that wants
  # rerere turns it on itself.
  #
  # Written into the template's repo-LOCAL config rather than passed as `-c` per
  # invocation, because a copy of the template is a copy of its `.git/config`:
  # one edit here hardens the build AND every example that goes on to commit in
  # a copied repo. Per-invocation pins would protect only the build.
  PINS = { "commit.gpgsign" => "false", "core.hooksPath" => "/dev/null",
           "maintenance.auto" => "false", "gc.auto" => "0",
           "rerere.enabled" => "false" }.freeze

  class GitFailed < StandardError; end

  # Two key shapes share it: the seed files hash for {.at}, and `[:layout, dir]`,
  # `[:derived, key]` or `[:into, files]` for the copy-returning builders.
  TEMPLATES = Concurrent::Map.new
  private_constant :TEMPLATES

  class << self
    # @param files [Hash{String=>String}] seed path => contents
    # @return [String] a directory to copy, never to mutate
    def at(files)
      TEMPLATES.compute_if_absent(files) { build(files) }
    end

    # The seed plus a fixture directory committed on top, on `main`.
    #
    # @param layout [String] a directory whose contents are copied over the seed
    # @param into [String] a directory the caller owns and removes
    # @return [String] `into`
    def with_layout(layout, into:)
      seed = at(SEED)
      copy_into(TEMPLATES.compute_if_absent([:layout, layout]) { build_layout(seed, layout) }, into)
      Lain::Project::Trust.for(project_dir: Lain::ProjectDir.new(root: into)).grant!
      into
    end

    # The seed plus whatever the block does to it, built once per key. The block
    # must not call SeedRepo's template methods: it runs inside the map's lock.
    #
    # @param key [String] a second block under the same key never runs
    # @yieldparam dir [String] a copy of the seed to commit on top of
    # @param into [String] a directory the caller owns and removes
    # @return [String] `into`
    def derived(key, into:, &block)
      seed = at(SEED)
      copy_into(TEMPLATES.compute_if_absent([:derived, key]) { build_derived(seed, &block) }, into)
    end

    # A copy of the single "seed" commit over SEED.merge(files), with its branch renamed to `main`.
    #
    # @param dir [String] a directory the caller owns and removes
    # @param files [Hash{String=>String}] path => contents merged over {SEED} in that commit
    # @return [String] `dir`
    def into(dir, files)
      seed = at(SEED.merge(files))
      copy_into(TEMPLATES.compute_if_absent([:into, files]) { build_on_main(seed) }, dir)
    end

    # @param dir [String] the repository to run in
    # @param args [Array<String>] git's argv after `-C dir`
    # @param input [String, nil] fed on stdin
    # @param env [Hash{String=>String,nil}] merged under {SCRUB}, except the 6 names in
    #   {Lain::GitEnv::IDENTITY_NAMES}, which a caller sets on purpose
    # @return [Lain::Shell::Out] already run
    # @raise [GitFailed] on any exit other than 0
    def git(dir, *args, input: nil, env: {})
      environment = env.merge(SCRUB, env.slice(*Lain::GitEnv::IDENTITY_NAMES))
      shell = Lain::Shell::Out.new("git", "-C", dir, *args, environment:, input:).run_command
      return shell if shell.exitstatus&.zero?

      raise GitFailed, "expected exit 0, got #{shell.exitstatus.inspect}: git -C #{dir} #{args.join(" ")}\n" \
                       "STDOUT: #{shell.stdout}\nSTDERR: #{shell.stderr}"
    end

    private

    def copy_into(template, dir)
      FileUtils.mkdir_p(dir)
      FileUtils.cp_r("#{template}/.", dir)
      dir
    end

    def new_template(seed)
      dir = Dir.mktmpdir("lain-seed-template")
      SpecCleanup.remove_at_exit(dir)
      copy_into(seed, dir)
    end

    def build_layout(seed, layout)
      dir = new_template(seed)
      FileUtils.cp_r(File.join(layout, "."), dir)
      git(dir, "add", "-A")
      git(dir, "commit", "-q", "-m", "layout")
      git(dir, "branch", "-M", "main")
      dir
    end

    def build_on_main(seed)
      dir = new_template(seed)
      git(dir, "branch", "-M", "main")
      dir
    end

    def build_derived(seed)
      dir = new_template(seed)
      yield dir
      dir
    end

    def build(files)
      dir = Dir.mktmpdir("lain-seed-template")
      SpecCleanup.remove_at_exit(dir)
      git(dir, "init", "-q")
      git(dir, "config", "user.email", "test@example.com")
      git(dir, "config", "user.name", "Test")
      # Before the first commit, so the build is covered by the same config the
      # copies inherit rather than by a separate mechanism.
      PINS.each { |key, value| git(dir, "config", key, value) }
      files.each { |path, body| File.write(File.join(dir, path), body) }
      git(dir, "add", "-A")
      git(dir, "commit", "-q", "-m", "seed")
      dir
    end
  end
end

# `git` in a seeded directory, as a spec's own helper: stripped stdout, and the pinned config of {SeedRepo.git}.
module SeedGit
  # @return [String] stripped stdout
  def seed_git(dir, *, input: nil) = SeedRepo.git(dir, *, input:).stdout.strip
end

RSpec.configure { |config| config.include SeedGit }
