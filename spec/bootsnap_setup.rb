# frozen_string_literal: true

# Bootsnap for every boot the suite pays: the suite itself (required at the
# top of spec_helper, before "lain") and each fresh-ruby subprocess (the
# prelude invariant spec `-r`s this file ahead of "lain"). Iseq caching is
# semantics-neutral -- the compiled code behaves identically, cold or warm --
# so the byte-identity invariant is untouched; only the require time drops.
# The cache lives under gitignored tmp/cache unless LAIN_BOOTSNAP_CACHE names
# another, and rebuilds lazily, so a cold cache is slower, never wrong. Only
# sources under the repo and the gem dirs are cached: bootsnap never evicts, so
# a per-run copy of the tree would otherwise add entries nothing reads again.
module LainBootsnap
  REPO = File.expand_path("..", __dir__)
  LOCKFILE = File.join(REPO, "Gemfile.lock")
  ROOTS = [REPO, RbConfig::CONFIG["rubylibprefix"], *Gem.path].map { "#{_1}/" }.freeze
  SCRATCH = "#{REPO}/tmp/".freeze

  module InTreeIseqCache
    def fetch(path, ...) = cached?(path.to_s) ? super : nil

    def cached?(path) = !path.start_with?(SCRATCH) && ROOTS.any? { path.start_with?(_1) }
  end

  module_function

  # Without this a ruby outside Bundler activates the newest installed bootsnap and msgpack, and
  # a later `bundler/setup` then refuses the clash. Read by hand rather than by Bundler, because
  # exe/lain replays its cached load path only while ::Bundler is undefined, and setting
  # BUNDLE_GEMFILE would leak lain's bundle into every project a child runs in.
  def activate_locked(name, graph = lock_graph)
    version, deps = graph.fetch(name)
    deps.each { activate_locked(_1, graph) }
    return if Gem.loaded_specs.key?(name)

    gem name, "= #{version}"
  end

  def lock_graph
    File.foreach(LOCKFILE).slice_before(/\A {4}\S/).to_h do |spec, *deps|
      [spec[/\A {4}(\S+) /, 1], [spec[/\(([^)-]+)/, 1], deps.filter_map { _1[/\A {6}(\S+)/, 1] }]]
    end
  end
end

LainBootsnap.activate_locked("bootsnap")
require "bootsnap"

Bootsnap.setup(cache_dir: ENV.fetch("LAIN_BOOTSNAP_CACHE", File.join(LainBootsnap::REPO, "tmp/cache")))
Bootsnap::CompileCache::ISeq.singleton_class.prepend(LainBootsnap::InTreeIseqCache)
