# frozen_string_literal: true

module Lain
  module SessionRecord
    Sections = Data.define(:profile, :compaction, :arms, :middleware, :provenance, :summarizer)

    # The header sections a launch contributes, each already a header Hash. One
    # value so the writer, the scribe and the chronicle pass a single argument,
    # and an omitted optional section defaults here once. The profile and the
    # provenance have no default, so a writer that forgets one raises instead of
    # writing a header no reader can compare. See {SessionRecord.header} for what
    # each section writes.
    class Sections
      EMPTY = {}.freeze
      private_constant :EMPTY

      # Each compaction field's header key, which is also its Thor option name.
      COMPACTION_FLAGS = { compact: "compact", strategy: "compact_strategy", keep: "compact_keep",
                           bytes: "compact_bytes", cap: "compact_cap", fallback: "compact_fallback",
                           schedule: "compact_schedule", provenance: "compact_provenance",
                           trigger: "compact_trigger" }.freeze

      # The run profile's fields the profile section records. The header already
      # carries the model as the context's own field, so the profile adds the
      # others beside it rather than a second copy. `effort` is the same case:
      # the Context's field is what the header records, and
      # {CLI::RunProfile.from_header} reads it from there.
      #
      # `keep_alive` is left out for a different reason: it is the only profile
      # field whose cost OUTLIVES the process, a pin being server state that
      # holds VRAM after lain exits. A profile field is what a `--resume`
      # RESOLVES from, so recording it would re-pin with no flag typed -- and
      # replaying it buys nothing, since a request carrying none leaves an
      # existing pin alone (docs/users/providers/ollama.md).
      #
      # The header's transport `extra` does still carry the value, being a
      # verbatim copy of what was sent. That is a record, not a resolution:
      # both readers of it replay dry and neither reaches a wire.
      RUN_HEADER_FIELDS = %i[provider api_base num_ctx num_batch].freeze

      # A compaction section is not asked for a header because
      # `CLI::Backend#compaction_header` resolves one from the backend already.
      #
      # @param profile [#to_header] `CLI::RunProfile`
      # @param compaction [Hash{String=>Object}]
      # @param arms [#to_header] `CLI::Arms`
      # @param middleware [#to_header] `Config::Middleware`
      # @param provenance [#to_header] {Provenance}
      # @param summarizer [Hash{String=>String}] the summarizer tier's provider and model
      # @return [Sections]
      def self.of(profile:, compaction:, arms:, middleware:, provenance:, summarizer:)
        new(profile: profile.to_header, compaction:, arms: arms.to_header, middleware: middleware.to_header,
            provenance: provenance.to_header, summarizer:)
      end

      # The one reader of {#to_header}: a section the header leaves out reads as
      # empty, and a header with no profile or provenance is {Bench::Session::Corrupt}.
      #
      # @param header [Hash{String=>Object}] a session header record
      # @return [Sections]
      # @raise [Bench::Session::Corrupt] when the header carries no provider or no provenance
      def self.from_header(header)
        Bench::Session::RequiredKeys.read(header, "provenance") { "the session header" }
        new(profile: profile_of(header), compaction: header.slice(*COMPACTION_FLAGS.values),
            arms: header.fetch("arms", EMPTY), middleware: header.fetch("middleware", EMPTY),
            provenance: header.slice("provenance"), summarizer: header.fetch("summarizer", EMPTY))
      end

      # @param header [Hash{String=>Object}] a session header record
      # @return [Hash{String=>Object}] the profile's header fields, as {CLI::RunProfile#to_header} wrote them
      # @raise [Bench::Session::Corrupt] when the header carries no provider
      def self.profile_of(header)
        Bench::Session::RequiredKeys.read(header, "provider") { "the session header" }
        header.slice(*RUN_HEADER_FIELDS.map(&:to_s)).compact
      end

      # @param profile [Hash{String=>Object}] the run profile's header fields, never empty
      # @param compaction [Hash{String=>Object}] the compaction section
      # @param arms [Hash{String=>String}] the bench arms that are on
      # @param middleware [Hash{String=>String}] whose trust digest admitted the middleware
      # @param provenance [Hash{String=>Hash}] what produced the run, never empty
      # @param summarizer [Hash{String=>String}] the summarizer tier's provider and model
      # @raise [ArgumentError] when the profile or the provenance is empty
      def initialize(profile:, provenance:, compaction: EMPTY, arms: EMPTY, middleware: EMPTY, summarizer: EMPTY)
        { profile:, provenance: }.each do |name, section|
          raise ArgumentError, "#{name} section is empty; a header without it cannot be compared" if section.empty?
        end

        super
      end

      # The sections as the flat record the header merges in: the profile and
      # compaction fields at the top, the other 3 each nested under their key
      # when they hold anything, and the provenance under its own.
      #
      # @return [Hash{String=>Object}]
      def to_header
        nested = { "arms" => arms, "middleware" => middleware, "summarizer" => summarizer }
        profile.merge(compaction, nested.reject { |_name, fields| fields.empty? }, provenance)
      end
    end
  end
end
