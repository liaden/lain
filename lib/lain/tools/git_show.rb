# frozen_string_literal: true

require "pathname"

module Lain
  module Tools
    # Reads one file, or a short log, from a ref the checkout's repository
    # reaches, so a reviewer can see what another branch holds without a
    # shell. Git is spawned with an argv and never a command string, which
    # keeps it tier 1.
    #
    # A blob is refused or windowed as read_file refuses or windows a file,
    # under a ceiling of the same size. Its path is judged at the same
    # boundary as read_file's: the gate and the secret mask both know this
    # tool by its `path` field.
    #
    # An object store borrowing from an alternate can lend a ref another
    # repository's objects, so every call is refused while one is configured.
    # The one alternate allowed is the one lain made: a clone lease reads its
    # upstream's objects and holds no refs, so inside one the ref and the blob
    # are read in the upstream lain's record names, and that upstream is
    # checked for alternates in turn.
    class GitShow < Tool
      BOUND = Tool::Bounds::Artifact.new(limit: Tool::Bounds::CEILINGS.fetch("git_show"))
      MAX_LOG = 50
      DEFAULT_LOG = 10
      TIMEOUT = 10
      # The oneline shape, spelled out so a config's `format.pretty` cannot change it.
      ONELINE = "--format=%h %s"
      CHECK = "--batch-check=%(objectname) %(objecttype) %(objectsize)"

      # A ref, and either a path in it or a log count; offset and limit window the path's blob.
      class Input < Tool::Input
        field :ref, :string, required: true,
                             description: "A branch, tag or commit sha this repository reaches, for example spike/m0."
        field :path, :string,
              description: "A file in that ref, relative to your working directory. Omit it for the ref's log."
        field :log, :integer,
              description: "How many commits of the ref's oneline log to return, at most #{MAX_LOG}. " \
                           "Defaults to #{DEFAULT_LOG} when path is omitted."
        field :offset, :integer, description: "With path: 1-based line number to start reading at."
        field :limit, :integer, description: "With path: maximum number of lines to return, counting from offset."

        validates :log, numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: MAX_LOG },
                        allow_nil: true
        validates :offset, :limit, numericality: {
          greater_than_or_equal_to: 1, less_than_or_equal_to: ReadFile::MAX_LINE_NUMBER
        }, allow_nil: true
        validate :one_mode

        private

        def one_mode
          errors.add(:base, "git_show takes a path or log, not both") if path && log
          errors.add(:base, "offset and limit window a path, so they need one") if path.nil? && (offset || limit)
        end
      end

      input_model Input

      # A refusal the model can act on, raised inside a call and answered as an error result.
      class Refusal < Error; end

      def name = "git_show"

      def description
        "Reads a file as another ref holds it, or that ref's oneline log, without touching the checkout. " \
          "Pass ref and path for the file; pass ref and log for the last log commits (at most #{MAX_LOG}). " \
          "A file is read as read_file reads one: whole by default, or one window with offset and limit, " \
          "refused rather than truncated over #{BOUND.limit} bytes, and gated or masked as read_file " \
          "is for the same path."
      end

      def rerunnable? = true
      def side_effects? = false

      protected

      def perform(input, invocation)
        git = Repository.at(session_of(invocation).worker_env.cwd)
        commit = git.commit(input.ref)
        answer = input.path ? blob(git, commit, input) : log(git, commit, input.log || DEFAULT_LOG)
        git.unborrowed!
        answer
      rescue Refusal, Shell::Out::Timeout => e
        Tool::Result.error(e.message)
      rescue SystemCallError, IOError => e
        Tool::Result.error("git_show could not run git: #{e.message}")
      ensure
        git&.close
      end

      private

      def log(git, commit, count)
        text, ok = git.run("log", "--no-color", "--no-show-signature", "--no-decorate", ONELINE, "-n", count.to_s,
                           commit, "--")
        raise Refusal, "git log failed for #{commit}" unless ok
        return Tool::Result.ok(text) if BOUND.admits?(text.bytesize)

        BOUND.refusal(subject: "the log of #{commit}", size: text.bytesize,
                      narrower: ["ask for fewer commits with a smaller log"])
      end

      def blob(git, commit, input)
        subject = "#{input.ref}:#{input.path}"
        oid, size = object(git, commit, input)
        text = windowed?(input) ? Window.new(input, subject).read(git, oid) : whole(git, oid, size, subject)
        text.is_a?(Tool::Result) ? text : utf8(text, subject)
      end

      def object(git, commit, input)
        named!(input.path)
        found, = git.run("cat-file", CHECK, input: "#{git.object_name(commit, input.path)}\n")
        oid, type, size = found.split
        raise Refusal, "#{input.ref} does not hold #{input.path}" if type.nil? || type == "missing"
        raise Refusal, "#{input.path} is a #{type} in #{input.ref}, not a file" unless type == "blob"

        [oid, Integer(size)]
      end

      # One lookup per line of git's stdin, so a line break would ask a second question; and git reads
      # `<sha>:.//etc/passwd` as the repository's own etc/passwd, not the file the boundary judged.
      def named!(path)
        raise Refusal, "the path holds a NUL, which no file name holds: #{path.inspect}" if path.include?("\0")
        raise Refusal, "the path holds a line break: #{path.inspect}" if path.include?("\n")
        raise Refusal, "path must be relative to your working directory: #{path}" if path.start_with?(File::SEPARATOR)
      end

      def windowed?(input) = !(input.limit.nil? && (input.offset.nil? || input.offset == 1))

      def whole(git, oid, size, subject)
        return BOUND.refusal(subject:, size:, narrower: [Window.pieces]) unless BOUND.admits?(size)

        text, ok = git.run("cat-file", "blob", oid)
        raise Refusal, "git could not read #{subject}" unless ok

        text
      end

      def utf8(text, subject)
        text = text.dup.force_encoding(Encoding::UTF_8)
        return Tool::Result.ok(text) if text.valid_encoding?

        Tool::Result.error("#{subject} is not valid UTF-8, so its contents cannot be recorded as part of this " \
                           "conversation")
      end

      # `limit` lines from 1-based `offset` of a blob, streamed so a large one
      # costs the ceiling and not the blob. A line over the ceiling ends the
      # walk, since no window can hold it.
      class Window
        def self.pieces
          "read it in pieces with git_show's offset and limit, each under #{BOUND.limit} bytes"
        end

        def initialize(input, subject)
          @offset = input.offset || 1
          @limit = input.limit
          @subject = subject
        end

        def read(git, oid)
          answer, whole = git.stream("cat-file", "blob", oid) do |io|
            io.set_encoding(Encoding::BINARY)
            served(*walk(io.each_line(BOUND.limit + 1).lazy.drop(@offset - 1)))
          end
          raise Refusal, "git could not read #{@subject}" unless whole

          answer
        end

        private

        # Stops at the first line that carries the served bytes past the
        # ceiling. The one line pulled past `limit` only says the blob goes on,
        # so it is not charged.
        def walk(lines)
          lines = lines.take(@limit + 1) if @limit
          size = 0
          count = 0
          taken = lines.take_while do |line|
            (size <= BOUND.limit).tap do
              size += line.bytesize if @limit.nil? || count < @limit
              count += 1
            end
          end
          [taken.to_a, size]
        end

        def served(lines, size)
          seen = @limit ? lines.first(@limit) : lines
          return refused(seen, size) unless BOUND.admits?(size)

          text = seen.join
          complete = (@limit.nil? || lines.size <= @limit) && @offset == 1
          complete ? text : "#{terminated(text)}... window only: #{covered(seen.size)} of #{@subject}"
        end

        def refused(seen, size)
          BOUND.refusal(subject: "the window over #{covered(seen.size)} of #{@subject}", size:,
                        narrower: ["narrow the window with a smaller limit or a later offset"])
        end

        def covered(count)
          count.zero? ? "no lines at or after line #{@offset}" : "lines #{@offset}-#{@offset + count - 1}"
        end

        def terminated(text) = text.empty? || text.end_with?("\n") ? text : "#{text}\n"
      end
    end
  end
end
