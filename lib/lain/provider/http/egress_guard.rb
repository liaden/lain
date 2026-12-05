# frozen_string_literal: true

require "faraday"

module Lain
  class Provider
    module HTTP
      # Refuses a model request whose body carries a value the run knows to be
      # secret, before any byte of it leaves. Installed on every provider, local
      # ones too, because a loopback endpoint can forward to a hosted model.
      #
      # It refuses only on the narrow set {Sensitivity::Secrets::Egress} names;
      # every other value the masker knows, and every shape the region detector
      # finds, is journaled as a flag and the request is sent.
      #
      # It matches a value's plain spelling only: an encoded, escaped, split or
      # case-changed value passes. It is a tripwire for the value pasted or read
      # back whole, not a boundary.
      #
      # It sits in the configured-middleware seat, like {PriceTierGuard}: inside
      # retry, so every attempt is checked, and before `request :json`, so the
      # body is still the caller's Hash. The user's own configured entries run
      # before it, so it checks the body they hand on. That seat passes an
      # entry's trailing Hash positionally, so this takes Faraday's options Hash.
      #
      # The values are read per request, because one can become known mid-chat.
      # Only the body is scanned: the API key is a known value and rides the
      # headers of every request.
      #
      # The home path, account and host are aliased to placeholders in every
      # string of the body, never refused: a refusal is sticky, and they ride
      # almost every chat. The alias is a pure function of the body, so the
      # cached prefix holds. Refusal reads the body as the caller wrote it, so
      # a secret spelling the account name is still caught.
      class EgressGuard < Faraday::Middleware
        class Refused < Lain::Error; end

        # Raised by a literal source asked before it was bound, which this
        # guard turns into a refusal rather than a request sent unchecked.
        class NotBound < Lain::Error; end

        NOT_READY = "egress guard not ready: the request to %<host>s was refused because the run's secret " \
                    "values were not bound yet"
        KNOWN_SECRET = "the request to %<host>s was not sent: it carries %<count>d known secret value(s)"
        # A position in the request, not a turn number: a compaction or a pin
        # changes what precedes it, though not how far back the head is.
        IN_TURN = "%<refused>s, first in message %<turn>d of %<turns>d in this request (its position here, so " \
                  "after a compaction it is not the turn number). Every later request is refused the same way " \
                  "until /rewind %<back>d moves the chat to before that message"
        OUTSIDE_TURNS = "%<refused>s in %<part>s, which every request repeats. Remove the value from memory or the " \
                        "instructions file, or unset the variable that holds it, then restart the chat"
        DENIED = "egress denied: the request to %<host>s was not sent, because the human did not approve it"

        # Where the digest a human approved rides the request, so a retry of
        # the same request is not asked again and a new request always is:
        # faraday-retry resends the one env it was handed.
        APPROVED = :lain_egress_approved

        # What a flag says of a region whose reason is not a shipped shape name (an over-mask
        # names the scanner's own text), so no name outside the table reaches the record.
        OTHER_SHAPE = "other shape"
        MESSAGES = "the messages"

        # The default hold: it supervises nothing, so a request pays no digest.
        module Unsupervised
          # @return [Boolean] false
          def self.supervises? = false

          # @param _summary [Hash]
          # @return [Boolean] true
          def self.call(_summary) = true
        end

        # The default identity: nothing to alias.
        module Unaliased
          # @param text [String]
          # @return [String] the same text
          def self.alias(text) = text
        end

        # The default known paths: the guard has no session behind it.
        NoPaths = -> { Sensitivity::KnownPaths::NONE }

        # @param literals [#egress] answers a {Sensitivity::Secrets::Egress}; read per request
        # @param journal [#<<] takes each {Telemetry::EgressRefused} and its Flagged sibling
        # @param hold [#supervises?, #call] asked with a summary, never the body, when it supervises
        # @param identity [#alias] turns the home path, account and host into placeholders
        # @param known [#call] answers the {Sensitivity::KnownPaths} the session owns, read per request
        # @return [Array] frozen, the entry the configured-middleware seat takes
        def self.entry(literals:, journal:, hold: Unsupervised, identity: Unaliased, known: NoPaths)
          [self, { literals:, journal:, hold:, identity:, known: }.freeze].freeze
        end

        # @param app [#call] the rest of the stack
        # @param options [Hash] the guard's collaborators, as {.entry} builds them
        # @option options [#egress] :literals answers a {Sensitivity::Secrets::Egress}; read per request
        # @option options [#<<] :journal takes each refusal and flag record
        # @option options [#supervises?, #call] :hold asked with a summary, never the body, when it supervises
        # @option options [#alias] :identity turns the home path, account and host into placeholders
        # @option options [#call] :known answers the {Sensitivity::KnownPaths} the session owns
        def initialize(app, options = {})
          super
          @literals = options.fetch(:literals)
          @journal = options.fetch(:journal)
          @hold = options.fetch(:hold, Unsupervised)
          @identity = options.fetch(:identity, Unaliased)
          @known = options.fetch(:known, NoPaths)
          @spelled = nil
          @refused = Pattern.new
          @flagged = Pattern.new
          @sent = Sent.new
        end

        def call(env)
          inspect_body(env) unless env.body.nil?
          @app.call(env)
        end

        private

        def inspect_body(env)
          host = env.url.host.to_s
          egress = known
          raise Refused, format(NOT_READY, host:) if egress.nil?

          scan = Scan.of(env.body)
          refuse_known(host, scan, egress)
          admit(env, host, aliased_scan(env, scan), egress)
        end

        # A new body, so the caller's is left as written and a retry, which
        # restores it, is aliased again the same way.
        def aliased_scan(env, scan)
          sent = aliased_value(env.body)
          return scan if sent.equal?(env.body)

          env.body = sent
          Scan.of(sent)
        end

        # Answers the very object it was given when nothing in it changed, so
        # a body naming no identity is neither copied nor scanned twice.
        def aliased_value(value)
          case value
          when Hash then kept(value, value.transform_values { aliased_value(_1) }, &:values)
          when Array then kept(value, value.map { aliased_value(_1) }, &:itself)
          when String then (sent = @identity.alias(value)) == value ? value : sent
          else value
          end
        end

        def kept(was, now) = yield(was).zip(yield(now)).all? { |before, after| before.equal?(after) } ? was : now

        def admit(env, host, scan, egress)
          unsent = @sent.unsent(scan.places)
          flagged = @flagged.over(floored(egress.flagged))
          flag(host, unsent.values, flagged)
          hold(env, scan, flagged) if @hold.supervises?
          @sent.remember(unsent.keys)
        end

        def refuse_known(host, scan, egress)
          refused = @refused.over(floored(egress.refused))
          refuse(host, scan, refused) if scan.matches?(refused)
        end

        def known
          @literals.egress
        rescue NotBound
          nil
        end

        # The session's directories as the body names them once aliased, which is how the scan reads it.
        def sent_paths
          owned = @known.call
          return @spelled.last if @spelled&.first.equal?(owned)

          (@spelled = [owned, owned.map { @identity.alias(_1) }]).last
        end

        def floored(values) = values.select { _1.bytesize >= Sensitivity::Literals::FLOOR }

        def refuse(host, scan, pattern)
          found = scan.carried(pattern.values)
          turn = scan.first_turn(pattern)
          @journal << Telemetry::EgressRefused.new(host:, count: found.size, turn:)
          raise Refused, refusal(format(KNOWN_SECRET, host:, count: found.size), scan, turn, pattern)
        end

        def refusal(refused, scan, turn, pattern)
          return format(OUTSIDE_TURNS, refused:, part: scan.part(pattern)) if turn.nil?

          format(IN_TURN, refused:, turn:, turns: scan.turns, back: scan.back(turn))
        end

        # Over what this provider has not sent before only, so a flagged value
        # is told once rather than on every request that resends it.
        def flag(host, places, pattern)
          known = sent_paths
          found = places.map { [_1, Sensitivity::Regions.detect(_1.text, known:)] }
          regions = found.flat_map(&:last)
          values = carried(places.map(&:text).join("\0"), pattern)
          return if (regions.size + values).zero?

          where = located(found, pattern) || places.first
          @journal << Telemetry::EgressRefused::Flagged.new(host:, regions: regions.size, values:, turn: where.turn,
                                                            part: where.part, shapes: shapes(regions),
                                                            arms: Sensitivity::Regions.arms(regions))
        end

        def located(found, pattern) = found.find { |place, here| here.any? || pattern.match?(place.text) }&.first

        # Entropy has no shape to name; the arms carry it.
        def shapes(regions)
          regions.reject { _1.reason == Sensitivity::Regions::ENTROPY_REASON }.map { builtin(_1.reason) }.uniq.sort
        end

        def builtin(reason) = Sensitivity::Regions::CONTENT_SHAPES.key?(reason) ? reason : OTHER_SHAPE

        def carried(text, pattern) = pattern.match?(text) ? pattern.values.count { text.include?(_1) } : 0

        def hold(env, scan, flagged)
          dumped = Canonical.dump(env.body)
          digest = Canonical.digest_bytes(dumped)
          return if env[APPROVED] == digest

          host = env.url.host.to_s
          raise Refused, format(DENIED, host:) unless @hold.call(summary(env, dumped, digest, scan, flagged))

          env[APPROVED] = digest
        end

        # Counted over the whole body rather than what is new, unlike {#flag}:
        # a human asked again about a resent credential must still see it.
        def summary(env, dumped, digest, scan, flagged)
          whole = scan.texts.join("\0")
          { endpoint: "#{env.url.host}#{env.url.path}", bytes: dumped.bytesize, body_digest: digest,
            literal_hits: carried(whole, flagged), flagged: Sensitivity::Regions.detect(whole, known: sent_paths).size }
        end

        # How a set of values is looked for in a text. One `include?` per value
        # reads the text once each, at about 0.18 ms a MB; one alternation reads
        # it once whatever the count, but at 0.4 to 3.7 ms a MB, slowest when the
        # values begin with characters the text is full of. So few values are
        # looked for one by one, and many through the alternation.
        class Pattern
          ONE_BY_ONE = 16

          Compiled = Data.define(:values, :regexp) do
            # @param text [String] binary
            # @return [Boolean]
            def match?(text)
              values.size <= ONE_BY_ONE ? values.any? { text.include?(_1) } : regexp.match?(text)
            end
          end

          def initialize
            @compiled = Compiled.new(values: [].freeze, regexp: Regexp.union)
          end

          # Recompiled only when the values change.
          #
          # @param values [Array<String>]
          # @return [Compiled]
          def over(values)
            compiled = @compiled
            compiled = @compiled = Compiled.new(values: values.freeze, regexp: Regexp.union(values)) \
              unless compiled.values == values
            compiled
          end
        end
        private_constant :Pattern

        # The digests of the texts already sent through this provider, so the
        # region detector reads only what a request adds: every request resends
        # the history, and detection costs about 30 ms a MB (measured 2026-11-10). Least recently sent
        # goes first past {BOUND} texts, a message or the system prompt and
        # tools each; a chat longer than that detects its oldest again.
        class Sent
          BOUND = 16_384

          def initialize
            @digests = {}
            @lock = Mutex.new
          end

          # @param places [Array<Place>]
          # @return [Hash{String=>Place}] digest to the first place holding it, for those not yet sent
          def unsent(places)
            keyed = places.each_with_object({}) { |place, found| found[Ext.blake3_hex(place.text)] ||= place }
            @lock.synchronize { keyed.reject { |digest, _| @digests.key?(digest) && touch(digest) } }
          end

          # Only once the request passed, so a declined one is detected again.
          #
          # @param digests [Array<String>]
          def remember(digests)
            @lock.synchronize do
              digests.each { @digests[_1] = true }
              @digests.shift while @digests.size > BOUND
            end
          end

          private

          def touch(digest)
            @digests[digest] = @digests.delete(digest)
          end
        end
        private_constant :Sent

        # A body's strings as bytes, each message's and each other part's
        # apart, so the first turn carrying a value is found by scanning the
        # messages in order, and a value outside them is named by its part.
        PARTS = { "the system prompt" => %i[system], "the tool schemas" => %i[tools] }.freeze
        private_constant :PARTS

        Place = Data.define(:turn, :part, :text)
        private_constant :Place

        Scan = Data.define(:messages, :calls, :parts) do
          def self.of(body)
            hash = body.is_a?(Hash) ? body.transform_keys(&:to_sym) : { body: }
            named = PARTS.transform_values { |keys| joined(hash.slice(*keys)) }
            rest = joined(hash.except(:messages, *PARTS.values.flatten))
            raw = Array(hash[:messages])
            new(messages: raw.map { joined(_1) }, calls: raw.map { call?(_1) },
                parts: named.merge("the request settings" => rest))
          end

          def self.call?(message)
            content = message.is_a?(Hash) ? message.transform_keys(&:to_sym)[:content] : nil
            Array(content).any? { _1.is_a?(Hash) && _1.transform_keys(&:to_sym)[:type].to_s == "tool_use" }
          end

          # Joined, then relabelled as bytes in place: copying each string to
          # binary first doubled the cost of the pass. Strings whose encodings
          # cannot join take the copying path.
          def self.joined(value)
            found = strings(value)
            found.join("\0").force_encoding(Encoding::BINARY)
          rescue Encoding::CompatibilityError
            found.map(&:b).join("\0")
          end

          def self.strings(value)
            case value
            when Hash then value.flat_map { |key, inner| [*strings(key), *strings(inner)] }
            when Array then value.flat_map { strings(_1) }
            when String then [value]
            when Symbol then [value.name]
            else []
            end
          end

          def matches?(pattern) = texts.any? { pattern.match?(_1) }

          # @return [Array<String>] the known values the body carries
          def carried(values) = values.select { |value| texts.any? { _1.include?(value) } }

          # @return [Integer, nil] 1-based
          def first_turn(pattern) = messages.index { pattern.match?(_1) }&.succ

          # @return [String] the first part outside the messages that matches
          def part(pattern) = parts.find { |_, text| pattern.match?(text) }&.first || "the request settings"

          def turns = messages.size

          # The distance back to the nearest settled head before message
          # `turn`: a head that is a tool call would dangle it.
          # @return [Integer]
          def back(turn)
            head = turn - 1
            head -= 1 while head.positive? && calls[head - 1]
            turns - head
          end

          def texts = [*messages, *parts.values]

          # @return [Array<Place>] messages in order, then the other parts
          def places
            [*messages.each_with_index.map { |text, at| Place.new(turn: at.succ, part: MESSAGES, text:) },
             *parts.map { |part, text| Place.new(turn: nil, part:, text:) }]
          end
        end
        private_constant :Scan
      end
    end
  end
end
