# frozen_string_literal: true

module Lain
  module CLI
    # A launch starts one detached `lain improve --if-friction <session>` over the project's newest
    # settled session, at most once a day and never twice for one session, so the harness improver
    # runs without anyone remembering to. It is {GcSchedule}'s stamp, lock, detached spawn and
    # launching-binary rule, with a second mark: the session last handed over.
    #
    # THE LAUNCH READS NO SESSION. Folding a long session into a friction report costs seconds, so
    # the launch decides from names, mtimes and the stamps alone, and the child it starts reads the
    # session and exits quietly when it is open or showed little ({Improve.worth_a_pass?}). It runs
    # at the next launch rather than at session close because shutdown pressure can hang an exit.
    # Only the user's config.rb can turn it off ({Config.improve_auto?}).
    class ImproveSchedule < GcSchedule
      # A session written to more recently than this may still be open, and is left for a later launch.
      SETTLED = 60 * 60

      # @param root [String] the project the pass runs in
      # @param paths [Paths] supplies the state dir, the sessions and the user's config
      # @param clock [#call] answers now
      # @param spawner [#call] starts `argv` with `Process.spawn` options
      # @param program [String] the launching binary, read when constructed
      # @param ruby [String] the interpreter that runs it
      # @param enabled [#call] whether the user allows the pass; read once per launch
      def initialize(root:, paths: Paths.new, clock: -> { Time.now }, spawner: SPAWN, program: $PROGRAM_NAME,
                     ruby: RbConfig.ruby, enabled: -> { Config.improve_auto?(paths:) })
        super(root:, paths:, clock:, spawner:, program:, ruby:)
        @enabled = enabled
      end

      # Keyed on the project a directory resolves to, as {GcSchedule.for} is; spelled here so that
      # stubbing the reap's builder does not reach this one.
      # @param cwd [String] where the launch will run
      # @param paths [Paths]
      # @param home [String, nil] the user's home directory, where resolution stops
      # @return [ImproveSchedule, GcSchedule::NONE]
      def self.for(cwd:, paths: Paths.new, home: paths.home_or_nil)
        new(root: Project::Resolver.new(home:, paths:).call(cwd:).project.root, paths:)
      rescue Error
        NONE
      end

      # @return [Boolean] whether this launch started a pass
      def call = enabled? && super

      private

      # Private: it names the candidate chosen for this launch, and is nil before one is.
      def command = [@ruby, File.expand_path(@program), "improve", "--if-friction", @candidate]

      def state(kind)
        ProjectDir.new(root: @root, paths: @paths)
                  .container("gc", key: "improve-#{@paths.project_hash(@root)}.#{kind}")
      end

      def seen_path = state("seen")

      # A config that cannot be read is the launch's own refusal to give, never this housekeeping's.
      def enabled?
        @enabled.call
      rescue Error
        false
      end

      def due?(stamp) = super && unseen?

      def unseen?
        @candidate = settled_session
        !@candidate.nil? && @candidate != seen
      end

      def spawned?(stamp)
        started = super
        mark_seen if started
        started
      end

      def settled_session
        dir = sessions_dir
        Paths.session_names(dir).reverse.find do |name|
          !Paths.ephemeral?(name) && @clock.call - File.mtime(Paths.session_file(name, dir:)) >= SETTLED
        end
      end

      def sessions_dir = @paths.filing_dir(root: @root)

      def seen
        File.read(seen_path).strip
      rescue Errno::ENOENT
        nil
      end

      def mark_seen = File.write(seen_path, "#{@candidate}\n")
    end
  end
end
