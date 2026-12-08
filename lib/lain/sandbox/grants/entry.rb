# frozen_string_literal: true

module Lain
  module Sandbox
    class Grants
      Entry = Data.define(:id, :kind, :subject, :requester, :at, :by)

      # One thing a project was granted, as its file holds it. The subject is bare: a {Leave}'s `host:crates.io` is the
      # kind `host` and the subject `crates.io`. A host has 1 spelling, so a revoke of it is of every way it is written.
      class Entry
        WORD = /\A[\w-]+\z/
        KIND = /\A[a-z_]+\z/
        # Refuses control, format, private-use and unassigned characters, those drawn as nothing, the braille blank,
        # every separator but single spaces inside, and a run of over 4 marks. Letters that look alike are not refused.
        HIDDEN = /[\p{Cc}\p{Cf}\p{Co}\p{Cn}\p{Default_Ignorable_Code_Point}\u2800]/
        LINE = /\A(?! )(?!.* {2})(?!.*\p{M}{5})(?:(?!#{HIDDEN})\P{Z}| )+(?<! )\z/
        # 1 to 65535, with no leading zero.
        PORT = /[1-9]\d{0,3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5]/
        # Its letters are spelled out, since a class under `i` also takes letters that fold to these.
        HOST = /\A[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*(?:\.|:#{PORT})?\z/
        HOSTED = :host
        MAIN = Requester.main.name

        # @param fields [Hash{String=>Object}] one line of the file
        # @return [Entry, nil] nil for a line that is no grant
        def self.read(fields)
          new(**fields.slice(*members.map(&:to_s)).transform_keys(&:to_sym))
        rescue ArgumentError
          nil
        end

        # @param value [Object]
        # @return [Boolean] whether a line could name a grant by it
        def self.id?(value) = value.is_a?(String) && value.valid_encoding? && WORD.match?(value)

        # @param id [String]
        # @param kind [Symbol, String]
        # @param subject [String]
        # @param requester [Requester, String] who asked, kept by name
        # @param at [String]
        # @param by [String] who answered
        # @raise [ArgumentError] for a member the file could not hold as 1 line and read back
        def initialize(id:, kind:, subject:, requester:, at:, by:)
          kind = checked(:kind, kind, KIND, Symbol)
          super(id: checked(:id, id, WORD), kind: kind.to_sym, subject: named(kind.to_sym, subject),
                at: checked(:at, at, LINE), requester: -Requester.of(requester).name, by: checked(:by, by, WORD))
        end

        # @param kind [Symbol, String]
        # @param subject [String]
        # @param requester [Requester, String] compared by name; the chat's own agent is above every child
        # @return [Boolean]
        def covers?(kind, subject, requester)
          thing?(kind, subject) && at_or_above?(Requester.of(requester).name)
        end

        # @param kind [Symbol, String]
        # @param subject [String]
        # @param requester [Requester, String] compared by name, and the chat's own agent is no child
        # @return [Boolean] whether it was granted to this requester itself
        def of?(kind, subject, requester) = thing?(kind, subject) && self.requester == Requester.of(requester).name

        # @param other [Entry]
        # @return [Boolean] whether both grant 1 thing to 1 requester
        def same_grant?(other) = with(id: other.id, at: other.at, by: other.by) == other

        # @return [Hash{Symbol=>Object}] the line the file holds
        def to_journal = to_h

        private

        def at_or_above?(name) = [MAIN, name].include?(requester)

        def named(kind, subject)
          subject = checked(:subject, subject, kind == HOSTED ? HOST : LINE)
          if subject.start_with?(Subject.new(kind:, name: "").to_s)
            raise ArgumentError, "subject must not repeat its kind: #{subject.inspect}"
          end

          kind == HOSTED ? -SeenHosts.normalize(subject) : subject
        end

        def thing?(kind, subject)
          self.kind == kind.to_sym && subject.is_a?(String) && self.subject == spelled(subject)
        end

        # As bytes, so that only ASCII folds and bytes that are not text are no host rather than a fault.
        def spelled(subject) = kind == HOSTED ? SeenHosts.normalize(subject.b) : subject

        def checked(name, value, shape, *also)
          text = text(name, value.to_s) if [String, *also].any? { value.is_a?(_1) }
          return -text if text && shape.match?(text)

          raise ArgumentError, "a grant's #{name} cannot be #{value.inspect}"
        end

        # Only bytes tagged as no text are taken for UTF-8: another encoding's, retagged, would be another subject.
        def text(name, value)
          case value.encoding
          when Encoding::UTF_8, Encoding::BINARY then return value.dup.force_encoding(Encoding::UTF_8)
          when Encoding::US_ASCII then return value.encode(Encoding::UTF_8) if value.ascii_only?
          end

          raise ArgumentError, "a grant's #{name} cannot be #{value.encoding}"
        end
      end
    end
  end
end
