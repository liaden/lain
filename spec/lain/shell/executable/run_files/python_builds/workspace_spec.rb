# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::PythonBuilds::Workspace do
  around do |example|
    Dir.mktmpdir("workspace") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  def write(relative, text)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def project(extra = "") = "[project]\nname = \"p\"\nversion = \"0\"\n#{extra}"

  def workspace(members, exclude = nil)
    "[tool.uv.workspace]\nmembers = #{members.inspect}\n#{"exclude = #{exclude.inspect}\n" if exclude}"
  end

  def of(relative = ".") = described_class.new(stat: Lain::Shell::Executable::Stat.new).of(File.join(root, relative))

  let(:unreadable) { Lain::Shell::Executable::RunFiles::PythonBuilds.const_get(:Unreadable) }

  def at(*relatives) = relatives.map { File.expand_path(_1, root) }

  describe "#of" do
    it "is the directory itself where no pyproject is above it" do
      expect(of("app")).to eq(at("app"))
    end

    it "is the nearest pyproject holding a [project]" do
      write("pyproject.toml", project)
      write("app/pyproject.toml", project)

      expect(of("app/src")).to eq(at("app"))
    end

    it "takes a pyproject holding only [tool.poetry] for a project" do
      write("pyproject.toml", project)
      write("app/pyproject.toml", "[tool.poetry]\nname = \"app\"\n")

      expect(of("app")).to eq(at("app"))
    end

    it "takes a pyproject holding only [tool.uv.workspace] for a project, and its own root" do
      write("pyproject.toml", project)
      write("app/pyproject.toml", workspace(["m"]))

      expect(of("app")).to eq(at("app"))
    end

    it "skips a pyproject holding neither" do
      write("pyproject.toml", project)
      write("app/pyproject.toml", "[tool.black]\nline-length = 100\n")

      expect(of("app")).to eq(at("."))
    end

    it "passes a directory named pyproject.toml, as uv does" do
      write("app/pyproject.toml", project)
      FileUtils.mkdir_p(File.join(root, "pyproject.toml"))

      expect(of("app")).to eq(at("app"))
    end

    it "adds the workspace root over a project its members list" do
      write("pyproject.toml", project(workspace(["m"])))
      write("m/pyproject.toml", project)

      expect(of("m")).to eq(at("m", "."))
    end

    it "is the project alone when no workspace root lists it, or one excludes it" do
      write("m/pyproject.toml", project)
      write("pyproject.toml", project(workspace(["other"])))
      expect(of("m")).to eq(at("m"))

      write("pyproject.toml", project(workspace(["*"], ["m"])))
      expect(of("m")).to eq(at("m"))
    end

    it "lets a star run across directories, as uv matches members and exclude" do
      write("a/x/m/pyproject.toml", project)
      write("pyproject.toml", project(workspace(["a/*"], ["a/x"])))
      expect(of("a/x/m")).to eq(at("a/x/m", "."))

      write("pyproject.toml", project(workspace(["a/x/m"], ["a/*"])))
      expect(of("a/x/m")).to eq(at("a/x/m"))
    end

    it "matches a member through the real path of a link, and is excluded only when both spellings are" do
      write("real/m/pyproject.toml", project)
      File.symlink(File.join(root, "real/m"), File.join(root, "link"))
      write("pyproject.toml", project(workspace(["real/m"])))
      expect(of("link")).to eq(at("link", "."))

      write("pyproject.toml", project(workspace(["real/m", "link"], ["real/m"])))
      expect(of("link")).to eq(at("link", "."))
    end

    it "matches a workspace root whose own path holds glob characters" do
      ["ws[1]", "ws\\x", "ws*", "ws?", "ws{a,b}"].each do |name|
        write("#{name}/pyproject.toml", project(workspace(["m"])))
        write("#{name}/m/pyproject.toml", project)

        expect(of("#{name}/m")).to eq(at("#{name}/m", name)), name
      end
    end

    it "stops at the first workspace root, even when it does not list the project" do
      write("mid/app/pyproject.toml", project)
      write("mid/pyproject.toml", project(workspace(["other"])))
      write("pyproject.toml", project(workspace(["mid/app"])))

      expect(of("mid/app")).to eq(at("mid/app"))
    end

    it "stops at a project that is no workspace root, between the project and a workspace root" do
      write("mid/app/pyproject.toml", project)
      write("mid/pyproject.toml", project)
      write("pyproject.toml", project(workspace(["mid/app"])))

      expect(of("mid/app")).to eq(at("mid/app"))
    end

    it "walks past a parent that holds no [project], to a workspace root" do
      write("mid/app/pyproject.toml", project)
      write("mid/pyproject.toml", "[tool.black]\nline-length = 100\n")
      write("pyproject.toml", project(workspace(["mid/app"])))

      expect(of("mid/app")).to eq(at("mid/app", "."))
    end

    it "is unknown for a members or exclude glob uv reads differently, or a list that is no list of strings" do
      write("app/pyproject.toml", project)
      ["[\"{app,x}\"]", "[\"a\\\\b\"]", "\"app\"", "[1]", "[\"**/app\"]", "[\"pk/**/m\"]",
       "[\"[^b]\"]", "[\"[]a]\"]", "[\"[a-]\"]"].each do |list|
        write("pyproject.toml", "[tool.uv.workspace]\nmembers = #{list}\n")
        expect { of("app") }.to raise_error(unreadable), list
        write("pyproject.toml", "[tool.uv.workspace]\nmembers = [\"app\"]\nexclude = #{list}\n")
        expect { of("app") }.to raise_error(unreadable), list
      end
    end

    it "reads a plain character class, a negation and a range, which uv and Ruby match alike" do
      write("a/pyproject.toml", project)
      ["[ab]", "[!b]", "[a-c]", "?"].each do |glob|
        write("pyproject.toml", project(workspace([glob])))
        expect(of("a")).to eq(at("a", ".")), glob
      end
    end

    it "is unknown for a workspace table that is no table, and a pyproject that is not TOML" do
      write("app/pyproject.toml", project)
      write("pyproject.toml", "tool.uv.workspace = 1\n")
      expect { of("app") }.to raise_error(unreadable)

      write("pyproject.toml", "[[[\n")
      expect { of("app") }.to raise_error(Lain::Ext::Toml::Invalid)
    end
  end
end
