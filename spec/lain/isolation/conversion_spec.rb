# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Isolation::Conversion do
  around do |example|
    Dir.mktmpdir("lain-conversion-spec") { |dir| (@top = File.realpath(dir)) and example.run }
  end

  let(:asked) { [] }

  def shell(exitstatus, stdout) = Lain::Isolation::Checkout::Done.new(exitstatus:, stdout:, stderr: "")

  def entry(name, blob)
    Lain::Isolation::Changes::Entry.new(name:, mode: "100644", blob: Lain::Isolation::Changes.id(blob.b, 40))
  end

  def settled?(blob, written, settings: [], exitstatus: 0, answer: nil)
    File.binwrite(File.join(@top, "f"), written)
    held = entry("f", blob)
    conversion = described_class.new(settings, format: "sha1", top: @top) do |words, **options|
      asked << [words, options]
      shell(exitstatus, "#{answer || held.blob}\n")
    end
    conversion.settles?([held])
  end

  # A git that agrees to anything, so only the bound on what a conversion may hide answers.
  describe "with git's word for it" do
    {
      "line endings" => ["a\n", "a\r\n"],
      "some line endings" => ["a\nb\n", "a\r\nb\n"],
      "ident text" => ["$Id$\n", "$Id: x $\n"],
      "little-endian UTF-16" => ["a\n", "a\n".encode("UTF-16LE")],
      "big-endian UTF-16" => ["a\n", "a\n".encode("UTF-16BE")],
      "all of them" => ["$Id$\na\n", "$Id: x $\r\na\r\n".encode("UTF-16LE")]
    }.each do |what, (blob, written)|
      it("takes #{what}") { expect(settled?(blob, written)).to be(true) }
    end

    {
      "a lone carriage return" => ["a\n", "a\r\r\n"],
      "a carriage return inside a line" => ["ab\n", "a\rb\n"],
      "a carriage return that ends a line" => ["a\nb\n", "a\rb\n"],
      "a space at a line's end" => ["a\n", "a \n"],
      "a word" => %W[a\n b\n],
      "ident text over 2 lines" => ["$Id$\n", "$Id: x\ny $\n"],
      "a byte order mark" => ["a\n", "﻿a\n".encode("UTF-16LE")],
      "a UTF-8 byte order mark" => ["a\n", "﻿a\n"],
      "an unpaired surrogate" => ["a", "\x00\xD8a\x00".b],
      "UTF-7" => ["a\n", "+AGE-\n"],
      "UTF-32" => ["a\n", "a\n".encode("UTF-32LE")]
    }.each do |what, (blob, written)|
      it("does not take #{what}, and does not ask") { expect([settled?(blob, written), asked]).to eq([false, []]) }
    end
  end

  it "does not take a bounded difference git does not convert" do
    expect(settled?("a\n", "a\r\n", answer: "0" * 40)).to be(false)
  end

  it "does not take the answer of a git that failed" do
    expect(settled?("a\n", "a\r\n", exitstatus: 128)).to be(false)
  end

  it "does not take a path that became a link" do
    File.write(File.join(@top, "real"), "a\r\n")
    File.symlink("real", File.join(@top, "link"))
    conversion = described_class.new([], format: "sha1", top: @top) { shell(0, "#{entry("link", "a\n").blob}\n") }

    expect(conversion.settles?([entry("link", "a\n")])).to be(false)
  end

  it "asks in a git dir of lain's own, with no config, attributes or index but the tree's" do
    settled?("a\n", "a\r\n", settings: [["core.autocrlf", nil], %w[core.eol crlf], %w[core.safecrlf true]])
    words, options = asked.first
    env = options.fetch(:env)

    expect([words, options.fetch(:input), options.fetch(:pins)])
      .to eq([["-C", @top, "hash-object", "--stdin-paths"], "\"f\"\n",
              %w[core.attributesFile=/dev/null core.safecrlf=false core.autocrlf=true core.eol=crlf]])
    expect(env).to include("GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
                           "GIT_ATTR_NOSYSTEM" => "1", "GIT_WORK_TREE" => @top,
                           "GIT_COMMON_DIR" => env.fetch("GIT_DIR"),
                           "GIT_INDEX_FILE" => File.join(env.fetch("GIT_DIR"), "index"))
    expect(env.fetch("GIT_DIR")).not_to start_with(@top)
  end

  it "makes each driver empty and required, whichever key names it" do
    settled?("a\n", "a\r\n", settings: [["filter.a.clean", "x"], ["filter.b.process", "x"], ["filter.c.smudge", "x"]])
    env = asked.first.last.fetch(:env)
    pairs = env.fetch("GIT_CONFIG_COUNT").to_i.times
               .to_h { [env["GIT_CONFIG_KEY_#{_1}"], env["GIT_CONFIG_VALUE_#{_1}"]] }

    expect(pairs).to eq(%w[a b c].to_h { ["filter.#{_1}.clean", ""] }
                                 .merge(%w[a b c].to_h { ["filter.#{_1}.smudge", ""] },
                                        %w[a b c].to_h { ["filter.#{_1}.process", ""] },
                                        %w[a b c].to_h { ["filter.#{_1}.required", "true"] }))
  end

  describe "#driven" do
    def driven(names, exitstatus: 0, driver: "lf")
      described_class.new([["filter.lf.clean", "x"]], format: "sha1", top: @top) do |words, **|
        asked << words
        shell(exitstatus, names.map { "#{_1}\0filter\0#{driver}\0" }.join)
      end.driven(names)
    end

    it("names a path whose driver is configured") { expect(driven(["a"])).to eq(["a"]) }
    it("does not name one whose driver is not") { expect(driven(["a"], driver: "other")).to eq([]) }
    it("names none when git failed") { expect(driven(["a"], exitstatus: 1)).to eq([]) }
    it("does not ask about no paths") { expect([driven([]), asked]).to eq([[], []]) }
  end
end
