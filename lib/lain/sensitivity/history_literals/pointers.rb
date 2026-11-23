# frozen_string_literal: true

require "json"
require "securerandom"
require "fileutils"

module Lain
  class Sensitivity
    class HistoryLiterals
      # What a scan found sensitive, kept so the next launch need not classify
      # every path again: each sensitive history path's blob ids, and which
      # names on disk were sensitive and which ordinary. It never holds a
      # value: the repository's own `.git` already stores the content an id
      # names, and a file on disk is re-read on every launch.
      #
      # An answer is reused only under the same lain source and the same
      # policy digest, since either can change what is sensitive, and
      # classifying reads nothing else.
      class Pointers
        KIND = "history"
        VERSION = 1
        # Files kept per project, the newest first: a chat and a gateway on 1 root hold different
        # policy digests, and a taint moves a chat's.
        KEEP = 4
        # Seconds a temp file may sit before a prune takes it for a crashed write's.
        ABANDONED = 60
        OBJECT_ID = /\A\h{40}(?:\h{24})?\z/

        # The classifier's built-in tables, the walk that reads them, and the lain files classify calls into.
        SOURCES = [*%w[sensitivity.rb landing.rb utf8.rb].map { File.expand_path("../../#{_1}", __dir__) },
                   *Dir.glob(File.expand_path("../**/*.rb", __dir__))].freeze

        # What a history walk found.
        #
        # @!attribute [r] tips
        #   @return [Array<String>] the commit ids the walk started from, sorted
        # @!attribute [r] shallow
        #   @return [String] a digest of the repository's shallow file, since a deepening fetch grows
        #     history behind unmoved tips
        # @!attribute [r] sensitive
        #   @return [Hash{String => Array<String>}] each sensitive history path's blob ids
        History = Data.define(:tips, :shallow, :sensitive) do
          # @param kept [Object] as parsed from the file
          # @return [History, nil] nil when it is not a history this class wrote
          def self.from(kept)
            return unless kept.is_a?(Hash) && Pointers.ids?(kept["tips"]) && kept["shallow"].is_a?(String) &&
                          kept["sensitive"].is_a?(Hash) && kept["sensitive"].each_value.all? { Pointers.ids?(_1) }

            new(tips: kept["tips"], shallow: kept["shallow"], sensitive: kept["sensitive"])
          end

          # @return [Array<String>] every blob id it lists, once each
          def blobs = sensitive.values.flatten.uniq

          # Paths only label the ids, so a name git spells in other bytes is scrubbed.
          #
          # @return [Hash]
          def stored
            { tips:, shallow:, sensitive: sensitive.to_h { |path, ids| [Pointers.utf8(path).scrub, ids.sort] } }
          end
        end

        # How a listing of the files on disk classified, by name relative to the root.
        #
        # @!attribute [r] sensitive
        #   @return [Array<String>] binary
        # @!attribute [r] ordinary
        #   @return [Array<String>] binary
        Disk = Data.define(:sensitive, :ordinary) do
          # @param kept [Object] as parsed from the file
          # @return [Disk, nil] nil when it is not a listing this class wrote
          def self.from(kept)
            names = kept.is_a?(Hash) ? kept.values_at("sensitive", "ordinary") : []
            return unless names.size == 2 && names.all? { |list| list.is_a?(Array) && list.all?(String) }

            new(sensitive: names[0].map(&:b), ordinary: names[1].map(&:b))
          end

          # A name that is not UTF-8 is left out, so the next launch classifies it again.
          #
          # @return [Hash]
          def stored = { sensitive: storable(sensitive), ordinary: storable(ordinary) }

          private

          def storable(names) = names.map { Pointers.utf8(_1) }.select(&:valid_encoding?).sort
        end

        Kept = Data.define(:history, :disk)

        # Both halves; either is nil when a scan could not answer it. Reopened, so {NONE} is the Data
        # class's own constant.
        #
        # @!attribute [r] history
        #   @return [History, nil]
        # @!attribute [r] disk
        #   @return [Disk, nil]
        class Kept
          NONE = new(history: nil, disk: nil)
        end

        # Keeps nothing, for a reader with no state home.
        module None
          # @param _policy [#digest] unread
          # @return [Kept] {Kept::NONE}
          def self.read(_policy) = Kept::NONE

          # @param _policy [#digest] unread
          # @param kept [Kept]
          # @return [Kept] the one given
          def self.write(_policy, kept) = kept
        end

        # @param paths [Paths]
        # @param root [String] the project root
        # @return [Pointers]
        def self.at(paths, root) = new(paths.container(KIND, key: paths.project_hash(root)))

        # Read by each instance built without a stamp, which is once per HistoryLiterals.
        #
        # @param ruby [String] the interpreter, whose `File.fnmatch?` and `Pathname#cleanpath` classify leans on
        # @return [String] a blake3 hex over lain's version, the Ruby and {SOURCES}
        def self.source_stamp(ruby: "#{RUBY_VERSION}p#{RUBY_PATCHLEVEL}")
          Ext.blake3_hex([VERSION, Lain::VERSION, ruby, *SOURCES.map { File.binread(_1) }].join("\0"))
        end

        # The ids are fed to git's stdin, where a line that is not an id could be read as an option.
        #
        # @param ids [Object]
        # @return [Boolean]
        def self.ids?(ids) = ids.is_a?(Array) && ids.all? { _1.is_a?(String) && OBJECT_ID.match?(_1) }

        # @param name [String] bytes
        # @return [String] the same bytes, labelled UTF-8
        def self.utf8(name) = name.dup.force_encoding(Encoding::UTF_8)

        # @param dir [String] absolute; the project's history container
        # @param stamp [String] the lain source the answers were computed by
        def initialize(dir, stamp: self.class.source_stamp)
          @dir = dir
          @stamp = stamp
        end

        # @param policy [#digest] what decided each path
        # @return [Kept] {Kept::NONE} when there is no file, or it was written under another source or policy
        def read(policy)
          kept = JSON.parse(File.read(file(policy)))
          (current?(kept, policy) && parsed(kept)) || Kept::NONE
        rescue SystemCallError, JSON::ParserError
          Kept::NONE
        end

        # Through a temp file renamed into place, since 2 launches can race.
        # A failed write keeps nothing, which only costs the next launch a full scan.
        #
        # @param policy [#digest]
        # @param kept [Kept]
        # @return [Kept] the one given
        def write(policy, kept)
          FileUtils.mkdir_p(@dir, mode: 0o700)
          temp = File.join(@dir, ".#{SecureRandom.hex(8)}")
          File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) { _1.write(serialized(policy, kept)) }
          File.rename(temp, file(policy))
          prune(file(policy))
          kept
        rescue SystemCallError
          FileUtils.rm_f(temp) if temp
          kept
        end

        private

        def file(policy)
          File.join(@dir, "pointers-#{policy.digest.delete_prefix("#{Canonical::DIGEST_ALGORITHM}:")[0, 16]}.json")
        end

        # Another launch may be reading a pruned file; it then only rescans. A temp file older than
        # {ABANDONED} seconds belongs to a write that crashed before its rename.
        def prune(written)
          others = Dir.glob(File.join(@dir, "pointers-*.json")) - [written]
          stale = others.sort_by { File.mtime(_1) }.reverse.drop(KEEP - 1)
          abandoned = Dir.glob(File.join(@dir, ".*"), File::FNM_DOTMATCH).select { abandoned?(_1) }
          FileUtils.rm_f(stale + abandoned)
        rescue SystemCallError
          nil
        end

        def abandoned?(path) = File.file?(path) && Time.now - File.mtime(path) > ABANDONED

        def serialized(policy, kept)
          JSON.generate(version: VERSION, stamp: @stamp, digest: policy.digest,
                        history: kept.history&.stored, disk: kept.disk&.stored)
        end

        def current?(kept, policy)
          kept.is_a?(Hash) && kept.values_at("version", "stamp", "digest") == [VERSION, @stamp, policy.digest]
        end

        # A section present but malformed keeps nothing at all, since the file is then not one this class wrote.
        def parsed(kept)
          history, disk = kept.values_at("history", "disk")
          sections = [history && History.from(history), disk && Disk.from(disk)]
          Kept.new(*sections) if [history, disk].zip(sections).none? { |raw, read| raw && read.nil? }
        end
      end
    end
  end
end
