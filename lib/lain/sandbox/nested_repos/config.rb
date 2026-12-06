# frozen_string_literal: true

module Lain
  module Sandbox
    class NestedRepos
      # The text of a git config with every setting that names a program, an include or a working tree elsewhere
      # taken out, by the same lists the approval rule reads a repository by. A line this cannot place goes too, and
      # so does every entry under a header it cannot place, since git may read what this cannot.
      #
      # A setting the config held before is left, when it is given as one of `held`: what is taken out is what the
      # call added or changed.
      class Config
        Repository = Approval::ComposedTerm::Repository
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
          entry = text.match(Repository::ENTRY)
          if text.match?(Repository::BLANK) then @kept << line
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
          close_entry unless line.chomp.match?(Repository::CONTINUED)
        end

        def continue_entry(line)
          @entry.lines << line
          close_entry unless line.chomp.match?(Repository::CONTINUED)
        end

        def close_entry
          entry = @entry
          @entry = nil
          entry.key ? judge(entry) : judge_unplaced(entry)
        end

        def judge(entry)
          return if @unplaced

          dangerous = Repository::KEYS.include?(entry.key.downcase) || dangerous_section?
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

        def dangerous_section? = @section && Repository::SECTIONS.include?(@section.first.split(".").first.downcase)

        def qualified(key) = [*@section, key].compact.join(".").force_encoding(Encoding::UTF_8).scrub
      end
    end
  end
end
