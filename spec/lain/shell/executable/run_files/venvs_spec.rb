# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe Lain::Shell::Executable::RunFiles::Venvs do
  around do |example|
    Dir.mktmpdir("run-files-venvs") do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  attr_reader :root

  describe "#build?" do
    subject(:venvs) { described_class.new(cwd: root, stat: Lain::Shell::Executable::Stat.new, directories: [root]) }

    it "is true for a bare uv sync, uv venv or poetry install stage, and false for any other" do
      expect([%w[uv sync], %w[uv -q venv], %w[poetry install]].map { venvs.build?(_1) }).to all(be(true))
      expect([%w[uv run x], %w[env uv sync], %w[poetry add x]].map { venvs.build?(_1) }).to all(be(false))
    end
  end

  describe "#built, the virtualenvs a package manager's call builds" do
    def built(argv, env: {}, cwd: File.join(root, "sub"))
      FileUtils.mkdir_p(cwd)
      Lain::Shell::Executable::RunFiles.new(cwd:, stat: Lain::Shell::Executable::Stat.new, roots: [root])
                                       .venvs.built(argv, env)
    end

    def candidates(cwd = File.join(root, "sub")) = [File.join(cwd, ".venv"), File.join(root, ".venv")]

    it "is every .venv uv sync, uv venv or poetry install could build, from the cwd up to the root" do
      [%w[uv sync], %w[uv --quiet sync --frozen], %w[uv venv], %w[poetry install], %w[poetry -q install]]
        .each do |argv|
        expect(built(argv)).to include(*candidates), argv.join(" ")
      end
    end

    it "adds the directory uv venv is handed, and the ones its environment names" do
      expect(built(%w[uv venv --seed w])).to include(File.join(root, "sub", "w"))
      expect(built(%w[uv sync], env: { "UV_PROJECT_ENVIRONMENT" => "/abs/env" })).to include("/abs/env")
      expect(built(%w[poetry install], env: { "VIRTUAL_ENV" => "/abs/venv" })).to include("/abs/venv")
    end

    it "is nothing for any other call, uv add and uv pip install included" do
      [%w[uv run pytest], %w[uv add requests], %w[uv pip install x], %w[poetry run pytest], %w[cp a b],
       %w[uv --bogus sync]].each do |argv|
        expect(built(argv)).to eq([]), argv.join(" ")
      end
    end

    # What a wrapper runs, and in which environment, the call cannot read, so no wrapped build is credited.
    it "is nothing for a stage a wrapper or an assignment runs" do
      [%w[env A=1 uv sync], %w[timeout 60 uv sync], %w[nice poetry install]].each do |argv|
        expect(built(argv)).to eq([]), argv.join(" ")
      end
    end
  end
end
