# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe "bin/ci/mise-ruby" do
  let(:script) { File.expand_path("../../bin/ci/mise-ruby", __dir__) }
  let(:version) { File.read(File.expand_path("../../.ruby-version", __dir__)).strip.delete_prefix("ruby-") }

  around { |example| Dir.mktmpdir("mise-ruby") { |dir| (@box = File.realpath(dir)) && example.run } }

  def install_dir = File.join(@box, "installs/ruby")

  def fake(path, body)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/bash\n#{body}\n")
    File.chmod(0o755, path)
  end

  # Each fake says what it was run with, and whether a library path reached it.
  def logged(name) = %(echo "#{name} $* lib=${LD_LIBRARY_PATH-unset} frozen=${BUNDLE_FROZEN-unset}" >> "$FAKE_LOG")

  before do
    %w[sudo apt-get].each { fake(File.join(@box, "bin", _1), "exit 0") }
    fake(File.join(@box, "bin/mise"), <<~SH)
      #{logged("mise")}
      [ "$1" = where ] && echo "#{install_dir}"
      exit 0
    SH
    %w[gem bundle].each { fake(File.join(install_dir, "bin", _1), logged(_1)) }
  end

  def run_script
    env = { "PATH" => "#{@box}/bin:#{ENV.fetch("PATH")}", "FAKE_LOG" => File.join(@box, "log"),
            "LD_LIBRARY_PATH" => "/opt/hosted/lib", "RUBYGEMS_VERSION" => "4.1.4", "BUNDLE_FROZEN" => nil,
            "GITHUB_PATH" => File.join(@box, "path"), "GITHUB_ENV" => File.join(@box, "env") }
    output, status = Open3.capture2e(env, "bash", script)
    raise output unless status.success?

    File.readlines(File.join(@box, "log"), chomp: true)
  end

  it "builds the repo's Ruby under mise and installs the frozen bundle into it, with no library path" do
    expect(run_script).to eq(["mise install ruby@#{version} lib=unset frozen=unset",
                              "mise where ruby@#{version} lib=unset frozen=unset",
                              "gem update --system 4.1.4 lib=unset frozen=unset",
                              "bundle install --jobs #{`nproc`.strip} lib=unset frozen=true"])
  end

  it "puts that Ruby first for the later steps and empties the library path the setup action set" do
    run_script

    expect([File.read(File.join(@box, "path")), File.read(File.join(@box, "env"))])
      .to eq(["#{install_dir}/bin\n", "LD_LIBRARY_PATH=\n"])
  end
end
