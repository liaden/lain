# frozen_string_literal: true

RSpec.describe "the answer words the sentences name" do
  let(:policy) { Lain::Frontend::ApprovalPolicy }
  let(:sandboxed) { Lain::Exec::Sandboxed }
  let(:scan) { /\banswer\s+`?(y once|once|hold|network|secrets|[a-z]+)/i }
  let(:model_facing) do
    sandboxed.constants.to_h { |name| ["Sandboxed::#{name}", sandboxed.const_get(name)] }
             .select { |_, value| value.is_a?(String) }
  end

  def prompt_words(**offered) = policy.tail(**offered).delete_prefix("[").delete_suffix("] ").split("/")

  def refusal_words(**offered) = policy.refusal(**offered).delete_prefix(policy::REFUSED_LEAD).split(/, | or /)

  def footer_words
    Lain::Frontend::Neovim::ApprovalView::FOOTER[/answers: (.*?)  \(/, 1].split(", ").map { _1.delete_suffix(" [note]") }
  end

  def table
    all = { network: true, secrets: true, scope: true }
    {
      "ApprovalPolicy.tail" => prompt_words(**all),
      "ApprovalPolicy.refusal" => refusal_words(**all),
      "ApprovalPolicy.tail (plain)" => prompt_words,
      "ApprovalPolicy.refusal (scope only)" => refusal_words(scope: true),
      "Command::Approve#usage" => approve_usage_words,
      "nvim footer" => footer_words
    }.merge(quoted(model_facing))
  end

  def approve_usage_words
    Lain::CLI::Command::Approve.new(prompt: nil).usage.scan(%r{\b[yN]/[yN]\b}).flat_map { _1.split("/") }
  end

  def quoted(texts)
    texts.transform_values { |text| text.scan(scan).flatten.map(&:downcase) }.reject { |_, words| words.empty? }
  end

  def unparsed(words_by_constant)
    words_by_constant.flat_map { |name, words| words.map { [name, _1] } }.reject do |_, word|
      Lain::Approval::Reply.parse(word, network: true, secrets: true, scope: true).then do |reply|
        !reply.is_a?(Lain::Approval::Reply::Unrecognised)
      end
    end
  end

  it "recognises every word a model-facing or prompt sentence tells someone to answer" do
    expect(unparsed(table)).to eq([])
  end

  it "finds the network answer in the contained refusal and the uncontainable one" do
    expect(table).to include("Sandboxed::REFUSED_CONTAINED" => ["network"], "Sandboxed::UNCONTAINABLE" => ["network"])
  end

  it "fails, naming the constant and the word, for a sentence that says answer allow" do
    expect(unparsed(quoted("Sandboxed::REFUSED_CONTAINED" => "they can answer allow to run it"))).to eq(
      [["Sandboxed::REFUSED_CONTAINED", "allow"]]
    )
  end

  it "names the prompt's tails and refusals, the approve usage and the nvim footer" do
    expect(table.keys).to include("ApprovalPolicy.tail", "ApprovalPolicy.refusal", "Command::Approve#usage",
                                  "nvim footer")
  end

  it "reads the four words the nvim footer names" do
    expect(footer_words).to eq(["y", "y once", "n", "hold"])
  end

  it "reads y, once and N in the tail with every answer offered" do
    expect(prompt_words(network: true, secrets: true, scope: true)).to eq(["y", "y once", "N", "network", "secrets"])
  end
end
