# frozen_string_literal: true

require "fileutils"
require "securerandom"

module Lain
  module Exec
    # Where python keeps bytecode for a command lain runs. With a prefix set, CPython (`sys.pycache_prefix`, 3.8 and
    # later) neither reads nor writes `__pycache__` beside a source, and pytest's assert rewriter follows it, so a
    # `.pyc` a command wrote in the checkout is never loaded in place of the source it claims to compile. A caller's
    # own value is replaced, since a project's would point back into the tree.
    #
    # One directory per process, private to it: a shared one would carry a `.pyc` a command planted in one session
    # into every later one. It goes at exit, and a start removes those of processes no longer running.
    module Pycache
      NAME = "PYTHONPYCACHEPREFIX"

      LOCK = Mutex.new
      @made = {}.freeze
      @owner = Process.pid

      class << self
        # @param paths [Paths]
        # @return [Hash{String => String}] the one name, to be laid over the child's environment
        def env(paths = Paths.new) = { NAME => directory(paths.pycache_dir) }

        private

        # A forked child makes its own, and never removes the parent's.
        def directory(root)
          LOCK.synchronize do
            unless @owner == Process.pid
              @made = {}.freeze
              @owner = Process.pid
            end
            @made = @made.merge(root => make(root)).freeze unless @made.key?(root)
            @made.fetch(root)
          end
        end

        def make(root)
          FileUtils.mkdir_p(root, mode: 0o700)
          sweep(root)
          dir = File.join(root, "#{Process.pid}-#{SecureRandom.hex(4)}")
          Dir.mkdir(dir, 0o700)
          owner = Process.pid
          at_exit { FileUtils.rm_rf(dir) if owner == Process.pid }
          dir
        end

        def sweep(root)
          Dir.children(root).each do |name|
            pid = name[/\A\d+/]&.to_i
            FileUtils.rm_rf(File.join(root, name)) if pid && !running?(pid)
          end
        end

        def running?(pid)
          Process.kill(0, pid)
          true
        rescue Errno::ESRCH
          false
        rescue SystemCallError
          true
        end
      end
    end
  end
end
