# frozen_string_literal: true

module Lain
  module Sandbox
    class Packages
      # What a chat has settled about each change so far, and the notes that tell the model of what still stands. Past
      # {FLOOD} notes of one kind for one lockfile it gives one summary, so a flood of packages is not a flood of
      # notes. Not thread safe: {Packages} holds its lock around every call.
      class Standing
        FLOOD = 5
        SUMMARIES = {
          waiting: "%<count>d dependencies in %<file>s need approval (%<names>s); ask the human before relying on them",
          refused: "%<count>d dependencies in %<file>s were refused (%<names>s): remove them, and do not retry them",
          other: "%<count>d dependencies in %<file>s are not approved (%<names>s): do not rely on them until told"
        }.freeze
        SHOWN = 3
        private_constant :SUMMARIES, :SHOWN

        Entry = Data.define(:state, :file, :name, :kind, :version, :raw, :pin_version, :outside)
        private_constant :Entry

        def initialize = @entries = {}

        # @param key [String]
        # @return [Boolean]
        def key?(key) = @entries.key?(key)

        # @param key [String]
        # @return [Symbol, String, nil] `:judging`, `:approved`, or the note the model is given
        def state(key) = @entries[key]&.state

        # @param key [String]
        # @param change [Changes::Change]
        # @param state [Symbol, String]
        # @param kind [Symbol] `:waiting`, `:refused` or `:other`, which words a summary
        # @return [void]
        def set(key, change, state, kind: :other)
          @entries[key] = Entry.new(state:, file: change.file, name: change.name, kind:,
                                    version: change.version, raw: change.raw || change.name,
                                    pin_version: change.pin&.version, outside: change.outside)
        end

        # @param key [String]
        # @return [void]
        def delete(key) = @entries.delete(key)

        # @param keys [Array<String>] the only ones to keep
        # @return [void]
        def keep(keys) = @entries.keep_if { |key, _| keys.include?(key) }

        # @return [void]
        def drop_judging = @entries.delete_if { |_, entry| entry.state == :judging }

        # @return [Array<Block>] every entry not approved, which a commit or a landing of its lockfile waits on
        def blocking
          @entries.values.reject { _1.state == :approved }.map do |entry|
            Block.new(file: entry.file, name: entry.name, version: entry.version, raw: entry.raw,
                      pin_version: entry.pin_version, outside: entry.outside,
                      state: entry.state == :judging ? :judging : entry.kind)
          end
        end

        # @return [Array<String>]
        def notes
          held = @entries.values.select { _1.state.is_a?(String) }
          held.group_by { [_1.file, _1.kind] }.flat_map do |(file, kind), group|
            group.size > FLOOD ? [summary(kind, file, group)] : group.map(&:state)
          end
        end

        private

        def summary(kind, file, group)
          names = group.first(SHOWN).map(&:name)
          names << "..." if group.size > SHOWN
          format(SUMMARIES.fetch(kind), count: group.size, file:, names: names.join(", "))
        end
      end
    end
  end
end
