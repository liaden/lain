# frozen_string_literal: true

module Lain
  class Sensitivity
    ScanInput = Data.define(:text, :checksums, :literals, :detected, :known) do
      def initialize(text:, checksums:, literals:, detected: nil, known: KnownPaths::NONE) = super
    end

    # What one command's output is scanned as, so the mask the model is shown
    # and the scan that withholds an automatically approved command's output
    # cannot disagree on a lockfile or a known value.
    #
    # @!attribute [r] text
    #   @return [String] the output
    # @!attribute [r] checksums
    #   @return [Boolean] whether every file the command reads is one the policy calls checksums
    # @!attribute [r] literals
    #   @return [Array<String>] the known values masked wherever they recur
    # @!attribute [r] known
    #   @return [KnownPaths] the directories lain owns, which the scan steps over
    # @!attribute [r] detected
    #   @return [Array<Regions::Region>, nil] the regions already found in the text, when {#detecting} ran
    class ScanInput
      # They print the environment, and a value there may sit behind a checksum word.
      ENVIRONMENT_PRINTERS = %w[env printenv].freeze
      ASSIGNMENT = /\A\w+=/

      # @param result [String] the command's output
      # @param parse [Shell::Parse::Result, nil] the command's parse; nil when the call names no command
      # @param named [Shell::Named] the paths the command names
      # @param policy [#checksums?] the session's path policy
      # @param secrets [#to_a] the values the call's worker knows
      # @param known [KnownPaths] the directories lain owns
      # @return [ScanInput]
      def self.of_bash(result, parse:, named:, policy:, secrets:, known: KnownPaths::NONE)
        checksums = !named.opaque? && !parse.nil? && !prints_environment?(parse) && lockfiles?(named, policy)
        new(text: result, checksums:, literals: secrets.to_a.map(&:-@).freeze, known:)
      end

      def self.lockfiles?(named, policy)
        read = named.paths.reject { _1.written || _1.guess }
        read.any? && read.all? do |path|
          path.pattern.nil? && policy.checksums?(path.resolved, within: File.dirname(path.resolved))
        end
      end

      def self.prints_environment?(parse)
        parse.stages.any? do |stage|
          program = stage.argv.drop_while { _1.match?(ASSIGNMENT) }.first.to_s.delete(%q('"))
          ENVIRONMENT_PRINTERS.include?(program.split(File::SEPARATOR).last)
        end
      end
      private_class_method :lockfiles?, :prints_environment?

      # @return [Array<Regions::Region>]
      def regions = detected || Regions.detect(text, checksums:, known:)

      # @return [ScanInput] this scan carrying its regions, so asking again does not detect again
      def detecting = with(detected: regions)

      # @param output [String]
      # @return [ScanInput] this scan over another text
      def over(output) = with(text: output, detected: nil)
    end
  end
end
