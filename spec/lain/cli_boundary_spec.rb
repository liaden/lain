# frozen_string_literal: true

require "prism"
require "tmpdir"

# Ratchet: domain code does not depend on the command line. bench/ may depend on it, as cli/
# does, and a bare `CLI::` there is often Bench's own. A bare `CLI` passes: `Exec::Docker` has one.
module CliBoundary
  ROOT = File.expand_path("../..", __dir__)
  EXEMPT = %r{\Alib/lain/(?:cli|bench)/}

  # Each is a wire value a CLI writer and an outside reader must agree on; the reader cites the
  # writer's constant so the 2 cannot drift.
  ALLOWED = {
    "CLI::PaneCommand::RUNTIME_ENV" => "the daemon hands a run the variables a pane is handed",
    "CLI::EnvDefaults::READ" => "the daemon hands a run the variables flag defaults are read from",
    "CLI::ComposedPrompt::KEY" => "a configured key must not take the compose key",
    "CLI::Up::Host::HERDR" => "the input pane reads the host name `lain up` set",
    "CLI::Up::Panes::CHAT" => "a report reads the chat pane id `lain up` recorded"
  }.freeze

  Use = Data.define(:path, :line, :name)

  class Scanner < Prism::Visitor
    attr_reader :uses

    def initialize(path)
      @path = path
      @uses = []
      super()
    end

    # Only the outermost path is recorded, so `CLI::Up::Panes::CHAT` is 1 use and not 3.
    def visit_constant_path_node(node)
      name = node.slice.gsub(/\s/, "").delete_prefix("::").delete_prefix("Lain::")
      return super unless name.start_with?("CLI::")

      @uses << Use.new(@path, node.location.start_line, name)
    end
  end

  def self.uses(root)
    Dir.glob("lib/lain/**/*.rb", base: root).grep_v(EXEMPT).sort.flat_map do |path|
      scanner = Scanner.new(path)
      Prism.parse_file(File.join(root, path)).value.accept(scanner)
      scanner.uses
    end
  end

  def self.findings(root: ROOT, allowed: ALLOWED)
    uses = uses(root)
    strays = uses.reject { allowed.key?(_1.name) }.map { "#{_1.path}:#{_1.line} names #{_1.name}" }
    strays + (allowed.keys - uses.map(&:name)).map { "#{_1} is allowlisted and no file names it" }
  end
end

RSpec.describe "the Lain::CLI boundary" do
  it "has no lib file outside cli/ and bench/ naming a CLI constant beyond the allowlist" do
    expect(CliBoundary.findings).to be_empty
  end

  it "catches a root-qualified reference and names the file" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "lib/lain/mode"))
      File.write(File.join(root, "lib/lain/mode/planted.rb"), "::Lain::CLI::Planted\n")

      expect(CliBoundary.findings(root:, allowed: {}))
        .to eq(["lib/lain/mode/planted.rb:1 names CLI::Planted"])
    end
  end

  it "fails on an allowlist entry that no file names, and names the entry" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "lib/lain"))

      expect(CliBoundary.findings(root:, allowed: { "CLI::Gone::WIRE" => "nothing reads it" }))
        .to eq(["CLI::Gone::WIRE is allowlisted and no file names it"])
    end
  end
end
