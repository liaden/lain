# frozen_string_literal: true

module Lain
  # A digest a person typed, taken the way every prefix matcher must: hex after an optional FULL scheme.
  # A bare or partial scheme names no hex, so it cannot match every digest through the scheme string.
  module DigestPrefix
    SCHEME = -"#{Canonical::DIGEST_ALGORITHM}:"
    HEX = /\A[0-9a-f]+\z/

    # @return [String, nil] the hex part of a typed prefix, nil unless it is 1 or more lowercase hex characters
    def self.hex(text)
      hex = text.to_s.delete_prefix(SCHEME)
      hex if hex.match?(HEX)
    end

    # @return [Boolean] false when hex(text) is nil, else whether digest, scheme removed, starts with it
    def self.match?(digest, text)
      hex = hex(text)
      !hex.nil? && bare(digest).start_with?(hex)
    end

    # @return [String] the digest without its scheme
    def self.bare(digest) = digest.to_s.delete_prefix(SCHEME)
  end
end
