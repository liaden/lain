# frozen_string_literal: true

module Lain
  module Sandbox
    # Judges the dependencies a sandboxed command left in the lockfiles at the checkout root, and only there. After
    # each call that touched a lockfile, every package the lockfile pins that the `Approved` set does not hold is
    # looked up at its registry and ruled on by {Ruling}: an approval is journaled with the facts that were read, and
    # any other answer parks to the human through {Parking}, the same park and tell path a host's first contact takes.
    # The set is HEAD's pins as of the part's start plus what was approved since, so a lockfile as that holds it is
    # pre-approved and costs a stat per call.
    #
    # The install, and any install script, has already run inside the sandbox when this is told of it, so a package
    # that parks stays installed: the model is told not to rely on it until the human answers, and is reminded by each
    # call's result while the question stands. Nothing here stops the install itself; {#blocking} is what a commit or a
    # landing that carries the lockfile asks, so the change cannot leave the checkout while a package still stands.
    class Packages
      include Part

      Block = Data.define(:file, :name, :version, :state, :raw, :pin_version, :outside) do
        def initialize(outside: nil, **rest) = super
      end

      # One package that stands between a lockfile change and a commit or a landing, in words a refusal can carry.
      #
      # @!attribute [r] state
      #   @return [Symbol] `:judging`, `:waiting` on the human, `:refused` by them, or `:other` for one left unapproved
      # @!attribute [r] raw
      #   @return [String] the name as the lockfile gives it, which a landing's pins are named by
      # @!attribute [r] pin_version
      #   @return [String, nil] the version the lockfile pins; none for an unreadable lockfile, which stands for the
      #     whole file
      # @!attribute [r] outside
      #   @return [Array<String>, nil] set for the block that stands for the lockfiles past the bound: every lockfile
      #     that was read, so it stands for any other
      class Block
        UNBLOCKS = "it unblocks when the human approves it or it is removed from %<file>s"
        WORDS = {
          judging: ["is being judged", "it unblocks when it is approved or it is removed from %<file>s"],
          waiting: ["is waiting for the human", UNBLOCKS],
          refused: ["was refused by the human", "it unblocks when it is removed from %<file>s"],
          other: ["is not approved", UNBLOCKS]
        }.freeze

        # @param path [String] a lockfile's path relative to the root
        # @return [Boolean] whether a commit that carries this path is what the block stands between
        def carries?(path) = path == file || (!outside.nil? && Lockfile.ecosystem_of(path) && !outside.include?(path))

        # @return [String] the package, its version, its state and what unblocks it
        def to_s
          state_words, unblock = WORDS.fetch(state)
          "#{name} #{version} in #{file} #{state_words}; #{format(unblock, file:)}"
        end
      end

      KIND = "dependency"
      MAX_READ = 40
      WAITING = "%<thing>s needs approval; the human has been asked; do not rely on it until told"
      NOBODY = "%<thing>s needs approval, and no human can be asked, so do not rely on it"
      APPROVED = "the human approved %<thing>s: it may be relied on"
      REFUSED = "the human refused %<thing>s: remove it, and do not retry it"
      POSTPONED = "the human postponed %<thing>s: do not rely on it until told"
      NOT_APPROVED = "no human approved %<thing>s: do not rely on it until told"
      GROUPS = {
        approved: "the human approved %<count>d dependencies in %<file>s: they may be relied on",
        refused: "the human refused %<count>d dependencies in %<file>s: remove them, and do not retry them",
        postponed: "the human postponed %<count>d dependencies in %<file>s: do not rely on them until told",
        none: "no human approved %<count>d dependencies in %<file>s: do not rely on them until told"
      }.freeze
      LOCKED = "the approvals file is locked by another lain: approvals made here are kept in memory, and written at " \
               "the next call or when this chat ends, once it is free; they are asked again if lain is killed " \
               "before then"
      UNWRITABLE = "the approvals file could not be written: approvals made here are kept in memory, and written at " \
                   "the next call or when this chat ends, once it can be; they are asked again if lain is killed " \
                   "before then"
      STORE_TROUBLE = { locked: LOCKED, unwritable: UNWRITABLE }.freeze
      WHY = {
        young: "too fresh", unread: "lookup failed", doubtful: "unblessed", asked: "unblessed",
        private: "private source", malformed: "malformed", mismatch: "source mismatch"
      }.freeze
      NOTE_FROM = "lain"
      NOTES = { held: WAITING, nobody: NOBODY, refused: REFUSED }.freeze
      KINDS = { held: :waiting, nobody: :other, refused: :refused }.freeze
      private_constant :KIND, :MAX_READ, :WAITING, :NOBODY, :APPROVED, :REFUSED, :POSTPONED, :NOT_APPROVED, :GROUPS,
                       :NOTE_FROM, :NOTES, :KINDS, :LOCKED, :UNWRITABLE, :STORE_TROUBLE, :WHY

      # @param root [String] the checkout whose lockfiles are read
      # @param get [#call] `(url) -> String`, as {Lookup}; none of it goes through the unit's proxy or grants
      # @param ruling [Ruling]
      # @param board [#call] answers the switchboard, read for the approval queue
      # @param journal [#<<]
      # @param tell [#call] `(from:, text:)`, as a chat's live mailbox posts a note
      # @param checkout [#run] the repository HEAD is read from, once, when the part starts
      # @param parking [Parking]
      # @param approved [Approved] what may be held without asking
      def initialize(root:, get:, ruling:, board:, journal:, tell:, checkout: Isolation::WalkedCheckout.of(root),
                     parking: Parking.new, approved: Approved.new)
        @root = root
        @get = get
        @ruling = ruling
        @board = board
        @journal = journal
        @tell = tell
        @checkout = checkout
        @parking = parking
        @standing = Standing.new
        @held = {}
        @approved = approved
        @again = {}
        @why = {}
        @stamp = @backlog = @trouble_told = nil
        @lock = Mutex.new
      end

      # HEAD is read here, before any call runs; a root with no HEAD trusts the pins on disk. A git that fails trusts
      # nothing: every pin present is then judged.
      #
      # @return [void]
      def start
        @approved.start(Changes.head(@root, checkout: @checkout))
      rescue Changes::Failed
        @approved.start({})
      ensure
        announce_lock
      end

      # @param call [CallContext]
      # @return [Array<String>] a note for each package that waits on the human or was refused by them
      def after(call, **)
        retry_writes
        return [] if call.none?

        judge(call) if due?
        ask_again(call)
        @lock.synchronize { @standing.notes }
      end

      # @return [void]
      def stop = retry_writes

      # What stands between this checkout's lockfile change and a commit or a landing: each package that is being
      # judged, waits on the human, was refused or was left unapproved. It is read from what this part has settled, in
      # memory, so a package stays here when the approvals file could not be written.
      #
      # @param landing [Changes::Landing, nil] the pins a landing carries over its base; none asks about the checkout's
      #   own lockfile as it stands
      # @return [Array<Block>]
      def blocking(landing: nil)
        held = @lock.synchronize { @standing.blocking }
        landing ? held.select { landing.holds?(_1) } : held
      end

      private

      def retry_writes
        @approved.flush
        announce_lock
      end

      def due?
        stamp = Changes.stamp(@root)
        @lock.synchronize { @backlog || (stamp != @stamp && (@stamp = stamp)) }
      end

      # A call that failed part way leaves nothing settled that was not ruled, so the next call judges it again.
      def judge(call)
        @approved.reload
        batch = claim(Changes.read(@root, approved: @approved))
        park(read(batch).filter_map { |change, facts| rule(change, facts, call) }, call)
      rescue StandardError
        @lock.synchronize do
          @stamp = nil
          @standing.drop_judging
        end
        raise
      end

      # A postponement is not an answer, so the question is put again by the next call, as a host's is.
      def ask_again(call)
        due = @lock.synchronize { @again.values.tap { @again.clear } }
        due.each { park(_1, call) }
      end

      # What a lockfile no longer holds as a change is forgotten, so a package that is put back is asked about again,
      # and a question about a package that is gone is withdrawn. A package a human refused is not asked about again.
      def claim(reading)
        fresh, gone = prune(reading.changes)
        gone.each { |subject, (requester, _)| @parking.withdraw(requester:, subject:) }
        take(*fresh.partition { @approved.refused?(_1) })
      end

      def prune(changes)
        keys = changes.map { key(_1) }
        @lock.synchronize do
          @standing.keep(keys)
          @why.keep_if { |key, _| keys.include?(key) }
          @again.keep_if { |_, items| items.any? { |change, _facts| keys.include?(key(change)) } }
          gone = @held.reject { |_, (_, held)| held.intersect?(keys) }
          gone.each_key { @held.delete(_1) }
          [changes.reject { @standing.key?(key(_1)) }, gone]
        end
      end

      def take(refused, rest)
        @lock.synchronize do
          refused.each { @standing.set(key(_1), _1, format(REFUSED, thing: thing(_1)), kind: :refused) }
          @backlog = rest.size > MAX_READ
          rest.first(MAX_READ).each { @standing.set(key(_1), _1, :judging) }
        end
      end

      # A page that cannot be read is facts unknown: {Ruling} parks it as `:unread` and no reviewer is asked.
      def read(changes)
        registry = Registry.new(get: @get)
        changes.to_h { |change| [change, (facts_of(registry, change) unless change.flaw)] }
      end

      def facts_of(registry, change)
        registry.facts(change)
      rescue StandardError
        nil
      end

      # @return [Array(Changes::Change, Facts), nil] the change and its facts when it must be parked
      def rule(change, facts, call)
        outcome = @ruling.call(change, facts, call:)
        record(change, facts, outcome, call)
        @lock.synchronize { @why[key(change)] = outcome.reason }
        return [change, facts] unless outcome.verdict == :approved

        settle(change, :approved)
        nil
      rescue StandardError
        @lock.synchronize { @standing.delete(key(change)) }
        raise
      end

      def park(items, call)
        items.group_by { _1.first.file }.each do |file, group|
          group.size > Standing::FLOOD ? hold_group(file, group, call) : group.each { hold(*_1, call) }
        end
      end

      def hold(change, facts, call)
        requester = call.origin.requester
        held = @parking.hold(@board.call.approvals, requester:, kind: KIND, subject: subject(change)) do |pending|
          answered(pending, [[change, facts]], call)
        end
        remember(subject(change), requester, [change], held)
        settle(change, format(NOTES.fetch(held), thing: thing(change)), kind: KINDS.fetch(held))
      end

      def hold_group(file, group, call)
        requester = call.origin.requester
        changes = group.map(&:first)
        subject = group_subject(file, changes)
        held = @parking.hold(@board.call.approvals, requester:, kind: KIND, subject:) do |pending|
          answered(pending, group, call)
        end
        remember(subject, requester, changes, held)
        changes.each { settle(_1, format(NOTES.fetch(held), thing: thing(_1)), kind: KINDS.fetch(held)) }
      end

      def remember(subject, requester, changes, held)
        @lock.synchronize { @held[subject] = [requester, changes.map { key(_1) }] } if held == :held
      end

      def answered(pending, items, call)
        return forget(items) if pending.respond_to?(:abandoned?) && pending.abandoned?

        human = pending.human?
        outcome = answer_of(pending, human)
        items = kept_by(items, call) if outcome == :approved
        return if items.empty?

        items.each { |change, facts| record(change, facts, journaled(outcome, human), call) }
        @lock.synchronize { @again[subject_of(items.map(&:first))] = items } if outcome == :postponed
        send(outcome, items.map(&:first), human, call)
      end

      # A yes is for what the human was shown, and a package taken out of the lockfile since is not approved by it: put
      # back, it is asked about again.
      def kept_by(items, call)
        kept = still_present(items)
        lost(items - kept, call)
        kept
      end

      # The yes is journaled as parked for the reason gone, since nothing was applied, and the question is asked again
      # by the next call.
      def lost(items, call)
        items.each { |change, facts| record(change, facts, Ruling::Outcome.new(:parked, :human, :gone), call) }
        @lock.synchronize do
          items.map(&:first).each { @standing.delete(key(_1)) }
          @stamp = nil
        end
      end

      def still_present(items)
        keys = Changes.read(@root, approved: @approved).changes.map { key(_1) }
        items.select { |change, _facts| keys.include?(key(change)) }
      rescue StandardError
        []
      end

      def answer_of(pending, human)
        return :approved if pending.approved? && human

        pending.postponed? ? :postponed : :refused
      end

      def journaled(outcome, human)
        return Ruling::Outcome.new(:approved, :human, :answered) if outcome == :approved

        Ruling::Outcome.new(:parked, human ? :human : :lain, outcome == :postponed ? :asked : :answered)
      end

      def forget(items) = @lock.synchronize { items.map(&:first).each { @standing.delete(key(_1)) } }

      def approved(changes, _human, _call)
        changes.each { settle(_1, :approved) }
        say(changes, :approved, APPROVED)
      end

      def refused(changes, human, call)
        changes.each { remember_refusal(_1, call) } if human
        words = human ? REFUSED : NOT_APPROVED
        changes.each { settle(_1, format(words, thing: thing(_1)), kind: human ? :refused : :other) }
        say(changes, human ? :refused : :none, words)
      end

      def remember_refusal(change, call)
        @approved.refuse(change)
        announce_lock
        @parking.refuse(requester: call.origin.requester, subject: subject(change))
      end

      def postponed(changes, human, _call)
        words = human ? POSTPONED : NOT_APPROVED
        changes.each { settle(_1, format(words, thing: thing(_1)), kind: :other) }
        say(changes, human ? :postponed : :none, words)
      end

      def subject_of(changes)
        return subject(changes.first) if changes.one?

        group_subject(changes.first.file, changes)
      end

      def say(changes, group_kind, single)
        return tell(format(single, thing: thing(changes.first))) if changes.one?

        tell(format(GROUPS.fetch(group_kind), count: changes.size, file: changes.first.file))
      end

      def settle(change, state, kind: :other)
        remember_approval(change) if state == :approved
        @lock.synchronize { @standing.set(key(change), change, state, kind:) }
      end

      def remember_approval(change)
        @approved.approve(change)
        announce_lock
      end

      def tell(text) = @tell.call(from: NOTE_FROM, text:)

      # Two pins are one question only when name, version and source all agree, and the source, which can hold anything
      # a lockfile does, is shown to no one but as a digest.
      def subject(change)
        "package:#{change.ecosystem}:#{change.name}@#{change.version}##{place(change)}#{within(change)}"
      end

      # Every package is named, with its version and why it is held, since the human answers for all of them at once.
      def group_subject(file, changes)
        digest = Canonical.digest(changes.map { key(_1) }.sort)[-16..]
        "packages:#{file}:#{changes.size} dependencies (#{changes.map { listed(_1) }.join(", ")})##{digest}"
      end

      def listed(change)
        why = WHY.fetch(@lock.synchronize { @why[key(change)] }, "unblessed")
        "#{change.name} #{change.version} (#{why})"
      end

      def announce_lock
        trouble = @approved.trouble
        changed = @lock.synchronize { (trouble != @trouble_told).tap { @trouble_told = trouble } }
        return unless changed && trouble

        @journal << Telemetry::CapabilityDegraded.new(capability: :package_store, requirer: self.class.name,
                                                      provider: STORE_TROUBLE.fetch(trouble))
        tell(STORE_TROUBLE.fetch(trouble))
      end

      def key(change) = "#{label(change)} #{place(change)}"

      def place(change) = Canonical.digest(change.source.to_s)[-16..]

      def label(change) = "#{change.ecosystem} #{change.name} #{change.version}#{within(change)}"

      # A lockfile below the root is a question of its own, so the same package pinned in two is asked about twice.
      def within(change) = (" in #{change.file}" if change.file.include?("/"))

      def thing(change)
        return "the unreadable lockfile #{change.name}" if change.flaw == :unread

        "dependency #{label(change)}"
      end

      def record(change, facts, outcome, call)
        @journal << Telemetry::DependencyJudged.new(
          ecosystem: change.ecosystem, name: change.name, version: change.version, previous: change.previous,
          verdict: outcome.verdict, by: outcome.by, reason: outcome.reason, downloads: facts&.downloads,
          first_published: facts&.first_published&.iso8601, version_published: facts&.version_published&.iso8601,
          call: call.call_id
        )
      end
    end
  end
end
