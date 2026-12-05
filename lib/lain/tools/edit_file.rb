# frozen_string_literal: true

module Lain
  module Tools
    # Structured, direct-Ruby `str_replace` edit, no subprocess -- the model
    # has no command string to interpolate, which is why a MUTATING operation
    # is still lowest-risk done as a structured call rather than shelled out to
    # `sed`/`patch`.
    #
    # The read-before-write contract is the point of this tool: `perform` never
    # runs unless {Lain::Session#read?} already says `path` was read on the
    # chain this call runs on, enforced by {Tool::Contracts} rather than an `if`
    # inside `#perform` -- the invariant is STRUCTURAL, not merely hoped for.
    #
    # Occurrences are counted with overlap ("aa" occurs twice in "aaa"), so
    # "exactly once" means what the model reads it to mean.
    class EditFile < Tool
      include Tool::FileTarget
      include Tool::JournalsWrites

      # The wire shape: the path to edit, the exact text to find, and its
      # replacement.
      class Input < Tool::Input
        field :path, :string, description: "Path to the file to edit.", required: true
        field :old_string, :string, description: "Exact text to replace. Must occur exactly once in the file.",
                                    required: true
        field :new_string, :string, description: "Text to replace old_string with.", required: true
      end

      input_model Input

      # Resolved exactly as {#perform} resolves it, so a message names the path
      # that would have been written rather than whatever spelling the model
      # sent. {Tool::Contracts} asks this AS the tool, which is what puts
      # {Tool::FileTarget}'s private resolver in its reach.
      SUBJECT = ->(input, invocation) { target(invocation, input.path) }
      private_constant :SUBJECT

      # THREE contracts, not one, because {Lain::Session} answers three
      # different refusals and a single message could only name one of them.
      #
      # ORDER IS DECLARATION ORDER, and it matters: a masked read is ALSO a
      # partial one, and a partial read is ALSO not a complete one, so the
      # narrowest cause must be tested FIRST or every masked file would be
      # refused as though it had merely been windowed, or never been read.
      # That wrong message is not cosmetic: a model told "path was never read
      # this session" about a file it just read re-reads it, gets the same
      # masked projection, is refused identically, and LOOPS.
      #
      # This message names NO remedy, because there is none within the session
      # and every softer wording tried so far was false. "A human must release
      # those regions" is false in both halves -- a re-read never re-asks
      # anybody, since {Middleware::RedactSecretReads} remembers the decline,
      # and a human who releases every region out of band still leaves this
      # refusal standing, because the masked set is add-only by
      # {Lain::Session::ReadSet}'s design. A model given any hint of a move
      # takes it, and here every move is a loop.
      requires("%<subject>s was read only in part this session -- sensitive regions were masked out of " \
               "what you saw, so editing it would clobber bytes you never read. Nothing in this session " \
               "will lift that, and re-reading will not: report it and do something else",
               subject: SUBJECT) do |input, invocation|
        !session_of(invocation).withheld?(Session::Withheld::Source.file(target(invocation, input.path)))
      end

      # The mirror image of the one above: here the missing bytes are missing
      # because the MODEL asked for a window, so the refusal does name a
      # remedy and the remedy is real -- windows over one version of the file
      # add up, so reading the lines it has not seen upgrades this path.
      #
      # It is also what keeps a bound on the unwindowed read survivable: a file
      # too large to read in one go is still reachable and still editable
      # through windows. {Tools::WriteFile} is not the escape hatch -- its
      # overwrite contract asks {Lain::Session#read?} too.
      # Before the partial read, since windows short of a line over the ceiling
      # are a partial read that more windows cannot finish. Only a file that
      # was not read in full pays for the scan.
      requires("%<subject>s was never read in full in this conversation's current history, and cannot be: it " \
               "holds a line over the #{ReadFile::LINE_LIMIT} bytes read_file serves in one line, which no read " \
               "covers -- #{ReadFile::BASH_EDIT}",
               subject: SUBJECT) do |input, invocation|
        path = target(invocation, input.path)
        session_of(invocation).read?(path) || !ReadFile.uncoverable?(path)
      end

      requires("only part of %<subject>s was read in this conversation's current history -- the windows you " \
               "read do not cover every line of one version of the file, so editing it would clobber lines you " \
               "never saw. Windows add up: read the lines you have not seen with offset and limit, or " \
               "the whole file again if it changed, then edit",
               subject: SUBJECT) do |input, invocation|
        !session_of(invocation).partially_read?(target(invocation, input.path))
      end

      requires("%<subject>s was never read in this conversation's current history",
               subject: SUBJECT) do |input, invocation|
        session_of(invocation).read?(target(invocation, input.path))
      end

      def name = "edit_file"

      def description
        "Replaces old_string with new_string in the file at path. " \
          "old_string must occur exactly once in the file's current contents " \
          "-- zero or multiple occurrences is refused as an error result, " \
          "never a guess. Every line of the file must have been read with " \
          "read_file earlier in this conversation; editing a file that was " \
          "never read is refused, and so is editing one only partly seen. " \
          "Windows add up: offset/limit reads that together cover the whole " \
          "of one version of the file count as a full read. A read undone by a " \
          "rewind no longer counts."
      end

      protected

      def perform(input, invocation)
        path = target(invocation, input.path)
        failing("edit", path) { holding_lease(invocation) { replacing(input, invocation, path) } }
      end

      private

      # A block-form replacement, not `sub(pattern, new_string)`: the two-arg
      # form interpolates `\1`-style back-references out of new_string even
      # though old_string is a literal, so a model-supplied new_string holding
      # a literal backslash-digit would be silently mangled. The block's return
      # value is used verbatim.
      def replacing(input, invocation, path)
        contents = File.read(path)
        occurrences = occurrences_of(input.old_string, contents)
        return Tool::Result.error(ambiguity_message(occurrences, path)) unless occurrences == 1

        session = session_of(invocation).record_pre_image(path) { contents }
        edited = contents.sub(input.old_string) { input.new_string }
        journalled_write(path, edited, invocation) do
          # The read-set entry is refreshed so a later edit_file call still sees
          # this path as read, and the write-set records it as this session's
          # snapshot scope ({Workspace::Snapshot}: write-set only, the documented
          # bash gap).
          session.record_read(path, tool_use_id: invocation&.tool_use_id).record_write(path, wrote: edited)
          show_edit(invocation, path, input)
          Tool::Result.ok("replaced 1 occurrence of old_string in #{path}")
        end
      end

      # Masked as whole text, then cut, so a secret is never left half-cut.
      def show_edit(invocation, path, input)
        limit = Frontend::Decorators::EditDiff::LIMIT
        removed = shown_lines(input.old_string, invocation)
        added = shown_lines(input.new_string, invocation)
        hidden = [removed.size - limit, 0].max + [added.size - limit, 0].max
        invocation&.channel&.push(Telemetry::EditApplied.new(path:, removed: removed.first(limit),
                                                             added: added.first(limit), hidden:))
      end

      def shown_lines(text, invocation)
        secrets = Sensitivity::Secrets::Source::DEFAULT.for(invocation&.context)
        Sensitivity::TextMask.text(text, secrets:).lines(chomp: true)
                             .map { |line| line.truncate(Telemetry::EditApplied::WIDTH) }
      end

      # `String#scan` counts NON-overlapping matches, which would call "aa" in
      # "aaa" unique and edit on a false premise; walking `index` forward by
      # one counts every window. `take_while` stops at the first nil, so the
      # produce block never sees one.
      def occurrences_of(needle, haystack)
        Enumerator.produce(haystack.index(needle)) { |at| haystack.index(needle, at + 1) }
                  .take_while(&:itself)
                  .size
      end

      def ambiguity_message(occurrences, path)
        "old_string occurs #{occurrences} times in #{path}; it must occur exactly once. " \
          "File left unchanged."
      end
    end
  end
end
