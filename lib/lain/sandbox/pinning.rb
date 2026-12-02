# frozen_string_literal: true

module Lain
  module Sandbox
    Pinning = Data.define(:breaches)

    # Judges a bwrap argv by one rule: a mount beneath a directory bound writable stays where it was put only while
    # no directory between them can be renamed. A mountpoint cannot be, so each one between must be a mount of the
    # same argv, or lie where nothing can be renamed. A mount a wider writable bind later covers is as good as moved.
    #
    # Every path is judged twice, as it is spelled and where it lands on the disk, and a breach of either is one: a
    # link between is a name a command can replace, and one above the writable directory hides what is beneath it.
    class Pinning
      # What is raised before a launch. Its message is a sentence a model can act on, and `template` and `words` are
      # that sentence for a caller that names paths its own way.
      class Refused < Error
        # @return [String]
        attr_reader :template
        # @return [Hash{Symbol => String}] what the template is filled with, but for its paths
        attr_reader :words
        # @return [Hash{Symbol => String}] the paths it is filled with
        attr_reader :paths

        # @param template [String]
        # @param paths [Hash{Symbol => String}]
        # @param words [Hash{Symbol => String}]
        def initialize(template, paths: {}, **words)
          @template = template
          @paths = paths
          @words = words
          super(format(template, **words, **paths.transform_values { Utf8.escaped(_1) }))
        end
      end

      # An argv this cannot place every mount of.
      class Unreadable < Refused
        # @param why [String]
        def initialize(why) = super(UNPLACED, why: Utf8.escaped(why))

        # @return [String] what a record of the refusal names
        def subject = words.fetch(:why)
      end

      # What a destination is beneath, or the destination, is not what it has to be.
      class Moved < Refused
        # @param dest [String]
        # @param path [String] which is not what it has to be
        # @param found [String] what it is
        def initialize(dest:, path:, found:) = super(STRAYED, found:, paths: { dest:, path: })

        # @return [String] what a record of the refusal names
        def subject = Utf8.legible(paths.fetch(:path))
      end

      STRAYED = "REFUSED by the sandbox, not a transient error: it mounts over %<dest>s, and %<path>s %<found>s, so " \
                "that mount could land somewhere else. Nothing ran, and every call will be refused until it is put " \
                "back or the link is removed; then calls run again. Put back what was there or remove the link, or " \
                "stop and tell the human which path it is."
      UNPLACED = "REFUSED by the sandbox, not a transient error: lain cannot tell what this call's sandbox would " \
                 "mount, since %<why>s. Nothing ran, and retrying will be refused again. Stop and tell the human, " \
                 "then wait for the answer."
      NEVER = ->(_dest) { false }

      # A bind that is `lost`, its source not there, is left out by bwrap or stops it, so nothing is made for it.
      Breach = Data.define(:dest, :beneath, :lost, :buried_by) do
        # @return [Array<String>] each name above the destination that a command can rename, the nearest first
        def loose = beneath.loose

        # @return [Array<String>] the host's directories on the way to the destination
        def steps = beneath.steps

        # @return [String, nil] the host's path the destination is mounted at
        def last = beneath.entry(dest)

        # @return [String]
        def to_s
          return "#{dest} is covered by the writable #{buried_by} mounted after it" if buried_by

          "#{dest} is beneath #{loose.join(", ")}, which a command can rename"
        end
      end

      # @param argv [Array<String>] a whole argv; what runs before bwrap and the command it runs are not read
      # @param facts [#symlink?, #readlink, #exist?] the disk
      # @return [Pinning]
      # @raise [Unreadable]
      def self.of(argv, facts: Seen.new) = ruling(Words.new(argv, facts:).mounts, facts)

      # Refuses an argv whose mounts would not land where it says: what a command moved or swapped for a link before
      # this is caught, and what one running at the same time swaps between this and the mount is not.
      #
      # @param argv [Array<String>] as {.of} takes it
      # @param linked [#call] whether a destination may itself be a link, to something that is there
      # @return [void]
      # @raise [Moved]
      # @raise [Unreadable]
      def self.check(argv, linked: NEVER)
        facts = Seen.new
        real = Real.new(facts)
        found = breaches(Words.new(argv, facts:).mounts, real)
        way = Way.new(facts)
        real.masked.each { way.refuse_dangling(_1) }
        found.each { |breach| way.check(breach, linked:) unless breach.buried_by }
        nil
      end

      # @param path [String] made, with each directory above it that is not there, through no link
      # @param beneath [String] the writable directory that holds it
      # @return [void]
      # @raise [Moved]
      # @raise [SystemCallError]
      def self.make(path, beneath:)
        base, named = [beneath, path].map { Steps.clean(_1.b) }
        Way.new(Seen.new).make([*Steps.between(base, named), named])
      end

      def self.ruling(mounts, facts) = new(breaches: Ractor.make_shareable(breaches(mounts, Real.new(facts))))

      # Nearly every argv meets no link, and is then judged once.
      def self.breaches(mounts, real)
        spelled = mounts.map(&:spelled)
        landed = mounts.map { real.land(_1) }
        found = Table.new.breaches(spelled)
        spelled.each_index.all? { spelled[_1].equal?(landed[_1]) } ? found : found | Table.new.breaches(landed)
      end
      private_class_method :ruling, :breaches

      # @return [Boolean]
      def ok? = breaches.empty?
    end
  end
end
