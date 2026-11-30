# frozen_string_literal: true

require "fileutils"
require "securerandom"
require "tmpdir"

module Lain
  module Isolation
    module Verifier
      # The directory a verify's suite is given as its TMPDIR, and the sweep of one a killed holder left behind.
      class Scratch
        LEFT_BEHIND = /\A#{StaleGroup::TMP_PREFIX}\h{8}\z/

        # @param state_home [String] lain's state directory, whose `verify` subdirectory is tried first
        # @param timeout [Numeric] seconds a run may last, which an entry must outlive to be swept
        # @param notice [#call] told, in words, why a place was refused and where the TMPDIR ended up
        def initialize(state_home:, timeout:, notice: ParentLock::Silent)
          @timeout = timeout
          @notice = notice
          @verify_root = File.join(state_home, "verify")
          @roots = [@verify_root, Dir.tmpdir]
        end

        # A run a killed holder left behind: only an entry named exactly as {#within} names one (a name
        # glued to other characters is missed, on purpose), a real directory of this user, older than a run may
        # last. Never a link, never outside the state directory, and removal follows no link at any level.
        # @return [nil]
        def sweep
          return unless own_directory?(@verify_root)

          Dir.children(@verify_root).grep(LEFT_BEHIND).each { remove_if_stale(File.join(@verify_root, _1)) }
        rescue SystemCallError
          nil
        end

        # Outside the checkout and every repository, so a suite that asks git or cargo about a fixture under its
        # TMPDIR never finds the checkout's own .git or Cargo.toml. On the checkout's device for an unboxed run,
        # whose suite may hard-link or rename out of TMPDIR; boxed, TMPDIR is its own mount, so nothing links or
        # renames across it whatever the device.
        # @param checkout [String] the candidate's checkout, which TMPDIR must stay clear of
        # @yieldparam dir [String] the TMPDIR, removed afterwards
        def within(checkout)
          dir = made_outside(checkout) || made_beside(checkout)
          yield dir
        ensure
          FileUtils.rm_rf(dir) if dir
        end

        private

        def remove_if_stale(path)
          stat = File.lstat(path)
          return unless own_directory?(path) && Time.now - stat.mtime > @timeout

          FileUtils.remove_entry_secure(path, true)
        end

        def own_directory?(path)
          stat = File.lstat(path)
          stat.directory? && stat.owned?
        rescue SystemCallError
          false
        end

        def made_outside(checkout) = @roots.lazy.filter_map { made_in(_1, checkout) }.first

        def made_in(root, checkout)
          FileUtils.mkdir_p(root, mode: 0o700)
          reason = refusal(root, checkout)
          return refused(root, reason) if reason

          File.join(File.realpath(root), "#{StaleGroup::TMP_PREFIX}#{SecureRandom.hex(4)}").tap { Dir.mkdir(_1, 0o700) }
        rescue SystemCallError => e
          refused(root, e.message)
        end

        def refusal(root, checkout)
          real = File.realpath(root)
          if root == @verify_root && !own_directory?(root) then "it is a link, or not a directory of this user"
          elsif device_of(real) != device_of(checkout) then "it is on another device than the checkout"
          elsif real.start_with?("#{checkout}/") then "it is inside the checkout"
          elsif (repo = ancestry(real).find { File.exist?(File.join(_1, ".git")) }) then "#{repo} is a repository"
          end
        end

        def refused(root, reason) = nil.tap { @notice.call("#{root} is not used for a verify's TMPDIR: #{reason}") }

        def device_of(path) = File.stat(path).dev

        def ancestry(path) = Enumerator.produce(path) { File.dirname(_1) }.take_while { _1 != "/" }

        # The checkout's own tmp is the last resort, and the notice says what the suite then cannot rely on.
        def made_beside(checkout)
          @notice.call("no directory outside #{checkout} and its repository can hold this verify's TMPDIR, so it " \
                       "is made inside the checkout, where git and cargo find the checkout from it")
          File.join(checkout, "tmp", "#{StaleGroup::TMP_PREFIX}#{SecureRandom.hex(4)}").tap { FileUtils.mkdir_p(_1) }
        end
      end
    end
  end
end
