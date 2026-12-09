# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::PythonBuilds do
  around do |example|
    Dir.mktmpdir("python-builds") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:project) { "[project]\nname = \"p\"\nversion = \"0\"\n" }
  let(:backend) { "[build-system]\nrequires = []\nbuild-backend = \"_backend\"\nbackend-path = [\".\"]\n" }

  def pyproject(*parts) = [project, *parts].join

  def depending(*parts) = pyproject(*parts).sub('version = "0"', "version = \"0\"\ndependencies = [\"m\"]")

  def write(relative, text = "x = 1\n")
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def files(*directories, argv: %w[uv sync], env: {})
    described_class.new(stat: Lain::Shell::Executable::Stat.new)
                   .of(argv, directories.empty? ? [root] : directories.map { File.join(root, _1) }, env)
  end

  describe "#of" do
    it "is nothing for a project that runs no code of its own" do
      write("pyproject.toml",
            "#{project}[build-system]\nrequires = [\"hatchling\"]\nbuild-backend = \"hatchling.build\"\n")
      write("tool.py")

      expect(files).to eq([])
    end

    it "is nothing where no pyproject is" do
      write("tool.py")

      expect(files).to eq([])
    end

    it "is every importable file under an in-tree backend's backend-path, at any depth, packages or not" do
      write("pyproject.toml", pyproject(backend))
      importable = [write("_backend.py"), write("pkg/__init__.py"), write("pkg/sub/deep.py"), write("ns/impl.py"),
                    write("_backend.pyc"), write("ext/_fast.cpython-314-x86_64-linux-gnu.so")]
      write("notes.txt")
      write(".venv/lib/site.py")

      expect(files).to match_array(importable)
    end

    it "reads the backend-path directory it names, relative to the pyproject" do
      write("pyproject.toml", pyproject(backend).sub('["."]', '["build_tools"]'))
      backend_file = write("build_tools/_backend.py")
      write("_backend.py")

      expect(files).to eq([backend_file])
    end

    it "reads the nearest project's pyproject, as uv finds its project" do
      write("pyproject.toml", project)
      write("sub/pyproject.toml", pyproject(backend))
      inner = write("sub/_backend.py")

      expect(files("sub", ".")).to eq([inner])
    end

    it "is each workspace member's pyproject and its backend, whatever matches the member globs" do
      write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"pkgs/*\", \"extra\"]\n"))
      member = write("pkgs/m/pyproject.toml", pyproject(backend))
      member_backend = write("pkgs/m/_backend.py")
      hidden = write("pkgs/.h/pyproject.toml", project)
      extra = write("extra/pyproject.toml", project)
      legacy = write("extra/setup.py")
      write("pkgs/setup.py")
      write("other/pyproject.toml", pyproject(backend))
      write("other/_backend.py")

      expect(files).to contain_exactly(member, member_backend, hidden, extra, legacy)
    end

    it "is each path source's pyproject, setup.py and setup.cfg, and its backend" do
      write("app/pyproject.toml", pyproject("[tool.uv.sources]\na = { path = \"../a\", editable = true }\n",
                                            "b = [{ git = \"https://x\" }, { path = \"b\" }]\n",
                                            "c = { workspace = true }\n"))
      a = write("a/pyproject.toml", pyproject(backend))
      a_backend = write("a/_backend.py")
      b = %w[pyproject.toml setup.py setup.cfg].map do |name|
        write("app/b/#{name}", "[project]\nname = \"b\"\nversion = \"0\"\n")
      end

      expect(files("app")).to contain_exactly(a, a_backend, *b)
    end

    it "is the archive a path source names, which uv builds" do
      write("pyproject.toml", pyproject("[tool.uv.sources]\na = { path = \"a-1.tar.gz\" }\n"))
      archive = write("a-1.tar.gz", "bytes")

      expect(files).to eq([archive])
    end

    it "follows a path source through the sources of the project it reaches, and stops at a cycle" do
      write("pyproject.toml", pyproject("[tool.uv.sources]\na = { path = \"a\" }\n"))
      a = write("a/pyproject.toml", pyproject("[tool.uv.sources]\nb = { path = \"../b\" }\nr = { path = \"..\" }\n"))
      b = write("b/pyproject.toml", pyproject(backend))
      b_backend = write("b/_backend.py")

      expect(files).to contain_exactly(a, b, b_backend)
    end

    it "is the project behind each PEP 508 direct reference, in dependencies, extras and dependency groups" do
      write("m/pyproject.toml", pyproject(backend))
      m_backend = write("m/_backend.py")
      r = write("r/setup.py")
      s = write("s/setup.cfg")
      write("pyproject.toml", pyproject("[tool.uv]\ndev-dependencies = [\"s @ file:./s\"]\n", <<~TOML))
        [project.optional-dependencies]
        extra = ["r @ ./r ; python_version > '3'"]
        [dependency-groups]
        dev = ["requests>=2", "m @ file://#{root}/m", { include-group = "other" }]
        other = ["w @ https://example.invalid/w.whl", "g @ git+https://example.invalid/g"]
      TOML

      expect(files).to contain_exactly(File.join(root, "m/pyproject.toml"), m_backend, r, s)
    end

    it "reads file:///${PROJECT_ROOT}/ against the project" do
      write("m/setup.py")
      write("pyproject.toml",
            "[project]\nname = \"p\"\nversion = \"0\"\ndependencies = [\"m @ file:///${PROJECT_ROOT}/m\"]\n")

      expect(files).to eq([File.join(root, "m/setup.py")])
    end

    it "is each poetry path dependency, in every dependency table, and the build script it runs" do
      write("pyproject.toml", pyproject(<<~TOML))
        [tool.poetry.dependencies]
        python = "^3.8"
        a = { path = "a", develop = true }
        b = [{ version = "1" }, { path = "b" }]
        f = { file = "dist/f-1.whl" }
        [tool.poetry.group.test.dependencies]
        c = { path = "c" }
        [tool.poetry.dev-dependencies]
        d = { path = "d" }
        [tool.poetry.build]
        script = "build.py"
      TOML
      %w[a b c d].each { write("#{_1}/pyproject.toml", project) }
      wheel = write("dist/f-1.whl", "bytes")
      script = write("build.py")

      expect(files).to contain_exactly(*%w[a b c d].map { File.join(root, _1, "pyproject.toml") }, wheel, script)
    end

    it "is the build script poetry's older tool.poetry.build string names" do
      write("pyproject.toml", pyproject("[tool.poetry]\nbuild = \"build.py\"\n"))
      script = write("build.py")

      expect(files).to eq([script])
    end

    it "is the project behind a direct reference in the build requirements and the uv override tables" do
      write("pyproject.toml", pyproject(<<~TOML))
        [tool.uv]
        override-dependencies = ["a @ ./a"]
        constraint-dependencies = ["b @ ./b"]
        build-constraint-dependencies = ["c @ ./c"]
        [build-system]
        requires = ["d @ file:./d"]
      TOML
      setups = %w[a b c d].map { write("#{_1}/setup.py") }

      expect(files).to match_array(setups)
    end

    describe "which pyprojects are read, as uv finds its project and workspace" do
      def named(name) = write("#{name}/pyproject.toml", pyproject(backend).sub('"p"', "\"#{name}\""))

      def source(name) = "[tool.uv.sources]\n#{name} = { path = \"#{name}\" }\n"

      def workspace(members, extra = "") = "[tool.uv.workspace]\nmembers = #{members.inspect}\n#{extra}"

      it "skips a parent pyproject that is no workspace root, whatever it names" do
        named("b")
        write("pyproject.toml", pyproject(source("b")))
        write("app/pyproject.toml", project)

        expect(files("app", ".")).to eq([])
        write("pyproject.toml", pyproject("[tool.uv]\ndev-dependencies = [\"b @ file://#{root}/b\"]\n"))
        expect(files("app", ".")).to eq([])
      end

      it "skips a workspace root that does not list the project, or that excludes it" do
        named("b")
        write("app/pyproject.toml", project)
        write("other/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["other"]), source("b")))
        expect(files("app", ".")).to eq([])

        write("pyproject.toml", pyproject(workspace(["*"], "exclude = [\"app\"]\n"), source("b")))
        expect(files("app", ".")).to eq([])
      end

      it "reads the workspace root a member's glob covers, and the root's other members" do
        b = named("b")
        sibling = write("pkgs/n/pyproject.toml", project)
        write("pkgs/m/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["pkgs/*"]), source("b")))

        expect(files("pkgs/m", ".")).to include(b, sibling)
      end

      it "reads a workspace root above the directories it is given" do
        b = named("b")
        write("app/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["app"]), source("b")))

        expect(files("app")).to include(b)
      end

      it "reads the parent project when the nearest pyproject holds none, though uv sync does nothing there" do
        a = named("a")
        write("pyproject.toml", pyproject(source("a")))
        write("app/pyproject.toml", "[tool.black]\nline-length = 100\n")

        expect(files("app", ".")).to include(a)
      end

      it "reads a root that is itself the project and the workspace" do
        b = named("b")
        write("pyproject.toml", pyproject(workspace(["m"]), source("b")))
        write("m/pyproject.toml", project)

        expect(files).to include(b)
      end

      it "is unknown when a members or exclude glob of an ancestor workspace cannot be expanded" do
        write("app/pyproject.toml", project)
        ["members = [\"{app,x}\"]\n", "members = [\"app\"]\nexclude = [\"{app,x}\"]\n"].each do |lines|
          write("pyproject.toml", pyproject("[tool.uv.workspace]\n#{lines}"))
          expect(files("app", ".")).to be_nil, lines
        end
      end

      it "is unknown when an ancestor's workspace table is not readable" do
        write("app/pyproject.toml", project)
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = \"app\"\n"))

        expect(files("app", ".")).to be_nil
      end

      it "reads a workspace root a member's star glob reaches across directories, and not one it excludes that way" do
        b = named("b")
        write("a/x/m/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["a/*"], "exclude = [\"a/x\"]\n"), source("b")))
        expect(files("a/x/m", ".")).to include(b)

        write("pyproject.toml", pyproject(workspace(["a/x/m"], "exclude = [\"a/*\"]\n"), source("b")))
        expect(files("a/x/m", ".")).to eq([])
      end

      it "skips a workspace root over a project that sits under another project" do
        named("b")
        write("mid/pyproject.toml", project)
        write("mid/app/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["mid/app"]), source("b")))

        expect(files("mid/app", "mid", ".")).to eq([])
      end

      it "takes a member's settings from the workspace root, so a local index there is unknown" do
        write("pyproject.toml", pyproject(workspace(["m"]), "[tool.uv]\nfind-links = [\"./wheels\"]\n"))
        write("m/pyproject.toml", pyproject("[tool.uv]\npackage = false\n"))

        expect(files("m", ".")).to be_nil
      end

      it "reads the config of the directory it runs in and the project's, for every command" do
        write("pyproject.toml", pyproject("[tool.uv]\nfind-links = [\"./wheels\"]\n"))
        write("src/uv.toml", "native-tls = false\n")

        [%w[uv sync], %w[uv add m], %w[uv pip install m], %w[uv build ..]].each do |argv|
          expect(files("src", ".", argv:)).to be_nil, argv.join(" ")
        end
      end

      it "reads a local index in the config of the directory it runs in, though the project holds none" do
        write("pyproject.toml", project)
        write("src/uv.toml", "find-links = [\"./wheels\"]\n")

        [%w[uv sync], %w[uv pip install m]].each { expect(files("src", ".", argv: _1)).to be_nil, _1.join(" ") }
      end

      it "is unknown for a members glob with a double star, which uv lets match no directory" do
        write("m/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["**/m"])))

        expect(files("m", ".")).to be_nil
      end

      it "is unknown for an exclude glob whose class starts with a caret, which uv reads as a character" do
        write("a/pyproject.toml", project)
        write("pyproject.toml", pyproject(workspace(["a"], "exclude = [\"[^b]\"]\n")))

        expect(files("a", ".")).to be_nil
      end

      it "still reads a nearest config's local index in a parent that is no project" do
        write("pyproject.toml", pyproject("[tool.uv]\nfind-links = [\"./wheels\"]\n"))
        write("app/pyproject.toml", project)

        expect(files("app", ".")).to be_nil
      end
    end

    describe "the strings of a uv settings table, whatever their key" do
      def member(name) = write("#{name}/pyproject.toml", pyproject(backend).sub('"p"', "\"#{name}\""))

      it "reads a direct reference or file URL at any key and depth, in a pyproject and in a uv.toml" do
        a = member("a")
        b = member("b")
        c = write("c/setup.py")
        d = write("d/setup.py")
        write("pyproject.toml", pyproject(<<~TOML))
          [tool.uv.extra-build-dependencies]
          p = ["a @ file://#{root}/a"]
          [tool.uv.not-yet-invented]
          deep = [{ nested = "b @ ./b" }]
          plain = "file://#{root}/c"
          shouted = "FILE://#{root}/d"
        TOML
        write("a/_backend.py")
        write("b/_backend.py")

        expect(files).to include(a, b, c, d, File.join(root, "a/_backend.py"), File.join(root, "b/_backend.py"))
      end

      it "reads the override, constraint and build-constraint tables of a uv.toml and its [pip] table" do
        write("pyproject.toml", project)
        setups = %w[a b c d].map { write("#{_1}/setup.py") }
        write("uv.toml", <<~TOML)
          override-dependencies = ["a @ ./a"]
          [pip]
          constraint-dependencies = ["b @ ./b"]
          build-constraint-dependencies = ["c @ ./c"]
          [extra-build-dependencies]
          p = ["d @ file://#{root}/d"]
        TOML

        expect(files).to match_array(setups)
      end

      it "reads a path key at any depth, and the user's uv.toml" do
        a = write("a/setup.py")
        b = write("b/setup.py")
        write("pyproject.toml", pyproject("[tool.uv.future]\nx = { path = \"a\" }\n"))
        write("xdg/uv/uv.toml", "constraint-dependencies = [\"b @ file://#{root}/b\"]\n")

        expect(files(env: { "XDG_CONFIG_HOME" => File.join(root, "xdg") })).to contain_exactly(a, b)
      end

      it "is unknown for a local find-links or index at any depth, and for a path that is no string" do
        write("pyproject.toml", pyproject("[tool.uv.future]\nfind-links = [\"./w\"]\n"))
        expect(files).to be_nil
        write("pyproject.toml", pyproject("[tool.uv.future]\nx = { path = 1 }\n"))
        expect(files).to be_nil
      end

      it "leaves ordinary strings, remote URLs and credentials alone" do
        write("pyproject.toml", pyproject(<<~TOML))
          [tool.uv]
          python-preference = "managed"
          index-url = "https://user:pw@pypi.example/simple"
          required-version = ">=0.5"
          [tool.uv.sources]
          g = { git = "https://example.invalid/g.git", rev = "v1" }
        TOML

        expect(files).to eq([])
      end
    end

    describe "which config uv reads" do
      it "stops at the nearest uv.toml or [tool.uv] pyproject, so a farther one's settings are shadowed" do
        write("pyproject.toml", pyproject("[tool.uv]\nfind-links = [\"./wheels\"]\n"))
        write("app/pyproject.toml", project)
        expect(files("app", ".")).to be_nil

        write("app/pyproject.toml", pyproject("[tool.uv]\nno-binary = false\n"))
        expect(files("app", ".")).to eq([])
        write("app/pyproject.toml", project)
        write("app/uv.toml", "no-binary = false\n")
        expect(files("app", ".")).to eq([])
      end
    end

    it "counts every entry it visits, directories too, against the limit" do
      stub_const("#{described_class}::LIMIT", 3)
      write("pyproject.toml", pyproject(backend))
      %w[a b c d].each { FileUtils.mkdir_p(File.join(root, _1)) }

      expect(files).to be_nil
    end

    it "reads a backend directory of several thousand files, as a real project's source tree is" do
      write("pyproject.toml", pyproject(backend))
      6_000.times { |i| write("pkg#{i / 100}/m#{i}.py", "\n") }

      expect(files.size).to be >= 6_000
    end

    it "is unknown for a local git source, which can carry code the run wrote" do
      ["[tool.uv.sources]\na = { git = \"file:///abs/repo\" }\n", "[tool.uv.sources]\na = { git = \"../repo\" }\n",
       "[tool.uv]\ndev-dependencies = [\"a @ git+file:///abs/repo\"]\n"].each do |text|
        write("pyproject.toml", pyproject(text))
        expect(files).to be_nil, text
      end
      write("pyproject.toml", pyproject("[tool.uv.sources]\na = { git = \"https://example.invalid/a.git\" }\n"))
      expect(files).to eq([])
    end

    it "reads a requirement of a pyproject [project] that names a local git source as unknown" do
      write("pyproject.toml", "#{project}dependencies = [\"a @ git+file:///abs/repo\"]\n")

      expect(files).to be_nil
    end

    it "is unknown when an option before the subcommand may move the project, or the environment does" do
      write("pyproject.toml", project)

      [%w[uv --directory w sync], %w[uv --project w sync], %w[uv --directory=w sync], %w[poetry -C w install],
       %w[uv --bogus sync]].each do |argv|
        expect(files(argv:)).to be_nil, argv.join(" ")
      end
      %w[UV_PROJECT UV_WORKING_DIR UV_CONFIG_FILE UV_ENV_FILE UV_PYTHON POETRY_VIRTUALENVS_PATH].each do |name|
        expect(files(env: { name => "w" })).to be_nil, name
      end
    end

    it "is unknown under a setting that names a requirements file, or a local index or find-links" do
      write("pyproject.toml", project)

      %w[UV_OVERRIDE UV_CONSTRAINT UV_BUILD_CONSTRAINT].each do |name|
        expect(files(env: { name => "x.txt" })).to be_nil, name
      end
      locals = ["./wheels", "/abs/wheels", "file:///abs/wheels", "named=./wheels", "https://pypi.example/s ./wheels"]
      %w[UV_FIND_LINKS UV_INDEX UV_INDEX_URL UV_EXTRA_INDEX_URL UV_DEFAULT_INDEX].each do |name|
        locals.each { expect(files(env: { name => _1 })).to be_nil, "#{name}=#{_1}" }
        expect(files(env: { name => "https://pypi.example/simple" })).to eq([]), name
      end
    end

    it "is unknown for a local find-links or index a stage names, and reads a remote one" do
      write("pyproject.toml", project)

      [%w[uv pip install --find-links ./x m], %w[uv pip install --find-links=./x m], %w[uv pip install -f ./x m],
       %w[uv pip install -f./x m], %w[uv pip install --index-url file:///x m], %w[uv pip install -i ./x m],
       %w[uv pip install --extra-index-url ./x m], %w[uv sync --default-index ./x], %w[uv sync --index n=./x],
       %w[uv sync --index=../x]].each do |argv|
        expect(files(argv:)).to be_nil, argv.join(" ")
      end
      expect(files(argv: %w[uv pip install --index-url https://pypi.example/simple -f https://x/l m])).to eq([])
    end

    it "is unknown for a local find-links or index in the pyproject, and reads a remote one" do
      {
        "find-links" => "[tool.uv]\nfind-links = [\"./wheels\"]\n",
        "pip find-links" => "[tool.uv.pip]\nfind-links = [\"file:///abs\"]\n",
        "index-url" => "[tool.uv]\nindex-url = \"../idx\"\n",
        "extra-index-url" => "[tool.uv]\nextra-index-url = [\"./idx\"]\n",
        "index table" => "[[tool.uv.index]]\nname = \"l\"\nurl = \"file:///abs/idx\"\n"
      }.each do |name, text|
        write("pyproject.toml", pyproject(text))
        expect(files).to be_nil, name
      end
      write("pyproject.toml", pyproject("[tool.uv]\nfind-links = [\"https://x/l\"]\n[[tool.uv.index]]\n" \
                                        "url = \"https://pypi.example/simple\"\n"))
      expect(files).to eq([])
    end

    describe "the uv.toml uv reads" do
      let(:local) { "find-links = [\"./wheels\"]\n" }

      def config(relative, text) = write(relative, text)

      it "is unknown for a local find-links or index in the project's uv.toml or a parent's" do
        write("pyproject.toml", project)
        write("sub/pyproject.toml", project)
        {
          "find-links" => local, "FILE url" => "find-links = [\"FILE:///abs\"]\n",
          "index-url" => "index-url = \"../idx\"\n", "extra-index-url" => "extra-index-url = [\"./idx\"]\n",
          "index table" => "[[index]]\nname = \"l\"\nurl = \"file:///abs\"\n",
          "pip table" => "[pip]\nfind-links = [\"./wheels\"]\n"
        }.each do |name, text|
          config("uv.toml", text)
          expect(files("sub", ".")).to be_nil, "parent #{name}"
          File.delete(File.join(root, "uv.toml"))
          config("sub/uv.toml", text)
          expect(files("sub", ".")).to be_nil, "project #{name}"
          File.delete(File.join(root, "sub/uv.toml"))
        end
      end

      it "reads a remote one, and a uv.toml with neither" do
        write("pyproject.toml", project)
        config("uv.toml", "find-links = [\"https://x/l\"]\n[[index]]\nurl = \"https://pypi.example/simple\"\n")
        expect(files).to eq([])
        config("uv.toml", "no-index = true\n")
        expect(files).to eq([])
      end

      it "is unknown for a uv.toml that cannot be parsed" do
        write("pyproject.toml", project)
        config("uv.toml", "[[[\n")

        expect(files).to be_nil
      end

      it "reads the file --config-file names, attached or not" do
        write("pyproject.toml", project)
        config("c.toml", local)

        [%w[uv sync --config-file c.toml], %w[uv sync --config-file=c.toml]].each do |argv|
          expect(files(argv:)).to be_nil, argv.join(" ")
        end
        config("c.toml", "no-index = true\n")
        expect(files(argv: %w[uv sync --config-file c.toml])).to eq([File.join(root, "c.toml")])
      end

      it "reads the user's and the system's uv.toml from the environment the call carries" do
        write("pyproject.toml", project)
        config("xdg/uv/uv.toml", local)
        config("home/.config/uv/uv.toml", local)
        config("etc/uv/uv.toml", local)

        [{ "XDG_CONFIG_HOME" => File.join(root, "xdg") }, { "HOME" => File.join(root, "home") },
         { "XDG_CONFIG_DIRS" => "/nowhere:#{File.join(root, "etc")}" }].each do |env|
          expect(files(env:)).to be_nil, env.inspect
          expect(files(env: { **env, "UV_NO_CONFIG" => "1" })).to eq([]), env.inspect
          expect(files(argv: %w[uv --no-config sync], env:)).to eq([]), env.inspect
        end
        expect(files(env: { "XDG_CONFIG_HOME" => File.join(root, "xdg"), "HOME" => File.join(root, "home") })).to be_nil
      end

      it "reads /etc/uv/uv.toml, the system's own" do
        write("pyproject.toml", project)
        stub_const("#{described_class}::SYSTEM_CONFIG", config("etc/uv.toml", local))

        expect(files).to be_nil
        expect(files(argv: %w[uv --no-config sync])).to eq([])
      end

      it "still reads the project's own under --no-config, and none for poetry" do
        write("pyproject.toml", project)
        config("uv.toml", local)

        expect(files(argv: %w[uv --no-config sync])).to be_nil
        expect(files(argv: %w[poetry install])).to eq([])
      end
    end

    it "names the pyvenv.cfg of each directory it skips, which a run can plant to hide a package" do
      write("pyproject.toml", pyproject(backend))
      cfg = write("helper/pyvenv.cfg", "home = /usr/bin\n")
      write("helper/__init__.py")

      expect(files).to eq([cfg])
    end

    it "follows a symlink to a directory, once per real path, and is unknown for one that leads nowhere" do
      write("pyproject.toml", pyproject(backend))
      kept = write("_backend.py")
      target = write("elsewhere/helper/__init__.py")
      File.symlink(File.join(root, "elsewhere/helper"), File.join(root, "helper"))
      File.symlink(File.join(root, "elsewhere/helper"), File.join(root, "again"))
      File.symlink(root, File.join(root, "loop"))

      expect(files).to contain_exactly(kept, target)
      File.symlink(File.join(root, "nowhere"), File.join(root, "dangling"))
      expect(files).to be_nil
    end

    it "is unknown for a path with a null byte" do
      write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"a\\u0000b\"]\n"))

      expect(files).to be_nil
    end

    it "skips a virtualenv and a dot directory under the backend-path, and keeps a __pycache__" do
      write("pyproject.toml", pyproject(backend))
      kept = [write("_backend.py"), write("__pycache__/_backend.cpython-314.pyc")]
      cfg = write("env/pyvenv.cfg", "home = /usr/bin\n")
      write("env/lib/site.py")
      write(".cache/hidden.py")

      expect(files).to contain_exactly(*kept, cfg)
    end

    it "is unknown for a backend-path that holds more importable files than it will count" do
      stub_const("#{described_class}::LIMIT", 2)
      write("pyproject.toml", pyproject(backend))
      %w[a b c].each { write("#{_1}.py") }

      expect(files).to be_nil
    end

    it "is unknown when a stage names a requirements file or a script, which may name any path" do
      write("pyproject.toml", project)

      [%w[uv pip install -r req.txt], %w[uv pip install -rreq.txt], %w[uv pip install --requirement=req.txt],
       %w[uv pip install -c c.txt x], %w[uv pip install --constraint c.txt x], %w[uv add -r req.txt],
       %w[uv pip sync req.txt], %w[uv pip compile req.in], %w[uv sync --script s.py], %w[uvx -r req.txt tool]]
        .each do |argv|
        expect(files(argv:)).to be_nil, argv.join(" ")
      end
    end

    it "leaves the flags of the program uv run starts alone" do
      write("pyproject.toml", project)

      expect(files(argv: %w[uv run pytest -c pytest.ini -r a])).to eq([])
    end

    it "reads uvx as uv tool run, so a --from path is a project it builds" do
      member = write("m/setup.py")

      expect(files(argv: %w[uvx --from ./m m])).to eq([member])
      expect(files(argv: %w[uv tool run --from=./m m])).to eq([member])
    end

    it "reads the poetry subcommands that can build, which are not inert" do
      write("pyproject.toml", pyproject(backend))
      backend_file = write("_backend.py")

      [%w[poetry publish --build], %w[poetry self add ./m], %w[poetry debug resolve]].each do |argv|
        expect(files(argv:)).to include(backend_file), argv.join(" ")
      end
      expect(files(argv: %w[poetry show])).to eq([])
    end

    it "is unknown for what it cannot read to the end" do
      {
        "a pyproject that is not TOML" => "[[[\n",
        "a backend-path that is no list of strings" => backend.sub('["."]', "[1]"),
        "a backend-path naming no directory" => backend.sub('["."]', '["gone"]'),
        "a member glob it cannot expand" => "[tool.uv.workspace]\nmembers = [\"pkgs/{a,b}\"]\n",
        "members that are no list of strings" => "[tool.uv.workspace]\nmembers = \"pkgs\"\n",
        "sources that are no table" => "[tool.uv]\nsources = \"a\"\n",
        "a path source with no string path" => "[tool.uv.sources]\na = { path = 1 }\n",
        "a source that is no table" => "[tool.uv.sources]\na = \"a\"\n",
        "a dependency that is no string" => "[dependency-groups]\ndev = [1]\n",
        "a poetry dependency that is no table or string" => "[tool.poetry.dependencies]\na = 1\n",
        "a poetry path that is no string" => "[tool.poetry.dependencies]\na = { path = 1 }\n"
      }.each do |name, text|
        FileUtils.rm_rf(Dir.children(root).map { File.join(root, _1) })
        write("pyproject.toml", project + text)
        write("_backend.py")

        expect(files).to be_nil, name
      end
    end

    it "is unknown when a project it reaches is unreadable" do
      write("pyproject.toml", pyproject("[tool.uv.sources]\na = { path = \"a\" }\n"))
      write("a/pyproject.toml", "[[[\n")

      expect(files).to be_nil
    end
  end

  describe "a PyPI backend's hook files it cannot read" do
    let(:hatch) { "[build-system]\nrequires = [\"hatchling\"]\nbuild-backend = \"hatchling.build\"\n" }
    let(:pdm) { "[build-system]\nrequires = [\"pdm-backend\"]\nbuild-backend = \"pdm.backend\"\n" }

    it "is unknown for a hook table, path or config it cannot read" do
      {
        "a build-backend that is no string" => "[build-system]\nrequires = []\nbuild-backend = 1\n",
        "a hatchling custom hook that is no table" => "#{hatch}[tool.hatch.build.hooks]\ncustom = 1\n",
        "a hatchling hook path that is no string" => "#{hatch}[tool.hatch.build.hooks.custom]\npath = 1\n",
        "hatchling hooks that are no table" => "#{hatch}[tool.hatch.metadata]\nhooks = 1\n",
        "a hatchling custom builder that is no table" => "#{hatch}[tool.hatch.build.targets]\ncustom = 1\n",
        "a hatchling version source that is no string" => "#{hatch}[tool.hatch.version]\nsource = 1\n",
        "a pdm custom-hook that is no string" => "#{pdm}[tool.pdm.build]\ncustom-hook = 1\n",
        "a pdm setup-script that is no string" => "#{pdm}[tool.pdm.build]\nsetup-script = 1\n"
      }.each do |name, text|
        FileUtils.rm_rf(Dir.children(root).map { File.join(root, _1) })
        write("pyproject.toml", project + text)

        expect(files).to be_nil, name
      end
    end

    it "is unknown when hatch.toml or .hatch.toml is not TOML" do
      %w[hatch.toml .hatch.toml].each do |name|
        FileUtils.rm_rf(Dir.children(root).map { File.join(root, _1) })
        write("pyproject.toml", pyproject(hatch))
        write(name, "[[[\n")

        expect(files).to be_nil, name
      end
    end

    it "is unknown for a backend lain does not know, so a build through it is held" do
      %w[maturin mesonpy scikit_build_core.build some.other_backend hatchling.build:].each do |name|
        write("pyproject.toml", pyproject("[build-system]\nrequires = []\nbuild-backend = \"#{name}\"\n"))

        expect(files).to be_nil, name
      end
    end

    it "is not unknown for an unknown backend that lives in the tree, whose files are counted" do
      write("pyproject.toml", pyproject(backend))
      written = write("_backend.py")

      expect(files).to eq([written])
    end

    it "is nothing for poetry-core, whose build script is read with the poetry tables" do
      write("pyproject.toml", pyproject("[build-system]\nrequires = []\nbuild-backend = \"poetry.core.masonry.api\"\n"))

      expect(files).to eq([])
    end
  end

  # The build code a stage runs, with the real uv: it ran before the stage's files were read, and the files the
  # reader gives are the ones that held it.
  describe "against the real uv", :seam do
    def uv
      ENV.fetch("PATH", "").split(":").map { File.join(_1, "uv") }.find { File.executable?(_1) }
    end

    def uv_env
      home = File.join(root, "home")
      FileUtils.mkdir_p(home)
      { "HOME" => home, "PATH" => ENV.fetch("PATH"), "UV_CACHE_DIR" => File.join(home, "cache"),
        "UV_OFFLINE" => "1", "UV_NO_CONFIG" => "1", "UV_PYTHON_DOWNLOADS" => "never",
        "UV_PYTHON" => "/usr/bin/python3" }
    end

    def synced?(directory)
      Open3.capture2e(uv_env, uv, "sync", chdir: directory, unsetenv_others: true).last.success?
    end

    def planting(mark)
      <<~PY
        def _plant():
            open(#{File.join(root, mark).inspect}, "w").write("ran")
        def get_requires_for_build_editable(config_settings=None):
            _plant(); return []
        def get_requires_for_build_sdist(config_settings=None):
            _plant(); return []
        def get_requires_for_build_wheel(config_settings=None):
            _plant(); return []
        def build_editable(*a, **k):
            _plant(); raise RuntimeError("planted")
        def build_wheel(*a, **k):
            _plant(); raise RuntimeError("planted")
      PY
    end

    before { skip "uv is not installed" unless uv && File.executable?("/usr/bin/python3") }

    it "gives the backend an in-tree project runs under uv sync" do
      write("app/pyproject.toml", pyproject(backend))
      written = write("app/_backend.py", planting("MARK"))

      synced?(File.join(root, "app"))

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(files("app")).to include(written)
    end

    it "gives the pyproject and backend of a workspace member uv sync builds" do
      write("ws/pyproject.toml", depending("[tool.uv.sources]\nm = { workspace = true }\n",
                                           "[tool.uv.workspace]\nmembers = [\"pkgs/*\"]\n"))
      member = write("ws/pkgs/m/pyproject.toml", pyproject(backend).sub('"p"', '"m"'))
      written = write("ws/pkgs/m/_backend.py", planting("MARK"))

      synced?(File.join(root, "ws"))

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(files("ws")).to include(member, written)
    end

    describe "a project's or workspace root's references, read wherever the nearest config is" do
      def member_a = write("a/pyproject.toml", pyproject(backend).sub('"p"', '"a"'))

      def run_in(directory, *args) = Open3.capture2e(uv_env, uv, *args, chdir: directory, unsetenv_others: true)

      def workspace_root(extra)
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"m\"]\n", extra))
        write("m/pyproject.toml",
              depending("[tool.uv]\ndev-dependencies = []\n").sub('["m"]', '["a"]').sub('"p"', '"m"'))
      end

      it "reads the root's path source when a uv.toml in the cwd is the nearest config" do
        write("pyproject.toml", depending("[tool.uv.sources]\na = { path = \"a\" }\n").sub('["m"]', '["a"]'))
        write("sub/uv.toml", "no-binary = false\n")
        member = member_a
        written = write("a/_backend.py", planting("MARK"))

        run_in(File.join(root, "sub"), "sync")

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("sub", ".")).to include(member, written)
      end

      it "reads a workspace root's path source from a member with its own [tool.uv], under sync and lock" do
        workspace_root("[tool.uv.sources]\na = { path = \"a\" }\n")
        member = member_a
        written = write("a/_backend.py", planting("MARK"))

        run_in(File.join(root, "m"), "sync")

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        %w[sync lock].each { expect(files("m", ".", argv: ["uv", _1])).to include(member, written), _1 }
      end

      it "reads the root's override-dependencies reference from such a member" do
        workspace_root("[tool.uv]\noverride-dependencies = [\"a @ file://#{root}/a\"]\n")
        member = member_a
        written = write("a/_backend.py", planting("MARK"))

        run_in(File.join(root, "m"), "sync")

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("m", ".")).to include(member, written)
      end
    end

    describe "the pyprojects uv does not read" do
      def b_project = write("b/pyproject.toml", pyproject(backend).sub('"p"', '"b"'))

      def app_project = write("app/pyproject.toml", pyproject)

      def named_ws_source
        write("b/_backend.py", planting("MARK"))
        write("b/pyproject.toml", pyproject(backend).sub('"p"', '"b"'))
      end

      it "builds nothing a parent that is no workspace root names, and none is read" do
        written = write("b/_backend.py", planting("MARK"))
        b_project
        write("pyproject.toml", depending("[tool.uv.sources]\nb = { path = \"b\" }\n").sub('["m"]', '["b"]'))
        app_project

        expect(synced?(File.join(root, "app"))).to be(true)
        expect(File.exist?(File.join(root, "MARK"))).to be(false)
        expect(files("app", ".")).not_to include(written)
      end

      it "builds nothing a workspace root that does not list the project names, and none is read" do
        written = write("b/_backend.py", planting("MARK"))
        b_project
        write("other/pyproject.toml", pyproject)
        write("pyproject.toml", depending("[tool.uv.workspace]\nmembers = [\"other\"]\n",
                                          "[tool.uv.sources]\nb = { path = \"b\" }\n").sub('["m"]', '["b"]'))
        app_project

        expect(synced?(File.join(root, "app"))).to be(true)
        expect(File.exist?(File.join(root, "MARK"))).to be(false)
        expect(files("app", ".")).not_to include(written)
      end

      it "builds what a workspace root reaches through a star glob that crosses directories, and it is read" do
        written = write("b/_backend.py", planting("MARK"))
        member = write("b/pyproject.toml", pyproject(backend).sub('"p"', '"b"'))
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"a/*\"]\nexclude = [\"a/x\"]\n",
                                          "[tool.uv.sources]\nb = { path = \"b\" }\n"))
        write("a/x/m/pyproject.toml", depending.sub('["m"]', '["b"]').sub('"p"', '"m"'))

        synced?(File.join(root, "a/x/m"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("a/x/m", ".")).to include(member, written)
      end

      it "builds what a workspace root reaches through a double star that matches no directory, and is unknown" do
        named_ws_source
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"**/m\"]\n",
                                          "[tool.uv.sources]\nb = { path = \"b\" }\n"))
        write("m/pyproject.toml", depending.sub('["m"]', '["b"]').sub('"p"', '"m"'))

        synced?(File.join(root, "m"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("m", ".")).to be_nil
      end

      it "builds what a workspace root names when its exclude glob has a caret class, and is unknown" do
        named_ws_source
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"a\"]\nexclude = [\"[^b]\"]\n",
                                          "[tool.uv.sources]\nb = { path = \"b\" }\n"))
        write("a/pyproject.toml", depending.sub('["m"]', '["b"]').sub('"p"', '"a"'))

        synced?(File.join(root, "a"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("a", ".")).to be_nil
      end

      it "builds what a workspace root named with glob characters lists, and it is read" do
        written = write("b/_backend.py", planting("MARK"))
        member = write("b/pyproject.toml", pyproject(backend).sub('"p"', '"b"'))
        write("ws[1]/pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"m\"]\n",
                                                "[tool.uv.sources]\nb = { path = \"../b\" }\n"))
        write("ws[1]/m/pyproject.toml", depending.sub('["m"]', '["b"]').sub('"p"', '"m"'))

        synced?(File.join(root, "ws[1]/m"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("ws[1]/m", "ws[1]")).to include(member, written)
      end

      it "builds what a workspace root above the directories it is given names, and it is read" do
        written = write("inner/a/_backend.py", planting("MARK"))
        member = write("inner/a/pyproject.toml", pyproject(backend).sub('"p"', '"a"'))
        write("pyproject.toml", pyproject("[tool.uv.workspace]\nmembers = [\"inner\"]\n",
                                          "[tool.uv.sources]\na = { path = \"inner/a\" }\n"))
        write("inner/pyproject.toml", depending.sub('["m"]', '["a"]').sub('"p"', '"inner"'))

        synced?(File.join(root, "inner"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("inner")).to include(member, written)
      end
    end

    it "gives the project a path source brings in, which uv sync builds" do
      write("app/pyproject.toml", depending("[tool.uv.sources]\nm = { path = \"../m\", editable = true }\n"))
      member = write("m/pyproject.toml", pyproject(backend).sub('"p"', '"m"'))
      written = write("m/_backend.py", planting("MARK"))

      synced?(File.join(root, "app"))

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(files("app")).to include(member, written)
    end

    it "gives the project a PEP 508 file reference brings in, which uv sync builds" do
      write("app/pyproject.toml", depending("").sub('["m"]', "[\"m @ file://#{root}/m\"]"))
      member = write("m/pyproject.toml", pyproject(backend).sub('"p"', '"m"'))
      written = write("m/_backend.py", planting("MARK"))

      synced?(File.join(root, "app"))

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(files("app")).to include(member, written)
    end

    it "gives the project uv pip install -e is handed, from the words that name it" do
      write("app/pyproject.toml", project)
      write("m/pyproject.toml", pyproject(backend).sub('"p"', '"m"'))
      written = write("m/_backend.py", planting("MARK"))
      env = uv_env
      Open3.capture2e(env, uv, "venv", chdir: File.join(root, "app"), unsetenv_others: true)

      Open3.capture2e(env, uv, "pip", "install", "--python", ".venv/bin/python", "-e", "../m",
                      chdir: File.join(root, "app"), unsetenv_others: true)

      argv = %w[uv pip install --python .venv/bin/python -e ../m]
      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(described_class.new(stat: Lain::Shell::Executable::Stat.new).of(argv, [File.join(root, "app")]))
        .to include(written)
    end

    it "gives the backend of the project uv build is run in" do
      write("m/pyproject.toml", pyproject(backend))
      written = write("m/_backend.py", planting("MARK"))

      Open3.capture2e(uv_env, uv, "build", chdir: File.join(root, "m"), unsetenv_others: true)

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(described_class.new(stat: Lain::Shell::Executable::Stat.new).of(%w[uv build], [File.join(root, "m")]))
        .to include(written)
    end

    it "gives the module of a backend that sits in a namespace package, which uv sync imports" do
      write("app/pyproject.toml", pyproject(backend).sub('"_backend"', '"nsb.impl"'))
      written = write("app/nsb/impl.py", planting("MARK"))

      synced?(File.join(root, "app"))

      expect(File.exist?(File.join(root, "MARK"))).to be(true)
      expect(files("app")).to include(written)
    end

    # No PyPI backend is installable offline, so a pure in-tree package under the real backend's name stands in
    # for it: it is what uv imports, and it runs the hook file as the real one would.
    describe "a hook file the backend runs" do
      def hook_runner(module_path, hook)
        write("app/backend/#{module_path}.py", <<~PY)
          import runpy, os
          def _run():
              runpy.run_path(os.path.join(os.getcwd(), #{hook.inspect}))
          def get_requires_for_build_editable(config_settings=None):
              _run(); return []
          def get_requires_for_build_wheel(config_settings=None):
              _run(); return []
          def build_editable(*a, **k):
              _run(); raise RuntimeError("planted")
          def build_wheel(*a, **k):
              _run(); raise RuntimeError("planted")
        PY
      end

      def hook(name) = write("app/#{name}", "open(#{File.join(root, "MARK").inspect}, 'w').write('ran')\n")

      def stand_in(backend_name)
        "[build-system]\nrequires = []\nbuild-backend = \"#{backend_name}\"\n" \
          "backend-path = [\"backend\"]\n"
      end

      it "gives the setup.py a setuptools build runs under uv sync" do
        write("app/pyproject.toml", pyproject(stand_in("setuptools.build_meta")))
        hook_runner("setuptools/build_meta", "setup.py")
        written = hook("setup.py")

        synced?(File.join(root, "app"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("app")).to include(written)
      end

      it "gives the hatch_build.py a hatchling custom hook runs under uv sync" do
        write("app/pyproject.toml", pyproject(stand_in("hatchling.build"), "[tool.hatch.build.hooks.custom]\n"))
        hook_runner("hatchling/build", "hatch_build.py")
        written = hook("hatch_build.py")

        synced?(File.join(root, "app"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("app")).to include(written)
      end

      it "gives the pdm_build.py pdm-backend runs under uv sync" do
        write("app/pyproject.toml", pyproject(stand_in("pdm.backend")))
        hook_runner("pdm/backend", "pdm_build.py")
        written = hook("pdm_build.py")

        synced?(File.join(root, "app"))

        expect(File.exist?(File.join(root, "MARK"))).to be(true)
        expect(files("app")).to include(written)
      end
    end

    it "builds nothing of the project's own and reads nothing more where none of it was written" do
      write("app/pyproject.toml", project)

      expect(synced?(File.join(root, "app"))).to be(true)
      expect(files("app")).to eq([])
    end
  end
end
