# frozen_string_literal: true

RSpec.describe InTmpdir do
  describe "a group that calls in_tmpdir" do
    in_tmpdir(:@dir)

    it "hands each example a real-pathed, empty directory" do
      expect([File.realpath(@dir), Dir.children(@dir)]).to eq([@dir, []])
    end

    it "removes the directory once the example is over" do
      leaked = nil
      RSpec.describe("inner") do
        in_tmpdir(:@dir)
        it("is there during the example") do
          expect(File.directory?(@dir)).to be(true)
          leaked = @dir
        end
      end.run(RSpec::Core::NullReporter)

      expect(File.exist?(leaked)).to be(false)
    end
  end

  describe "a group that names its variable and prefix" do
    in_tmpdir(:@scratch, prefix: "lain-named")

    it "sets that variable under that prefix" do
      expect(File.basename(@scratch)).to start_with("lain-named")
    end
  end

  describe "the example form" do
    it "yields a real-pathed directory and removes it afterwards" do
      seen = nil
      in_tmpdir { |dir| seen = [dir, File.realpath(dir), File.directory?(dir)] }

      expect([seen[0], seen[0] == seen[1], seen[2], File.exist?(seen[0])]).to eq([seen[0], true, true, false])
    end
  end

  describe "under a symlinked TMPDIR" do
    around do |example|
      Dir.mktmpdir("lain-link") do |made|
        real = File.realpath(made)
        FileUtils.mkdir(File.join(real, "target"))
        File.symlink(File.join(real, "target"), File.join(real, "link"))
        @target = File.join(real, "target")
        with_env("TMPDIR" => File.join(real, "link")) { example.run }
      end
    end

    it "yields the resolved path in the example form" do
      seen = in_tmpdir { |dir| dir }

      expect(seen).to start_with("#{@target}/")
    end

    it "sets the resolved path in the group form" do
      seen = nil
      RSpec.describe("inner") do
        in_tmpdir(:@dir)
        it("records") do
          expect(File.directory?(@dir)).to be(true)
          seen = @dir
        end
      end.run(RSpec::Core::NullReporter)

      expect(seen).to start_with("#{@target}/")
    end
  end
end
