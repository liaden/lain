# frozen_string_literal: true

require "json"
require "tmpdir"

RSpec.describe Lain::LlamaRdna::Blob do
  let(:models_dir) { Dir.mktmpdir("llama-rdna-blob") }

  after { FileUtils.remove_entry(models_dir) }

  def write_manifest(digest:, name: "qwen3.8", tag: "27b")
    dir = File.join(models_dir, "manifests", "registry.ollama.ai", "library", name)
    FileUtils.mkdir_p(dir)
    layers = [
      { "mediaType" => "application/vnd.ollama.image.template", "digest" => "sha256:other" },
      { "mediaType" => "application/vnd.ollama.image.model", "digest" => digest }
    ]
    File.write(File.join(dir, tag), JSON.generate("layers" => layers))
  end

  def write_blob(name)
    FileUtils.mkdir_p(File.join(models_dir, "blobs"))
    File.write(File.join(models_dir, "blobs", name), "x")
  end

  describe ".resolve" do
    it "finds the blob through ollama's manifest" do
      write_manifest(digest: "sha256:abc")
      write_blob("sha256-abc")

      expect(described_class.resolve("qwen3.8:27b", models_dir:)).to eq(File.join(models_dir, "blobs", "sha256-abc"))
    end

    it "names the path when the blob is absent" do
      write_manifest(digest: "sha256:abc")

      expect { described_class.resolve("qwen3.8:27b", models_dir:) }
        .to raise_error(described_class::Missing, %r{blobs/sha256-abc})
    end

    it "names the manifest when the model was never pulled" do
      expect { described_class.resolve("qwen3.8:27b", models_dir:) }
        .to raise_error(described_class::Missing, /manifest/)
    end

    context "with a manifest that cannot name a model layer" do
      def write_raw(text)
        dir = File.join(models_dir, "manifests", "registry.ollama.ai", "library", "qwen3.8")
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "27b"), text)
      end

      [
        ["has no model layer", JSON.generate("layers" => [{ "mediaType" => "other", "digest" => "sha256:x" }])],
        ["is not JSON", "not json {"],
        ["has no layers", JSON.generate("config" => {})]
      ].each do |label, text|
        it "names the manifest when it #{label}" do
          write_raw(text)

          expect { described_class.resolve("qwen3.8:27b", models_dir:) }
            .to raise_error(described_class::Missing, %r{manifests/registry.ollama.ai/library/qwen3.8/27b})
        end
      end
    end
  end
end
