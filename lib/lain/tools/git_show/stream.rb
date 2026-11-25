# frozen_string_literal: true

module Lain
  module Tools
    class GitShow < Tool
      # Stands in for a {Shell::Out} under a {Isolation::Checkout}, so the checkout that pins every other git
      # call builds this one too, while git's stdout goes to a walk as it arrives rather than into memory. A
      # walk that reads to the end is checked against git's exit status, since a git that failed partway
      # looks like a short blob; a walk that stopped early has what it asked for, and git is killed.
      class Stream
        attr_reader :answer, :exitstatus

        # @param timeout [Numeric] seconds the walk may wait on git
        # @yieldparam io [IO] git's stdout
        def initialize(timeout:, &walk)
          @timeout = timeout
          @walk = walk
          @command = nil
        end

        # A checkout may ask a follow-up of the same factory, whether a failed read met a partial clone, and
        # that answer is read whole.
        #
        # @return [#call] a `shell_out_factory`
        def factory
          lambda do |*argv, environment: {}, **options|
            if @command
              Shell::Out.new(*argv, environment:, **options)
            else
              @command = [environment, argv]
              self
            end
          end
        end

        def stdout = ""
        def stderr = ""

        def whole? = exitstatus&.zero? || false

        # @return [self]
        # @raise [Refusal] when git outlives the bound
        def run_command
          reader, pid = spawned
          @answer = @walk.call(reader)
          drained = reader.eof?
          reader.close
          @exitstatus = drained ? Process.wait2(pid).last.exitstatus : stopped_early(pid)
          self
        rescue IO::TimeoutError
          stop(pid)
          raise Refusal, "git took longer than #{@timeout} seconds to answer"
        ensure
          reader.close unless reader.nil? || reader.closed?
        end

        private

        def spawned
          reader, writer = IO.pipe
          environment, argv = @command
          pid = Process.spawn(environment, *argv, in: File::NULL, out: writer, err: File::NULL, pgroup: true)
          reader.timeout = @timeout
          [reader, pid]
        ensure
          writer&.close
        end

        # A walk that stopped early has what it asked for, so git's own end is not its answer.
        def stopped_early(pid)
          stop(pid)
          0
        end

        def stop(pid)
          begin
            Process.kill("KILL", -pid)
          rescue Errno::ESRCH
            nil
          end
          Process.wait(pid)
        end
      end
    end
  end
end
