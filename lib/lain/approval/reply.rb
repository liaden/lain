# frozen_string_literal: true

module Lain
  module Approval
    # The one grammar for a human's reply: a verdict word, then an optional
    # note. A word the grammar does not know is {Unrecognised}, never a deny,
    # so the caller asks again instead of guessing consent or refusal.
    module Reply
      Unrecognised = Data.define(:text)

      WORDS = {
        Verdict::Approve => %w[approved approve yes y],
        Verdict::Deny => %w[denied deny nope nah no n],
        Verdict::Hold => %w[hold wait stop]
      }.freeze

      # An approval is the one reading nobody may guess into, so it takes only a
      # full stop or exclamation marks as a tail and a note only after a comma,
      # colon or dash. A deny or hold may be looser: a stray reading costs less.
      # Punctuation separates a looser note only when space follows it or it
      # touches the word, so "n ./build" keeps its path.
      LOOSE = { tail: "[[:punct:]]*", separator: "[[:punct:]]\\s*|\\s+(?:[[:punct:]]\\s+)?" }.freeze

      GRAMMAR = {
        Verdict::Approve => { tail: "\\.?|!*|[,:\\-]\\s*", separator: "\\s*[,:\\-]\\s*" },
        Verdict::Deny => LOOSE,
        Verdict::Hold => LOOSE
      }.freeze

      PATTERNS = GRAMMAR.to_h do |kind, grammar|
        words = WORDS.fetch(kind).join("|")
        [kind, /\A\s*(?:#{words})(?:(?:#{grammar[:tail]})\s*\z|(?:#{grammar[:separator]})(?<note>\S.*))/mi]
      end.freeze

      # The approval words then once, under an approval's strict tail, so a note can never widen or narrow a scope.
      ONCE_WORD = "once"
      ONCE = WORDS.fetch(Verdict::Approve).join("|").then do |words|
        /\A\s*(?:#{words})\s+#{ONCE_WORD}(?:(?:#{GRAMMAR.dig(Verdict::Approve, :tail)})\s*\z|
         (?:#{GRAMMAR.dig(Verdict::Approve, :separator)})(?<note>\S.*))/mix
      end
      # @param line [String]
      # @param scope [Boolean] whether the asker offers the once answer; where it does not, "y once" is unrecognised
      # @return [Verdict::Approve, Verdict::Hold, Verdict::Deny, Unrecognised]
      def self.parse(line, scope: false)
        text = line.to_s
        verdict = (scope && once(text)) || plain(text)
        verdict || Unrecognised.new(text: text.dup.freeze)
      end

      # @param verdict [Verdict::Approve, Verdict::Hold, Verdict::Deny]
      # @return [String] the normal form {parse} reads back to an equal verdict, offering the answer it chose
      def self.render(verdict)
        word = verdict.once? ? "#{WORDS.fetch(Verdict::Approve).first} #{ONCE_WORD}" : WORDS.fetch(verdict.class).first
        verdict.note ? "#{word}, #{verdict.note}" : word
      end

      def self.once(text)
        ONCE.match(text)&.then { Verdict::Approve.new(note: _1[:note], scope: :once) }
      end

      def self.plain(text)
        kind, match = PATTERNS.lazy.map { |k, pattern| [k, pattern.match(text)] }.find { _2 }
        kind&.new(note: match[:note])
      end
      private_class_method :once, :plain
    end
  end
end
