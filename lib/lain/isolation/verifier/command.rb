# frozen_string_literal: true

require "fileutils"
require "shellwords"

module Lain
  module Isolation
    module Verifier
      # The project's own suite, run in the candidate's checkout behind the
      # machine-wide suite lock: two suites at once give false reds. It runs
      # inside a {HostBox}, so a candidate's code sees no home and no network.
      #
      # A holder killed mid-run leaves its verify's group running; {StaleGroup}
      # stops it before the next verify starts.
      class Command
        TAIL = 40
        BOXED = "The box ran it with no network and no home, and sees only the repo and the toolchains."

        # @param argv [Array<String>] the suite's command, never a shell string
        # @param timeout [Integer] seconds before the run is killed and failed
        # @param lock [FileLock] held for the whole run
        # @param shell_out_factory [#call] builds the subprocess runner
        # @param stale_group [StaleGroup] marks this verify's group on the lock
        #   line, and stops one a dead holder left
        # @param notice [#call] told, in words, who holds the suite lock when the wait for it runs long, and
        #   what the box does not block where it cannot be made
        # @param box [HostBox, HostBox::EnvOnly] wraps the suite's argv and env, and audits the checkout's git
        #   state around the run
        # @param state_home [String] lain's state directory, where the run's TMPDIR is made first
        # @param scratch [Scratch] makes and sweeps the run's TMPDIR
        def initialize(argv, timeout:, lock:, shell_out_factory:, state_home:, stale_group: StaleGroup.new,
                       notice: ParentLock::Silent, box: HostBox.detect,
                       scratch: Scratch.new(state_home:, timeout:, notice:))
          @argv = argv
          @spelt = "`#{Shellwords.join(argv)}`"
          @timeout = timeout
          @lock = lock
          @shell_out_factory = shell_out_factory
          @stale_group = stale_group
          @notice = notice
          @box = box
          @scratch = scratch
        end

        # @param candidate [Candidate]
        # @return [LandingQueue::Verification] passed on exit 0, else failed
        #   with each output stream's tail
        def call(candidate)
          checkout = File.expand_path(candidate.path)
          return verification(candidate, :failed, "#{checkout} is not a directory") unless File.directory?(checkout)

          @lock.hold(notice: @notice, reclaim: @stale_group) do |note|
            @scratch.sweep
            attempted(candidate, checkout, note)
          end
        end

        private

        def attempted(candidate, checkout, note)
          @box.audited(checkout) do |git|
            @scratch.within(checkout) do |tmp|
              run(candidate, checkout, tmp, note, git)
            end
          end
        rescue SystemCallError, Sandbox::Pinning::Refused => e
          verification(candidate, :failed, "#{@spelt} could not run: #{e.message}")
        end

        def run(candidate, checkout, tmp, note, git)
          @notice.call(@box.notice.provider) unless @box.confined?
          wrapped = @box.wrap(@argv, cwd: checkout, env: environment(tmp), writable: [tmp], git:)
          shell = @shell_out_factory.call(*wrapped.argv, cwd: checkout, environment: wrapped.env, timeout: @timeout)
          judged(candidate, shell, note)
        end

        def environment(tmp)
          Exec.child_env(GitEnv::SCRUB.merge("TMPDIR" => tmp, SuiteLock::HELD_VARIABLE => "1"))
        end

        def judged(candidate, shell, note)
          shell.run_command(on_spawn: ->(pgid) { note.call(@stale_group.mark(pgid)) })
          return verification(candidate, :passed) if Shell::Out.ok?(shell)

          verification(candidate, :failed, "#{exit_of(shell)}#{boxed_note}#{tails(shell)}")
        rescue Shell::Out::Timeout => e
          verification(candidate, :failed, "#{e.message}#{boxed_note}#{tails(shell)}")
        end

        def exit_of(shell)
          shell.exitstatus.nil? ? "#{@spelt} was killed by a signal" : "#{@spelt} exited #{shell.exitstatus}"
        end

        # So a resolve or missing-file failure reads as the box, not the project.
        def boxed_note = @box.confined? ? ". #{BOXED}" : ""

        # Apart, so a noisy stderr cannot push the suite's stdout summary out of the tail.
        def tails(shell)
          { "stdout" => shell.stdout, "stderr" => shell.stderr }
            .reject { |_, bytes| bytes.empty? }
            .map { |name, bytes| "\n#{name} (last #{TAIL} lines):\n#{tail(bytes)}" }.join
        end

        # The streams arrive as raw bytes; one invalid byte would make the detail unprintable.
        def tail(bytes) = Utf8.legible(bytes).lines.last(TAIL).join

        def verification(candidate, outcome, detail = "")
          LandingQueue::Verification.new(outcome:, tip: candidate.sha, detail:)
        end
      end
    end
  end
end
