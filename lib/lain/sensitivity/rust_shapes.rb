# frozen_string_literal: true

require "strscan"

module Lain
  class Sensitivity
    # Every shape {Regions} scans, translated from Onigmo into the dialect fancy-regex reads and
    # compiled into 1 {Ext::Regions} set. The set is built on first use and kept: eager load runs
    # every class body on every boot, and most sessions never scan a file.
    #
    # The translation is narrow on purpose. It knows what the shapes use, and refuses any other
    # Onigmo feature by the shape's name rather than guessing what fancy-regex would make of it.
    #
    # The decision rules that judge a scan's matches are translated the same way and compiled once
    # into 1 {Ext::Regions::Decider}, so the Ruby constants stay the one statement of each rule.
    module RustShapes
      # A shape uses an Onigmo feature the translation does not carry.
      class Untranslatable < Lain::Error; end

      SHAPES = Regions::CONTENT_SHAPES.merge(
        %w[TOKEN PEM_PUBLIC OPENSSH_PUBLIC CHECKSUM_FIELD INTEGRITY_FIELD OBJECT_ID_FIELD NODE_ID_FIELD
           ASSET_NAME_FIELD ASSET_URL_FIELD FORGE_OBJECT_URL GIST_URL]
          .to_h { [_1, Regions.const_get(_1)] }
      ).freeze
      NAMES = SHAPES.keys.freeze
      # The shapes no match of which can cross a newline, so a line one cannot finish is over-masked
      # alone. A shape left off over-masks to the end of the text instead: the safe side.
      SINGLE_LINE = (NAMES - ["pem private key block", "credential assignment", "toml assignment",
                              "quoted password key", "credential literal assignment", "PEM_PUBLIC"]).freeze
      # The shapes Ruby still reads match by match: the entropy arm, the public keys and the fields.
      UNJUDGED = NAMES.each_index.reject { Regions::CONTENT_SHAPES.key?(NAMES[_1]) }.freeze

      # The literals each shape's matches always hold, at least 1 of them, ASCII case-insensitively. A
      # shape runs only on a text holding 1, and one with none listed runs on every text: `TOKEN`
      # because the unhinted entropy arm stays ungated, and `CHECKSUM_FIELD` because its alternatives
      # share no fixed literal.
      LITERALS = {
        "openai-style api key" => %w[sk-],
        "aws access key id" => %w[AKIA],
        "pem private key block" => ["-----BEGIN"],
        "github token" => %w[ghp_ gho_ ghu_ ghs_ ghr_ github_pat_],
        "stripe key" => %w[sk_live_ sk_test_ rk_live_ rk_test_ whsec_],
        "slack token" => %w[xoxa- xoxb- xoxp- xoxo- xoxs- xoxr-],
        "jwt" => %w[eyJ],
        **CredentialPatterns::ISSUER_PREFIXES,
        "credential assignment" => %w[pass secret api_key api-key apikey token],
        "dotenv assignment" => %w[=],
        "toml assignment" => %w[=],
        "yaml assignment" => %w[:],
        "netrc password" => %w[password],
        "pgpass entry" => %w[:],
        "htpasswd hash" => %w[:],
        "msmtprc password" => %w[password],
        "quoted password key" => %w[pass pwd],
        "url credentials" => %w[://],
        "bearer header" => %w[bearer],
        "suffixed password key" => %w[pass],
        "mysql password flag" => %w[mysql mariadb],
        "credential literal assignment" => %w[pass secret api_key api-key apikey token],
        "password variable assignment" => %w[passwd= password= _pwd=],
        "PEM_PUBLIC" => ["-----BEGIN"],
        "OPENSSH_PUBLIC" => %w[AAAA],
        "INTEGRITY_FIELD" => %w[sha1-],
        "OBJECT_ID_FIELD" => %w[_id $oid],
        "NODE_ID_FIELD" => %w[id"],
        "ASSET_NAME_FIELD" => %w[name"],
        "ASSET_URL_FIELD" => %w[url"],
        "FORGE_OBJECT_URL" => %w[github. gitlab. bitbucket. codeberg. huggingface.],
        "GIST_URL" => %w[gist.github.]
      }.each_value(&:freeze).freeze

      # Every detect reads the set, so threads can meet a cold one together; each would compile its own.
      COMPILING = Mutex.new
      private_constant :COMPILING

      class << self
        # @return [Ext::Regions::Set] every one of {SHAPES}, indexed as {names} lists them
        def compiled = @compiled || COMPILING.synchronize { @compiled ||= compile(SHAPES, LITERALS) }

        # @return [Ext::Regions::Decider] the decision over a scan of {compiled}, and the entropy judgements
        def decider = @decider || COMPILING.synchronize { @decider ||= Decision.compile }

        # @return [Array<String>] the shape names, at the indexes a scan reports
        def names = NAMES

        # @return [Array<Integer>] the indexes of the shapes no decision judges
        def unjudged = UNJUDGED

        # @param name [String]
        # @return [Boolean] whether no match of the shape can cross a newline
        def single_line?(name) = SINGLE_LINE.include?(name)

        # @param shapes [Hash{String => Regexp}]
        # @param literals [Hash{String => Array<String>}] by shape name; a shape left out runs on every text
        # @return [Ext::Regions::Set]
        # @raise [Untranslatable] naming the first shape that uses a feature the translation lacks
        def compile(shapes, literals = {})
          Ext::Regions.compile(shapes.map do |name, regexp|
            [name, Translation.new(name, regexp).source, single_line?(name), literals.fetch(name, [])]
          end)
        end
      end

      # The rules {Ext::Regions::Decider} judges a scan's matches and a token by, gathered from the
      # constants that state them.
      module Decision
        module_function

        # @return [Ext::Regions::Decider]
        def compile = Ext::Regions.decider(NAMES.map { role(_1) }, rules, bars)

        def role(name)
          return "unjudged" unless Regions::CONTENT_SHAPES.key?(name)
          return Regions::REFERENCE_CHECKED.include?(name) ? "checked value" : "value" if Regions::VALUED.include?(name)

          Regions::VALUE_GATED_ONLY.include?(name) ? "shaped match" : "match"
        end

        def rules
          listed = { "assignment" => Regions::ASSIGNMENTS, "issuer" => Regions::ISSUER_FIXED,
                     "hinted class" => Entropy::HINTED_CLASSES }
          single = {
            "reference" => Regions::REFERENCE_VALUE, "name hint" => Regions::NAME_HINT,
            "key suffix" => Regions::KEY_SUFFIX, "key value" => Regions::KEY_VALUE,
            "secret naming" => Regions::SECRET_NAMING, "ordinary value" => Regions::ORDINARY_VALUE,
            "substance" => Regions::ALPHANUMERIC_RUN, "call value" => Regions::CALL_VALUE,
            "hex" => Entropy::HEX, "base64" => Entropy::BASE64, "word segment" => Entropy::WORD_SEGMENT,
            "real word" => Entropy::REAL_WORD, "camel piece" => Entropy::CAMEL_PIECE,
            "identifier run" => Entropy::IDENTIFIER_RUN, "word hex" => Entropy::WORD_HEX,
            "tmpname" => Entropy::TMPNAME, "digest hex" => Entropy::DIGEST_HEX, "hinted hex" => Entropy::HINTED_HEX
          }
          entries = listed.to_a + single.map { |key, regexp| [key, [regexp]] } +
                    Entropy::CONTENT_ADDRESSED.map { ["content addressed", _1] }
          entries.map { |key, regexps| [key, regexps.map { Translation.new(key, _1).source }] }
        end

        def bars
          { "hex_entropy" => Entropy::HEX_ENTROPY, "hex_length" => Entropy::HEX_LENGTH,
            "base64_entropy" => Entropy::BASE64_ENTROPY, "base64_length" => Entropy::BASE64_LENGTH,
            "substance_length" => CredentialPatterns::SUBSTANCE_LENGTH,
            "identifier_words" => Entropy::IDENTIFIER_WORDS, "identifier_word_length" => Entropy::IDENTIFIER_WORD_LENGTH,
            "identifier_digit_share" => Entropy::IDENTIFIER_DIGIT_SHARE,
            "hinted_length" => Entropy::HINTED_LENGTH, "hinted_entropy" => Entropy::HINTED_ENTROPY,
            "hinted_hex_entropy" => Entropy::HINTED_HEX_ENTROPY }
        end
      end
      private_constant :Decision

      # 1 Ruby regex in the Rust dialect. Line anchors are always multiline in Ruby, so `m` is always
      # on; Ruby's `m` is Rust's `s`. Extended mode is resolved here, by dropping its whitespace and
      # comments, so a space inside a class stays the literal Ruby reads it as.
      class Translation
        HEX = "0-9a-fA-F"
        # Letters fancy-regex reads as Onigmo does, over ASCII bytes.
        CLASS_ESCAPES = %w[w W s S d D n r t f v x].freeze
        ESCAPES = (CLASS_ESCAPES + %w[b B A z] + ("1".."9").to_a).freeze
        REWRITTEN = { "h" => "[#{HEX}]", "H" => "[^#{HEX}]", "Z" => "(?=\\n?\\z)" }.freeze
        REWRITTEN_IN_CLASS = { "h" => HEX, "H" => "[^#{HEX}]" }.freeze
        PLAIN_GROUP = /\(\?(?:<[=!]|[=!>:])/
        NAMED_GROUP = /\(\?<([A-Za-z_]\w*)>/
        FLAG_GROUP = /\(\?([imx]*)(?:-([imx]*))?([:)])/

        # @param name [String] the shape, for a refusal
        # @param regexp [Regexp]
        def initialize(name, regexp)
          @name = name
          @regexp = regexp
        end

        # @return [String]
        # @raise [Untranslatable]
        def source
          @scanner = StringScanner.new(@regexp.source)
          @names = Hash.new(0)
          @backrefs = []
          @extended = [@regexp.options.anybits?(Regexp::EXTENDED)]
          body = +""
          body << token until @scanner.eos?
          refuse("a backreference to a repeated name") if @backrefs.any? { @names[_1] > 1 }
          "#{prefix}#{body}"
        end

        private

        def prefix
          flags = "m"
          flags += "i" if @regexp.options.anybits?(Regexp::IGNORECASE)
          flags += "s" if @regexp.options.anybits?(Regexp::MULTILINE)
          "(?#{flags})"
        end

        def token
          return "" if @extended.last && skipped_extended?
          return escape if @scanner.scan("\\")
          return character_class if @scanner.scan("[")
          return group if @scanner.check(/\(/)
          return close if @scanner.scan(")")

          refuse("a possessive quantifier") if @scanner.check(/[*+?}]\+/)
          @scanner.getch
        end

        def skipped_extended? = !@scanner.scan(/\s+|#[^\n]*/).nil?

        def escape
          letter = @scanner.getch
          return backref if letter == "k"

          REWRITTEN.fetch(letter) { allowed_escape(letter, ESCAPES) }
        end

        def backref
          refuse("a backreference that is not \\k<name>") unless @scanner.scan(/<([A-Za-z_]\w*)>/)
          @backrefs << @scanner[1]
          "\\k<#{@scanner[1]}>"
        end

        def character_class
          out = +"["
          out << "^" if @scanner.scan("^")
          out << "\\]" if @scanner.scan("]")
          depth = 1
          until depth.zero?
            refuse("an unclosed class") if @scanner.eos?
            piece, depth = class_piece(depth)
            out << piece
          end
          out
        end

        def class_piece(depth)
          return [class_escape, depth] if @scanner.scan("\\")
          return ["[", depth + 1] if @scanner.scan("[")
          return ["]", depth - 1] if @scanner.scan("]")

          [@scanner.getch, depth]
        end

        def class_escape
          letter = @scanner.getch
          REWRITTEN_IN_CLASS.fetch(letter) { allowed_escape(letter, CLASS_ESCAPES) }
        end

        def allowed_escape(letter, letters)
          refuse("the escape \\#{letter}") if letter.nil? || (letter.match?(/[[:alnum:]]/) && !letters.include?(letter))
          "\\#{letter}"
        end

        def group
          return opened(@scanner.matched) if @scanner.scan(PLAIN_GROUP)
          return opened(counted(@scanner[1])) if @scanner.scan(NAMED_GROUP)
          return flagged if @scanner.scan(FLAG_GROUP)
          return opened(@scanner.matched) if @scanner.scan(/\((?!\?)/)

          refuse("the group #{@scanner.peek(3)}")
        end

        def opened(text)
          @extended.push(@extended.last)
          text
        end

        def close
          refuse("an unbalanced )") if @extended.size == 1
          @extended.pop
          ")"
        end

        def counted(name)
          @names[name] += 1
          "(?<#{name}>"
        end

        def flagged
          on = @scanner[1]
          off = @scanner[2].to_s
          ending = @scanner[3]
          extended = (@extended.last || on.include?("x")) && !off.include?("x")
          rust = flags(on, off)
          return inline(extended, rust) if ending == ")"

          @extended.push(extended)
          rust.empty? ? "(?:" : "(?#{rust}:"
        end

        def inline(extended, rust)
          @extended[-1] = extended
          rust.empty? ? "" : "(?#{rust})"
        end

        def flags(on, off)
          rust_on, rust_off = [on, off].map { _1.delete("x").tr("m", "s") }
          rust_off.empty? ? rust_on : "#{rust_on}-#{rust_off}"
        end

        def refuse(feature)
          raise Untranslatable, "shape #{@name.inspect} uses #{feature}, which the Rust scan does not carry"
        end
      end
      private_constant :Translation
    end
  end
end
