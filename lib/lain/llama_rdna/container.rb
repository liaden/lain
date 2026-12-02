# frozen_string_literal: true

module Lain
  module LlamaRdna
    # The podman invocation for the patched llama-server, measured on this GPU.
    # Pure: it builds argv and executes nothing.
    class Container
      IMAGE = "ghcr.io/stew675/llama-cpp-rdna-boosts:server-rocm-10.2-v18-919794500-r366"
      # The config ID `podman image inspect --format '{{.Id}}'` prints; a
      # manifest digest can differ between tags of one image, so it is not used.
      IMAGE_ID = "sha256:2074100bb502a861fe7d5edc4cdb6a4babaa87e72c4a65dd531bc577551b526f"
      NAME = "rdnaboost"
      LABEL_KEY = "lain"
      LABEL_VALUE = "llama-rdna"
      ID = /\A[0-9a-f]{64}\z/
      PORT = 8099
      SUPPORTED = %w[qwen3.8:27b].freeze

      # The mount is `<dir>/blobs:/models:ro`, where a colon or a comma would add options or a second mount.
      MOUNT_UNSAFE = /[:,]/

      # The model was not measured with this recipe.
      class Unsupported < Lain::Error; end

      DRAFT_MAX = "--spec-draft-n-max"
      DRAFT_FLOOR = "--spec-draft-n-min-adaptive"
      # Its default floor of 3 sits above a lower ceiling, so drafting stops.
      MIN_SAFE_DEPTH = 3
      # Repeating one of these would make api_base or the model mount lie.
      OWNED = %w[--port --host -m --model].freeze

      SERVER_FLAGS = [
        "-c", "32768", "-fa", "on", "-ctk", "q8_0", "-ctv", "q8_0", "-ngl", "99", "-np", "1",
        "--port", PORT.to_s, "--host", "127.0.0.1", "--no-webui", "-b", "2048", "-ub", "2048",
        "--spec-type", "draft-mtp-adaptive", "--spec-draft-n-max", "5", "--spec-draft-mtp-vocab", "65536"
      ].freeze

      def self.for(model:, models_dir:, extra_flags: [])
        unless SUPPORTED.include?(model)
          raise Unsupported, "#{model} was not measured: the draft-mtp flag aborts a model with no MTP layers"
        end

        check_extra(extra_flags)
        check_models_dir(models_dir)

        new(models_dir:, blob: Blob.resolve(model, models_dir:), extra_flags:)
      end

      def self.check_extra(flags)
        raise ArgumentError, "ngram-mod hung the server on this image" if flags.any? { |f| f.include?("ngram-mod") }

        OWNED.each do |owned|
          repeated = flags.any? { |f| f == owned || f.start_with?("#{owned}=") }
          raise ArgumentError, "#{owned} is fixed by the container and cannot be repeated" if repeated
        end
        check_depth(flags)
      end

      def self.check_models_dir(dir)
        return unless MOUNT_UNSAFE.match?(dir)

        raise ArgumentError, "the models dir cannot contain a colon or a comma: #{dir.inspect}"
      end

      def self.check_depth(flags)
        depth = last_whole(flags, DRAFT_MAX)
        return unless depth && depth < MIN_SAFE_DEPTH

        floor = last_whole(flags, DRAFT_FLOOR)
        return if floor && floor <= depth

        raise ArgumentError, "#{DRAFT_MAX} #{depth} needs #{DRAFT_FLOOR} at or below it: " \
                             "drafting stops below the adaptive floor and decode runs slower than no MTP"
      end

      # llama-server keeps the last occurrence of a repeated flag.
      def self.last_whole(flags, name)
        raw = flags.each_with_index.filter_map do |flag, i|
          flag.start_with?("#{name}=") ? flag.delete_prefix("#{name}=") : (flags[i + 1] if flag == name)
        end.last
        raw && Integer(raw, 10)
      rescue ArgumentError, TypeError
        raise ArgumentError, "#{name} needs a whole number, got #{raw.inspect}"
      end
      private_class_method :check_extra, :check_models_dir, :check_depth, :last_whole

      def initialize(models_dir:, blob:, extra_flags:)
        @models_dir = models_dir
        @blob = blob
        @extra_flags = extra_flags
      end

      # `-d`: podman returns the container ID and the script holds no client process, so
      # nothing it does can kill the server by accident. `--pull=never`: a missing pinned
      # image fails here rather than fetching whatever the tag now names. The label is how
      # stop and the next start recognise this container as theirs. `--log-opt max-size`
      # bounds the server's log, which podman otherwise grows without limit; only some log
      # drivers honour it, so `--log-driver k8s-file` names one that does rather than the
      # host's default. No `--rm`: a container that died during the load keeps its log,
      # which is the failure text.
      def run_argv
        ["podman", "run", "-d", "--pull=never", "--label", "#{LABEL_KEY}=#{LABEL_VALUE}",
         "--log-driver", "k8s-file", "--log-opt", "max-size=10m", "--name", NAME, "--network=host",
         "--device", "/dev/kfd", "--device", "/dev/dri", "--group-add", "video",
         "-v", "#{@models_dir}/blobs:/models:ro", IMAGE,
         "-m", "/models/#{File.basename(@blob)}", *SERVER_FLAGS, *@extra_flags]
      end

      # A container's own ID, never its name, so a name taken over between inspect and stop is not stopped.
      def stop_argv(id) = ["podman", "stop", "-t", "5", id]

      def remove_argv(id) = ["podman", "rm", id]

      def logs_argv(id) = ["podman", "logs", "--tail", "5", id]

      # `container` so an image or a pod that happens to share the name is never read; the
      # label comes last because its value is the one field that may hold spaces.
      def inspect_argv(ref = NAME)
        ["podman", "container", "inspect", "--format",
         "{{.Id}} {{.State.Running}} {{.Image}} {{index .Config.Labels \"#{LABEL_KEY}\"}}", ref]
      end

      def api_base = "http://127.0.0.1:#{PORT}"
    end
  end
end
