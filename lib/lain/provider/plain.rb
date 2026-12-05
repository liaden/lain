# frozen_string_literal: true

module Lain
  class Provider
    # What a decoder may let reach the Timeline: it is canonical, so a String that
    # is not valid UTF-8 or a Float that is not finite raises there and ends the loop.
    module Plain
      module_function

      # Finite numbers and valid-UTF-8 strings, String keys included, all the way down.
      def plain?(value)
        case value
        when Hash then value.all? { |key, item| key.is_a?(String) && plain?(key) && plain?(item) }
        when Array then value.all? { |item| plain?(item) }
        when String then value.valid_encoding?
        when Float then value.finite?
        when Integer, true, false, nil then true
        else false
        end
      end

      # A copy with every String repaired and every non-finite Float dropped to nil.
      def scrub(value)
        case value
        when String then value.dup.force_encoding(::Encoding::UTF_8).scrub("�")
        when Hash then value.to_h { |key, item| [scrub(key), scrub(item)] }
        when Array then value.map { |item| scrub(item) }
        when Float then value.finite? ? value : nil
        else value
        end
      end
    end
  end
end
