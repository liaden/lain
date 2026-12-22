# frozen_string_literal: true

module Lain
  module Sandbox
    class NestedRepos
      # The text of a git config with every setting that names a program, an include or a working tree elsewhere
      # taken out, by the lists below. A line this cannot place goes too, and so does every entry under a header it
      # cannot place, since git may read what this cannot.
      #
      # A setting the config held before is left, when it is given as one of `held`: what is taken out is what the
      # call added or changed.
      class Config
        # Sections and keys whose value is a program to run, a file to include, or a working tree elsewhere; matched
        # case-insensitively, as git does. A partial clone fetches a missing object on read, so what a fetch runs or
        # reaches through counts as well.
        SECTIONS = %w[include includeif pager filter difftool mergetool gpg credential protocol url].freeze
        KEYS = %w[pager fsmonitor external textconv command process clean smudge driver program editor hookspath
                  sshcommand askpass gitproxy alternaterefscommand packobjectshook difffilter cmd helper worktree
                  showsignature partialclone promisor uploadpack receivepack vcs].freeze
        BLANK = /\A\s*(?:[#;].*)?\z/
        ENTRY = /\A\s*([A-Za-z][A-Za-z0-9-]*)\s*(?:=.*)?\z/
        # git reads a value ending in a backslash on into the next line, which a reading line by line cannot place.
        CONTINUED = /\\\s*\z/
        UNREADABLE = "a line git could read as config"
        HEADER = /\A\s*\[\s*([A-Za-z0-9.-]+)(?:\s+"((?:[^"\\\n]|\\.)*)")?\s*\](?:\s*[#;].*)?\s*\z/
        Entry = Data.define(:lines, :key)

        # @param text [String] a config file's bytes
        # @param held [Array<Array>] {#signatures} of the settings that stay
        def initialize(text, held: [])
          @held = held.dup
          @section = nil
          @unplaced = false
          @header = nil
          @entry = nil
          @kept = []
          @removed = []
          @signatures = []
          text.b.each_line { |line| take(line) }
        end

        # @return [String]
        def trimmed = @kept.join

        # @return [Array<String>] the settings taken out, as written and qualified by their section; a line that
        #   could not be placed is named once
        def removed = @removed.uniq

        # @return [Array<Array>] one for each setting that names a program, kept or not, which a later {Config} is
        #   given as `held`
        attr_reader :signatures

        private

        def take(line)
          @entry ? continue_entry(line) : start(line)
        end

        def start(line)
          text = line.chomp
          header = text.match(HEADER)
          entry = text.match(ENTRY)
          if text.match?(BLANK) then @kept << line
          elsif header then open_section(header, line)
          else begin_entry(line, entry && entry[1])
          end
        end

        def open_section(match, line)
          @unplaced = false
          @section = [match[1], match[2]]
          @header = nil
          dangerous_section? ? @header = line : @kept << line
        end

        def begin_entry(line, key)
          @entry = Entry.new(lines: [line], key:)
          close_entry unless line.chomp.match?(CONTINUED)
        end

        def continue_entry(line)
          @entry.lines << line
          close_entry unless line.chomp.match?(CONTINUED)
        end

        def close_entry
          entry = @entry
          @entry = nil
          entry.key ? judge(entry) : judge_unplaced(entry)
        end

        def judge(entry)
          return if @unplaced

          dangerous = KEYS.include?(entry.key.downcase) || dangerous_section?
          dangerous ? stays?(entry, qualified(entry.key)) : @kept.concat(entry.lines)
        end

        def judge_unplaced(entry)
          @unplaced = true unless stays?(entry, UNREADABLE)
        end

        # @return [Boolean] whether the setting stays
        def stays?(entry, name)
          signature = [*@section, entry.lines.join.strip]
          @signatures << signature
          held = @held.index(signature)
          return kept_entry?(entry, held) if held

          @removed << name
          false
        end

        def kept_entry?(entry, held)
          @held.delete_at(held)
          @kept << @header if @header
          @header = nil
          @kept.concat(entry.lines)
          true
        end

        def dangerous_section? = @section && SECTIONS.include?(@section.first.split(".").first.downcase)

        def qualified(key) = [*@section, key].compact.join(".").force_encoding(Encoding::UTF_8).scrub
      end
    end
  end
end
