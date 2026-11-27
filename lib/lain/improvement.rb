# frozen_string_literal: true

require "json"
require "time"

module Lain
  # A change a finished session suggests for the lain user's OWN setup: a
  # verb line for their user or project config file, a slot fill, or a
  # skill, each answering one friction signal. Deliberately not a
  # {Telemetry} event on the per-session {Lain::Journal}: the user's setup
  # outlives every project it runs in, so the note lands in the
  # cross-project file {Paths#improvements_path} names.
  #
  # `Sink` (reopened below) is the one writer and this record only describes
  # itself -- the {Memory::Item}/{Memory::Recorder} split.
  #
  # @!attribute [r] id
  #   @return [String] a digest of the kind, target and change (the note when there is no change),
  #     plus the project for a project-file change, so the same suggestion from 2 sessions is 1 note
  Improvement = Data.define(:id, :note, :kind, :target, :change, :signal, :evidence_digests, :project_hash,
                            :session, :at) do
    include Telemetry::Journalable

    # `LINE_MAX_BYTES` is reached via `self.class::`, not by bare name: this
    # block is lexically scoped to `Lain` (the trap {Request::SYSTEM_PREFIX}
    # documents), not to the reopened `Improvement` below where it lives.
    def initialize(note:, kind:, signal:, evidence_digests:, project_hash:, session:, target: nil, change: nil,
                   at: Time.now.utc)
      fields = { note:, kind:, target:, change:, signal:, evidence_digests: normalized_digests(evidence_digests),
                 project_hash:, session: }
      self.class.check!(**fields)

      super(id: identity(kind:, target:, change:, note:, project_hash:),
            **fields.transform_values { |value| interned(value) }, at: normalized_at(at))
      assert_within_line_budget!
    end

    # One NDJSON line, newline included: the exact bytes {Sink#append} writes in
    # its single `write` call.
    def line
      "#{JSON.generate(to_journal)}\n"
    end

    private

    # A project file belongs to the project that wrote the note; the user's
    # file is read by every project, so its change is one note wherever it came from.
    def identity(kind:, target:, change:, note:, project_hash:)
      scope = target.to_s == "project" ? [project_hash.to_s] : []
      Canonical.digest([kind.to_s, target&.to_s, *scope, (change || note).to_s])
    end

    def interned(value)
      case value
      when nil then nil
      when Array then value
      else -value.to_s
      end
    end

    def normalized_digests(evidence_digests)
      Array(evidence_digests).map { |digest| -digest.to_s }.freeze
    end

    def normalized_at(at)
      at.is_a?(Time) ? -at.utc.iso8601(6) : -at.to_s
    end

    # A caller-supplied evidence_digests list can blow the cross-process
    # line-atomicity budget even under NOTE_MAX_BYTES -- fail construction
    # loudly rather than write a line that risks tearing across two writes.
    def assert_within_line_budget!
      budget = self.class::LINE_MAX_BYTES
      return if line.bytesize <= budget

      raise ArgumentError,
            "record exceeds the #{budget}-byte line budget (#{line.bytesize} bytes) once " \
            "evidence_digests is included -- trim the list"
    end
  end

  class Improvement
    include Declarative

    # Reopened rather than declared inside the `Data.define(...) do ... end`
    # block above: a `module`/`class` keyword written INSIDE that block is
    # lexically scoped to `Lain`, not to the Data-defined class -- the same trap
    # {Request::SYSTEM_PREFIX} documents.

    # A config verb line the user accepts into a file, or advice on a slot
    # fill or a skill the user edits by hand.
    KINDS = %w[config slot skill].freeze

    # The config file a `config` note's change lands in.
    TARGETS = %w[user project].freeze

    # The prefix of a {Friction::Signal#key}, before the colon that names its subject.
    SIGNAL_KINDS = Friction::Signal::KINDS.map(&:to_s).freeze

    # The tool is built before the session's report exists, so a signal is held
    # to the kinds a report can raise rather than to that report's own keys.
    SIGNAL_SHAPE = /\A#{Regexp.union(SIGNAL_KINDS)}(?::.+)?\z/

    SIGNAL_REFUSAL = "must be a friction signal key, one of #{SIGNAL_KINDS.join(", ")}, " \
                     "with its subject after a colon where it has one".freeze

    # Two sentences of reason: the change itself rides in `change`.
    NOTE_MAX_BYTES = 600

    # PIPE_BUF, the conservative cross-process line-atomicity bound: a single
    # `write(2)` of at most this many bytes to a file opened O_APPEND cannot
    # interleave with another writer's own single write, on every filesystem this
    # harness runs on. Every record is asserted against it at construction rather
    # than hoped to stay under it.
    LINE_MAX_BYTES = 4096

    # `check!` and not `settle!`, because `at` normalizes a {Time} and the
    # String fields are INTERNED (`-`) rather than merely frozen; both are
    # coercions a settled copy would lose, so the constructor keeps them and
    # this declaration only refuses.
    declare do
      attribute :note
      attribute :kind
      attribute :target
      attribute :change
      attribute :signal
      attribute :evidence_digests
      attribute :project_hash
      attribute :session

      validates :note, presence: { message: "must not be blank" }
      validates :kind, inclusion: { in: KINDS, message: "must be one of #{KINDS.inspect}, got %<value>s" }
      validates :target, :change, presence: { message: "is required for a config note" }, if: -> { kind == "config" }
      validates :target, inclusion: { in: TARGETS, message: "must be one of #{TARGETS.inspect}" }, allow_nil: true
      validates :evidence_digests, presence: { message: "must name at least 1 digest from the report" }
      validates :project_hash, presence: { message: "must name the project, got nil" }
      validates :session, presence: { message: "must name the session, got nil" }
      validate :note_within_size_budget
      validates :signal, format: { with: SIGNAL_SHAPE, message: SIGNAL_REFUSAL }

      private

      # ActiveModel's `length:` validator counts CHARACTERS; the budget is a
      # BYTE budget, what `write(2)` actually sees.
      def note_within_size_budget
        size = note.to_s.bytesize
        errors.add(:note, "must be at most #{NOTE_MAX_BYTES} bytes, got #{size}") if size > NOTE_MAX_BYTES
      end
    end

    # The human's answer to one note, appended beside it: the file stays
    # append-only and a reader folds the latest status per id.
    #
    # @!attribute [r] id
    #   @return [String] the {Improvement#id} this settles
    # @!attribute [r] status
    #   @return [String] one of {STATUSES}
    Status = Data.define(:id, :status, :at) do
      include Telemetry::Journalable

      def initialize(id:, status:, at: Time.now.utc)
        raise ArgumentError, "id must name an improvement, got #{id.inspect}" if id.to_s.empty?
        unless STATUSES.include?(status.to_s)
          raise ArgumentError, "status must be one of #{STATUSES.inspect}, got #{status.inspect}"
        end

        super(id: -id.to_s, status: -status.to_s, at: at.is_a?(Time) ? -at.utc.iso8601(6) : -at.to_s)
      end

      def journal_type = "improvement_status"

      # One NDJSON line, newline included.
      def line = "#{JSON.generate(to_journal)}\n"
    end

    STATUSES = %w[accepted dismissed].freeze

    # The one writer. Opens fresh for every append rather than holding a
    # long-lived fd the way {Journal} does, because the callers here are
    # concurrent PROCESSES (dogfood sessions in separate repos), not fibers in
    # one: a {Journal}-style handle buys in-process Monitor ordering, which does
    # nothing for a sibling process's own fd. `File::APPEND` (O_APPEND) at
    # `open(2)` is what makes them safe -- every writer's single `write(2)`
    # atomically seeks to end-of-file and writes, so lines interleave whole,
    # never torn, as long as each stays under {LINE_MAX_BYTES}.
    class Sink
      # Counted after the write returns, so a refused or raised append is never reported as stored.
      attr_reader :appended

      def initialize(session:, paths: Paths.new, project_hash: paths.project_hash)
        @appended = 0
        @paths = paths
        @session = session
        @project_hash = project_hash
      end

      # Returns the record actually written, or nil when the file already holds its id.
      #
      # @param fields [Hash] the {Improvement} fields the caller chooses: note, kind, target, change,
      #   signal and evidence_digests
      # @return [Improvement, nil]
      def append(**fields)
        record = Improvement.new(**fields, project_hash: @project_hash, session: @session)
        return if stored?(record.id)

        write(record.line)
        @appended += 1
        record
      end

      private

      # Read whole on every append, since another session's pass may have
      # written since: the file is a few KB, and a pass appends a handful.
      def stored?(id)
        path = @paths.improvements_path
        File.exist?(path) && File.foreach(path).any? { |line| stored_record?(Journal.parse(line), id) }
      end

      def stored_record?(record, id) = record&.fetch("type", nil) == "improvement" && record["id"] == id

      def write(line)
        File.open(@paths.improvements_path, File::WRONLY | File::CREAT | File::APPEND, 0o644) do |file|
          file.write(line)
        end
      end
    end
  end
end
