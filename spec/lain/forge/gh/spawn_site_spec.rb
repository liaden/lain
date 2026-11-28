# frozen_string_literal: true

require "prism"

# gh is started in one place, so no caller can run it as an account the config did not name.
RSpec.describe "gh spawn sites" do
  runner = File.expand_path("../../../../lib/lain/forge/gh/runner.rb", __dir__)

  def spelling_files(paths)
    paths.select do |path|
      tree = Prism.parse_file(path).value
      spells_gh?(tree, gh_constants(tree))
    end
  end

  def gh_constants(node)
    own = constant_write?(node) && gh_word?(node.value, []) ? [const_name(node)] : []
    own + node.compact_child_nodes.flat_map { |child| gh_constants(child) }
  end

  def constant_write?(node) = node.is_a?(Prism::ConstantWriteNode) || node.is_a?(Prism::ConstantPathWriteNode)

  def const_name(node) = node.is_a?(Prism::ConstantWriteNode) ? node.name : node.target.name

  def spells_gh?(node, constants)
    gh_call?(node, constants) || node.compact_child_nodes.any? { |child| spells_gh?(child, constants) }
  end

  def gh_call?(node, constants)
    return false unless node.is_a?(Prism::CallNode)

    first = node.arguments&.arguments&.first
    !first.nil? && gh_word?(first, constants)
  end

  def gh_word?(node, constants)
    case node
    when Prism::StringNode then node.unescaped == "gh"
    when Prism::ArrayNode then !node.elements.empty? && gh_word?(node.elements.first, constants)
    when Prism::SplatNode then !node.expression.nil? && gh_word?(node.expression, constants)
    when Prism::ConstantReadNode, Prism::ConstantPathNode then constants.include?(node.name)
    else false
    end
  end

  it "has the runner as the only lib file that spells gh as a call's first argument" do
    files = Lain::LOADER.dirs.flat_map { |dir| Dir[File.join(dir, "**", "*.rb")] }

    expect(files).not_to be_empty
    expect(spelling_files(files)).to eq([runner])
  end

  [
    ["a bare literal", "Shell::Out.new(\"gh\", \"auth\", \"token\").run_command\n"],
    ["a constant holding it", "GH = \"gh\"\nShell::Out.new(GH, \"auth\")\n"],
    ["a qualified constant holding it", "Gh::BIN = \"gh\"\nShell::Out.new(Gh::BIN, \"auth\")\n"],
    ["a splatted word list", "Shell::Out.new(*%w[gh auth])\n"],
    ["an array argument", "Shell::Out.new([\"gh\", \"a\"])\n"]
  ].each do |shape, source|
    it "reports a file that spawns gh through #{shape} outside the runner" do
      Dir.mktmpdir do |dir|
        planted = File.join(dir, "planted.rb")
        File.write(planted, source)

        expect(spelling_files([planted])).to eq([planted])
      end
    end
  end

  it "reports only the file that spawns gh outside the runner" do
    Dir.mktmpdir do |dir|
      planted = File.join(dir, "planted.rb")
      File.write(planted, "Shell::Out.new(\"gh\", \"auth\", \"token\").run_command\n")
      quiet = File.join(dir, "quiet.rb")
      File.write(quiet, "# gh is mentioned\nputs \"the gh tool\"\n")

      expect(spelling_files([planted, quiet])).to eq([planted])
    end
  end
end
