# frozen_string_literal: true

require "tmpdir"

RSpec.describe Lain::Prompt::Toolchain do
  def in_project(files = {})
    Dir.mktmpdir do |root|
      files.each { |name, body| File.write(File.join(root, name), body) }
      yield root
    end
  end

  let(:rspec_layout) { Lain::TestLayout.preset("rspec") }

  it "names ruby, cargo and the declared test preset from the project's files" do
    in_project(".ruby-version" => "4.0.10\n", "Cargo.toml" => "[package]\nname = \"x\"\n") do |root|
      card = described_class.new(root:, layout: -> { rspec_layout }).to_s

      expect(card).to include("ruby 4.0.10", "cargo", "preset rspec")
    end
  end

  it "reads versions from .tool-versions, mise.toml tools and rust-toolchain" do
    in_project(".tool-versions" => "nodejs 22.1.0\n",
               "mise.toml" => "[env]\nTOKEN = \"x\"\n[tools]\npython = \"3.14\"\n[settings]\nx = 1\n",
               "rust-toolchain.toml" => "[toolchain]\nchannel = \"1.90\"\n") do |root|
      card = described_class.new(root:).to_s

      expect(card).to include("nodejs 22.1.0", "python 3.14", "rust 1.90")
      expect(card).not_to include("TOKEN")
    end
  end

  it "omits the tests line when the project declares no layout" do
    in_project(".ruby-version" => "4.0.10") do |root|
      expect(described_class.new(root:).to_s).not_to include("preset")
    end
  end

  it "renders nothing for a project with none of the files" do
    in_project do |root|
      expect(described_class.new(root:).to_s).to eq("")
    end
  end

  it "skips a file the sensitivity policy withholds" do
    in_project(".tool-versions" => "ruby 3.0.0\n", ".ruby-version" => "4.0.10") do |root|
      card = described_class.new(root:, withheld: ->(path) { path.end_with?(".tool-versions") }).to_s

      expect(card).to include("ruby 4.0.10")
      expect(card).not_to include("3.0.0")
    end
  end

  it "renders the same bytes twice and spawns no process" do
    in_project(".ruby-version" => "4.0.10", "Gemfile" => "source 'x'\n") do |root|
      toolchain = described_class.new(root:, layout: -> { rspec_layout })
      allow(Process).to receive(:spawn).and_call_original
      allow(IO).to receive(:popen).and_call_original
      first = toolchain.to_s
      %i[system spawn `].each { |name| expect(toolchain).not_to receive(name) }

      expect(toolchain.to_s).to eq(first)
      expect(Process).not_to have_received(:spawn)
      expect(IO).not_to have_received(:popen)
      expect(first).to be_frozen
    end
  end

  it "reads each file once per render" do
    in_project(".ruby-version" => "4.0.10", "Cargo.toml" => "") do |root|
      allow(File).to receive(:read).and_call_original

      described_class.new(root:).to_s

      expect(File).to have_received(:read).with(File.join(root, ".ruby-version"), anything).once
    end
  end

  it "finds the tools table past a trailing comment and an indented header" do
    mise = "  [env]  # secrets\nTOKEN = \"x\"\n[tools] # versions\npython = \"3.14\"\n  [settings]\nnode = \"9\"\n"
    in_project("mise.toml" => mise) do |root|
      card = described_class.new(root:).to_s

      expect(card).to include("python 3.14")
      expect(card).not_to include("node 9")
      expect(card).not_to include("TOKEN")
    end
  end

  it "is empty as NONE" do
    expect(described_class::NONE.to_s).to eq("")
  end
end
