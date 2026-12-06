# frozen_string_literal: true

RSpec.describe Lain::Sandbox::Includes do
  around do |example|
    Dir.mktmpdir("includes") do |dir|
      @root = File.realpath(dir)
      with_env("HOME" => @root) { example.run }
    end
  end

  def inc(name, body = "") = File.join(@root, name).tap { File.write(_1, body) }

  def naming(*targets) = targets.map { "[include]\n\tpath = #{_1}\n" }.join

  def reach(*seeds) = described_class.new(root: @root).reach(seeds)

  it "follows a chain of files through the paths they name" do
    first = inc("a.inc", naming(File.join(@root, "b.inc")))
    second = inc("b.inc")

    expect(reach(first)).to eq([first, second])
  end

  it "ends a cycle where it closes" do
    first = inc("a.inc", naming(File.join(@root, "b.inc")))
    second = inc("b.inc", naming(first))

    expect(reach(first)).to contain_exactly(first, second)
  end

  it "stops a chain at the depth git itself follows" do
    names = Array.new(14) { |n| File.join(@root, "c#{n}.inc") }
    names.each_cons(2) { |from, to| File.write(from, naming(to)) }
    File.write(names.last, "")

    expect(reach(names.first).size).to eq(described_class::DEPTH + 1)
  end

  it "leaves out a path outside the root, and the root itself" do
    outside = File.join(Dir.tmpdir, "outside-#{Process.pid}.inc")

    expect(reach(outside, @root)).to eq([])
  end

  it "leaves out a directory, which is no config git can read" do
    dir = File.join(@root, "adir")
    FileUtils.mkdir_p(dir)

    expect(reach(dir)).to eq([])
  end

  it "keeps a seed that does not exist yet" do
    absent = File.join(@root, "later.inc")

    expect(reach(absent)).to eq([absent])
  end
end
