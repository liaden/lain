# frozen_string_literal: true

require "fileutils"

module Lain
  module Tools
    # Structured, direct-Ruby whole-file write, no subprocess -- the same
    # tier-1 reasoning as {ReadFile} and {EditFile}.
    #
    # Its read-before-write contract is NARROWER than {EditFile}'s, which
    # always requires a prior read because it can only mutate a file that
    # already exists. `write_file` also CREATES, and a path that does not exist
    # yet cannot possibly have been read this session -- so the overwrite
    # precondition fires only when `path` already exists on disk. Creating a
    # brand-new file is unconditionally allowed; overwriting still demands the
    # same discipline, so a model cannot blind-clobber a file it never read.
    class WriteFile < Tool
      include Tool::FileTarget
      include Tool::JournalsWrites

      # The wire shape: the path to write, and its full new contents.
      class Input < Tool::Input
        field :path, :string, description: "Path to the file to write.", required: true
        # blank_ok: content="" is a legitimate whole-file write (an empty file,
        # or truncating one to empty) -- see Tool::Input#field. The key stays
        # required in the wire schema; only the blank-VALUE rejection lifts.
        field :content, :string, description: "Full contents to write to the file.", required: true, blank_ok: true
      end

      input_model Input

      # Resolved as {#perform} resolves it -- {Tools::EditFile::SUBJECT}'s
      # reason, mirrored.
      SUBJECT = ->(input, invocation) { target(invocation, input.path) }
      private_constant :SUBJECT

      # The masked case FIRST, and for a harder reason than {EditFile}'s: an
      # edit over a masked file rewrites one span, but a WRITE replaces the
      # whole file with what the model has -- and what the model has is the
      # projection, PLACEHOLDERS INCLUDED. So the secret is not merely
      # clobbered, it is replaced on disk by the literal `<redacted:1>` and
      # gone. That is the destruction {Lain::Session}'s read-set comment names
      # as the reason the masked state exists at all.
      #
      # Deliberately NOT short-circuited by `!File.exist?`, unlike the
      # overwrite guard below: a path that was read is a path that exists, so
      # the create case cannot reach this predicate with a mask recorded, and
      # ordering the exist? test first would only hide that.
      #
      # No remedy named, for {EditFile}'s reason: there is none within the
      # session, and a message that implies one produces a loop.
      requires("%<subject>s was read only in part this session -- sensitive regions were masked out of " \
               "what you saw, so writing it back would replace them with their placeholders. Nothing in " \
               "this session will lift that: report it and do something else",
               subject: SUBJECT) do |input, invocation|
        !session_of(invocation).withheld?(Session::Withheld::Source.file(target(invocation, input.path)))
      end

      # Only an OVERWRITE is guarded: a nonexistent path short-circuits the
      # predicate to true, so first-time creation is never blocked on a read
      # that was impossible to perform. The exist?-then-write is a
      # check-then-act, NOT a lock -- sound for the one-call-at-a-time model
      # this harness runs today, not in general against a concurrent writer.
      # Before the plain refusal, whose remedy -- read it -- cannot work here.
      requires("%<subject>s exists and was never read in full in this conversation's current history, and " \
               "cannot be: it holds a line over the #{ReadFile::LINE_LIMIT} bytes read_file " \
               "serves in one line, which no read covers -- #{ReadFile::BASH_EDIT}",
               subject: SUBJECT) do |input, invocation|
        path = target(invocation, input.path)
        !File.exist?(path) || session_of(invocation).read?(path) || !ReadFile.uncoverable?(path)
      end

      requires("%<subject>s exists and was never read in full in this conversation's current history",
               subject: SUBJECT) do |input, invocation|
        path = target(invocation, input.path)
        !File.exist?(path) || session_of(invocation).read?(path)
      end

      def name = "write_file"

      def description
        "Writes content to the file at path, creating it if it does not " \
          "exist and overwriting it if it does. Creating a new file needs no " \
          "prior read. Overwriting a file that already exists requires " \
          "every line of it was read with read_file earlier in this " \
          "conversation (windows that together cover it count) -- writing " \
          "over a file that was never read is refused, never a silent clobber."
      end

      protected

      def perform(input, invocation)
        holding_lease(invocation) { written(input, invocation) }
      end

      private

      def written(input, invocation)
        path = target(invocation, input.path)
        session = session_of(invocation)
        refusal = make_parents(path, session)
        return Tool::Result.error(refusal) if refusal

        failing("write", path) do
          session.record_pre_image(path) { File.file?(path) ? File.binread(path) : nil }
          journalled_write(path, input.content, invocation) do
            # The session now KNOWS this file's contents, so recording the read
            # lets a following write_file or edit_file see it as read. The
            # write-set mirrors edit_file's ({Workspace::Snapshot}: write-set
            # only, the documented bash gap).
            session.record_read(path, tool_use_id: invocation&.tool_use_id).record_write(path, wrote: input.content)
            Tool::Result.ok("wrote #{input.content.bytesize} bytes to #{path}")
          end
        end
      end

      # Judged where the parent really lands, and made one segment at a time
      # from there, so a link planted between the check and the mkdir is met
      # as an existing entry rather than followed out of the roots.
      def make_parents(path, session)
        parent = File.dirname(path)
        return if File.directory?(parent)

        env = session.worker_env
        return file_refusal(path, nearest_existing(parent)) unless File.directory?(nearest_existing(parent))

        landing = Landing.eventual(parent, cwd: env.cwd, facts: FileFacts::LIVE).first
        refusal = parents_refusal(path, landing, parent, write_bounds(session, env))
        refusal || segments_below(landing).lazy.filter_map { make_segment(path, _1, write_bounds(session, env)) }.first
      rescue SystemCallError, Landing::Dangling
        "could not write #{path}: its directory #{parent} cannot be resolved"
      end

      # The project root stands in for the gate's own when no bounds were cut,
      # since the root is what the gate holds a write to.
      def write_bounds(session, env)
        env.bounds || Sensitivity::Bounds.of(writes: [session.project_root, env.cwd])
      end

      def parents_refusal(path, landing, parent, bounds)
        existing = nearest_existing(landing)
        if File.realpath(existing) != existing
          "could not write #{path}: #{existing} is a link, not the directory it was checked as"
        elsif !bounds.write?(landing)
          "could not write #{path}: its directory #{parent} is outside the roots this agent may write"
        end
      end

      def file_refusal(path, existing) = "could not write #{path}: #{existing} is a file, not a directory"

      def nearest_existing(landing)
        landing.then { |dir| File.exist?(dir) ? dir : nearest_existing(File.dirname(dir)) }
      end

      def segments_below(landing)
        base = nearest_existing(landing)
        landing.delete_prefix(base).split(File::SEPARATOR).reject(&:empty?)
               .each_with_object([base]) { |name, dirs| dirs << File.join(dirs.last, name) }.drop(1)
      end

      # The directory above is looked at again just before each mkdir, since
      # one swapped for a link after the check would take the mkdir with it.
      def make_segment(path, segment, bounds)
        verify_segment(path, File.dirname(segment), bounds) || create_segment(path, segment, bounds)
      end

      def create_segment(path, segment, bounds)
        Dir.mkdir(segment)
        verify_segment(path, segment, bounds)
      rescue Errno::EEXIST
        verify_segment(path, segment, bounds)
      end

      def verify_segment(path, segment, bounds)
        return if !File.symlink?(segment) && File.directory?(segment) && bounds.write?(File.realpath(segment))

        "could not write #{path}: #{segment} is a link or lies outside the roots this agent may write"
      end
    end
  end
end
