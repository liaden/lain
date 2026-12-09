# frozen_string_literal: true

RSpec.describe Lain::Shell::Executable::RunFiles::Inline do
  describe ".code" do
    it "reads what an interpreter's code option is handed, in each form it is given" do
      expect(described_class.code(["python3", "-c", "import a"])).to eq(["import a"])
      expect(described_class.code(["ruby", "-e", "puts 1", "-eputs(2)"])).to eq(["puts 1", "puts(2)"])
      expect(described_class.code(["node", "--eval=x()", "--print", "y()"])).to include("x()")
    end

    it "reads none from a module run, an interpreter given no code option, or a program that takes none" do
      expect(described_class.code(%w[python3 -m run])).to eq([])
      expect(described_class.code(%w[python3 run.py])).to eq([])
      expect(described_class.code(["git", "-c", "x"])).to eq([])
    end
  end

  describe ".command_string" do
    it "reads the first word after a shell's options once -c is seen, skipping options that take a value" do
      expect(described_class.command_string(["bash", "-c", "ls"])).to eq("ls")
      expect(described_class.command_string(["sh", "-o", "pipefail", "-ec", "ls -l"])).to eq("ls -l")
      expect(described_class.command_string(["bash", "--", "-c", "ls"])).to be_nil
    end

    it "is nil for a shell given no -c, and for a program that is no shell" do
      expect(described_class.command_string(%w[bash script.sh])).to be_nil
      expect(described_class.command_string(["python3", "-c", "x"])).to be_nil
    end

    it "reads the rest of a bun exec as the string it runs" do
      expect(described_class.command_string(%w[bun exec echo hi])).to eq("echo hi")
      expect(described_class.command_string(%w[bun exec])).to be_nil
    end
  end
end
