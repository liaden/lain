# frozen_string_literal: true

RSpec.describe Lain::Sensitivity::Entropy do
  let(:decider) { Lain::Sensitivity::RustShapes.decider }

  describe "the decider's high?" do
    it "accepts a random 32-char base64 token" do
      expect(decider.high?("Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E")).to be(true)
    end

    it "accepts a 40-char git sha" do
      expect(decider.high?("a94a8fe5ccb19ba61c4c0873d391e987982fbbd3")).to be(true)
    end

    it "rejects a path of words" do
      expect(decider.high?("var/lib/postgresql/data/base/pg_wal_dir")).to be(false)
    end

    it "rejects a hex run below the length floor" do
      expect(decider.high?("3f5a9c2e1d7b")).to be(false)
    end

    it "rejects a GGUF model id" do
      expect(decider.high?("bartowski/GLM-4-9B-Chat-GGUF")).to be(false)
    end

    it "rejects a mixed-case org and model id" do
      expect(decider.high?("HuggingFaceTB/SmolLM2-360M-Instruct-GGUF")).to be(false)
    end

    it "rejects a long base64-legal run whose entropy is below the floor" do
      expect(decider.high?("ghghghghghghghghghghghghgh")).to be(false)
    end

    it "still flags a prefixed token" do
      expect(decider.high?("ghp_6Fz9qL2vX8mN4pR7tY1wK3sD5hJ0aB2cE4gI")).to be(true)
    end

    it "still flags alternating capital-digit runs either side of a slash" do
      expect(decider.high?("Ab1Cd2Ef3Gh4/Ij5Kl6Mn7Op8Qr9St0Uv1Wx2")).to be(true)
    end

    it "still flags a second alternating run either side of a slash" do
      expect(decider.high?("Kd8Fj2Ls9Qw/Tr5Yu1Io7Pa3Zx6Cv4Bn0Mm")).to be(true)
    end

    it "accepts real model ids" do
      ids = %w[meta-llama/Llama-3.1-8B-Instruct Qwen/Qwen2.5-Coder-7B]
      expect(ids.map { decider.high?(_1) }).to eq([false, false])
    end

    it "still flags a random mixed-case segment after a slash" do
      expect(decider.high?("keys/Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E")).to be(true)
    end
  end

  it "leaves the entropy measures and the judgements built on them to the extension" do
    expect(described_class.methods + described_class.private_methods)
      .not_to include(:shannon, :alphabet_run?, :high?, :predictable?, :hinted?)
  end

  # A UTF-8 String with a stray byte raised ArgumentError from Ruby's regexps; the decider reads its bytes.
  describe "a String whose bytes are not its UTF-8" do
    def broken(text) = text.b.force_encoding(Encoding::UTF_8).tap { expect(_1).not_to be_valid_encoding }

    it "is judged by its bytes, as the same bytes in binary are" do
      token = "Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E\xff"

      expect(decider.high?(broken(token))).to be(decider.high?(token.b)).and be(false)
    end

    it "is still predictable when an alphabet run covers its bytes" do
      expect(decider.predictable?(broken("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef\xff"), false)).to be(true)
    end
  end

  # The answers Entropy.hinted? gave in Ruby before the judgement moved into the decider.
  describe "the decider's hinted_each?" do
    let(:frozen) do
      {
        "Qm9vT2s3x9ZpL1aB" => true,
        "3f5a9c2e1d7b4086" => true,
        "Qm9vT2s3x9ZpL1a" => false,
        "qm9vt2s3x9zpl1ab" => false,
        "12345678901234567" => false,
        "7d9f2c1e-3b4a-4c5d-8e6f-0a1b2c3d4e5f" => false,
        "1.24.3-rc.1+build.20261018" => false,
        "Qm9vQm9vT2s3T2s3" => false,
        "aaaa1111bbbb2222" => false,
        "3f5a9c2e1d7b408" => false,
        "BLD20261018X7Q9ZK" => false,
        "3F5A9C2E1D7B4086" => true,
        "Qm9vT2s3/x9ZpL1aB" => false,
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef0123" => false,
        "28e89f0b9fca089cc2c6396a4ccfa0e37f639d263349669a581a6936df935634" => true,
        "g11nWplHeQ5ZqTY" => false,
        "fKUvwa021MiW6hn8" => true,
        "ln0ZM6bf06w1cFmTv" => true,
        "DP8JpgeiVyqiB86SlmOK" => true,
        "0jsSXhz3RypParKMXoC4gLnz" => true,
        "TNDM6fa5orq8A8kHvXj4G5hSzdaQ5DW5" => true,
        "zdnMSEcdnsawOUz1iy11uyOw8yU8wymIGXV1MyN8" => true,
        "0e94fdfab79a993b" => true,
        "61afd03d942f25eba22b" => true,
        "ebf5e432a401e61c49db28154ce59c05" => true,
        "17e189d84b264f04030e05445ed7b4e87f32fa0c" => true,
        "47254A661462BE79C70667E8" => true,
        "uqa4o554c9ebi3a9whkv" => false,
        "E9JXV389SSPTA54717RC" => false,
        "ghp_6Fz9qL2vX8mN4pR7tY1wK3sD5hJ0aB2cE4gI" => true,
        "kai_matmul_clamp_f32_qsi8d32p1x8_neon" => false,
        "VkPhysicalDeviceShaderBfloat16FeaturesKHR" => false,
        "AbAbAbAbAbAbAb12" => false,
        "a1B2a1B2a1B2a1B2a1B2" => false,
        "0000000000000000a" => false,
        "deadbeefdeadbeef" => false,
        "Aa1Bb2Cc3Dd4Ee5F" => true,
        "abcdefghijklmnopqrstuvwxyz012345" => false,
        "sk-proj-Xk9mP2qR7vL4nT8wZ3bY6cH1" => true,
        "Xk9mP2qR7vL4nT8w+Z3bY6cH1" => true
      }
    end

    it "answers each token as the Ruby predicate did, in order, in 1 call" do
      expect(decider.hinted_each?(frozen.keys)).to eq(frozen.values)
    end

    it "answers an empty batch with an empty list" do
      expect(decider.hinted_each?([])).to eq([])
    end
  end

  describe "the decider's predictable?" do
    it "is true for slash-joined words" do
      expect(decider.predictable?("var/lib/postgresql/data", false)).to be(true)
    end

    it "is true for an alphabet run" do
      expect(decider.predictable?("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef", false)).to be(true)
    end

    it "is false for a random token" do
      expect(decider.predictable?("Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E", false)).to be(false)
    end

    {
      "md5" => "fa39a630d203fd86c87d4a1f5d1e88a4",
      "sha1" => "a060eea4645974845f4617573851fef55b484d89",
      "sha256" => "87a760f0e59750fc3c04a887a562c415784bdd55fd442b604230dea3587eb2ce",
      "sha512" => "6e0cc266de6456cfe7bbe6345a519cb93a014aea55962d6fcd7d23e224c7172a" \
                  "14c4fc7f162ffa8b13f164f262cea6efb905a518a11caa6216e4dd8ab2350b61"
    }.each do |algorithm, hex|
      it "is true for lowercase hex of #{algorithm}'s width" do
        expect(decider.predictable?(hex, false)).to be(true)
      end
    end

    it "is false for uppercase hex of a digest's width" do
      upper = "87A760F0E59750FC3C04A887A562C415784BDD55FD442B604230DEA3587EB2CE"

      expect(decider.predictable?(upper, false)).to be(false)
    end

    it "is false for lowercase hex one character off a digest's width" do
      widths = %w[87a760f0e59750fc3c04a887a562c415784bdd55fd442b604230dea3587eb2c
                  87a760f0e59750fc3c04a887a562c415784bdd55fd442b604230dea3587eb2ce8]

      expect(widths.map { decider.predictable?(_1, false) }).to eq([false, false])
    end
  end

  describe "the decider's predictable? over an identifier run" do
    where(:case_name, :name) do
      [
        ["a snake name with digit groups", "kai_matmul_clamp_f32_qsi8d32p1x8_qsi4c32p4x8_1x4x32_neon_dotprod"],
        ["a bindgen name", "ggml_ftype_GGML_FTYPE_MOSTLY_Q4_0"],
        ["a Vulkan camel-case name", "VkPhysicalDeviceShaderBfloat16FeaturesKHR"],
        ["an upper-case name with digit groups", "SQ4BIT_KERNEL_COMP_1x8x2_4X8X4"]
      ]
    end
    with_them do
      it "is true" do
        expect(decider.predictable?(name, true)).to be(true)
      end
    end

    where(:case_name, :token) do
      [
        ["base62 cut by underscores", "Qm9vT2s3x9_ZpL1aBc7Yw2_RtUv5NhGd8E_kJ4mQ6xP"],
        ["an unbroken base62 run", "AiNMeWhSal36gt8Sf4y31W79aI4joMeUjxJditW"],
        ["a name glued to a random run", "whisper_params_Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E"],
        ["groups of letters and digits with no 2 words among them", "a8f3k2m9_x1z7q4w2_p0o9i8u7_y6t5r4e3"],
        ["2 words among mostly digit groups", "kai_matmul_9x8c7v6_p3o2i1u4_a1s2d3f4_k5j6h7g8"],
        ["letter pairs with no word among them", "xk_qz_mw_tr_vb_ph"],
        ["two pieces only", "whisper_params_ctx_Qm9vT2s3x9"],
        ["an unbroken random run that breaks into capitals and short lowercase runs", "YixTuInEiNLBF5AfyaGdwq8Kkd"]
      ]
    end
    with_them do
      it "is false" do
        expect(decider.predictable?(token, true)).to be(false)
      end
    end
  end

  describe "the decider's predictable? over path segments" do
    it "is true for a cargo artifact path, whose crate name carries a hash suffix" do
      expect(decider.predictable?("target/debug/deps/word_count-46e9759e7fd1a230", false)).to be(true)
    end

    {
      "nix store" => "/nix/store/b6gvzjyb2pg0kjfwrjmg1vfhh54ad73z-firefox-33",
      "git object" => "git/objects/a0/9a35458c702b33eeacc393d103063234e8bc28",
      "docker overlay" => "lib/docker/overlay2/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08/diff",
      "git sha256 object" => "git/objects/48/252ddff0e5089bd97927c6886df5f7f3d85c82d84ebf6ae75c520bb239fd37",
      "huggingface snapshot" => "hub/models--Qwen--Qwen3-8B/snapshots/a09a35458c702b33eeacc393d103063234e8bc28/config",
      "huggingface repo with dashed names" =>
        "hub/models--meta-llama--Meta-Llama-3-8B/snapshots/a09a35458c702b33eeacc393d103063234e8bc28/config",
      "huggingface snapshot cut at a dot in its repo name" =>
        "5-7B-Instruct/snapshots/6fbdb2765e2d88513dc1825bdd5b168c26453ddd/config",
      "temporary directory named for its date, pid and a short random suffix" =>
        "/home/alice/tmp/lain/lain-issue-actor20261121-3138037-uzht41",
      "temporary directory with no prefix" => "/home/alice/tmp/d20261121-3138037-1x9k2p/out.log"
    }.each do |layout, path|
      it "is true for a #{layout} path" do
        expect(decider.predictable?(path, false)).to be(true)
      end
    end

    it "is true for a forge URL path whose last segment is a hyphenated upper-case name" do
      expect(decider.predictable?("com/rust-lang/rust/blob/master/LICENSE-MIT", false)).to be(true)
    end

    it "is false for an upper-case UUID segment" do
      expect(decider.predictable?("dl/7C9E6B1A-5F3D-4A28-9B0E-D41F8A2C6E75/setup.exe", false)).to be(false)
    end

    it "is false for an upper-case segment of hyphen-joined digit groups" do
      expect(decider.predictable?("keys/3F5A9-C2E1D-7B4C5-D8E6F-0A1B2/license", false)).to be(false)
    end

    it "is false for a name glued to a hex run wider than a build hash" do
      path = "hook/webhook_signing_secret-cf588750bd0289e64e97338301006fdc/run"

      expect(decider.predictable?(path, false)).to be(false)
    end

    it "is false for a key-width hex segment outside a known layout" do
      path = "com/keys/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08/send"

      expect(decider.predictable?(path, false)).to be(false)
    end

    it "is false for a hash segment in a layout's place but not its shape" do
      expect(decider.predictable?("var/lib/docker/overlay2/Xk9mP2qR7vL4nT8wZ3bY6cH1/diff", false)).to be(false)
    end

    it "is false for a random mixed-case segment" do
      expect(decider.predictable?("files/Xk9mP2qR7vL4nT8wZ3bY6cH1/data", false)).to be(false)
    end

    {
      "a long random suffix" => "/home/alice/tmp/lain-x20261121-3138037-Xk9mP2qR7vL4nT8wZ3bY6cH1",
      "a random prefix" => "/home/alice/tmp/xk9mp2qr7vl4nt8wz3by6ch1q20261121-3138037-uzht41"
    }.each do |what, path|
      it "is false for a temporary directory name with #{what}" do
        expect(decider.predictable?(path, false)).to be(false)
      end
    end
  end

  describe "public tokens a source tree and a toolchain listing hold" do
    let(:sha) { "a09a35458c702b33eeacc393d103063234e8bc28" }

    it "finds no region in a commit permalink comment" do
      text = "// ref: https://github.com/openai/whisper/blob/#{sha}/whisper/decoding.py#L480-L493\n"

      expect(Lain::Sensitivity::Regions.detect(text)).to be_empty
    end

    it "guards that a toolchain bin listing stays free of regions" do
      text = "/home/alice/.rustup/toolchains/1.95.0-x86_64-unknown-linux-gnu/bin:\ncargo\ncargo-clippy\nrustc\n"

      expect(Lain::Sensitivity::Regions.detect(text)).to be_empty
    end

    it "still finds the same hex in a url that is not a blob permalink" do
      text = "// ref: https://example.com/openai/whisper/keys/#{sha}/whisper/decoding.py#L480-L493\n"

      expect(Lain::Sensitivity::Regions.detect(text)).not_to be_empty
    end

    it "still finds the same hex behind a secret's keyword" do
      expect(Lain::Sensitivity::Regions.detect("api_secret = #{sha}\n")).not_to be_empty
    end

    it "finds no region in a rust std source path pinned to a compiler commit" do
      text = "/rustc/#{sha}/library/core/src/str/pattern.rs\n"

      expect(Lain::Sensitivity::Regions.detect(text)).to be_empty
    end

    it "still finds the same hex in a path that is not under rustc" do
      text = "/opt/vendor/#{sha}/library/core/src/str/pattern.rs\n"

      expect(Lain::Sensitivity::Regions.detect(text)).not_to be_empty
    end
  end
end
