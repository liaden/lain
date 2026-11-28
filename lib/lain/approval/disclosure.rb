# frozen_string_literal: true

require "active_support/core_ext/string/inflections"

module Lain
  module Approval
    Disclosure = Data.define(:holdings, :unnameable, :unscanned, :binaries, :digests)

    # What a bash call would reach before it runs: how many sensitive regions
    # each file it reads holds, whether lain could name its files at all, and
    # which reads it did not scan whole. Built by {Middleware::ParsedCommand}
    # at most once per call, so the parked row and the judge read the same
    # facts and no file is read twice.
    #
    # @!attribute [r] holdings
    #   @return [Hash{String => Integer}] each file the call reads, as the row
    #     names it (relative to the session's directory when below it), and its
    #     count, at most {Scanner::CEILING}
    # @!attribute [r] unnameable
    #   @return [Boolean] whether lain could not name the files the call touches
    # @!attribute [r] unscanned
    #   @return [Array<String>] each read lain did not scan whole, named as in holdings: a glob, a
    #     directory or search root, a file past the cap, or one it could not open as a regular file
    # @!attribute [r] binaries
    #   @return [Array<String>] each executable the call reads whose printable text held no known-format
    #     region, named as in holdings; it counts as scanned and clean, so it is never in unscanned
    # @!attribute [r] digests
    #   @return [Hash{String => String, nil}] each file the call reads, by its absolute path, and the digest of the
    #     bytes the scan read; nil for one too large or too binary to scan whole
    class Disclosure
      HOLDS = "%<path>s holds %<count>s sensitive %<noun>s"
      UNNAMEABLE = "lain cannot name the files it touches"
      UNSCANNED = "reads files lain did not scan whole: %<paths>s"
      BINARY = "%<path>s is binary; checked for known key formats only, random-looking tokens were not checked"
      HERE = "."
      RECURSIVE = "/**"

      # Counts the sensitive regions in one file's leading bytes, the lockfile
      # rule applied by the file's name as the classifier reads it.
      class Scanner
        CAP = 256 * 1024
        CEILING = 100
        # Lines are fed in pieces this size, so counting can stop at the ceiling.
        PIECE = 16 * 1024
        # Non-blocking, so a FIFO swapped in after the path was named cannot hold the open.
        OPEN_FLAGS = File::RDONLY | File::NONBLOCK

        # @!attribute [r] regions
        #   @return [Integer, nil] nil when nothing was read
        # @!attribute [r] whole
        #   @return [Boolean] whether every byte was scanned
        # @!attribute [r] binary
        #   @return [Boolean] whether the file is an executable whose printable text held no secret; a count
        #     built without it says text
        # @!attribute [r] digest
        #   @return [String, nil] the digest of the bytes scanned, nil unless they were the whole file as text
        Count = Data.define(:regions, :whole, :binary, :digest) do
          def initialize(regions:, whole:, binary: false, digest: nil) = super
        end

        UNREAD = Count.new(regions: nil, whole: false)

        # A scan of an executable's raw bytes reports noise as secrets, so an executable is judged by its
        # printable runs instead, and is only listed unscanned when those hold no region. It is taken as one
        # only when every test agrees, each a way text can look like a binary; a file that cannot be judged is
        # text, and text appended to a binary is found by the runs scan.
        module Binary
          MAGICS = ["\x7fELF", "\xFE\xED\xFA\xCE", "\xFE\xED\xFA\xCF", "\xCE\xFA\xED\xFE",
                    "\xCF\xFA\xED\xFE"].map { _1.b.freeze }.freeze
          TEXT = "^\t\n\r\x20-\x7e"
          SHARE = 0.5
          STRING = /[\x20-\x7e\t]{8,}/n

          # @param bytes [String] the whole file, read within the cap, tagged binary
          def self.of?(bytes) = magic?(bytes) && !utf8?(bytes) && mostly_binary?(bytes)

          # @return [String] each run of 8 or more printable bytes, one to a line
          def self.strings(bytes) = bytes.scan(STRING).join("\n").force_encoding(Encoding::UTF_8)

          def self.magic?(bytes) = MAGICS.include?(bytes.byteslice(0, 4))

          def self.mostly_binary?(bytes) = bytes.count(TEXT) >= bytes.bytesize * SHARE

          # Tagged and restored in place, so a file at the cap is not copied to be asked.
          def self.utf8?(bytes)
            bytes.force_encoding(Encoding::UTF_8).valid_encoding?
          ensure
            bytes.force_encoding(Encoding::BINARY)
          end
          private_class_method :magic?, :mostly_binary?, :utf8?
        end

        # A replay's file facts record where files are, never what they hold, so
        # over them nothing is opened and no region is counted.
        #
        # @param policy [#file_facts, #checksums?] the session's path policy
        # @return [Scanner, Unscanned]
        def self.over(policy) = policy.file_facts.equal?(FileFacts::LIVE) ? new(policy) : Unscanned

        # The digest a call's whole files name this file by, read as {#call} reads it, so a later read of the same
        # bytes matches the release they were shown under.
        #
        # @param path [String] absolute
        # @return [String, nil] nil past the cap, for a binary, or for anything but a regular file
        def self.whole_digest(path)
          File.open(path, OPEN_FLAGS) { |file| digest_of(leading(file)) if file.stat.file? }
        rescue SystemCallError, IOError
          nil
        end

        # @param file [IO] open on a regular file
        # @return [String] the first bytes a scan reads, one past the cap so an over-cap file shows as one
        def self.leading(file) = file.read(CAP + 1).to_s

        # @param bytes [String] as {.leading} read them
        # @return [String, nil] their digest, nil unless they are the whole file as text
        def self.digest_of(bytes) = (Canonical.digest_bytes(bytes) unless bytes.bytesize > CAP || Binary.of?(bytes))

        # @param classifier [#checksums?] whether a path is a lockfile of checksums
        def initialize(classifier)
          @classifier = classifier
          freeze
        end

        # The descriptor is asked what it is, not the path, so a file swapped
        # between naming and opening is judged as what was opened.
        #
        # @param path [String] absolute
        # @return [Count, nil] nil for a path that names nothing a read could reach
        def call(path)
          File.open(path, OPEN_FLAGS) { |file| counted(path, file) }
        rescue Errno::ENOENT, Errno::ENOTDIR, ArgumentError, EncodingError
          nil
        rescue SystemCallError, IOError
          UNREAD
        end

        private

        def counted(path, file)
          stat = file.stat
          return if stat.chardev?
          return UNREAD unless stat.file?

          bytes = Scanner.leading(file)
          return executable(path, bytes) if Binary.of?(bytes)
          return Count.new(regions: regions(path, bytes.byteslice(0, CAP)), whole: false) if bytes.bytesize > CAP

          Count.new(regions: regions(path, bytes), whole: true, digest: Scanner.digest_of(bytes))
        end

        # No digest, since what was scanned is the printable runs and not the file. Patterns only: symbol names and
        # string tables are high-entropy by construction, so the entropy arm flags a build's own text, and the park
        # text states that random-looking tokens in a binary were not checked.
        def executable(path, bytes)
          found = regions(path, Binary.strings(bytes), detector: :pattern)
          Count.new(regions: found, whole: true, binary: found.zero?)
        end

        def regions(path, text, detector: nil)
          checksums = @classifier.checksums?(path, within: File.dirname(path))
          total = 0
          pieces(text).find { |piece| (total += found(piece, checksums, detector)) >= CEILING }
          [total, CEILING].min
        end

        def found(piece, checksums, detector)
          Middleware::RedactSecretReads::Scan.new(piece, checksums:).regions.count do |region|
            detector.nil? || region.detector == detector
          end
        end

        # Whole lines, so no region is cut unless one line outgrows a piece.
        def pieces(text)
          size = 0
          text.each_line.slice_before { |line| (size += line.bytesize) > PIECE && (size = line.bytesize) }
              .lazy.map(&:join)
        end
      end

      # The scan of a session whose files cannot be read: nothing is a file it can count.
      module Unscanned
        # @param _path [String]
        # @return [nil]
        def self.call(_path) = nil
      end

      # @param named [Shell::Named] the paths the call names
      # @param cwd [String] absolute; the session's directory, a file below it named from there
      # @param scan [#call] `path -> Scanner::Count or nil`, nil for a path that names nothing
      # @param listing [Boolean] the call is {Shell::PureListing}, so it opens none of the files it names
      # @return [Disclosure]
      def self.of(named, cwd:, scan:, listing: false)
        read = listing ? [] : named.paths.reject { _1.written || _1.guess || _1.directory }
        files, bulk = read.partition { _1.pattern.nil? }
        counts = counted(files, scan)
        new(holdings: held(counts, cwd), unnameable: named.opaque?, unscanned: unscanned(bulk, counts, cwd),
            binaries: binaries(counts, cwd), digests: digests(counts))
      end

      # @param context [Object, nil]
      # @return [Disclosure] the context's, or {NONE}
      def self.in(context) = context.respond_to?(:disclosure) ? context.disclosure : NONE

      def self.held(counts, cwd)
        counts.reject { |_, count| count.regions.nil? }.to_h { |path, count| [shown(path, cwd), count.regions] }
      end

      def self.counted(files, scan)
        files.map(&:resolved).uniq.filter_map { |path| scan.call(path)&.then { [path, _1] } }
      end

      def self.digests(counts) = counts.to_h { |path, count| [path, count.digest] }

      def self.binaries(counts, cwd) = counts.select { |_, count| count.binary }.map { |path, _| shown(path, cwd) }

      def self.unscanned(bulk, counts, cwd)
        partial = counts.reject { |_, count| count.whole }.map(&:first)
        [*bulk.map { root(_1) }, *partial].map { shown(_1, cwd) }
      end

      # A search reads below its root, so the root is what it names; a glob is named as written.
      def self.root(path) = path.pattern.end_with?(RECURSIVE) ? path.resolved : path.pattern

      def self.shown(path, cwd)
        return path if cwd == File::SEPARATOR
        return HERE if path == cwd

        below = cwd.end_with?(File::SEPARATOR) ? cwd : "#{cwd}#{File::SEPARATOR}"
        path.start_with?(below) ? path.delete_prefix(below) : path
      end
      private_class_method :held, :counted, :digests, :binaries, :unscanned, :root, :shown

      # Above {NONE}, which is built through it.
      def names(list) = Ractor.make_shareable(list.map { -_1.to_s }.uniq)
      private :names

      def initialize(holdings:, unnameable:, unscanned: [], binaries: [], digests: {})
        super(holdings: Ractor.make_shareable(holdings.to_h { |path, count| [-path.to_s, Integer(count)] }),
              unnameable: unnameable == true, unscanned: names(unscanned), binaries: names(binaries),
              digests: Ractor.make_shareable(digests.to_h { |path, digest| [-path.to_s, digest&.then { -_1.to_s }] }))
      end

      NONE = new(holdings: {}, unnameable: false)

      # @return [Boolean] whether a file it reads holds a region, or what it reads is not wholly known
      def secret_bearing? = holds_secrets? || unnameable || unscanned.any?

      # @return [Boolean] whether a file it reads holds a region: all an automatic allow is contained for, since
      #   a read lain could not name or scan whole is most of a build or a commit
      def holds_secrets? = holdings.values.any?(&:positive?)

      # All or nothing, so a release built from it never covers a call that read anything lain did not see whole.
      #
      # @return [Array<Array(String, String)>] each file it reads, absolute, with its digest; empty unless every
      #   file was named and scanned whole
      def whole_files
        return [] if unnameable || unscanned.any? || digests.empty? || digests.value?(nil)

        digests.to_a.freeze
      end

      # @return [Array<Parked::Queue::Reason>] lain's own words, each path inspected
      def notes
        [*held_notes,
         *binary_notes,
         *(Parked::Queue::Reason.own(UNNAMEABLE) if unnameable),
         *(Parked::Queue::Reason.own(format(UNSCANNED, paths: unscanned.map(&:inspect).join(", "))) if unscanned.any?)]
      end

      private

      def held_notes
        holdings.select { _2.positive? }.map { |path, count| Parked::Queue::Reason.own(held_note(path, count)) }
      end

      def binary_notes = binaries.map { |path| Parked::Queue::Reason.own(format(BINARY, path: path.inspect)) }

      def held_note(path, count)
        shown = count >= Scanner::CEILING ? "#{count} or more" : count.to_s
        format(HOLDS, path: path.inspect, count: shown, noun: "region".pluralize(count))
      end
    end
  end
end
