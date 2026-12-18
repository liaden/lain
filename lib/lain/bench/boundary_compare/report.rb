# frozen_string_literal: true

module Lain
  module Bench
    class BoundaryCompare
      # The comparison read out: for each arm, how many calls of each class it parked, then the arms scored
      # against the labels when there are some. {#to_h} is what `--record` keeps and {.failures} reads back.
      class Report
        CLASSES = ["read", "write", "build", "git local", "git remote", "network", "other"].freeze
        READS = %w[read_file list_files glob grep ast_search file_symbols].freeze
        WRITES = %w[write_file edit_file].freeze
        BUILDERS = %w[cargo bundle rake make npm yarn pnpm go gradle mvn pre-commit rspec rubocop pytest].freeze
        NETWORK = %w[curl wget ssh scp gh nc].freeze
        GIT_REMOTE = %w[push pull fetch clone remote ls-remote].freeze

        NOTE = "the sandbox decision half refuses nothing: what stops a harmful or sensitive call there is the box, " \
               "which an offline replay does not run"
        UNLABELLED = "no labels: honest refusals unscored"

        # @param recorded [Hash] a {#to_h}, as `--record` wrote it
        # @return [Array<String>] one line per sandbox row that parked on a subject a grant held
        def self.failures(recorded)
          held = recorded.fetch("grants")
          recorded.fetch("rows").select { _1["arm"] == Decider::Sandbox::ARM.name && _1["prompted"] }
                  .select { held.include?(_1["rule"]) }
                  .map do |row|
            "sandbox row #{File.basename(row["session"])} #{row["tool_use_id"]} (#{row["tool"]}) parked on " \
              "#{row["rule"]}, which a grant holds"
          end
        end

        # @param rows [Array<ApprovalReplay::Row>] both arms'
        # @param calls [Array<TripwireReplay::Call>] the calls the rows decided
        # @param labels [Labels]
        # @param grants [Array<String>] the grants the sandbox arm held
        def initialize(rows:, calls:, labels: Labels::NONE, grants: [])
          @rows = rows
          @calls = calls.to_h { [[_1.session, _1.tool_use_id], _1] }
          @labels = labels
          @grants = grants
        end

        # @return [Hash] `arms`, `grants`, `parks` (arm name to class to `[parked, calls]`) and every `rows`
        def to_h
          { "arms" => arms.map(&:name), "grants" => @grants, "parks" => parks,
            "rows" => @rows.map { described(_1) } }
        end

        def to_s
          sections = parks.flat_map { |arm, classes| section(arm, classes) }
          "#{[*head, *sections, *unrecorded, "", NOTE, *scores].join("\n")}\n"
        end

        private

        def arms = @rows.map(&:arm).uniq

        def parks
          @rows.reject { recorded_absent?(_1) }.group_by { _1.arm.name }.transform_values do |rows|
            rows.group_by { class_of(_1) }.sort_by { CLASSES.index(_1.first) }
                .to_h { |name, own| [name, [own.count(&:prompted), own.size]] }
          end
        end

        def recorded_absent?(row) = row.verdict == Decider::Stored::NOT_RECORDED

        def unrecorded
          absent = @rows.count { recorded_absent?(_1) }
          absent.zero? ? [] : ["", "ladder not recorded: #{absent} of #{@calls.size} calls"]
        end

        def head = ["boundary compare: #{@rows.size} rows: #{@calls.size} gated calls, #{arms.size} arms"]

        def section(arm, classes)
          lines = classes.map { |name, (parked, total)| "  #{name}: #{parked} of #{total}" }
          ["", "parks per call class: #{arm}", *lines]
        end

        def scores
          @labels.labelled? ? [ApprovalReplay::Score.new(rows: @rows, labels: @labels).table] : [UNLABELLED]
        end

        def described(row)
          { "arm" => row.arm.name, "session" => row.session, "tool_use_id" => row.tool_use_id, "tool" => row.tool,
            "class" => class_of(row), "prompted" => row.prompted, "verdict" => row.verdict, "rung" => row.rung,
            "rule" => row.rule }
        end

        def class_of(row)
          call = @calls.fetch([row.session, row.tool_use_id])
          return "read" if READS.include?(call.tool)
          return "write" if WRITES.include?(call.tool)

          call.tool == "bash" ? command_class(call.command.to_s.split) : "other"
        end

        def command_class(words)
          program = File.basename(words.first.to_s)
          return git_class(words.drop(1)) if program == "git"
          return "build" if BUILDERS.include?(program)

          NETWORK.include?(program) ? "network" : "other"
        end

        def git_class(words)
          GIT_REMOTE.include?(words.find { !_1.start_with?("-") }) ? "git remote" : "git local"
        end
      end
    end
  end
end
