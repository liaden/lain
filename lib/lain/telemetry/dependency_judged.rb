# frozen_string_literal: true

module Lain
  module Telemetry
    module Carriers
      # The closed fields are checked so a typo cannot become a record nobody reads. The facts a registry did not give
      # are nil, which an interned attribute would turn into an empty string.
      class DependencyJudged < Declarative::Carrier
        attribute :ecosystem, :lain_interned
        attribute :name, :lain_interned
        attribute :version, :lain_interned
        attribute :previous
        attribute :verdict, :lain_interned
        attribute :by, :lain_interned
        attribute :reason, :lain_interned
        attribute :downloads
        attribute :first_published
        attribute :version_published
        attribute :call, :lain_interned
        validates :ecosystem,
                  inclusion: { in: %w[bundler cargo npm], message: "must be a known ecosystem, got %<value>s" }
        validates :name, presence: { message: "must name the package" }
        validates :version, presence: { message: "must name the version" }
        validates :verdict, inclusion: { in: %w[approved parked], message: "must be approved or parked, got %<value>s" }
        validates :by,
                  inclusion: { in: %w[judge reviewer bypass human lain],
                               message: "must be a known answerer, got %<value>s" }
        reasons = %w[popular reviewed young unread private mismatch malformed doubtful asked answered gone]
        validates :reason, inclusion: { in: reasons,
                                        message: "must be a known reason, got %<value>s" }
        validates :call, presence: { message: "must name the call that changed the lockfile" }
      end
    end

    # A package a lockfile change brought in, and what was decided about it: the answerer, the reason, and the
    # registry facts it read, nil for one it could not. Dates are the registry's own ISO 8601 text.
    DependencyJudged = Data.define(:ecosystem, :name, :version, :previous, :verdict, :by, :reason, :downloads,
                                   :first_published, :version_published, :call) do
      include Journalable

      def initialize(ecosystem:, name:, version:, verdict:, by:, reason:, call:, previous: nil, downloads: nil,
                     first_published: nil, version_published: nil)
        settled = Carriers::DependencyJudged.settle!(ecosystem:, name:, version:, previous:, verdict:, by:, reason:,
                                                     downloads:, first_published:, version_published:, call:)
        super(**settled, **settled.slice(:ecosystem, :verdict, :by, :reason).transform_values(&:to_sym),
              **settled.slice(:previous, :first_published, :version_published).transform_values { _1 && -_1.to_s })
      end
    end
  end
end
