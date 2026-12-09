# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::PythonBuilds::Hooks do
  around do |example|
    Dir.mktmpdir("hooks") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  let(:hatch) { "[build-system]\nrequires = [\"hatchling\"]\nbuild-backend = \"hatchling.build\"\n" }
  let(:pdm) { "[build-system]\nrequires = [\"pdm-backend\"]\nbuild-backend = \"pdm.backend\"\n" }
  let(:setuptools) { "[build-system]\nrequires = [\"setuptools\"]\nbuild-backend = \"setuptools.build_meta\"\n" }
  let(:flit) { "[build-system]\nrequires = [\"flit_core\"]\nbuild-backend = \"flit_core.buildapi\"\n" }

  def write(relative, text = "x = 1\n")
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def hooks(*parts)
    tree = Lain::Ext::Toml.parse("[project]\nname = \"my-pkg\"\nversion = \"0\"\n#{parts.join}")
    described_class.new(stat: Lain::Shell::Executable::Stat.new).of(root, tree)
  end

  describe "#of" do
    it "is hatchling's hatch_build.py, which a custom build hook runs, only where one is written" do
      expect(hooks(hatch, "[tool.hatch.build.hooks.custom]\n")).to eq([])

      hook = write("hatch_build.py")

      expect(hooks(hatch, "[tool.hatch.build.hooks.custom]\n")).to eq([hook])
    end

    it "is the path a hatchling custom hook names, relative to the project, under build or metadata hooks" do
      build = write("tools/build_hook.py")
      metadata = write("meta.py")
      write("hatch_build.py")

      expect(hooks(hatch, "[tool.hatch.build.hooks.custom]\npath = \"tools/build_hook.py\"\n",
                   "[tool.hatch.metadata.hooks.custom]\npath = \"meta.py\"\n")).to contain_exactly(build, metadata)
    end

    it "is the custom hook of a hatchling build target" do
      hook = write("w.py")

      expect(hooks(hatch, "[tool.hatch.build.targets.wheel.hooks.custom]\npath = \"w.py\"\n")).to eq([hook])
    end

    it "is hatchling's custom builder, hatch_build.py by default or the path it names" do
      default = write("hatch_build.py")
      expect(hooks(hatch, "[tool.hatch.build.targets.custom]\n")).to eq([default])

      named = write("builder.py")

      expect(hooks(hatch, "[tool.hatch.build.targets.custom]\npath = \"builder.py\"\n")).to eq([named])
    end

    it "is the file a custom hatchling version source runs, hatch_build.py by default or the path it names" do
      default = write("hatch_build.py")
      expect(hooks(hatch, "[tool.hatch.version]\nsource = \"custom\"\n")).to eq([default])

      named = write("ver.py")

      expect(hooks(hatch, "[tool.hatch.version]\nsource = \"custom\"\npath = \"ver.py\"\n")).to eq([named])
    end

    it "is nothing for a hatchling version source that is not custom" do
      write("hatch_build.py")
      write("ver.py")

      expect(hooks(hatch, "[tool.hatch.version]\nsource = \"regex\"\npath = \"ver.py\"\n")).to eq([])
    end

    it "is nothing for a hatchling hook that is not custom" do
      write("hatch_build.py")
      write("v.py")

      expect(hooks(hatch, "[tool.hatch.build.hooks.vcs]\nversion-file = \"v.py\"\n")).to eq([])
    end

    it "is the union of the custom hooks pyproject.toml, hatch.toml and .hatch.toml name" do
      write("hatch.toml", "[build.hooks.custom]\npath = \"from_hatch.py\"\n")
      write(".hatch.toml", "[metadata.hooks.custom]\npath = \"from_dot.py\"\n")
      files = %w[from_hatch.py from_dot.py own.py].map { write(_1) }

      expect(hooks(hatch, "[tool.hatch.build.hooks.custom]\npath = \"own.py\"\n")).to match_array(files)
    end

    it "reads the config files only for hatchling" do
      write("hatch.toml", "[build.hooks.custom]\npath = \"x.py\"\n")
      write("x.py")

      expect(hooks(pdm)).to eq([])
    end

    it "is pdm_build.py for pdm-backend, or the file custom-hook names" do
      default = write("pdm_build.py")
      expect(hooks(pdm)).to eq([default])

      named = write("hooks/mine.py")

      expect(hooks(pdm, "[tool.pdm.build]\ncustom-hook = \"hooks/mine.py\"\n")).to eq([named])
    end

    it "is the setup-script pdm-backend runs, beside its hook" do
      script = write("build.py")
      hook = write("pdm_build.py")

      expect(hooks(pdm, "[tool.pdm.build]\nsetup-script = \"build.py\"\n")).to contain_exactly(script, hook)
    end

    it "is setup.py for setuptools, by either build_meta spelling, or where no backend is named" do
      setup = write("setup.py")
      [setuptools, setuptools.sub("build_meta\"", "build_meta:__legacy__\""), "",
       "[build-system]\nrequires = [\"setuptools\"]\n"].each do |table|
        expect(hooks(table)).to eq([setup])
      end
    end

    it "is nothing for a setup.py or hook file beside a backend that does not run it" do
      write("setup.py")
      write("hatch_build.py")
      write("pdm_build.py")

      expect(hooks(flit)).to eq([])
      expect(hooks(hatch)).to eq([])
    end

    it "is nothing for poetry-core, whose build script is read from the poetry tables" do
      write("setup.py")

      expect(hooks("[build-system]\nrequires = []\nbuild-backend = \"poetry.core.masonry.api\"\n")).to eq([])
    end

    describe "flit_core" do
      it "is the module flit imports to read a dynamic version or description, the project's name" do
        write("other.py")
        module_file = write("my_pkg.py")

        expect(dynamic("version")).to eq([module_file])
        expect(dynamic("description")).to eq([module_file])
      end

      it "is the package's __init__.py, or the module under src" do
        init = write("my_pkg/__init__.py")
        expect(dynamic("version")).to eq([init])

        FileUtils.rm_rf(File.join(root, "my_pkg"))
        under_src = write("src/my_pkg.py")

        expect(dynamic("version")).to eq([under_src])
      end

      it "is the module [tool.flit.module] names" do
        named = write("custom_mod/__init__.py")
        write("my_pkg.py")

        expect(dynamic("version", "[tool.flit.module]\nname = \"custom_mod\"\n")).to eq([named])
      end

      it "is nothing where no dynamic field makes flit import the module" do
        write("my_pkg.py")

        expect(dynamic("readme")).to eq([])
      end

      def dynamic(field, extra = "")
        tree = Lain::Ext::Toml.parse("[project]\nname = \"my-pkg\"\ndynamic = [#{field.inspect}]\n#{flit}#{extra}")
        described_class.new(stat: Lain::Shell::Executable::Stat.new).of(root, tree)
      end
    end
  end
end
