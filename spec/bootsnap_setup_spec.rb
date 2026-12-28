# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe "spec/bootsnap_setup.rb" do
  let(:repo) { File.expand_path("..", __dir__) }
  let(:cache) { Dir.mktmpdir("lain-bootsnap-spec-cache-") }
  let(:baseline_cache) { Dir.mktmpdir("lain-bootsnap-spec-baseline-") }
  let(:scratch) { Dir.mktmpdir("lain-bootsnap-spec-src-") }

  after do
    FileUtils.remove_entry(cache, true)
    FileUtils.remove_entry(baseline_cache, true)
    FileUtils.remove_entry(scratch, true)
  end

  def boot_requiring(path, cache_dir: cache, env: {})
    out, status = Open3.capture2e(
      { "LAIN_BOOTSNAP_CACHE" => cache_dir }.merge(env), RbConfig.ruby, "-r", File.join(repo, "spec/bootsnap_setup.rb"),
      "-e", "require ARGV.first if ARGV.first; puts :ran", *path
    )
    raise "child failed: #{out}" unless status.success?

    out
  end

  def count_in(dir) = Dir.glob(File.join(dir, "bootsnap/compile-cache-iseq/**/*")).count { File.file?(_1) }

  # Booting bootsnap itself caches gem sources, so a count means something only against a boot that requires nothing.
  def cached_beyond_boot
    boot_requiring(nil, cache_dir: baseline_cache)
    count_in(cache) - count_in(baseline_cache)
  end

  def write_source(dir)
    File.join(dir, "probe_source.rb").tap { File.write(_1, "puts :probe_loaded\n") }
  end

  it "compiles a source outside the repo without a cache entry" do
    out = boot_requiring(write_source(scratch))

    expect([out.include?("probe_loaded"), cached_beyond_boot]).to eq([true, 0])
  end

  it "still caches a source under the repo" do
    boot_requiring(File.join(repo, "lib/lain/chores.rb"))

    expect(cached_beyond_boot).to eq(1)
  end

  it "still caches a stdlib source the boot itself does not load" do
    boot_requiring("shellwords")

    expect(cached_beyond_boot).to be >= 1
  end

  it "caches a source under a gem path that is not under the ruby prefix" do
    gem_home = File.join(scratch, "gems")
    FileUtils.mkdir_p(File.join(gem_home, "gems/probe-1/lib"))
    source = write_source(File.join(gem_home, "gems/probe-1/lib"))
    boot_requiring(source, env: { "GEM_PATH" => [gem_home, *Gem.path].join(File::PATH_SEPARATOR) })

    expect(cached_beyond_boot).to eq(1)
  end

  it "compiles a source in a sibling directory sharing the repo's name prefix without a cache entry" do
    sibling = "#{repo}-sibling"
    FileUtils.mkdir_p(sibling)
    boot_requiring(write_source(sibling))

    expect(cached_beyond_boot).to eq(0)
  ensure
    FileUtils.remove_entry(sibling, true)
  end

  describe "beside gems newer than the lockfile" do
    let(:locked) do
      Bundler::LockfileParser.new(File.read(File.join(repo, "Gemfile.lock"))).specs
                             .to_h { [_1.name, _1.version.to_s] }.slice("bootsnap", "msgpack")
    end

    # msgpack's stub stays inside bootsnap's requirement and is the real gem under a newer number,
    # because bootsnap writes its load-path store with it at exit.
    def newer_gems
      File.join(scratch, "newer").tap do |home|
        stub_gem(home, "bootsnap", "99.0.0") do |dir|
          FileUtils.mkdir_p("#{dir}/lib") && File.write("#{dir}/lib/bootsnap.rb", "")
        end
        stub_gem(home, "msgpack", "1.99.0") do |dir|
          FileUtils.ln_s(Gem.loaded_specs.fetch("msgpack").full_gem_path, dir)
        end
      end
    end

    def stub_gem(home, name, version)
      FileUtils.mkdir_p([File.join(home, "gems"), File.join(home, "specifications")])
      yield File.join(home, "gems/#{name}-#{version}")
      File.write(File.join(home, "specifications/#{name}-#{version}.gemspec"), <<~RUBY)
        Gem::Specification.new { |s| s.name = #{name.dump}; s.version = #{version.dump}; s.summary = "stub" }
      RUBY
    end

    def bare_ruby(script)
      bare = %w[RUBYOPT RUBYLIB BUNDLE_GEMFILE BUNDLER_SETUP BUNDLER_VERSION BUNDLE_BIN_PATH].to_h { [_1, nil] }
      env = bare.merge("LAIN_BOOTSNAP_CACHE" => cache, "GEM_PATH" => [newer_gems, *Gem.path].join(File::PATH_SEPARATOR))
      Open3.capture2e(env, RbConfig.ruby, "-e", script, chdir: scratch)
    end

    it "activates the locked bootsnap and msgpack, from a cwd with no Gemfile, exporting nothing" do
      out, status = bare_ruby(<<~RUBY)
        require #{File.join(repo, "spec/bootsnap_setup.rb").dump}
        p [Gem.loaded_specs.slice("bootsnap", "msgpack").transform_values { _1.version.to_s },
           ENV.key?("BUNDLE_GEMFILE"), defined?(::Bundler)]
      RUBY

      expect([status.success?, out.strip]).to eq([true, [locked, false, nil].inspect])
    end

    it "keeps a msgpack the process activated before it" do
      out, status = bare_ruby(<<~RUBY)
        gem "msgpack"
        require #{File.join(repo, "spec/bootsnap_setup.rb").dump}
        p Gem.loaded_specs.slice("bootsnap", "msgpack").transform_values { _1.version.to_s }
      RUBY

      kept = { "bootsnap" => locked["bootsnap"], "msgpack" => "1.99.0" }
      expect([status.success?, out.strip]).to eq([true, kept.inspect])
    end
  end

  it "compiles a source under the repo's tmp without a cache entry" do
    Dir.mktmpdir("lain-bootsnap-spec-", File.join(repo, "tmp")) do |dir|
      boot_requiring(write_source(dir))
    end

    expect(cached_beyond_boot).to eq(0)
  end
end
