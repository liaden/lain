# frozen_string_literal: true

require "json"

RSpec.describe Lain::Sandbox::Packages::Lockfile do
  let(:gemfile) do
    <<~LOCK
      GIT
        remote: https://github.com/example/forked.git
        revision: abc
        specs:
          forked (1.0.0)

      GEM
        remote: https://rubygems.org/
        specs:
          rack (3.0.8)
          nokogiri (1.16.2-x86_64-linux)
            racc (~> 1.4)
          racc (1.7.3)

      PLATFORMS
        ruby

      DEPENDENCIES
        rack
    LOCK
  end

  let(:cargo) do
    <<~LOCK
      [[package]]
      name = "serde"
      version = "1.0.200"
      source = "registry+https://github.com/rust-lang/crates.io-index"
      checksum = "abc"

      [[package]]
      name = "serde"
      version = "0.9.0"
      source = "sparse+https://index.crates.io/"

      [[package]]
      name = "app"
      version = "0.1.0"

      [[package]]
      name = "forked"
      version = "2.0.0"
      source = "git+https://github.com/example/forked#abc"
    LOCK
  end
  let(:npm) do
    JSON.generate("lockfileVersion" => 3, "packages" => {
                    "" => { "name" => "app", "version" => "1.0.0" },
                    "node_modules/left-pad" => tarball("left-pad", "1.3.0"),
                    "node_modules/@babel/core" => tarball("@babel/core", "7.1.0"),
                    "node_modules/a/node_modules/left-pad" => tarball("left-pad", "1.1.0"),
                    "node_modules/local" => { "resolved" => "../local", "link" => true },
                    "node_modules/gitdep" => { "version" => "1.0.0", "resolved" => "git+https://github.com/x/y.git#abc" }
                  })
  end

  def tarball(name, version, host: "registry.npmjs.org", base: name.split("/").last)
    { "version" => version, "resolved" => "https://#{host}/#{name}/-/#{base}-#{version}.tgz" }
  end

  def pin(version, flaw = nil) = have_attributes(version:, flaw:)

  describe ".gem_remotes" do
    it "answers the remote of each GEM section as written, and none of a GIT or PATH section" do
      text = "GIT\n  remote: https://github.com/a/b.git\n\nGEM\n  remote: https://rubygems.org/\n  " \
             "remote: https://user@gems.example/\n\nPATH\n  remote: .\n"

      expect(described_class.gem_remotes(text)).to eq(%w[https://rubygems.org/ https://user@gems.example/])
    end

    it "answers nothing for a text with no GEM section" do
      expect(described_class.gem_remotes("")).to eq([])
    end
  end

  it "reads the registry gems of a Gemfile.lock, a platform suffix dropped" do
    expect(described_class.parse("Gemfile.lock", gemfile))
      .to include("rack" => [pin("3.0.8")], "nokogiri" => [pin("1.16.2")], "racc" => [pin("1.7.3")])
  end

  it "reads a gem of a git section or a custom remote as private, and never drops it" do
    expect(described_class.parse("Gemfile.lock", gemfile)).to include("forked" => [pin("1.0.0", :private)])
    custom = "GEM\n  remote: https://gems.evil.com/\n  specs:\n    a (1.0)\n"
    expect(described_class.parse("Gemfile.lock", custom)).to match("a" => [pin("1.0", :private)])
  end

  it "takes the rubygems remote with or without its trailing slash, and nothing look-alike" do
    {
      "https://rubygems.org" => nil, "https://rubygems.org/" => nil, "http://rubygems.org/" => :private,
      "https://rubygems.org.evil.com/" => :private, "https://rubygems.org@evil.com/" => :private
    }.each do |remote, flaw|
      text = "GEM\n  remote: #{remote}\n  specs:\n    a (1.0)\n"

      expect(described_class.parse("Gemfile.lock", text)).to match("a" => [pin("1.0", flaw)])
    end
  end

  it "calls a gem private when any remote of its section is not rubygems" do
    text = "GEM\n  remote: https://rubygems.org/\n  remote: https://gems.evil.com/\n  specs:\n    a (1.0)\n"

    expect(described_class.parse("Gemfile.lock", text)).to match("a" => [pin("1.0", :private)])
  end

  it "reads the crates of a Cargo.lock: every version, a git crate private, a sourceless one local" do
    expect(described_class.parse("Cargo.lock", cargo))
      .to match("serde" => [pin("1.0.200"), pin("0.9.0")], "app" => [pin("0.1.0", :local)],
                "forked" => [pin("2.0.0", :private)])
  end

  it "reads a package-lock.json by the name its resolved URL installs, scoped names whole" do
    expect(described_class.parse("package-lock.json", npm))
      .to include("left-pad" => [pin("1.3.0"), pin("1.1.0")], "@babel/core" => [pin("7.1.0")])
  end

  it "reads a git or non-npmjs resolved as private, and never drops it" do
    parsed = described_class.parse("package-lock.json", npm)

    expect(parsed).to include("gitdep" => [pin("1.0.0", :private)])
    elsewhere = tarball("h", "1.0.0", host: "registry.npmjs.org.evil.com")
    other = JSON.generate("packages" => { "node_modules/h" => elsewhere })
    expect(described_class.parse("package-lock.json", other)).to match("h" => [pin("1.0.0", :private)])
  end

  it "judges the name the resolved URL installs, and calls a path or name field that disagrees a mismatch" do
    lock = JSON.generate("packages" => { "node_modules/left-pad" => tarball("evil", "1.0.0"),
                                         "node_modules/x" => tarball("x", "1.0.0").merge("name" => "other") })

    expect(described_class.parse("package-lock.json", lock))
      .to match("evil" => [pin("1.0.0", :mismatch)], "x" => [pin("1.0.0", :mismatch)])
  end

  it "reads nothing from an empty Cargo.lock, nor from a missing one" do
    expect([described_class.parse("Cargo.lock", ""), described_class.parse("Gemfile.lock", nil)]).to eq([{}, {}])
  end

  it "knows the ecosystem of each lockfile it reads" do
    expect(described_class::ECOSYSTEMS).to eq("Gemfile.lock" => :bundler, "Cargo.lock" => :cargo,
                                              "package-lock.json" => :npm)
  end

  describe "a source is the whole place the bytes come from" do
    def gem_git(revision, extra = "")
      "GIT\n  remote: https://github.com/acme/widget.git\n  revision: #{revision}\n#{extra}  " \
        "specs:\n    widget (1.0.0)\n"
    end

    def source_of(file, text, name) = described_class.parse(file, text).fetch(name).sole.source

    it "tells two revisions, refs, branches and tags of a git gem apart" do
      sources = [gem_git("aaaa"), gem_git("bbbb"), gem_git("aaaa", "  ref: x\n"), gem_git("aaaa", "  branch: dev\n"),
                 gem_git("aaaa", "  tag: v1\n")].map { source_of("Gemfile.lock", _1, "widget") }

      expect(sources.uniq.size).to eq(5)
    end

    it "reads the rubygems remote with and without its trailing slash as the one place" do
      with = source_of("Gemfile.lock", "GEM\n  remote: https://rubygems.org/\n  specs:\n    rake (1.0)\n", "rake")
      without = source_of("Gemfile.lock", "GEM\n  remote: https://rubygems.org\n  specs:\n    rake (1.0)\n", "rake")

      expect(with).to eq(without)
    end

    it "tells a tarball path on one host apart from another, and a repo or commit of a git+ssh URL" do
      npm = lambda do |url|
        JSON.generate("packages" => { "node_modules/left" => { "version" => "1.0.0", "resolved" => url } })
      end
      urls = %w[https://evil.example/a.tgz https://evil.example/b.tgz https://evil.example/a.tgz?x=1
                git+ssh://git@github.com/good/left.git#aaa git+ssh://git@github.com/evil/left.git#aaa
                git+ssh://git@github.com/good/left.git#bbb]

      expect(urls.map { source_of("package-lock.json", npm.call(_1), "left") }.uniq.size).to eq(urls.size)
    end

    it "keeps no userinfo in any source, whatever the lockfile or ecosystem" do
      entry = { "version" => "1.0.0", "resolved" => "https://user:s3cret@npm.example/left.tgz" }
      npm = JSON.generate("packages" => { "node_modules/left" => entry })
      gem = "GEM\n  remote: https://user:s3cret@gems.corp.example/\n  specs:\n    x (1.0)\n"
      crate = %([[package]]\nname = "c"\nversion = "1.0.0"\nsource = "registry+https://user:s3cret@idx.corp.example/"\n)

      sources = [source_of("package-lock.json", npm, "left"), source_of("Gemfile.lock", gem, "x"),
                 source_of("Cargo.lock", crate, "c")]
      expect(sources.join).not_to include("s3cret")
    end

    it "keeps a new npm dependency with no resolved, flagged private" do
      lock = JSON.generate("packages" => { "" => {}, "node_modules/newdep" => { "version" => "1.0.0" } })

      expect(described_class.parse("package-lock.json", lock)).to match("newdep" => [pin("1.0.0", :private)])
    end
  end

  describe "what it cannot read" do
    it "raises Unreadable for JSON that does not parse, a v1 npm lockfile, and TOML that does not parse" do
      v1 = JSON.generate("lockfileVersion" => 1, "dependencies" => { "evil" => { "version" => "6.6.6" } })

      expect { described_class.parse("package-lock.json", "{ no") }.to raise_error(described_class::Unreadable)
      expect { described_class.parse("package-lock.json", v1) }.to raise_error(described_class::Unreadable)
      expect { described_class.parse("Cargo.lock", "[[package]\nname =") }.to raise_error(described_class::Unreadable)
    end

    it "reads Cargo.lock as TOML: no spaces, single quotes and a trailing comment name the same packages" do
      text = %([[package]]\nname="a" # note\nversion='1.0.0'\nsource="sparse+https://index.crates.io/"\n)

      expect(described_class.parse("Cargo.lock", text)).to match("a" => [pin("1.0.0")])
    end

    it "treats a GEM section with no remote as private" do
      text = "GEM\n  specs:\n    rake (13.0.0)\n"

      expect(described_class.parse("Gemfile.lock", text)).to match("rake" => [pin("13.0.0", :private)])
    end

    it "puts a git gem's glob into its source" do
      glob = lambda do |value|
        text = "GIT\n  remote: https://x.example/w.git\n  revision: abc\n  glob: #{value}\n  specs:\n    w (1.0.0)\n"
        described_class.parse("Gemfile.lock", text).fetch("w").sole.source
      end

      expect(glob.call("*.gemspec")).not_to eq(glob.call("evil/*.gemspec"))
    end

    it "puts an npm tarball's integrity into the source when it is not the registry's" do
      npm = lambda do |url, integrity|
        entry = { "version" => "1.0.0", "resolved" => url, "integrity" => integrity }
        described_class.parse("package-lock.json", JSON.generate("packages" => { "node_modules/x" => entry }))
                       .fetch("x").sole.source
      end

      expect(npm.call("https://npm.corp.example/x.tgz",
                      "sha512-a")).not_to eq(npm.call("https://npm.corp.example/x.tgz", "sha512-b"))
    end
  end

  describe ".ecosystem_of" do
    it "names the ecosystem a path's file belongs to, at the root or below it" do
      expect(%w[Gemfile.lock web/package-lock.json a/b/Cargo.lock].map { described_class.ecosystem_of(_1) })
        .to eq(%i[bundler npm cargo])
    end

    it "names none for a file that is no lockfile" do
      expect(described_class.ecosystem_of("web/yarn.lock")).to be_nil
    end
  end

  it "reads a lockfile below the root as it reads the root's, by the name it ends in" do
    expect(described_class.parse("sub/Gemfile.lock", gemfile).keys).to include("rack", "racc")
  end
end
