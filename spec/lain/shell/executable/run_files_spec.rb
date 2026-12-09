# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles do
  around do |example|
    Dir.mktmpdir("run-files-root") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:fresh_paths) { [] }
  let(:fresh) do
    Struct.new(:paths) do
      def fresh?(path) = paths.include?(path)

      def written_under(deep, shallow = [], _skips = nil)
        paths.select { |path| [*deep, *shallow].any? { path == _1 || path.start_with?("#{_1}/") } }
      end
    end.new(fresh_paths)
  end
  let(:resolver) { Lain::Shell::Executable::Resolver.new(root:, fresh:, host_env: {}) }

  def body_for(relative)
    case File.basename(relative)
    when /\A\.rspec/ then "--color\n"
    when /\.(?:toml|ini|cfg)\z/ then "[pytest]\n"
    else "x\n"
    end
  end

  # The minimum git accepts as a git dir, so a fixture's `.git` is one the walk stops at as git's does.
  def lay_out_git_dir(dir)
    FileUtils.mkdir_p([File.join(dir, "objects"), File.join(dir, "refs")])
    File.write(File.join(dir, "HEAD"), "ref: refs/heads/main\n")
  end

  def touch(relative, mode: 0o644)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    if path.include?("/.git/") && !path.match?(%r{/\.git/(modules|worktrees)/})
      lay_out_git_dir(path[%r{\A.*?/\.git(?=/)}])
    end
    File.write(path, body_for(relative))
    File.chmod(mode, path)
    path
  end

  def stage(*argvs, path: "/usr/bin:/bin")
    worker_env = Lain::WorkerEnv.new(cwd: root, env: { "PATH" => path })
    resolver.for(worker_env).call(Lain::Shell::Term.of(*argvs)).last
  end

  def run_paths(*argv) = stage(argv).run_files.map(&:path)

  describe "an interpreter's script operand" do
    it "is a run file, classed by where it sits" do
      script = touch("scripts/x.rb")

      expect(stage(%w[ruby scripts/x.rb]).run_files)
        .to contain_exactly(have_attributes(path: script, klass: :project, fresh: false))
    end

    it "is found past options that take a value" do
      script = touch("t.py")
      touch("lib/unrelated.py")

      expect(run_paths("python3", "-W", "ignore", "t.py")).to eq([script])
    end

    it "is found for a shell" do
      expect(run_paths("sh", "x.sh")).to eq([File.join(root, "x.sh")])
    end

    it "carries the freshness of the file" do
      script = touch("t.py")
      fresh_paths << script

      expect(stage(%w[python3 t.py]).run_files).to contain_exactly(have_attributes(path: script, fresh: true))
    end

    it "is a run file even when missing, but unclassifiable" do
      expect(stage(%w[sh x.sh]).run_files).to contain_exactly(have_attributes(klass: :unresolved, fresh: false))
    end

    it "is absent for inline code" do
      expect(run_paths("ruby", "-e", "puts 1")).to eq([])
      expect(run_paths("sh", "-c", "true")).to eq([])
    end
  end

  describe "a versioned interpreter" do
    subject(:files) { described_class.new(cwd: "/work", stat: Lain::Shell::Executable::Stat.new) }

    it "reads the script it is handed, as its unversioned name does" do
      [%w[python3.12 fresh.py], %w[python3.14 fresh.py], %w[ruby3.4 fresh.rb], %w[perl5.40 fresh.pl]].each do |argv|
        expect(files.of(argv)).to eq([File.join("/work", argv.last)]), argv.join(" ")
      end
    end

    it "keeps its valued options and its inline forms" do
      expect(files.of(%w[python3.12 -W ignore fresh.py])).to eq(["/work/fresh.py"])
      expect(files.of(["python3.12", "-c", "print(1)"])).to eq([])
    end

    it "reads no stdin program from bun, and no inline code from a python module run" do
      expect(files.stdin?(%w[bun])).to be(false)
      expect(files.stdin?(%w[python3])).to be(true)
      expect(described_class::Inline.code(["python3", "-c", "import run"])).to eq(["import run"])
      expect(described_class::Inline.command_string(["bash", "-c", "ls"])).to eq("ls")
    end

    it "leaves a program that is not an interpreter alone" do
      expect(files.of(%w[sqlite3 db.sqlite])).to eq([])
      expect(files.of(%w[busybox sh])).to eq([])
    end
  end

  describe "a launcher that hands a script on" do
    it "runs the script uv and poetry hand an interpreter, or uv runs as python" do
      script = touch("run.py")

      [%w[uv run run.py], %w[uv run python run.py], %w[uv --quiet run --frozen python3 run.py],
       %w[poetry run python run.py]].each do |argv|
        expect(run_paths(*argv)).to eq([script]), argv.join(" ")
      end
    end

    it "reads uv run -m as python -m, so pytest's own files are what it runs" do
      touch("tests/test_a.py")

      expect(stage(%w[uv run -m pytest])).to have_attributes(name: "python")
      expect(run_paths("uv", "run", "-m", "pytest")).to eq([])
    end

    it "runs the script bun is handed, directly or through bun run" do
      script = touch("run.js")

      expect(run_paths("bun", "run.js")).to eq([script])
      expect(run_paths("bun", "run", "run.js")).to eq([script])
    end

    it "reads bun's package.json for a subcommand or a package script, never the subcommand as a file" do
      manifest = touch("package.json")

      expect(run_paths("bun", "install")).to eq([manifest])
      expect(run_paths("bun", "run", "build")).to eq([manifest])
    end

    it "reads bunfig.toml for every bun stage, since what it preloads runs first" do
      bunfig = touch("bunfig.toml")
      script = touch("run.js")
      manifest = touch("package.json")

      expect(run_paths("bun", "run.js")).to contain_exactly(script, bunfig)
      expect(run_paths("bun", "install")).to contain_exactly(manifest, bunfig)
    end

    it "runs what bun is told to preload, past it to the script" do
      preload = touch("pre.js")
      script = touch("run.js")

      expect(run_paths("bun", "--preload", "pre.js", "run.js")).to contain_exactly(preload, script)
      expect(run_paths("bun", "-r", "pre.js", "run.js")).to contain_exactly(preload, script)
    end

    it "cannot place bun's script once it moves its directory or preloads by an attached value" do
      touch("run.js")
      touch("pre.js")

      [%w[bun --cwd=sub run.js], %w[bun --cwd sub run.js], %w[bun --preload=pre.js run.js]].each do |argv|
        expect(stage(argv)).to have_attributes(klass: :unresolved, run_files: []), argv.join(" ")
      end
    end

    it "reads the project uv builds before it runs anything, and the interpreter it pins" do
      project = %w[pyproject.toml setup.py setup.cfg uv.toml .python-version].map { touch(_1) }
      File.write(project.first, "[project]\nname = \"p\"\n")
      File.write(project.fetch(3), "no-index = true\n")
      script = touch("run.py")

      expect(run_paths("uv", "run", "python", "run.py")).to contain_exactly(*project, script)
    end

    describe "the code uv builds from the project, which the run may have written" do
      def build_project
        File.write(touch("pyproject.toml"), "[project]\nname = \"p\"\n[build-system]\nrequires = []\n" \
                                            "build-backend = \"_backend\"\nbackend-path = [\".\"]\n")
        touch("_backend.py")
      end

      it "reads an in-tree backend as a run file of uv sync, uv lock and uv run" do
        backend = build_project

        [%w[uv sync], %w[uv lock], %w[uv --quiet sync --frozen], %w[uv run python -c 1]].each do |argv|
          expect(run_paths(*argv)).to include(backend), argv.join(" ")
        end
      end

      it "reads a workspace member and a path source the same way" do
        File.write(touch("pyproject.toml"), "[tool.uv.workspace]\nmembers = [\"m\"]\n[tool.uv.sources]\n" \
                                            "a = { path = \"a\" }\n")
        member = File.write(touch("m/pyproject.toml"),
                            "[project]\nname = \"m\"\n") && File.join(root, "m/pyproject.toml")
        source = touch("a/setup.py")

        expect(run_paths("uv", "sync")).to include(member, source)
      end

      it "reads it for every uv and poetry subcommand that builds the project, and for one it cannot classify" do
        backend = build_project

        [%w[uv add x], %w[uv remove x], %w[uv export], %w[uv tree], %w[uv build], %w[uv version], %w[uv pip install x],
         %w[uv tool install x], %w[uv tool run x], %w[uv future],
         %w[poetry install], %w[poetry build], %w[poetry add x], %w[poetry lock], %w[poetry update],
         %w[poetry run x], %w[poetry future]].each do |argv|
          expect(run_paths(*argv)).to include(backend), argv.join(" ")
        end
      end

      it "reads uvx's --from path, and leaves a stage that may build another project :unresolved" do
        build_project
        member = touch("m/setup.py")

        expect(run_paths("uvx", "--from", "./m", "m")).to include(member)
        [%w[uv --directory m sync], %w[poetry -C m install], %w[uv pip install -r req.txt]].each do |argv|
          expect(stage(argv)).to have_attributes(klass: :unresolved), argv.join(" ")
        end
      end

      it "leaves a uv sync :unresolved under a setting that moves its project" do
        build_project
        worker = Lain::WorkerEnv.new(cwd: root, env: { "PATH" => "/usr/bin:/bin", "UV_PROJECT" => "w" })

        expect(resolver.for(worker).call(Lain::Shell::Term.of(%w[uv sync])).last).to have_attributes(klass: :unresolved)
      end

      it "reads it for none that builds nothing" do
        backend = build_project

        [%w[uv venv], %w[uv python list], %w[uv pip list], %w[uv pip freeze], %w[uv pip uninstall x],
         %w[uv tool list], %w[uv cache clean], %w[uv self version], %w[uv init], %w[uv format],
         %w[poetry show], %w[poetry check], %w[poetry config --list], %w[poetry env info],
         %w[poetry new x]].each do |argv|
          expect(run_paths(*argv)).not_to include(backend), argv.join(" ")
        end
      end

      it "reads the project a word of the stage names, attached to its option or not" do
        File.write(touch("pyproject.toml"), "[project]\nname = \"p\"\n")
        setups = %w[m n o p].map { touch("#{_1}/setup.py") }
        wheel = touch("dist/w-1.whl")

        [%w[uv pip install -e ./m], %w[uv add ./n], %w[uv tool install --from=./o x], %w[uv pip install dist/w-1.whl],
         %w[poetry add ./p]].each_with_index do |argv, index|
          expect(run_paths(*argv)).to include([setups[0], setups[1], setups[2], wheel, setups[3]].fetch(index)),
                                      argv.join(" ")
        end
      end

      it "reads a poetry project's path dependency" do
        File.write(touch("pyproject.toml"), "[tool.poetry.dependencies]\nm = { path = \"m\" }\n")
        member = touch("m/setup.py")

        expect(run_paths("poetry", "install")).to include(member)
      end

      it "carries whether the run wrote it" do
        backend = build_project
        fresh_paths << backend

        expect(stage(%w[uv sync]).run_files).to include(have_attributes(path: backend, fresh: true))
      end

      it "reads nothing more for a uv call that does not build, or a project with no code of its own" do
        backend = build_project

        expect(run_paths("uv", "pip", "list")).not_to include(backend)
        File.write(File.join(root, "pyproject.toml"), "[project]\nname = \"p\"\nversion = \"0\"\n")
        expect(run_paths("uv", "sync")).to contain_exactly(File.join(root, "pyproject.toml"))
      end

      it "leaves uv :unresolved when the project cannot be read to the end" do
        File.write(touch("pyproject.toml"), "[tool.uv.workspace]\nmembers = [\"{a,b}\"]\n")

        expect(stage(%w[uv sync])).to have_attributes(name: "uv", klass: :unresolved)
      end
    end

    it "reads the project uv and poetry find in a directory above, up to the project root" do
      project = touch("pyproject.toml")
      File.write(project, "[project]\nname = \"p\"\n")
      script = touch("sub/run.py")
      sub = Lain::WorkerEnv.new(cwd: File.join(root, "sub"), env: { "PATH" => "/usr/bin:/bin" })
      bound = resolver.for(sub)

      [%w[uv run python run.py], %w[poetry run python run.py]].each do |argv|
        expect(bound.call(Lain::Shell::Term.of(argv)).last.run_files.map(&:path)).to contain_exactly(project, script),
                                                                                     argv.join(" ")
      end
    end

    it "leaves uv :unresolved when an option hands it a path to install from" do
      touch("run.py")

      [%w[uv run --with ./plugin python run.py], %w[uv run --with-editable=. python run.py],
       %w[uv run --env-file .env python run.py]].each do |argv|
        expect(stage(argv)).to have_attributes(name: "uv", klass: :unresolved), argv.join(" ")
      end
    end

    describe "the virtualenv a launcher runs its program from" do
      def launched(argv, env: {}, cwd: root)
        worker_env = Lain::WorkerEnv.new(cwd:, env: { "PATH" => "/usr/bin:/bin", **env })
        resolver.for(worker_env).call(Lain::Shell::Term.of(argv)).last.run_files.map(&:path)
      end

      it "runs the program from the .venv in the cwd, for uv run and poetry run" do
        pytest = touch(".venv/bin/pytest", mode: 0o755)

        [%w[uv run pytest], %w[uv run --no-project pytest -x], %w[poetry run pytest]].each do |argv|
          expect(launched(argv)).to include(pytest), argv.join(" ")
        end
      end

      it "runs the venv's python for a script uv hands it, or for python -m" do
        python = touch(".venv/bin/python", mode: 0o755)
        touch("old.py")

        [%w[uv run old.py], %w[uv run python old.py], %w[uv run -m pytest]].each do |argv|
          expect(launched(argv)).to include(python), argv.join(" ")
        end
      end

      it "runs the program from a .venv in a directory above, up to the project root" do
        pytest = touch(".venv/bin/pytest", mode: 0o755)
        FileUtils.mkdir_p(File.join(root, "sub"))

        [%w[uv run pytest], %w[poetry run pytest]].each do |argv|
          expect(launched(argv, cwd: File.join(root, "sub"))).to include(pytest), argv.join(" ")
        end
      end

      it "runs the program from the virtualenv VIRTUAL_ENV names, as given or relative to the cwd" do
        pytest = touch("w/bin/pytest", mode: 0o755)

        [{ "VIRTUAL_ENV" => File.join(root, "w") }, { "VIRTUAL_ENV" => "w" }].each do |env|
          expect(launched(%w[uv run --active pytest], env:)).to include(pytest), env.inspect
          expect(launched(%w[poetry run pytest], env:)).to include(pytest), env.inspect
        end
      end

      it "runs the program from the environment UV_PROJECT_ENVIRONMENT names" do
        pytest = touch("w2/bin/pytest", mode: 0o755)

        [{ "UV_PROJECT_ENVIRONMENT" => "w2" }, { "UV_PROJECT_ENVIRONMENT" => File.join(root, "w2") }].each do |env|
          expect(launched(%w[uv run pytest], env:)).to include(pytest), env.inspect
        end
        expect(launched(%w[env UV_PROJECT_ENVIRONMENT=w2 uv run pytest])).to include(pytest)
      end

      it "runs poetry's program from the venvs in its cache, which uv never uses" do
        pytest = touch("home/.cache/pypoetry/virtualenvs/p-x-py3/bin/pytest", mode: 0o755)
        other = touch("pc/virtualenvs/q-y-py3/bin/pytest", mode: 0o755)

        expect(launched(%w[poetry run pytest], env: { "HOME" => File.join(root, "home") })).to include(pytest)
        expect(launched(%w[poetry run pytest], env: { "POETRY_CACHE_DIR" => File.join(root, "pc") })).to include(other)
        expect(launched(%w[uv run pytest], env: { "HOME" => File.join(root, "home") })).not_to include(pytest)
      end

      it "names only the venv's interpreters for a subcommand that runs no program, or one named by its path" do
        touch(".venv/bin/pytest", mode: 0o755)
        pythons = [touch(".venv/bin/python", mode: 0o755), touch(".venv/bin/python3.12", mode: 0o755)]

        [%w[uv sync], %w[uv lock], %w[uv pip list], %w[uv venv], %w[poetry install]].each do |argv|
          expect(launched(argv)).to match_array(pythons), argv.join(" ")
        end
        expect(launched(%w[uv run /usr/bin/env])).not_to include(File.join(root, ".venv/bin/env"))
      end

      # uv and poetry ask the environment's interpreter what it is before most subcommands, so a written one runs.
      it "names the interpreter of every venv uv run would use, for any subcommand" do
        above = touch(".venv/bin/python", mode: 0o755)
        active = touch("w/bin/python3", mode: 0o755)
        cached = touch("home/.cache/pypoetry/virtualenvs/p-x-py3/bin/python", mode: 0o755)
        FileUtils.mkdir_p(File.join(root, "sub"))

        expect(launched(%w[uv sync], cwd: File.join(root, "sub"))).to include(above)
        expect(launched(%w[uv lock], env: { "VIRTUAL_ENV" => File.join(root, "w") })).to include(above, active)
        expect(launched(%w[poetry install], env: { "HOME" => File.join(root, "home") })).to include(above, cached)
      end
    end

    it "leaves what a launcher runs :unresolved when one of its options cannot be read" do
      touch("run.py")

      expect(stage(%w[uv run --directory sub run.py])).to have_attributes(name: "uv", klass: :unresolved,
                                                                          run_files: [])
    end
  end

  describe "node handed a name with no extension" do
    it "runs the file node finds for it, as node would" do
      script = touch("run.js")

      expect(run_paths("node", "run")).to eq([script])
    end

    it "prefers a file of that exact name" do
      exact = touch("run")
      touch("run.js")

      expect(run_paths("node", "run")).to eq([exact])
    end

    it "tries each extension node loads" do
      module_script = touch("run.mjs")

      expect(run_paths("node", "run")).to eq([module_script])
    end
  end

  describe "an interpreter that reads its program from stdin" do
    it "makes the stage :unresolved for a pipe" do
      expect(stage(%w[cat], %w[ruby])).to have_attributes(klass: :unresolved)
    end

    it "makes the stage :unresolved for a dash operand" do
      expect(stage(%w[ruby -])).to have_attributes(klass: :unresolved, run_files: [])
    end

    it "does not mistake a version query for stdin" do
      expect(stage(%w[python3 -V])).to have_attributes(klass: :system, run_files: [])
    end

    it "keeps the wrapper that ran it" do
      expect(stage(%w[nice ruby -]).wrappers.map(&:name)).to eq(["nice"])
    end
  end

  describe "a test runner" do
    it "runs the spec files and directories it is given" do
      spec = touch("spec/x_spec.rb")
      FileUtils.mkdir_p(File.join(root, "tests"))

      expect(run_paths("bundle", "exec", "rspec", "spec/x_spec.rb")).to include(spec)
      expect(run_paths("pytest", "tests/")).to eq([])
    end

    it "ignores a line suffix and flags" do
      spec = touch("spec/x_spec.rb")

      expect(run_paths("rspec", "--format", "doc", "spec/x_spec.rb:12")).to eq([spec])
    end

    it "does not treat a plain tool's operands as run files" do
      touch("README.md")

      expect(run_paths("cat", "README.md")).to eq([])
    end
  end

  describe "a build tool" do
    it "runs the Makefile that exists" do
      makefile = touch("Makefile")

      expect(run_paths("make")).to eq([makefile])
    end

    it "runs the file make -f names" do
      touch("Makefile")
      other = touch("other.mk")

      expect(run_paths("make", "-f", "other.mk")).to eq([other])
    end

    it "cannot classify make reading its makefile from stdin" do
      expect(stage(%w[make -f -])).to have_attributes(klass: :unresolved)
    end

    it "runs the Rakefile, and bundle exec its Gemfile and lock" do
      touch("Rakefile")
      touch("Gemfile")
      touch("Gemfile.lock")
      files = %w[Rakefile Gemfile Gemfile.lock].map { |name| File.join(root, name) }

      expect(run_paths("rake")).to eq([File.join(root, "Rakefile")])
      expect(run_paths("bundle", "exec", "rake")).to match_array(files)
    end

    it "names only the config that exists" do
      touch("package.json")

      expect(run_paths("npm", "run", "build")).to eq([File.join(root, "package.json")])
      expect(run_paths("bundle", "exec", "true")).to eq([])
    end

    it "runs Cargo.toml and build.rs for cargo" do
      toml = touch("Cargo.toml")
      build = touch("build.rs")

      expect(run_paths("cargo", "build")).to contain_exactly(toml, build)
    end

    it "names cargo's lockfile and its project config as build inputs when they exist" do
      files = %w[Cargo.toml build.rs Cargo.lock .cargo/config.toml].map { touch(_1) }

      expect(run_paths("cargo", "build")).to match_array(files)
    end

    it "classes a config file the project owns as :project and notes its freshness" do
      makefile = touch("Makefile")
      fresh_paths << makefile

      expect(stage(%w[make]).run_files).to contain_exactly(have_attributes(klass: :project, fresh: true))
    end
  end

  describe "direnv" do
    it "runs the project's .envrc" do
      envrc = touch(".envrc")

      expect(run_paths("direnv", "exec", ".", "rspec")).to eq([envrc])
    end

    it "leaves the wrapped program unresolved" do
      touch(".envrc")

      expect(stage(%w[direnv exec . rspec])).to have_attributes(klass: :unresolved)
    end
  end

  describe "git" do
    it "runs the config and every hook that exists" do
      config = touch(".git/config")
      hook = touch(".git/hooks/pre-commit", mode: 0o755)

      expect(run_paths("git", "commit")).to contain_exactly(config, hook)
    end

    it "lists no .sample file as a run file" do
      config = touch(".git/config")
      %w[pre-commit.sample pre-push.sample fsmonitor-watchman.sample].each { touch(".git/hooks/#{_1}", mode: 0o755) }

      expect(run_paths("git", "status")).to eq([config])
    end

    it "finds the git directory above the cwd" do
      config = touch(".git/config")
      worker_env = Lain::WorkerEnv.new(cwd: File.join(root, "sub"), env: { "PATH" => "/usr/bin" })
      FileUtils.mkdir_p(File.join(root, "sub"))

      found = resolver.for(worker_env).call(Lain::Shell::Term.of(%w[git status])).sole.run_files.map(&:path)

      expect(found).to eq([config])
    end

    it "lists the config of the common dir a .git directory's commondir names, which is what git reads" do
      common = File.join(root, "elsewhere")
      touch("elsewhere/config")
      lay_out_git_dir(File.join(root, "elsewhere"))
      touch(".git/config")
      File.write(touch(".git/commondir"), "../elsewhere\n")

      expect(stage(%w[git status]).run_files).to contain_exactly(have_attributes(path: File.join(common, "config")))
    end

    it "marks the common config as git's own, and no other file" do
      touch("elsewhere/config")
      lay_out_git_dir(File.join(root, "elsewhere"))
      File.write(touch(".git/commondir"), "../elsewhere\n")
      hook = touch("elsewhere/hooks/pre-commit", mode: 0o755)
      files = described_class.new(cwd: root, stat: Lain::Shell::Executable::Stat.new)
      found = files.of(%w[git status])

      expect(found.grep(described_class::GitConfig)).to eq([File.join(root, "elsewhere", "config")])
      expect(found).to include(hook)
    end

    it "reads a commondir as git does, trimming only the trailing newline, so a trailing space is part of the name" do
      touch("elsewhere/config")
      spaced = touch("elsewhere /config")
      lay_out_git_dir(File.join(root, "elsewhere "))
      touch(".git/config")
      File.write(touch(".git/commondir"), "../elsewhere \n")

      expect(stage(%w[git status]).run_files.map(&:path)).to eq([spaced])
    end

    it "cannot tell what git runs when the commondir cannot be read" do
      touch(".git/config")
      FileUtils.mkdir_p(File.join(root, ".git", "commondir"))

      expect(stage(%w[git status]).run_files).to contain_exactly(have_attributes(klass: :unresolved))
    end

    it "has no run files outside a repository" do
      expect(stage(%w[git status])).to have_attributes(klass: :system, run_files: [])
    end
  end

  describe "a shell told to read its program from stdin" do
    it "is :unresolved for -s and for a cluster holding s" do
      expect(stage(%w[sh -s x.sh])).to have_attributes(klass: :unresolved)
      expect(stage(%w[bash -s -- a])).to have_attributes(klass: :unresolved)
      expect(stage(%w[bash -is x.sh])).to have_attributes(klass: :unresolved)
    end
  end

  describe "options that take a value" do
    it "skips a shell's -o, -O and rcfile values" do
      script = touch("x.sh")

      expect(run_paths("bash", "-o", "posix", "x.sh")).to eq([script])
      expect(run_paths("bash", "-O", "extglob", "x.sh")).to eq([script])
      expect(run_paths("bash", "--rcfile", "rc", "x.sh")).to eq([script])
      expect(run_paths("bash", "--init-file", "rc", "x.sh")).to eq([script])
      expect(run_paths("bash", "+o", "posix", "x.sh")).to eq([script])
    end

    it "cannot place a ruby script after -C, -x, -S or -X, an alias of -C" do
      touch("x.rb")

      expect(stage(%w[ruby -Xsub x.rb])).to have_attributes(klass: :unresolved, run_files: [])

      expect(stage(%w[ruby -C sub x.rb])).to have_attributes(klass: :unresolved)
      expect(stage(%w[ruby -Csub x.rb])).to have_attributes(klass: :unresolved)
      expect(stage(%w[ruby -x x.rb])).to have_attributes(klass: :unresolved)
      expect(stage(%w[ruby -S x.rb])).to have_attributes(klass: :unresolved)
    end

    it "takes the operand after a bare --" do
      script = touch("x.rb")

      expect(run_paths("ruby", "--", "x.rb")).to eq([script])
    end
  end

  describe "python -m" do
    it "cannot place an arbitrary module, which imports from the cwd" do
      expect(stage(%w[python3 -m mymod])).to have_attributes(klass: :unresolved)
      expect(stage(%w[python3 -mmymod])).to have_attributes(klass: :unresolved)
    end

    it "runs the module file a local name finds, and the packages it imports on the way" do
      mine = touch("mymod.py")
      init = touch("pkg/__init__.py")
      mod = touch("pkg/mod.py")

      expect(run_paths("python3", "-m", "mymod")).to eq([mine])
      expect(run_paths("python3", "-mmymod")).to eq([mine])
      expect(run_paths("python3", "-m", "pkg.mod")).to contain_exactly(init, mod)
    end

    it "treats pytest as a test runner" do
      FileUtils.mkdir_p(File.join(root, "tests"))

      expect(run_paths("python3", "-m", "pytest", "tests/")).to eq([])
    end
  end

  describe "make -C" do
    it "names the makefile in that directory" do
      touch("Makefile")
      sub = touch("sub/Makefile")

      expect(run_paths("make", "-C", "sub")).to eq([sub])
      expect(run_paths("make", "--directory=sub")).to eq([sub])
    end

    it "falls back to the cwd when that directory has none" do
      makefile = touch("Makefile")
      FileUtils.mkdir_p(File.join(root, "sub"))

      expect(run_paths("make", "-C", "sub")).to eq([makefile])
    end

    it "prefers GNUmakefile, then makefile, then Makefile" do
      gnu = touch("GNUmakefile")
      touch("makefile")

      expect(run_paths("make")).to eq([gnu])
    end
  end

  describe "a test runner given no operand" do
    it "runs the conventional files, and no directory, which the walk of what it collects covers" do
      touch("spec/a_spec.rb")
      rspec = touch(".rspec")

      expect(run_paths("rspec")).to contain_exactly(rspec)
    end

    it "lists pytest's tree" do
      names = %w[pytest.ini conftest.py pyproject.toml setup.cfg].map { |name| touch(name) }
      FileUtils.mkdir_p(File.join(root, "tests"))

      expect(run_paths("pytest")).to match_array(names)
    end

    it "lists a test module the run wrote, and none it did not" do
      old = touch("tests/test_old.py")
      written = touch("sub/test_w.py")
      fresh_paths << written

      expect(run_paths("pytest")).to include(written)
      expect(run_paths("pytest")).not_to include(old)
      expect(run_paths("python3", "-m", "pytest")).to include(written)
    end

    it "marks a collected test module fresh when the run wrote it" do
      written = touch("sub/test_w.py")
      fresh_paths << written

      expect(stage(%w[pytest]).run_files.to_h { [_1.path, _1.fresh] }).to include(written => true)
    end

    it "reads a test runner it cannot read the options of as no run files at all" do
      expect(described_class.new(cwd: root, stat: Lain::Shell::Executable::Stat.new, written: fresh)
                            .of(%w[pytest -c other.ini])).to be_nil
      expect(described_class.new(cwd: root, stat: Lain::Shell::Executable::Stat.new, written: fresh)
                            .placed?(%w[rspec --default-path chk])).to be(false)
    end

    it "keeps the conventional files of a bare run, and lists the specs the run wrote under spec" do
      rspec = touch(".rspec")
      written = touch("spec/w_spec.rb")
      fresh_paths << written

      expect(run_paths("rspec")).to include(rspec, written)
    end

    it "lists jest's package.json and config" do
      package = touch("package.json")
      config = touch("jest.config.js")

      expect(run_paths("jest")).to contain_exactly(package, config)
    end
  end

  describe "git beyond a plain checkout" do
    def worktree(name)
      common = File.join(root, "main/.git")
      gitdir = File.join(common, "worktrees", name)
      FileUtils.mkdir_p([gitdir, File.join(common, "hooks"), File.join(root, name)])
      File.write(File.join(root, name, ".git"), "gitdir: #{gitdir}\n")
      File.write(File.join(gitdir, "commondir"), "../..\n")
      File.write(File.join(common, "config"), "[core]\n")
      [File.join(root, name), common]
    end

    RSpec::Matchers.define :be_unread do
      match { |stage| stage.run_files.any? { _1.klass == :unresolved } }
    end

    def git_in(cwd, *args)
      worker_env = Lain::WorkerEnv.new(cwd:, env: { "PATH" => "/usr/bin" })
      resolver.for(worker_env).call(Lain::Shell::Term.of(["git", *args])).sole
    end

    it "follows a linked worktree to the common config and hooks" do
      dir, common = worktree("wt")
      hook = File.join(common, "hooks/pre-commit")
      File.write(hook, "#!/bin/sh\n")

      expect(git_in(dir, "commit").run_files.map(&:path)).to contain_exactly(File.join(common, "config"), hook)
    end

    it "reads a git dir in the checkout whose common dir lies outside it, with nothing laying it out, as unread" do
      outside = File.join(File.dirname(root), "run-files-outside-#{Process.pid}")
      FileUtils.mkdir_p([File.join(outside, "objects"), File.join(outside, "refs")])
      File.write(File.join(outside, "config"), "[core]\n\tfsmonitor = x\n")
      File.write(File.join(outside, "pointer"), "#{outside}\n")
      FileUtils.mkdir_p(File.join(root, "x", ".git"))
      File.write(File.join(root, "x", ".git", "HEAD"), "ref: refs/heads/main\n")
      File.symlink(File.join(outside, "pointer"), File.join(root, "x", ".git", "commondir"))

      expect(git_in(File.join(root, "x"), "status").run_files).to contain_exactly(have_attributes(klass: :unresolved))
    ensure
      FileUtils.rm_rf(outside)
    end

    describe "a git dir or work tree named by an option" do
      def outside_common
        outside = File.join(File.dirname(root), "run-files-outside-#{Process.pid}")
        FileUtils.mkdir_p([File.join(outside, "objects"), File.join(outside, "refs")])
        File.write(File.join(outside, "config"), "[core]\n\tfsmonitor = x\n")
        File.write(File.join(outside, "pointer"), "#{outside}\n")
        FileUtils.mkdir_p(File.join(root, "x", ".git"))
        File.write(File.join(root, "x", ".git", "HEAD"), "ref: refs/heads/main\n")
        File.symlink(File.join(outside, "pointer"), File.join(root, "x", ".git", "commondir"))
        outside
      end

      it "reads --git-dir=, spelled either way, as it reads -C" do
        outside = outside_common

        [["--git-dir=x/.git"], ["--git-dir", "x/.git"], ["-C", "x", "--git-dir=.git"],
         ["--git-dir=.git", "-C", "x"]].each do |option|
          expect(git_in(root, *option, "status").run_files).to contain_exactly(have_attributes(klass: :unresolved))
        end
      ensure
        FileUtils.rm_rf(outside)
      end

      it "lists the config of a git dir named directly" do
        config = touch("x/.git/config")

        expect(git_in(root, "--git-dir=x/.git", "status").run_files.map(&:path)).to eq([config])
        expect(git_in(root, "--git-dir", "x/.git", "status").run_files.map(&:path)).to eq([config])
      end

      it "still reads the checkout's own .git" do
        config = touch(".git/config")

        expect(git_in(root, "--git-dir=.git", "status").run_files.map(&:path)).to eq([config])
      end

      it "takes the hooks path relative to the --work-tree" do
        touch(".git/config")
        File.write(File.join(root, ".git/config"), "[core]\n\thooksPath = githooks\n")
        hook = touch("tree/githooks/pre-commit")

        found = git_in(root, "--git-dir=.git", "--work-tree=tree", "commit").run_files.map(&:path)

        expect(found).to contain_exactly(File.join(root, ".git/config"), hook)
      end

      it "reads a git dir that does not exist as unknown" do
        expect(git_in(root, "--git-dir=nowhere", "status")).to be_unread
      end

      it "reads an option it cannot read as unread, leaving a file for the lease to refuse" do
        touch(".git/config")

        [%w[--bare], %w[--exec-path=/x], %w[--exec-path], %w[--super-prefix=a/], %w[--list-cmds=main],
         %w[--namespace n],
         %w[--attr-source x], %w[-c core.fsmonitor=x], %w[-c core.worktree=/x], %w[-c alias.s=!sh], %w[-c core.pager=x],
         %w[--config-env=core.fsmonitor=X], %w[--git-dir=]].each do |option|
          expect(git_in(root, *option, "status")).to be_unread, option.inspect
        end
        expect([git_in(root, "-c"), git_in(root, "--work-tree")]).to all(be_unread)
      end

      it "lists no run files for the commands that print and exit as the first word" do
        touch(".git/config")

        [%w[--version], %w[-h]].each do |option|
          expect(git_in(root, *option).run_files).to be_empty, option.inspect
        end
      end

      it "reads an unread option before a -C as it reads one after" do
        touch("x/.git/config")

        expect(git_in(root, "--exec-path=/x", "-C", "x", "status")).to be_unread
        expect(git_in(root, "-C", "x", "--exec-path=/x", "status")).to be_unread
      end

      it "reads through the options that leave the repository and its config alone" do
        config = touch(".git/config")

        [%w[--namespace=n], %w[--attr-source=HEAD], %w[--no-pager --namespace=n], %w[-p],
         %w[-c color.ui=false], %w[-c user.name=x], %w[-c user.email=a@b.c], %w[-c advice.detachedHead=false],
         %w[-c core.quotePath=false], %w[-c init.defaultBranch=main], %w[-c log.date=short], %w[-c diff.noprefix=true],
         %w[-c format.pretty=oneline], %w[--config-env=user.name=NAME]].each do |option|
          expect(git_in(root, *option, "status").run_files.map(&:path)).to eq([config]), option.inspect
        end
      end

      it "reads a config key by its name whatever the case, so a spelling cannot slip past the allowlist" do
        touch(".git/config")

        [%w[-c CORE.FSMONITOR=x], %w[-c colorx.ui=x], %w[-c core.quotepathx=x],
         %w[-c user.name.x=y]].each do |option|
          expect(git_in(root, *option, "status")).to be_unread, option.inspect
        end
        expect(git_in(root, "-c", "COLOR.UI=false", "status")).not_to be_unread
      end

      it "reads the work tree once, whether or not a git dir was named" do
        File.write(touch(".git/config"), "[core]\n\thooksPath = githooks\n")
        hook = touch("tree/githooks/pre-commit")
        touch("githooks/pre-commit")

        found = git_in(root, "--work-tree=tree", "commit").run_files.map(&:path)

        expect(found).to contain_exactly(File.join(root, ".git/config"), hook)
      end

      it "reads a git dir given as 2 words, and resolves it from the directory the last -C names" do
        touch(".git/config")
        other = touch("other/.git/config")

        expect(git_in(root, "--git-dir", ".git", "-C", "other", "status").run_files.map(&:path)).to eq([other])
      end

      it "reads a git dir named through a pointer file to a git dir of the checkout by that git dir's own config" do
        config = touch("g/config")
        File.write(File.join(root, "y.git"), "gitdir: #{File.join(root, "g")}\n")

        expect(git_in(root, "--git-dir=y.git", "status").run_files.map(&:path)).to eq([config])
      end

      it "reads a git dir named through a pointer file whose common dir lies outside as unread" do
        outside = File.join(File.dirname(root), "run-files-pointer-#{Process.pid}")
        FileUtils.mkdir_p(outside)
        File.write(File.join(outside, "pointer"), "#{outside}\n")
        FileUtils.mkdir_p(File.join(root, "g"))
        File.symlink(File.join(outside, "pointer"), File.join(root, "g", "commondir"))
        File.write(File.join(root, "y.git"), "gitdir: #{File.join(root, "g")}\n")

        expect(git_in(root, "--git-dir=y.git",
                      "status").run_files).to contain_exactly(have_attributes(klass: :unresolved))
      ensure
        FileUtils.rm_rf(outside)
      end
    end

    def outside_dir
      outside = File.join(File.dirname(root), "run-files-direct-#{Process.pid}")
      FileUtils.mkdir_p([File.join(outside, "objects"), File.join(outside, "refs")])
      File.write(File.join(outside, "config"), "[core]\n\tfsmonitor = x\n")
      outside
    end

    describe "a git dir named directly, with no commondir to lead out" do
      it "reads a .git file naming a git dir outside the checkout as unread" do
        outside = outside_dir
        FileUtils.mkdir_p(File.join(root, "y"))
        File.write(File.join(root, "y", ".git"), "gitdir: #{outside}\n")

        expect(git_in(root, "-C", "y", "status")).to be_unread
        expect(git_in(File.join(root, "y"), "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end

      it "reads --git-dir naming a git dir outside the checkout, by path or through a link, as unread" do
        outside = outside_dir
        File.symlink(outside, File.join(root, "z"))

        [outside, "z"].each { expect(git_in(root, "--git-dir=#{_1}", "status")).to be_unread, _1 }
      ensure
        FileUtils.rm_rf(outside)
      end

      it "still lists the config of a git dir inside the checkout, named by a .git file" do
        config = touch("g/config")
        FileUtils.mkdir_p(File.join(root, "y"))
        File.write(File.join(root, "y", ".git"), "gitdir: #{File.join(root, "g")}\n")

        expect(git_in(File.join(root, "y"), "status").run_files.map(&:path)).to eq([config])
      end
    end

    describe "a directory that is itself a git dir" do
      def bare(name, commondir: nil)
        dir = File.join(root, name)
        FileUtils.mkdir_p([File.join(dir, "objects"), File.join(dir, "refs")])
        File.write(File.join(dir, "HEAD"), "ref: refs/heads/main\n")
        File.write(File.join(dir, "commondir"), "#{commondir}\n") if commondir
        dir
      end

      it "reads a bare git dir whose commondir leads out of the checkout as unread, from itself or from below" do
        outside = outside_dir
        bare("b", commondir: outside)

        [[root, "-C", "b"], [File.join(root, "b"), "-C", "."], [File.join(root, "b", "refs")],
         [root, "-C", "b/refs"], [root, "-C", "b/objects"]].each do |cwd, *option|
          expect(git_in(cwd, *option, "status")).to be_unread, [cwd, *option].inspect
        end
      ensure
        FileUtils.rm_rf(outside)
      end

      it "lists the config of a bare git dir inside the checkout, before the repository above it" do
        touch(".git/config")
        bare("b")
        config = touch("b/config")

        expect(git_in(root, "-C", "b", "status").run_files.map(&:path)).to eq([config])
      end

      it "does not take a directory with no valid HEAD for a git dir" do
        config = touch(".git/config")
        FileUtils.mkdir_p([File.join(root, "n", "objects"), File.join(root, "n", "refs")])
        File.write(File.join(root, "n", "HEAD"), "garbage\n")

        expect(git_in(root, "-C", "n", "status").run_files.map(&:path)).to eq([config])
      end

      it "takes a HEAD of 40 hex digits for valid whatever follows them, as git reads only the leading hex" do
        outside = outside_dir
        %w[a g].each do |tail|
          dir = bare("h#{tail}", commondir: outside)
          File.write(File.join(dir, "HEAD"), "#{"0" * 40}#{tail}\n")

          expect(git_in(root, "-C", "h#{tail}", "status")).to be_unread, tail
        end
      ensure
        FileUtils.rm_rf(outside)
      end

      it "needs the objects and refs git needs, in the common dir where there is a commondir" do
        config = touch(".git/config")
        FileUtils.mkdir_p([File.join(root, "n", "objects"), File.join(root, "lone"), File.join(root, "empty")])
        File.write(File.join(root, "n", "HEAD"), "ref: refs/heads/main\n")
        File.write(File.join(root, "lone", "HEAD"), "ref: refs/heads/main\n")
        File.write(File.join(root, "lone", "commondir"), "../empty\n")

        %w[n lone].each { expect(paths_of(git_in(root, "-C", _1, "status"))).to eq([config]), _1 }
      end

      it "takes a git dir whose commondir leads to a common dir holding the objects and refs" do
        outside = outside_dir
        dir = File.join(root, "w")
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "HEAD"), "ref: refs/heads/main\n")
        File.write(File.join(dir, "commondir"), "#{outside}\n")

        expect(git_in(root, "-C", "w", "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end

      it "reads the checkout's own git dir the same from inside it" do
        config = touch(".git/config")
        FileUtils.mkdir_p([File.join(root, ".git", "objects"), File.join(root, ".git", "refs")])
        File.write(File.join(root, ".git", "HEAD"), "ref: refs/heads/main\n")

        expect(git_in(File.join(root, ".git", "refs"), "status").run_files.map(&:path)).to eq([config])
      end
    end

    def paths_of(stage) = stage.run_files.map(&:path)

    describe "a gitfile naming a git dir outside the checkout whose commondir leads back in" do
      it "is unread, since the git dir itself is not vouched for" do
        outside = outside_dir
        inner = File.join(root, "inner")
        FileUtils.mkdir_p([File.join(outside, "g"), inner])
        File.write(File.join(inner, "config"), "[core]\n")
        File.write(File.join(outside, "g", "commondir"), "#{inner}\n")
        FileUtils.mkdir_p(File.join(root, "y"))
        File.write(File.join(root, "y", ".git"), "gitdir: #{File.join(outside, "g")}\n")

        expect(git_in(root, "-C", "y", "status")).to be_unread
        expect(git_in(root, "--git-dir=y/.git", "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end
    end

    describe "a root below the repository" do
      let(:resolver) do
        Lain::Shell::Executable::Resolver.new(root: File.join(root, "repo", "sub"), fresh:, host_env: {})
      end

      it "reads the repository above it as it did, whether found by the walk or named" do
        config = touch("repo/.git/config")
        FileUtils.mkdir_p(File.join(root, "repo", "sub", "deeper"))
        cwd = File.join(root, "repo", "sub")

        [[cwd, "status"], [File.join(cwd, "deeper"), "log"], [cwd, "--git-dir=../.git", "diff"],
         [cwd, "-C", "..", "status"]].each do |where, *args|
          expect(paths_of(git_in(where, *args))).to eq([config]), args.inspect
        end
      end

      it "reads a submodule's git dir under the repository above it" do
        config = touch("repo/.git/modules/m/config")
        FileUtils.mkdir_p(File.join(root, "repo", "sub", "m"))
        File.write(File.join(root, "repo", "sub", "m", ".git"),
                   "gitdir: #{File.join(root, "repo", ".git", "modules", "m")}\n")

        expect(paths_of(git_in(File.join(root, "repo", "sub", "m"), "status"))).to eq([config])
      end

      it "does not take a gitfile for the repository it judges, at the root or above it" do
        outside = outside_dir
        FileUtils.mkdir_p(File.join(root, "repo", "sub"))
        File.write(File.join(root, "repo", "sub", ".git"), "gitdir: #{outside}\n")
        File.write(File.join(root, "repo", ".git"), "gitdir: #{outside}\n")

        expect(git_in(File.join(root, "repo", "sub"), "status")).to be_unread
        FileUtils.rm_f(File.join(root, "repo", "sub", ".git"))
        expect(git_in(File.join(root, "repo", "sub"), "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end

      it "keeps the rule it had for the .git directory the walk finds above the root, whose common dir is inside" do
        config = touch("repo/sub/common/config")
        lay_out_git_dir(File.join(root, "repo", "sub", "common"))
        lay_out_git_dir(File.join(root, "repo", ".git"))
        File.write(File.join(root, "repo", ".git", "commondir"), "../sub/common\n")

        expect(paths_of(git_in(File.join(root, "repo", "sub"), "status"))).to eq([config])
      end

      it "does not take a .git directory whose commondir leads out for a repository either" do
        outside = outside_dir
        FileUtils.mkdir_p(File.join(root, "repo", "sub"))
        FileUtils.mkdir_p(File.join(root, "repo", ".git", "modules", "m"))
        File.write(File.join(root, "repo", ".git", "commondir"), "#{outside}\n")
        FileUtils.mkdir_p(File.join(root, "repo", "sub", "m"))
        File.write(File.join(root, "repo", "sub", "m", ".git"),
                   "gitdir: #{File.join(root, "repo", ".git", "modules", "m")}\n")

        expect(git_in(File.join(root, "repo", "sub", "m"), "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end

      it "still reads an outside git dir a pointer names as unread" do
        outside = outside_dir
        FileUtils.mkdir_p(File.join(root, "repo", "sub", "y"))
        File.write(File.join(root, "repo", "sub", "y", ".git"), "gitdir: #{outside}\n")

        expect(git_in(File.join(root, "repo", "sub", "y"), "status")).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end
    end

    describe "the gitfile the walk read" do
      it "is a run file once the run has written it, and none while it is as it was" do
        dir, = worktree("wt")
        gitfile = File.join(dir, ".git")

        expect(git_in(dir, "status").run_files.map(&:path)).not_to include(gitfile)
        fresh_paths << gitfile
        expect(git_in(dir, "status").run_files).to include(have_attributes(path: gitfile, fresh: true))
        expect(git_in(dir, "--git-dir=.git",
                      "status").run_files).to include(have_attributes(path: gitfile, fresh: true))
      end
    end

    describe "a gitfile at the root that is laid out like a linked worktree of another repository" do
      def victim_with_gitfile
        victim = File.join(File.dirname(root), "run-files-victim-#{Process.pid}", ".git")
        FileUtils.mkdir_p([File.join(victim, "worktrees", "vw"), File.join(victim, "objects"),
                           File.join(victim, "refs")])
        File.write(File.join(victim, "worktrees", "vw", "commondir"), "../..\n")
        File.write(File.join(victim, "config"), "[alias]\n\tst = !x\n")
        File.write(File.join(root, ".git"), "gitdir: #{File.join(victim, "worktrees", "vw")}\n")
        victim
      end

      it "holds the gitfile as a run file once the run has written it, whatever names the victim's git dir" do
        victim = victim_with_gitfile
        gitfile = File.join(root, ".git")
        fresh_paths << gitfile

        [["--git-dir=#{victim}", "status"], ["--git-dir=#{victim}", "--work-tree=.", "status"]].each do |args|
          expect(git_in(root, *args).run_files).to include(have_attributes(path: gitfile, fresh: true)), args.inspect
        end
      ensure
        FileUtils.rm_rf(File.dirname(victim))
      end

      it "lists nothing of the gitfile while it is as it was" do
        victim = victim_with_gitfile

        expect(paths_of(git_in(root, "--git-dir=#{victim}", "status"))).not_to include(File.join(root, ".git"))
      ensure
        FileUtils.rm_rf(File.dirname(victim))
      end
    end

    describe "a .git that is a link" do
      def victim_git_dir
        victim = File.join(File.dirname(root), "run-files-link-victim-#{Process.pid}", ".git")
        FileUtils.mkdir_p([File.join(victim, "objects"), File.join(victim, "refs")])
        File.write(File.join(victim, "config"), "[alias]\n\tst = !x\n")
        File.write(File.join(victim, "HEAD"), "ref: refs/heads/main\n")
        victim
      end

      it "is a pointer at the root, listed so a link the run wrote holds, and its outside target is unread" do
        victim = victim_git_dir
        File.symlink(victim, File.join(root, ".git"))
        fresh_paths << File.join(root, ".git")

        found = git_in(root, "status")

        expect(found).to be_unread
        expect(found.run_files).to include(have_attributes(path: File.join(root, ".git"), fresh: true))
        expect(git_in(root, "--git-dir=#{victim}", "status")).to be_unread
      ensure
        FileUtils.rm_rf(File.dirname(victim))
      end

      it "is a pointer in a subdirectory of a repository, not that repository's own .git directory" do
        victim = victim_git_dir
        touch(".git/config")
        FileUtils.mkdir_p(File.join(root, "sub"))
        File.symlink(victim, File.join(root, "sub", ".git"))

        expect([git_in(File.join(root, "sub"), "status"), git_in(root, "-C", "sub", "status")]).to all(be_unread)
      ensure
        FileUtils.rm_rf(File.dirname(victim))
      end

      it "lists a link named by --git-dir, so one the run wrote holds" do
        touch("real/.git/config")
        link = File.join(root, "link")
        File.symlink(File.join(root, "real", ".git"), link)
        fresh_paths << link

        expect(git_in(root, "--git-dir=#{link}", "status").run_files.map(&:path)).to include(link)
      end

      it "walks past a .git directory git would not accept to the directory above that is a git dir itself" do
        outside = outside_dir
        lay_out_git_dir(File.join(root, "b"))
        File.write(File.join(root, "b", "commondir"), "#{outside}\n")
        FileUtils.mkdir_p(File.join(root, "b", ".git"))

        expect(git_in(File.join(root, "b"), "status")).to be_unread
        expect(git_in(root, "-C", "b", "status")).to be_unread
      end

      it "reads the bare git dir's own config where an empty .git directory sits inside it" do
        config = touch("b/config")
        lay_out_git_dir(File.join(root, "b"))
        FileUtils.mkdir_p(File.join(root, "b", ".git"))

        expect(paths_of(git_in(File.join(root, "b"), "status"))).to eq([config])
      end

      it "starts the walk from the physical cwd, as getcwd gives it, not through a link" do
        config = touch("n/.git/config")
        FileUtils.mkdir_p(File.join(root, "n", "deep"))
        File.symlink(File.join(root, "n", "deep"), File.join(root, "ln"))

        expect(paths_of(git_in(File.join(root, "ln"), "status"))).to eq([config])
      end

      it "walks past a .git link whose target is no git dir, to the directory itself and then the parent" do
        config = touch(".git/config")
        FileUtils.mkdir_p([File.join(root, "sub"), File.join(root, "plain")])
        File.symlink(File.join(root, "plain"), File.join(root, "sub", ".git"))

        expect(paths_of(git_in(File.join(root, "sub"), "status"))).to eq([config])
      end

      it "reads a FIFO named config as no config, and does not block on it" do
        touch(".git/config")
        File.delete(File.join(root, ".git", "config"))
        File.mkfifo(File.join(root, ".git", "config"))

        expect { Timeout.timeout(10) { git_in(root, "status") } }.not_to raise_error
      end

      it "reads a link to a gitfile as the gitfile, which git does, so an outside target is unread" do
        victim = victim_git_dir
        File.write(File.join(root, "gitfile"), "gitdir: #{victim}\n")
        File.symlink(File.join(root, "gitfile"), File.join(root, ".git"))

        expect(git_in(root, "status")).to be_unread
      ensure
        FileUtils.rm_rf(File.dirname(victim))
      end

      it "leaves a link to a git dir inside the checkout read by that git dir's config" do
        config = touch("real/.git/config")
        File.symlink(File.join(root, "real", ".git"), File.join(root, ".git"))

        expect(paths_of(git_in(root, "status"))).to eq([config])
      end
    end

    describe "a submodule in a linked worktree" do
      it "reads the submodule's git dir under the worktree's own git dir" do
        dir, common = worktree("wt")
        modules = File.join(common, "worktrees", "wt", "modules", "mod")
        FileUtils.mkdir_p(File.join(dir, "mod"))
        File.write(File.join(modules, "config").tap { FileUtils.mkdir_p(modules) }, "[core]\n")
        File.write(File.join(dir, "mod", ".git"), "gitdir: #{modules}\n")
        resolved = Lain::Shell::Executable::Resolver.new(root: dir, fresh:, host_env: {})
        worker_env = Lain::WorkerEnv.new(cwd: dir, env: { "PATH" => "/usr/bin" })
        run = ->(*args) { resolved.for(worker_env).call(Lain::Shell::Term.of(["git", *args])).sole }

        expect([run.call("-C", "mod", "status"), run.call("--git-dir=mod/.git", "status")])
          .to all(satisfy { |stage| stage.run_files.none? { _1.klass == :unresolved } })
        expect(paths_of(run.call("-C", "mod", "status"))).to eq([File.join(modules, "config")])
      end

      it "still reads a plain outside git dir a pointer names as unread" do
        dir, = worktree("wt")
        outside = outside_dir
        FileUtils.mkdir_p(File.join(dir, "mod"))
        File.write(File.join(dir, "mod", ".git"), "gitdir: #{outside}\n")
        resolved = Lain::Shell::Executable::Resolver.new(root: dir, fresh:, host_env: {})
        worker_env = Lain::WorkerEnv.new(cwd: dir, env: { "PATH" => "/usr/bin" })

        found = resolved.for(worker_env).call(Lain::Shell::Term.of(%w[git -C mod status])).sole

        expect(found).to be_unread
      ensure
        FileUtils.rm_rf(outside)
      end
    end

    it "reads a linked worktree whose common dir lies outside the checkout, since its git dir is laid out under it" do
      main = File.join(File.dirname(root), "run-files-main-#{Process.pid}", ".git")
      admin = File.join(main, "worktrees", "wt")
      FileUtils.mkdir_p([admin, File.join(root, "wt")])
      File.write(File.join(main, "config"), "[core]\n")
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(root, "wt", ".git"), "gitdir: #{admin}\n")

      expect(git_in(File.join(root, "wt"), "status").run_files.map(&:path)).to eq([File.join(main, "config")])
    ensure
      FileUtils.rm_rf(File.dirname(main))
    end

    it "reads a common dir through a link inside the checkout by where it really is" do
      FileUtils.mkdir_p(File.join(root, "real", "c"))
      File.write(File.join(root, "real", "c", "config"), "[core]\n")
      lay_out_git_dir(File.join(root, "real", "c"))
      File.symlink(File.join(root, "real"), File.join(root, "lnk"))
      FileUtils.mkdir_p(File.join(root, "x", ".git"))
      File.write(File.join(root, "x", ".git", "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(root, "x", ".git", "commondir"), "#{File.join(root, "lnk", "c")}\n")

      expect(git_in(File.join(root, "x"),
                    "status").run_files.map(&:path)).to eq([File.join(root, "real", "c", "config")])
    end

    it "is :unresolved when the .git file cannot be read" do
      FileUtils.mkdir_p(File.join(root, "wt"))
      File.write(File.join(root, "wt/.git"), "garbage\n")

      expect(git_in(File.join(root, "wt"), "status")).to be_unread
    end

    it "reads a CRLF pointer as it reads an LF one" do
      dir, common = worktree("wt")
      File.write(File.join(dir, ".git"), "gitdir: #{File.join(common, "worktrees/wt")}\r\n")

      expect(git_in(dir, "status").run_files.map(&:path)).to include(File.join(common, "config"))
    end

    it "is :unresolved for a pointer spelling git refuses" do
      dir, common = worktree("wt")
      File.write(File.join(dir, ".git"), "gitdir:#{File.join(common, "worktrees/wt")}\n")

      expect(git_in(dir, "status")).to be_unread
    end

    it "never walks past a .git file into a parent repository" do
      touch(".git/config")
      FileUtils.mkdir_p(File.join(root, "sub"))
      File.write(File.join(root, "sub/.git"), "garbage\n")

      expect(git_in(File.join(root, "sub"), "status")).to be_unread
    end

    it "follows core.hooksPath from the config" do
      touch(".git/config")
      File.write(File.join(root, ".git/config"), "[core]\n\thooksPath = githooks\n")
      hook = touch("githooks/pre-commit")
      touch(".git/hooks/pre-commit")

      expect(git_in(root, "commit").run_files.map(&:path)).to contain_exactly(File.join(root, ".git/config"), hook)
    end

    it "is :unresolved when the config redirects hooks somewhere unreadable" do
      touch(".git/config")
      File.write(File.join(root, ".git/config"), "[core]\n\thooksPath = ~/hooks\n")

      expect(git_in(root, "commit")).to be_unread
    end

    it "is :unresolved when the config includes another file" do
      touch(".git/config")
      File.write(File.join(root, ".git/config"), "[include]\n\tpath = ../other\n")

      expect(git_in(root, "commit")).to be_unread
    end

    it "is :unresolved when hooksPath uses git config syntax this does not parse" do
      ['"githooks"', "githooks # mine", "githooks; mine", "git\\\nhooks"].each do |value|
        touch(".git/config")
        File.write(File.join(root, ".git/config"), "[core]\n\thooksPath = #{value}\n")

        expect(git_in(root, "commit")).to be_unread
      end
    end

    it "reads hooksPath and includes from config.worktree too" do
      dir, common = worktree("wt")
      gitdir = File.join(common, "worktrees/wt")
      File.write(File.join(gitdir, "config.worktree"), "[core]\n\thooksPath = elsewhere\n")
      hook = touch("wt/elsewhere/pre-commit")

      expect(git_in(dir, "commit").run_files.map(&:path)).to contain_exactly(File.join(common, "config"),
                                                                             File.join(gitdir, "config.worktree"), hook)
      File.write(File.join(gitdir, "config.worktree"), "[include]\n\tpath = x\n")
      expect(git_in(dir, "commit")).to be_unread
    end

    it "lists config.worktree of a linked worktree" do
      dir, common = worktree("wt")
      extra = File.join(common, "worktrees/wt/config.worktree")
      File.write(extra, "[core]\n")

      expect(git_in(dir, "status").run_files.map(&:path)).to include(extra)
    end

    it "is :unresolved when options move the repository or the config" do
      touch(".git/config")

      expect(git_in(root, "-c", "core.hooksPath=/x", "commit")).to be_unread
      expect(git_in(root, "--git-dir=/x", "commit")).to be_unread
    end

    describe "git -C" do
      it "reads the config and hooks of the directory it names" do
        config = touch("sub/.git/config")
        hook = touch("sub/.git/hooks/pre-commit")

        expect(git_in(root, "-C", "sub", "commit").run_files.map(&:path)).to contain_exactly(config, hook)
      end

      it "composes with a second -C" do
        config = touch("a/b/.git/config")

        expect(git_in(root, "-C", "a", "-C", "b", "status").run_files.map(&:path)).to contain_exactly(config)
      end

      it "is :unresolved when the directory does not exist or has no value" do
        expect(git_in(root, "-C", "elsewhere", "commit")).to be_unread
        expect(git_in(root, "-C")).to be_unread
      end

      it "is :unresolved after a global option that takes a value" do
        touch("other/.git/config")
        touch("repo/.git/config")

        [%w[--namespace foo], %w[--attr-source x]].each do |option|
          expect(git_in(File.join(root, "repo"), *option, "-C", "../other", "log"))
            .to be_unread, option.inspect
        end
      end

      it "walks past the options that take no value" do
        config = touch("sub/.git/config")

        expect(git_in(root, "--no-pager", "-C", "sub", "log").run_files.map(&:path)).to contain_exactly(config)
      end

      it "follows a symlinked directory to the repository git really uses" do
        planted = touch("real/.git/hooks/pre-commit")
        FileUtils.mkdir_p(File.join(root, "work"))
        File.symlink(File.join(root, "real"), File.join(root, "work/link"))
        touch("work/.git/config")
        physical = touch(".git/config")

        expect(git_in(root, "-C", "work/link", "commit").run_files.map(&:path)).to include(planted)
        expect(git_in(root, "-C", "work/link", "-C", "..", "commit").run_files.map(&:path))
          .to eq([physical])
      end

      it "resolves a symlink before a .. operand applies" do
        touch("other/sub/x")
        File.symlink(File.join(root, "other/sub"), File.join(root, "link"))
        physical = touch("other/.git/config")
        touch(".git/config")

        expect(git_in(root, "-C", "link/..", "log").run_files.map(&:path)).to eq([physical])
      end

      it "is :unresolved when another option moves the repository as well" do
        touch("sub/.git/config")

        expect(git_in(root, "-C", "sub", "--git-dir=/x", "commit")).to be_unread
      end
    end
  end

  it "is deeply frozen on the Executable" do
    touch("Makefile")

    expect(stage(%w[make])).to be_deeply_frozen
  end

  it "journals each run file" do
    touch("Makefile")

    expect(stage(%w[make]).to_journal["run_files"])
      .to eq([{ "path" => File.join(root, "Makefile"), "klass" => "project", "fresh" => false }])
  end

  it "is not what LandedFlags reads its build inputs from" do
    source = File.read(File.expand_path("../../../../lib/lain/isolation/merge_coordinator/landed_flags.rb", __dir__))

    expect(source).not_to include("RunFiles")
  end
end
