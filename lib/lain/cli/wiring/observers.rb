# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # The in-process folds a chat registers on its session's journal, so
      # each sees every record the chat writes, durable or teed.
      class Observers
        UNSAID = ->(_line) {}
        # Wall time, so a live hit and a replayed record's `ts` sit on the same line.
        WALL_CLOCK = -> { Process.clock_gettime(Process::CLOCK_REALTIME) }
        DEGRADED_NOTICE = "write records could not be read, so every user or project binary counts as changed this " \
                          "session and goes to the judge or to you; resume from an intact session to restore it"

        # Hands the ledger the time each record arrives at, so the ledger itself reads no clock.
        class Clocked
          # @param ledger [Tripwire::Ledger]
          # @param clock [#call] answers epoch seconds
          def initialize(ledger, clock)
            @ledger = ledger
            @clock = clock
          end

          # @param event [Hash, #to_journal]
          # @return [self]
          def <<(event)
            @ledger.fold(event, at: @clock.call)
            self
          end
        end

        # Remembers why the bash sandbox could not be built, or that docker holds bash instead: the header
        # still names the confine arm, so the human must hear what bash really runs in.
        class Unconfined
          def initialize
            @because = nil
            @contained = false
          end

          # @param event [Hash, #to_journal] a journal record
          # @return [self]
          def <<(event)
            @because ||= event.provider if degraded?(event, :sandbox)
            @contained ||= degraded?(event, :container)
            self
          end

          # @return [Array<String>]
          def notices
            [("the bash sandbox could not be built (#{@because}), so bash runs unconfined" if @because),
             ("bash runs in the docker container, not in the bash sandbox" if @contained)].compact
          end

          private

          def degraded?(event, capability)
            event.is_a?(Telemetry::CapabilityDegraded) && event.capability == capability
          end
        end

        # Tells the chat the moment its phone surface goes off: the surface degrades mid-chat, after the
        # startup notices are said, and a relay that is misconfigured would otherwise be silent.
        class PhoneSurface
          NOTICE = "phone surface off: %<reason>s"

          # @param say [#call] shows a line in the chat
          def initialize(say)
            @say = say
            @said = false
          end

          # @param event [Hash, #to_journal] a journal record
          # @return [self]
          def <<(event)
            say(event.provider) if off?(event) && !@said
            self
          end

          private

          def say(reason)
            @said = true
            @say.call(format(NOTICE, reason:))
          end

          def off?(event)
            event.is_a?(Telemetry::CapabilityDegraded) && event.capability == Approval::RemoteSurface::CAPABILITY
          end
        end

        # Tells the chat the moment a command touched a file that runs later as the human, or put back a link above
        # one: the model reads it in its tool result, and the human would otherwise only find it in the journal.
        class RunLaterWrites
          # @param say [#call] shows a line in the chat
          def initialize(say)
            @say = say
          end

          # @param event [Hash, #to_journal] a journal record
          # @return [self]
          def <<(event)
            @say.call(event.told) if event.is_a?(Telemetry::LeaveRequested) && !event.told.empty?
            self
          end
        end

        # A project with a link on the way to a persistence file cannot run a workspace call at all, so under
        # that arm the human hears it once at start rather than from each refused call.
        class Unsealed
          NOTICE = "%<link>s is a link inside the project, so the workspace sandbox refuses every bash call the " \
                   "judge, a rule or bypass approves; replace the link with its file, or restart with --confine reader"

          # Asks nothing of a chat whose arm writes no project.
          module Unasked
            def self.notices = []
          end

          # @param arms [Arms]
          # @param project [#root]
          # @return [Unsealed, Unasked]
          def self.for(arms:, project:) = arms.workspace? ? new(project.root) : Unasked

          # @param root [String]
          def initialize(root)
            @root = root
          end

          # @return [Array<String>]
          def notices
            Confine::Profile.seals(root: @root, tmpdir: Dir.tmpdir)
            []
          rescue Confine::Profile::Unsealable => e
            [format(NOTICE, link: e.link)]
          end
        end

        # @param chronicle [#observe, #durable_journal] registers each observer on every journal the chat
        #   writes, and takes the reason a lineage could not be read
        # @param paths [Paths] resolves the sessions directory a resume chains through
        # @param project [Project] the chat's own, whose directories hold the sessions
        # @param resumed [Resume::Result, nil] nil for a fresh chat
        # @param arms [Arms] a {Tripwire::Ledger} always folds the journal too, and under `tripwire: :stop`
        #   it trips the {Tripwire::Stops} the observers hold
        # @param say [#call] shows a line in the chat while it runs
        # @param clock [#call] answers the epoch seconds each record reaches the ledger at
        # @return [Observers]
        def self.register(chronicle:, paths:, project:, resumed:, arms:, say: UNSAID, clock: WALL_CLOCK)
          stops = arms.tripwire_stops? ? Tripwire::Stops.new : Tripwire::Stops::None
          fresh, seen_hosts = lineage(paths, project, resumed, chronicle.durable_journal)
          new(fresh:, seen_hosts:,
              unsealed: Unsealed.for(arms:, project:), stops:, phone: PhoneSurface.new(say),
              run_later: RunLaterWrites.new(say)).tap do |observers|
            observers.register(chronicle)
            ledger = Tripwire::Ledger.new(journal: chronicle.durable_journal, stops:,
                                          hidden: Confine::Profile.hidden(paths.home))
            chronicle.observe(Clocked.new(ledger, clock))
          end
        end

        # What the chain a chat continues from says of it. A chain that cannot be walked is one whose writes and
        # whose hosts are unknown.
        #
        # @param paths [Paths] resolves the sessions directory a resume chains through
        # @param project [Project] the chat's own, whose directories hold the sessions
        # @param resumed [Resume::Result, nil] nil for a fresh chat
        # @param journal [#<<] the durable journal, where a fault lands and the lineage records what the sandbox
        #   made
        # @return [Array(Shell::Executable::Fresh, #projection)]
        def self.lineage(paths, project, resumed, journal)
          return [Shell::Executable::Fresh.for_lineage([], journal:), Sandbox::SeenHosts::Live.new] if resumed.nil?

          continued(chain(paths, project, resumed), resumed, journal)
        rescue StandardError => e
          Sandbox::SeenHosts::Seeding.degrade(journal, e)
          [Shell::Executable::Fresh.unknown(e, journal:), Sandbox::SeenHosts::Live.new(Sandbox::SeenHosts.unknown)]
        end

        def self.chain(paths, project, resumed)
          dir = paths.filing_dir(root: project.root)
          Resume::ChainWalk.new(paths:, dir:).paths(Paths.session_file(resumed.file, dir:))
        end

        def self.continued(chain, resumed, journal)
          [Shell::Executable::Fresh.for_lineage(chain, journal:),
           Sandbox::SeenHosts::Seeding.new(Sandbox::SeenHosts::History.new(chain, said: resumed.written), journal:)]
        end

        private_class_method :lineage, :chain, :continued

        # @return [Shell::Executable::Fresh] which files changed during this lineage
        attr_reader :fresh

        # @return [Tripwire::Stops, Tripwire::Stops::None] who the tripwire has stopped
        attr_reader :stops

        # @param fresh [Shell::Executable::Fresh]
        # @param seen_hosts [Sandbox::SeenHosts::Live, Sandbox::SeenHosts::Seeding] the fold of the hostnames tool
        #   output showed
        # @param unconfined [Unconfined] hears the sandbox degrade while the toolset is built
        # @param unsealed [#notices] whether the project can run a workspace call
        # @param stops [Tripwire::Stops, Tripwire::Stops::None]
        # @param phone [PhoneSurface] tells the chat when its phone surface goes off
        # @param run_later [RunLaterWrites] tells the chat when a command touched a file that runs later
        def initialize(fresh:, unconfined: Unconfined.new, unsealed: Unsealed::Unasked, stops: Tripwire::Stops::None,
                       phone: PhoneSurface.new(UNSAID), seen_hosts: Sandbox::SeenHosts::Live.new,
                       run_later: RunLaterWrites.new(UNSAID))
          @fresh = fresh
          @seen_hosts = seen_hosts
          @unconfined = unconfined
          @unsealed = unsealed
          @stops = stops
          @phone = phone
          @run_later = run_later
        end

        # What {ToolsetBuild} takes of the lineage. The hostnames are a slot, since the fold waits on a resumed
        # chain's history.
        #
        # @return [Hash{Symbol=>Object}]
        def lineage_reads = { fresh:, seen: method(:seen_hosts) }

        # Waits for a resumed chain's history to be read.
        #
        # @return [Sandbox::SeenHosts] the fold up to the last record the chronicle told it
        def seen_hosts = @seen_hosts.projection

        # What the human should be told about the lineage and the sandbox, said once at startup. A sandbox
        # that was never built refuses nothing, so the seal is asked about only when bash is confined.
        #
        # @return [Array<String>]
        def notices
          unconfined = @unconfined.notices
          [*(DEGRADED_NOTICE if @fresh.degraded?), *unconfined, *(@unsealed.notices if unconfined.empty?)]
        end

        # @param chronicle [#observe]
        # @return [self]
        def register(chronicle)
          chronicle.observe(@fresh)
          chronicle.observe(@unconfined)
          chronicle.observe(@phone)
          chronicle.observe(@run_later)
          chronicle.observe(@seen_hosts)
          self
        end
      end
    end
  end
end
