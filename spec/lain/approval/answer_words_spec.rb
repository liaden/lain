# frozen_string_literal: true

RSpec.describe "the answer words the sentences name" do
  let(:policy) { Lain::Frontend::ApprovalPolicy }
  let(:sandboxed) { Lain::Exec::Sandboxed }
  let(:containment) { Lain::Confine::Sandbox::Containment }
  let(:scan) { /\banswer\s+`?(y once|once|hold|network|secrets|[a-z]+)/i }
  let(:model_facing) do
    named = [sandboxed, sandboxed::Lifting, containment, Lain::CLI::Exe::ExecFlags].flat_map do |owner|
      owner.constants.map { |name| ["#{owner.name.demodulize}::#{name}", owner.const_get(name)] }
    end
    named.select { |_, value| value.is_a?(String) }.to_h
  end

  def prompt_words(**offered) = policy.tail(**offered).delete_prefix("[").delete_suffix("] ").split("/")

  def refusal_words(**offered) = policy.refusal(**offered).delete_prefix(policy::REFUSED_LEAD).split(/, | or /)

  def footer_words
    Lain::Frontend::Neovim::ApprovalView::FOOTER[/answers: (.*?)  \(/, 1].split(", ").map { _1.delete_suffix(" [note]") }
  end

  def table
    {
      "ApprovalPolicy.tail" => prompt_words(scope: true),
      "ApprovalPolicy.refusal" => refusal_words(scope: true),
      "ApprovalPolicy.tail (plain)" => prompt_words,
      "ApprovalPolicy.refusal (plain)" => refusal_words,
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
      Lain::Approval::Reply.parse(word, scope: true).then { |reply| !reply.is_a?(Lain::Approval::Reply::Unrecognised) }
    end
  end

  it "recognises every word a model-facing or prompt sentence tells someone to answer" do
    expect(unparsed(table)).to eq([])
  end

  it "names the grant a refused contained call needs, and no answer word, in the 2 refusals that offered network" do
    refusals = model_facing.slice("Sandboxed::REFUSED_CONTAINED", "Sandboxed::UNCONTAINABLE").values

    expect(refusals).to all(include("grant `unconfined`"))
    expect(refusals.flat_map { _1.scan(scan).flatten }).to eq([])
  end

  it "quotes the dead words network and secrets in no model-facing or prompt string" do
    strings = model_facing.values + [policy.tail(scope: true), policy.refusal(scope: true),
                                     Lain::Frontend::Neovim::ApprovalView::FOOTER]

    dead = /\banswer\s+`?(?:network|secrets)\b|\b(?:network|secrets) (?:runs|answer)\b|approved with secrets/i

    expect(strings.grep(dead)).to eq([])
  end

  it "fails, naming the constant and the word, for a sentence that says answer allow" do
    expect(unparsed(quoted("Sandboxed::REFUSED_CONTAINED" => "they can answer allow to run it"))).to eq(
      [["Sandboxed::REFUSED_CONTAINED", "allow"]]
    )
  end

  it "fails for a sentence that still says answer network" do
    expect(unparsed(quoted("Sandboxed::UNCONTAINABLE" => "only the answer `network` can run it"))).to eq(
      [["Sandboxed::UNCONTAINABLE", "network"]]
    )
  end

  it "names the prompt's tails and refusals, the approve usage and the nvim footer" do
    expect(table.keys).to include("ApprovalPolicy.tail", "ApprovalPolicy.refusal", "Command::Approve#usage",
                                  "nvim footer")
  end

  it "reads the four words the nvim footer names" do
    expect(footer_words).to eq(["y", "y once", "n", "hold"])
  end

  it "reads y, y once and N in the tail, and no word beyond them" do
    expect(prompt_words(scope: true)).to eq(["y", "y once", "N"])
    expect(prompt_words).to eq(%w[y N])
  end

  it "answers Unrecognised to the old words at the terminal prompt, and says the words it takes" do
    replies = %w[network secrets].map { policy.read(_1, scope: true) }

    expect(replies).to all(be_a(Lain::Approval::Reply::Unrecognised))
    expect(policy.refusal(scope: true)).to eq("#{policy::REFUSED_LEAD}y, y once, n, hold")
  end
end
