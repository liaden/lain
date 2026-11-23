# frozen_string_literal: true

module Lain
  class Sensitivity
    module Regions
      # Every shape in 1 Rust scan of the bytes. What a shape could not finish comes back as a span it
      # over-masks, so a limit never under-masks and nothing is rescanned in Ruby.
      class RustScanner
        NO_GROUPS = {}.freeze
        private_constant :NO_GROUPS

        # @return [RustScanner] the one production scanner; it compiles nothing until it first scans
        def self.default = DEFAULT

        # Rows only for the shapes Ruby reads; {RustShapes.decider} decides the rest from the scan.
        #
        # @param bytes [String] BINARY
        # @return [Array(Array<Array(String, Integer, Integer, Hash{String => Array(Integer, Integer)})>,
        #   Ext::Regions::Scan)] rows of [shape name, start, finish, groups] for {RustShapes.unjudged},
        #   then 1 row for each over-masked span, with no groups and a 5th element, true; and the scan
        def scan(bytes)
          scan = RustShapes.compiled.scan(bytes)
          names = RustShapes.names
          rows = scan.matches_of(RustShapes.unjudged).map do |index, start, finish, groups|
            [names.fetch(index), start, finish, groups]
          end
          [rows + scan.over_masked.map { |index, start, finish| [names.fetch(index), start, finish, NO_GROUPS, true] },
           scan]
        end

        DEFAULT = new
      end
    end
  end
end
