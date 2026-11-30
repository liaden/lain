# frozen_string_literal: true

module Lain
  module LlamaRdna
    # Refuses to start the container while the GPU's VRAM is already held:
    # the load needs about 18.8 GiB of the card, so with more than the limit
    # used it would fail mid-load or make ollama thrash. Changing -ub or the
    # draft depth means rechecking the default limit.
    class VramGate
      DEFAULT_LIMIT_MIB = 4096
      BYTES_PER_MIB = 1024 * 1024

      # The card holds more VRAM than the limit allows.
      class VramHeld < Lain::Error; end

      # No card exposes its VRAM counters, so nothing can be vouched for.
      class NoGpu < Lain::Error; end

      # One reading of a card's counters, in bytes.
      Reading = Struct.new(:used, :total) do
        def used_mib = used / BYTES_PER_MIB

        def used_mib_ceil = (used / BYTES_PER_MIB.to_f).ceil

        def total_mib = total / BYTES_PER_MIB
      end
      private_constant :Reading

      COUNTERS = %w[mem_info_vram_used mem_info_vram_total].freeze
      CARD_DIR = /\Acard\d+\z/
      DIGITS = /\A\d+\n?\z/

      # @param sysfs [String] the drm class directory
      def initialize(sysfs: "/sys/class/drm")
        @sysfs = sysfs
      end

      # @param limit_mib [Integer]
      # @return [Integer] MiB used on the largest card
      # @raise [VramHeld, NoGpu]
      def check!(limit_mib: DEFAULT_LIMIT_MIB)
        reading = largest_reading
        return reading.used_mib unless reading.used > limit_mib * BYTES_PER_MIB

        raise VramHeld, "GPU VRAM is held: #{reading.used_mib_ceil} MiB used, " \
                        "limit #{limit_mib} MiB, card total #{reading.total_mib} MiB"
      end

      # @return [Integer] MiB used on the card with the largest VRAM
      # @raise [NoGpu]
      def used_mib = largest_reading.used_mib

      private

      # The discrete card has the most VRAM; card numbering varies by box.
      # Equal totals fall back to the fuller card so a held one always counts.
      def largest_reading
        readings = card_dirs.filter_map { |dir| reading_for(dir) }
        readings.max_by { |r| [r.total, r.used] } ||
          raise(NoGpu, "no card under #{@sysfs} exposes #{COUNTERS.join(" and ")}")
      end

      def card_dirs
        Dir.children(@sysfs).grep(CARD_DIR).sort.map { |name| File.join(@sysfs, name, "device") }
      rescue SystemCallError
        []
      end

      # A card with one counter or an unreadable pair may be the one the
      # container would use, so it refuses rather than yielding to a smaller card.
      def reading_for(dir)
        paths = COUNTERS.map { |name| File.join(dir, name) }
        return nil unless paths.any? { |path| File.exist?(path) }

        used, total = paths.map { |path| digits(path) }
        raise NoGpu, "invalid VRAM counters under #{dir}" unless total.positive? && used <= total

        Reading.new(used, total)
      end

      def digits(path)
        text = File.read(path)
        raise NoGpu, "unreadable VRAM counter #{path}" unless DIGITS.match?(text)

        text.to_i
      rescue SystemCallError
        raise NoGpu, "unreadable VRAM counter #{path}"
      end
    end
  end
end
