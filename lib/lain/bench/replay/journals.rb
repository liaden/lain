# frozen_string_literal: true

module Lain
  module Bench
    module Replay
      # The gated calls session files journaled, as a replay reads them.
      module Journals
        # @param paths [Array<String>] session files
        # @return [Array<TripwireReplay::Call>] the ruled calls that can be decided: joined, and of a tool in
        #   {TOOLS}, sessions one after another in journal order
        # @raise [CLI::Refusal] for a header recording another session format
        def self.replayable(paths)
          paths.flat_map do |path|
            records = Journal.records(File.foreach(path)).to_a
            current_header(path, records)
            TripwireReplay::Call.joined(records, session: path).select { _1.joined? && TOOLS.include?(_1.tool) }
          end
        end

        def self.current_header(path, records)
          header = records.find { _1["type"] == SessionRecord::HEADER_TYPE }
          return header if header.nil? || SessionRecord.current_format?(header)

          raise CLI::Refusal, "#{path} is #{::Lain::CLI::Resume::Selector::OTHER_FORMAT}"
        end
        private_class_method :current_header
      end
    end
  end
end
