# frozen_string_literal: true

require "pathname"

module Lain
  module Isolation
    class Worktree
      # Which repository a worktree lain cut belongs to, recorded beside the tree when it was cut. A child writes
      # its own `.git` pointer, and may write the admin dir it names, so neither can say which repository lain's
      # git should read; the record stands outside both.
      #
      # A record that is absent is a tree lain did not register. One that is there and cannot be believed, for any
      # reason, is a tampered tree: read as absent, it would send git back to the pointer.
      class Registration
        # A path a record's lines cannot hold.
        class Unrecordable < Error; end

        RECORD = ".worktree"

        # The directories of a lease root that hold trees of their own; a lease is named by a hash, so none is one.
        GROUPS = [[], [RETAINED], %w[verify], %w[children], ["children", RETAINED]].freeze

        CHECKS = { read?: "the record %<record>s cannot be read",
                   whole?: "%<path>s is not a directory",
                   pointed?: "%<path>s/.git is not the pointer lain registered",
                   named_back?: "%<admin>s does not name %<path>s back",
                   shared?: "%<admin>s does not name its repository",
                   unconfigured?: "%<admin>s holds a config.worktree its repository does not" }.freeze
        HEAD = %r{\A(?:ref: (?=refs/))?(\h{40}|\h{64}|refs/[\w./-]+)\z}n
        private_constant :GROUPS, :CHECKS, :HEAD

        # @param path [String] a worktree
        # @return [String] its record
        def self.record(path) = File.join(File.dirname(path), ".#{File.basename(path)}#{RECORD}")

        # @param path [String] a worktree just cut
        # @param common [String] its repository's common git dir
        # @param admin [String] the admin dir git gave it
        # @raise [Unrecordable]
        def self.write(path, common:, admin:)
          recordable!(path, common, admin)
          AtomicFile.write(record(path), "#{common}\n#{admin}\n", mode: 0o600)
        end

        # @param paths [Array<String>]
        # @raise [Unrecordable] for one no line can hold
        def self.recordable!(*paths)
          odd = paths.find { _1.match?(/[\r\n]/n) }
          raise Unrecordable, "#{odd.inspect} holds a line break" if odd
        end

        # @param path [String]
        # @return [Registration, nil] the one recorded for exactly that worktree
        def self.at(path)
          path = File.expand_path(path)
          return unless laid_out?(path)

          File.lstat(record(path))
          new(path:, lines: lines(record(path)))
        rescue Errno::ENOENT, Errno::ENOTDIR
          nil
        rescue SystemCallError
          new(path:, lines: [])
        end

        # @param root [String] a lease root
        # @return [Array<Registration>] every one recorded under it
        def self.under(root)
          GROUPS.flat_map { |group| Dir.glob(File.join(root, *group, ".*#{RECORD}")) }
                .map { File.join(File.dirname(_1), File.basename(_1, RECORD).delete_prefix(".")) }
                .filter_map { at(_1) }
        end

        # Read as written first, so a link a call made inside the tree cannot lead out of it.
        #
        # @param dir [String] any directory
        # @return [Registration, nil] the one whose worktree holds `dir`
        def self.enclosing(dir)
          [File.expand_path(dir), Paths.resolved(dir)].uniq.lazy.filter_map { holding(_1) }.first
        end

        def self.holding(dir)
          return unless Clone::Guard.inside_container?(dir)

          Pathname(dir).ascend.lazy.filter_map { at(_1.to_s) }.first
        end
        private_class_method :holding

        # A record a child plants inside its own tree is at no such place.
        #
        # @param path [String]
        # @return [Boolean] whether lain puts trees of its own there
        def self.laid_out?(path)
          base = Clone::Guard.container
          container = [base, Paths.resolved(base)].find { Landing.under?(path, _1) }
          return false if container.nil?

          _key, *group, name = Pathname(path).relative_path_from(container).each_filename.to_a
          !name.nil? && GROUPS.include?(group)
        rescue ::Lain::Error
          false
        end

        # A FIFO or a device in the record's place is not opened.
        def self.lines(record)
          stat = File.lstat(record)
          return [] unless stat.file? && stat.owned?

          File.binread(record).force_encoding(Encoding::UTF_8).lines(chomp: true)
        end
        private_class_method :lines

        # @return [String] the worktree
        attr_reader :path

        # @return [String] its admin dir, or "" when the record cannot be read
        attr_reader :admin

        def initialize(path:, lines:)
          @path = path
          @read = lines.size == 2 && lines.none?(&:empty?)
          @common, @admin = @read ? lines : ["", ""]
        end

        # @return [Hash] the environment that holds a git to this worktree and its repository
        def env = { "GIT_DIR" => @admin, "GIT_COMMON_DIR" => @common, "GIT_WORK_TREE" => @path }

        # @return [String] why lain runs no git there, or "" when nothing stops it
        def refusal
          found = mismatch
          found.empty? ? "" : Tampered.refusal(found, @path)
        end

        # @return [String] what no longer matches, or ""
        def mismatch
          failed = CHECKS.find { |check, _| !send(check) }
          failed ? format(failed.last, path: @path, admin: @admin, record: self.class.record(@path)) : ""
        end

        # Read in process and as data: which commit a tampered tree stands on must not take a git to learn.
        #
        # @return [String] the commit or ref the admin dir's HEAD holds, or "" when there is none to read
        def recorded_head
          head = File.join(@admin, "HEAD")
          return "" unless @read && real?(head)

          File.binread(head).chomp[HEAD, 1].to_s
        rescue SystemCallError
          ""
        end

        private

        def read? = @read

        def whole? = real?(@path, :directory?)

        def pointed? = real?(dot_git) && same?(GitPointer.target(dot_git).to_s, @admin)

        def named_back? = real?(@admin, :directory?) && same?(named("gitdir"), dot_git)

        def shared? = same?(named("commondir"), @common)

        # `worktree add` copies the repository's own, so only a copy that still matches was not written since. One
        # changed between this and the command it precedes is read: the pins and the raw compare outrank it, but a
        # command that writes a tree would run a filter or merge driver it names. A boxed arm keeps the admin dir's
        # config read-only, so only the arms with no box are open to it.
        def unconfigured?
          own = File.join(@admin, "config.worktree")
          return true unless File.exist?(own) || File.symlink?(own)

          given = File.join(@common, "config.worktree")
          real?(own) && real?(given) && File.binread(own) == File.binread(given)
        rescue SystemCallError
          false
        end

        # The path an admin dir's file holds, which under `worktree.useRelativePaths` is relative to that dir.
        def named(file)
          held = File.join(@admin, file)
          real?(held) ? File.expand_path(File.binread(held).chomp, @admin) : ""
        rescue SystemCallError, ArgumentError
          ""
        end

        # Resolved but for the last component, so a link standing in for the pointer itself is not followed.
        def same?(one, other)
          spelled(one) == spelled(other)
        rescue SystemCallError, ArgumentError
          false
        end

        def spelled(path) = File.join(File.realpath(File.dirname(path)), File.basename(path)).b

        def dot_git = File.join(@path, ".git")

        def real?(path, kind = :file?)
          File.lstat(path).public_send(kind)
        rescue SystemCallError
          false
        end
      end
    end
  end
end
