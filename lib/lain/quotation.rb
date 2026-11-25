# frozen_string_literal: true

module Lain
  # Text a prompt quotes but did not write: a note, a reply, an earlier agent's words. None has a bound where
  # it was written, so every quote is cut at a limit the caller names, and says it was cut and from how much.
  module Quotation
    module_function

    # @param text [#to_s]
    # @param limit [Integer] the most characters quoted
    # @return [String] each line behind `> `, then a note when it was cut
    def block(text, limit:)
      text = text.to_s
      quote = text[0, limit].lines.map { "> #{_1}".rstrip }.join("\n")
      return quote unless text.size > limit

      "#{quote}\n\nThe quote is cut at #{limit} of its #{text.size} characters."
    end

    # @param text [#to_s]
    # @param limit [Integer] the most characters kept
    # @return [String] the text on one line, with a note when it was cut
    def line(text, limit:)
      folded = text.to_s.split.join(" ")
      return folded unless folded.size > limit

      "#{folded[0, limit]} (cut at #{limit} of its #{folded.size} characters)"
    end

    # @param section [String] a whole section, already built from bounded parts
    # @param limit [Integer] the most characters kept
    # @return [String] the section, cut with a note when it is longer
    def capped(section, limit:)
      return section unless section.size > limit

      "#{section[0, limit]}\n\nThis section is cut at #{limit} of its #{section.size} characters."
    end
  end
end
