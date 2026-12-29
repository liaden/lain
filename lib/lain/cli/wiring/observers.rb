# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # The in-process folds a chat registers on its session's journal, so
      # each sees every record the chat writes, durable or teed.
      class Observers
        UNSAID = ->(_line) {}
        NO_BUILD = -> {}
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

        # The fold of what each lineage has done that makes a later leave worth a human's eye: the chain a resumed chat
        # continues from, then each record as it arrives. A lineage's marks are read once per record written, not once
        # per call, since reading replays every fact the fold holds.
        class Marked
          UNUSED = -> { Tripwire::Marks.unit }
          UNTIMED = -> {}
          # A chain that cannot be read may hold any mark, so every lineage is marked, and a human is asked.
          UNREAD = Telemetry::SourceMasked.new(tool_use_id: "", kind: :file, regions: 1,
                                               key: "the resumed chain could not be read, so leaves to a new host park")
          CAPABILITY = :marks

          # A file of the chain that could not be read, and the line it stopped at.
          class Unreadable < Lain::Error; end

          # The records of a resumed chain's files, which a chat reads when the first call asks. A line that is no
          # record is skipped, as {Journal.records} does everywhere.
          class History
            # @param chain [Array<String>] the chain's session files, oldest first
            # @param homes [Array<String>] as {Tripwire::Marks.unit} takes them
            def initialize(chain, homes: [])
              @chain = chain
              @homes = homes
            end

            # @return [Tripwire::Marks]
            # @raise [Unreadable] naming the file and line a read stopped at
            def call = @chain.inject(Tripwire::Marks.unit(homes: @homes)) { |marks, file| fold(marks, file) }

            private

            def fold(marks, file)
              line = 0
              lines = File.foreach(file).lazy.map { |text| (line += 1) && text }
              Journal.records(lines).inject(marks) do |folded, hash|
                folded.step(Telemetry.read(hash, strict: false), at: hash["ts"])
              end
            rescue StandardError => e
              raise Unreadable, "#{file}:#{line} (#{e.class})"
            end
          end

          # @param history [#call] answers the {Tripwire::Marks} the chain left, read once
          # @param journal [#<<] where a history that cannot be read is said
          # @param homes [Array<String>] the state homes whose lain-written directories no read marks
          # @param clock [#call] answers the epoch seconds a record arrives at, or nil where none is kept
          def initialize(history: UNUSED, journal: Channel::Null.instance, homes: [], clock: UNTIMED)
            @history = history
            @journal = journal
            @homes = homes
            @clock = clock
            @live = Tripwire::Marks.unit(homes:)
            @told = {}
            @lock = Mutex.new
            @reading = Mutex.new
          end

          # @return [Tripwire::Marks]
          def projection
            seeded
            @lock.synchronize { whole }
          end

          # @param lineage [String] {Tripwire::Marks::MAIN} or a child's spawn digest
          # @return [Hash{Symbol=>Tripwire::Marks::Held}] each mark the lineage holds, with what set it
          def held(lineage)
            seeded
            @lock.synchronize { @told[lineage] ||= whole.held(lineage) }
          end

          # @param entry [Hash, #to_journal]
          # @return [self]
          def <<(entry)
            record = entry.is_a?(Hash) ? Telemetry.read(entry, strict: false) : entry
            @lock.synchronize { advance(@live.step(record, at: method(:written_at))) }
            self
          end

          private

          def whole = @whole ||= @seeded.combine(@live)

          def written_at
            seconds = @clock.call
            seconds && Time.at(seconds).utc.iso8601(6)
          end

          # Read under a lock of its own, so a journal write never waits for the chain.
          def seeded
            @reading.synchronize { @seeded ||= read }
          end

          def read
            @history.call
          rescue StandardError => e
            @journal << Telemetry::CapabilityDegraded.new(capability: CAPABILITY, requirer: self.class.name,
                                                          provider: unread(e))
            Tripwire::Marks.unit(homes: @homes).step(UNREAD)
          end

          def unread(error)
            where = error.is_a?(Unreadable) ? error.message : error.class
            "the resumed chain could not be read (#{where}), so every lineage counts as touched_secret " \
              "and a leave to a new host parks for a human"
          end

          def advance(stepped)
            return if stepped.equal?(@live)

            @live = stepped
            @whole = nil
            @told = {}
          end
        end

        # The grants a project holds for a requester, as the subjects a call's context names them, read from the store
        # at each call. A store that cannot be read holds nothing here, which only asks more of the human; the gate
        # reads it again and says why.
        class Granted
          # @param store [#call] answers the {Sandbox::Grants} or {Sandbox::Grants::None}, which a chat builds late
          def initialize(store) = @store = store

          # @param origin [CallContext::Origin]
          # @return [Array<String>] e.g. "host:crates.io": what the config grants and what was granted this requester
          def call(origin)
            store = @store.call
            held = [*store.declared, *store.select { _1.covers?(_1.kind, _1.subject, origin.requester) }]
            held.map { "#{_1.kind}:#{_1.subject}" }.uniq.freeze
          rescue Sandbox::Grants::Unreadable, Project::Trust::Untrusted, Config::Refusal
            [].freeze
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
                   "judge, a rule or bypass approves; replace the link with its file, or restart with --confine off"

          # Asks nothing of a chat whose arm writes no project.
          module Unasked
            def self.notices = []
          end

          # @param arms [Arms]
          # @param project [#root]
          # @return [Unsealed, Unasked]
          def self.for(arms:, project:) = arms.sandboxed? ? new(project.root) : Unasked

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
        # @param build [#call] answers the chat's {ToolsetBuild}, which is made after the observers, or nil
        # @return [Observers]
        def self.register(chronicle:, paths:, project:, resumed:, arms:, say: UNSAID, clock: WALL_CLOCK,
                          build: NO_BUILD)
          stops = arms.tripwire_stops? ? Tripwire::Stops.new : Tripwire::Stops::None
          fresh, seen_hosts, marks = lineage(paths, project, resumed, chronicle.durable_journal, clock)
          new(fresh:, seen_hosts:, marks:,
              unsealed: Unsealed.for(arms:, project:), stops:, phone: PhoneSurface.new(say),
              run_later: RunLaterWrites.new(say), build:).tap do |observers|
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
        # @param clock [#call] answers the epoch seconds each record arrives at
        # @return [Array(Shell::Executable::Fresh, #projection, Marked)]
        def self.lineage(paths, project, resumed, journal, clock)
          marking = { homes: homes_of(paths), clock: }
          return begun(journal, marking) if resumed.nil?

          continued(chain(paths, project, resumed), resumed, journal, marking)
        rescue StandardError => e
          Sandbox::SeenHosts::Seeding.degrade(journal, e)
          [Shell::Executable::Fresh.unknown(e, journal:), Sandbox::SeenHosts::Live.new(Sandbox::SeenHosts.unknown),
           Marked.new(history: -> { raise e }, journal:, homes: homes_of(paths), clock:)]
        end

        # The state home as the paths spell it and as the disk does, since a record names it whichever way its writer
        # was told, and the chain a chat resumes holds both.
        def self.homes_of(paths)
          home = paths.state_home
          real = File.join(Landing.real(File.dirname(home)), File.basename(home))
          [home, real].uniq
        end

        def self.begun(journal, marking)
          [Shell::Executable::Fresh.for_lineage([], journal:), Sandbox::SeenHosts::Live.new, Marked.new(**marking)]
        end

        def self.chain(paths, project, resumed)
          dir = paths.filing_dir(root: project.root)
          Resume::ChainWalk.new(paths:, dir:).paths(Paths.session_file(resumed.file, dir:))
        end

        def self.continued(chain, resumed, journal, marking)
          [Shell::Executable::Fresh.for_lineage(chain, journal:),
           Sandbox::SeenHosts::Seeding.new(Sandbox::SeenHosts::History.new(chain, said: resumed.written), journal:),
           Marked.new(history: Marked::History.new(chain, homes: marking.fetch(:homes)), journal:, **marking)]
        end

        private_class_method :lineage, :homes_of, :begun, :chain, :continued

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
        # @param marks [Marked] the fold of what each lineage has done that a later leave answers to
        # @param build [#call] answers the chat's {ToolsetBuild}, which is made after the observers, or nil
        def initialize(fresh:, unconfined: Unconfined.new, unsealed: Unsealed::Unasked, stops: Tripwire::Stops::None,
                       phone: PhoneSurface.new(UNSAID), seen_hosts: Sandbox::SeenHosts::Live.new,
                       run_later: RunLaterWrites.new(UNSAID), marks: Marked.new, build: NO_BUILD)
          @fresh = fresh
          @seen_hosts = seen_hosts
          @unconfined = unconfined
          @unsealed = unsealed
          @stops = stops
          @phone = phone
          @run_later = run_later
          @marks = marks
          @call_sources = CallContext::Sources.new(grants: Granted.new(-> { grants_of(build.call) }),
                                                   marks: method(:marked_for))
        end

        # What {ToolsetBuild} takes of the lineage. The hostnames are a slot, since the fold waits on a resumed
        # chain's history.
        #
        # @return [Hash{Symbol=>Object}]
        def lineage_reads = { fresh:, seen: method(:seen_hosts), call_sources: }

        # What a call's grants and marks are read from, for the chat and every child it spawns.
        #
        # @return [CallContext::Sources]
        attr_reader :call_sources

        # @return [Tripwire::Marks] the fold up to the last record the chronicle told it
        def marks = @marks.projection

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
          chronicle.observe(Approval::ToolGuard::LEASES)
          chronicle.observe(@unconfined)
          chronicle.observe(@phone)
          chronicle.observe(@run_later)
          chronicle.observe(@seen_hosts)
          chronicle.observe(@marks)
          self
        end

        private

        def grants_of(build) = build&.sandbox_grants || Sandbox::Grants::NONE

        def marked_for(origin) = @marks.held(origin.spawn || Tripwire::Marks::MAIN)
      end
    end
  end
end
