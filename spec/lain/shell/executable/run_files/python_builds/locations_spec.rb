# frozen_string_literal: true

RSpec.describe Lain::Shell::Executable::RunFiles::PythonBuilds::Locations do
  describe ".local?" do
    it "is true for a path, a file URL in any case, a named location, and any one of several" do
      ["./wheels", "../idx", "/abs/wheels", "wheels", "file:///abs", "FILE://abs", "File:x", "n=./wheels",
       "https://pypi.example/simple ./wheels", "https://a/simple,file:///b"].each do |value|
        expect(described_class.local?(value)).to be(true), value
      end
    end

    it "is false for remote locations only" do
      ["https://pypi.example/simple", "http://x/l", "name=https://x/simple", "https://a/s https://b/s",
       ""].each do |value|
        expect(described_class.local?(value)).to be(false), value
      end
    end
  end

  describe ".reference" do
    it "is the absolute path a direct reference or file URL names, against the directory" do
      {
        "m @ file:///abs/m" => "/abs/m", "m @ file://localhost/abs/m" => "/abs/m", "m @ file:./m" => "/dir/m",
        "m @ ./m" => "/dir/m", "m[x] @ ../m ; python_version > '3'" => "/m", "m @ FILE:///abs/m" => "/abs/m",
        "m @ file:///${PROJECT_ROOT}/m" => "/dir/m", "m @ ${PROJECT_ROOT}/m" => "/dir/m"
      }.each { |requirement, path| expect(described_class.reference("/dir", requirement)).to eq(path), requirement }
    end

    it "is nil for a requirement that names no local path" do
      ["requests>=2", "m @ https://example.invalid/m.whl", "m @ git+https://example.invalid/m"].each do |requirement|
        expect(described_class.reference("/dir", requirement)).to be_nil, requirement
      end
    end

    it "reads a local git source as unreadable, and a non-string requirement too" do
      ["m @ git+file:///abs/repo", "m @ GIT+FILE:///abs/repo"].each do |requirement|
        expect { described_class.reference("/dir", requirement) }.to raise_error(StandardError), requirement
      end
      expect { described_class.reference("/dir", 1) }.to raise_error(StandardError)
    end
  end

  describe ".settings" do
    def paths(node, **) = described_class.settings(node, "/dir", **)

    it "is every local project or archive a string names, at any key and depth" do
      node = { "a" => ["m @ ./m", { "deep" => { "x" => "file:///abs/n" } }],
               "sources" => { "p" => { "path" => "../p" } }, "list" => [{ "path" => "q" }] }

      expect(paths(node)).to contain_exactly("/dir/m", "/abs/n", "/p", "/dir/q")
    end

    it "leaves ordinary strings, remote URLs, credentials and other values alone" do
      node = { "python-preference" => "managed", "index-url" => "https://user:pw@pypi.example/simple", "n" => 1,
               "flag" => true, "required-version" => ">=0.5", "none" => [] }

      expect(paths(node)).to eq([])
    end

    it "is unreadable for a local index or find-links, and for a path that is no string" do
      [{ "find-links" => ["./w"] }, { "index-url" => "../idx" }, { "extra-index-url" => ["file:///x"] },
       { "default-index" => "./i" }, { "index" => [{ "url" => "file:///x" }] }, { "pip" => { "find-links" => "./w" } },
       { "path" => 1 }, { "deep" => { "path" => [1] } }, { "sources" => { "a" => { "git" => "file:///abs/repo" } } },
       { "git" => "../repo" }].each do |node|
        expect { paths(node) }.to raise_error(StandardError), node.inspect
      end
    end

    it "leaves the index keys alone when told they are shadowed, but still reads a path and a git source" do
      expect(paths({ "find-links" => ["./w"], "a" => "m @ ./m" }, indexes: false)).to eq(["/dir/m"])
      expect { paths({ "git" => "file:///abs/repo" }, indexes: false) }.to raise_error(StandardError)
    end
  end
end
