# frozen_string_literal: true

require "json"
require "tmpdir"

RSpec.describe Lain::LlamaRdna::Container do
  let(:models_dir) { Dir.mktmpdir("llama-rdna-container") }
  let(:image) { "ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366" }

  before do
    dir = File.join(models_dir, "manifests", "registry.ollama.ai", "library", "qwen3.8")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "27b"), JSON.generate("layers" => [
                                                      { "mediaType" => "application/vnd.ollama.image.model",
                                                        "digest" => "sha256:abc" }
                                                    ]))
    FileUtils.mkdir_p(File.join(models_dir, "blobs"))
    File.write(File.join(models_dir, "blobs", "sha256-abc"), "x")
  end

  after { FileUtils.remove_entry(models_dir) }

  def build(**) = described_class.for(model: "qwen3.8:27b", models_dir:, **)

  it "builds the researched argv exactly" do
    expect(build.run_argv).to eq(
      ["podman", "run", "-d", "--pull=never", "--label", "lain=llama-rdna", "--log-driver", "k8s-file",
       "--log-opt", "max-size=10m",
       "--name", "rdnaboost", "--network=host",
       "--device", "/dev/kfd", "--device", "/dev/dri", "--group-add", "video",
       "-v", "#{models_dir}/blobs:/models:ro", image,
       "-m", "/models/sha256-abc", "-c", "32768", "-fa", "on", "-ctk", "q8_0", "-ctv", "q8_0",
       "-ngl", "99", "-np", "1", "--port", "8099", "--host", "127.0.0.1", "--no-webui",
       "-b", "2048", "-ub", "2048", "--spec-type", "draft-mtp-adaptive",
       "--spec-draft-n-max", "5", "--spec-draft-mtp-vocab", "65536"]
    )
  end

  it "never names ngram-mod" do
    expect(build.run_argv.join(" ")).not_to include("ngram-mod")
  end

  it "pins the image by release and states its ID" do
    expect(build.run_argv).to include(image)
    expect(build.run_argv).not_to include("ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2")
    expect(described_class::IMAGE_ID)
      .to eq("sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f")
  end

  it "appends extra flags" do
    expect(build(extra_flags: ["--no-mmap"]).run_argv.last).to eq("--no-mmap")
  end

  it "refuses a draft depth under the adaptive floor without the matching minimum" do
    expect { build(extra_flags: ["--spec-draft-n-max", "2"]) }
      .to raise_error(ArgumentError, /--spec-draft-n-max.*--spec-draft-n-min-adaptive.*slower than no MTP/m)
  end

  it "accepts a low depth that sets the adaptive minimum" do
    flags = ["--spec-draft-n-max", "2", "--spec-draft-n-min-adaptive", "2"]

    expect(build(extra_flags: flags).run_argv.last(4)).to eq(flags)
  end

  describe "the draft depth guard" do
    it "reads the equals form" do
      expect { build(extra_flags: ["--spec-draft-n-max=2"]) }.to raise_error(ArgumentError, /--spec-draft-n-max/)
    end

    it "lets the last depth win" do
      expect { build(extra_flags: %w[--spec-draft-n-max 2 --spec-draft-n-max 4]) }.not_to raise_error
      expect { build(extra_flags: %w[--spec-draft-n-max 4 --spec-draft-n-max 2]) }.to raise_error(ArgumentError)
    end

    it "accepts the equals form of the floor" do
      expect { build(extra_flags: %w[--spec-draft-n-max=2 --spec-draft-n-min-adaptive=2]) }.not_to raise_error
    end

    it "lets the last floor win" do
      flags = %w[--spec-draft-n-max 2 --spec-draft-n-min-adaptive 2 --spec-draft-n-min-adaptive 3]

      expect { build(extra_flags: flags) }.to raise_error(ArgumentError, /--spec-draft-n-min-adaptive/)
    end

    it "ignores a floor above the depth" do
      flags = %w[--spec-draft-n-max 2 --spec-draft-n-min-adaptive 3]

      expect { build(extra_flags: flags) }.to raise_error(ArgumentError)
    end

    it "names the flag whose value is not a whole number" do
      expect { build(extra_flags: %w[--spec-draft-n-max two]) }
        .to raise_error(ArgumentError, /--spec-draft-n-max/)
      expect { build(extra_flags: %w[--spec-draft-n-max 2 --spec-draft-n-min-adaptive x]) }
        .to raise_error(ArgumentError, /--spec-draft-n-min-adaptive/)
    end
  end

  describe "flags that would make the object lie" do
    it "builds the port flag from PORT" do
      argv = build.run_argv

      expect(argv[argv.index("--port") + 1]).to eq(described_class::PORT.to_s)
    end

    ["--port", "--host", "-m", "--model"].each do |flag|
      it "refuses a repeated #{flag} in either form" do
        expect { build(extra_flags: [flag, "x"]) }.to raise_error(ArgumentError, /#{flag}/)
        expect { build(extra_flags: ["#{flag}=x"]) }.to raise_error(ArgumentError, /#{flag}/)
      end
    end

    it "refuses ngram-mod anywhere" do
      expect { build(extra_flags: ["--spec-type", "draft-mtp-adaptive,ngram-mod"]) }
        .to raise_error(ArgumentError, /ngram-mod/)
    end

    it "allows other repeats" do
      expect { build(extra_flags: %w[-c 16384]) }.not_to raise_error
    end
  end

  it "refuses a model the recipe was not measured on" do
    expect { described_class.for(model: "qwen3-coder:30b", models_dir:) }
      .to raise_error(described_class::Unsupported, /no MTP layers/)
  end

  it "raises the blob's refusal when the blob is absent" do
    FileUtils.rm(File.join(models_dir, "blobs", "sha256-abc"))

    expect { build }.to raise_error(Lain::LlamaRdna::Blob::Missing, /sha256-abc/)
  end

  it "stops, removes and reads logs by the container's own ID" do
    id = "a" * 64

    expect(build.stop_argv(id)).to eq(["podman", "stop", "-t", "5", id])
    expect(build.remove_argv(id)).to eq(["podman", "rm", id])
    expect(build.logs_argv(id)).to eq(["podman", "logs", "--tail", "5", id])
    expect(build.api_base).to eq("http://127.0.0.1:8099")
  end

  it "starts detached, without a pull and without --rm, so a dead container keeps its log" do
    argv = build.run_argv

    expect(argv).to include("-d", "--pull=never")
    expect(argv).not_to include("--rm")
  end

  it "labels the container so stop and the next start can tell it is theirs" do
    argv = build.run_argv

    expect(argv[argv.index("--label") + 1]).to eq("#{described_class::LABEL_KEY}=#{described_class::LABEL_VALUE}")
  end

  it "refuses a models dir whose mount a colon or a comma would rewrite" do
    ["/a:b", "/a,b", "/a:ro,b"].each do |dir|
      expect { described_class.for(model: "qwen3.8:27b", models_dir: dir) }
        .to raise_error(ArgumentError, /colon or a comma/)
    end
  end

  it "inspects by name or by ID, reading ID, state, image and label, and only a container" do
    format = "{{.Id}} {{.State.Running}} {{.Image}} {{index .Config.Labels \"lain\"}}"

    expect(build.inspect_argv).to eq(["podman", "container", "inspect", "--format", format, "rdnaboost"])
    expect(build.inspect_argv("b" * 64).last).to eq("b" * 64)
  end

  it "has a namespace file of its own, and no Provider constant" do
    expect(Object.const_source_location("Lain::LlamaRdna").first).to end_with("lib/lain/llama_rdna.rb")
    expect(Lain::Provider.const_defined?(:Container, false)).to be(false)
  end
end
