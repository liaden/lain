# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Lain
  module Isolation
    # Whether git's built-in conversions alone stand between a file and its blob, asked of git in a git dir lain
    # made, so nothing the repository's config names can run, whatever it names by then. Every driver configured is
    # made required and empty there: a path that chooses one fails the whole answer, rather than being read as if
    # no driver had converted it.
    #
    # A child chooses the attributes git reads, so git's word is not enough. The bytes must also come to the blob by
    # nothing but line endings, the text inside `$Id$` and strict UTF-16, which is all this can hide: an encoding
    # that reads 2 spellings as 1 letter, or drops a byte order mark, comes to it by no such way and is left raw.
    class Conversion
      SCRATCH_ENV = { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
                      "GIT_ATTR_NOSYSTEM" => "1" }.freeze
      PINS = ["core.attributesFile=/dev/null", "core.safecrlf=false"].freeze
      KEPT = %w[core.autocrlf core.eol].freeze
      DRIVER = /\Afilter\.(.*)\.(?:clean|smudge|process)\z/mn
      OFF = { "clean" => "", "smudge" => "", "process" => "", "required" => "true" }.freeze
      IDENT = /\$Id:[^\n$]*\$/n
      WIDE = [Encoding::UTF_16LE, Encoding::UTF_16BE].freeze
      UNQUOTED = /[^\x20-\x21\x23-\x5b\x5d-\x7e]/n
      FORMAT = "[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat = %s\n"
      private_constant :SCRATCH_ENV, :PINS, :KEPT, :DRIVER, :OFF, :IDENT, :WIDE, :UNQUOTED, :FORMAT

      # @param settings [Array<Array(String, String)>] the config keys {SealedGit} listed, in git's order
      # @param format [String] the repository's object format
      # @param top [String] the working tree
      # @yieldparam words [Array<String>] a git command, to be run with `env:`, `pins:` and `input:`
      def initialize(settings, format:, top:, &launch)
        @settings = settings
        @format = format
        @top = top
        @launch = launch
      end

      # @return [Array<String>] each driver the config names
      def drivers = @settings.filter_map { |key, _| key[DRIVER, 1] }.uniq

      # @param entries [Array<Changes::Entry>]
      # @return [Boolean] whether every one is its blob, converted
      def settles?(entries)
        return false unless entries.all? { bounded?(_1) }

        shell = asked("hash-object", "--stdin-paths", input: entries.map { "#{quoted(_1.name)}\n" }.join)
        Shell::Out.ok?(shell) && shell.stdout.split == entries.map(&:blob)
      end

      # @param names [Array<String>]
      # @return [Array<String>] those whose attributes choose a configured driver
      def driven(names)
        return [] if names.empty?

        shell = asked("check-attr", "-z", "--stdin", "filter", input: names.join("\0"))
        answers = Shell::Out.ok?(shell) ? shell.stdout.b.split("\0").each_slice(3).to_a : []
        answers.filter_map { |name, _, driver| name if drivers.include?(driver) }
      end

      private

      def asked(*words, input:)
        Dir.mktmpdir("lain-conversion") do |dir|
          %w[objects refs].each { Dir.mkdir(File.join(dir, _1)) }
          File.write(File.join(dir, "HEAD"), "ref: refs/heads/none\n")
          File.write(File.join(dir, "config"), format(FORMAT, @format))
          @launch.call(["-C", @top, *words], env: env(dir), pins: [*PINS, *kept], input:)
        end
      end

      def env(dir)
        off = drivers.product(OFF.to_a).each_with_index.flat_map do |(driver, (key, value)), index|
          [["GIT_CONFIG_KEY_#{index}", "filter.".b + driver + ".#{key}".b], ["GIT_CONFIG_VALUE_#{index}", value]]
        end
        place = { "GIT_DIR" => dir, "GIT_COMMON_DIR" => dir, "GIT_WORK_TREE" => @top,
                  "GIT_INDEX_FILE" => File.join(dir, "index") }
        { **SCRATCH_ENV, **place, "GIT_CONFIG_COUNT" => (off.size / 2).to_s, **off.to_h }
      end

      def kept = @settings.to_h.slice(*KEPT).map { |key, value| "#{key}=#{value || "true"}" }

      # As git quotes a path, which is how a line can hold any name.
      def quoted(name) = "\"#{name.b.gsub(UNQUOTED) { |byte| format("\\%03o", byte.ord) }}\""

      def bounded?(entry)
        bytes = Changes.bytes(@top, entry.name) or return false

        texts(bytes).product([false, true], [false, true]).any? do |text, eol, ident|
          text = text.gsub("\r\n".b, "\n".b) if eol
          text = text.gsub(IDENT, "$Id$".b) if ident
          Changes.id(text, entry.blob.size) == entry.blob
        end
      end

      def texts(bytes)
        wide = WIDE.map { bytes.dup.force_encoding(_1) }.select(&:valid_encoding?)
        [bytes, *wide.map { _1.encode(Encoding::UTF_8).b }]
      end
    end
  end
end
