# frozen_string_literal: true

module Lain
  module Sandbox
    class NestedRepos
      # When a file was born, which touching, chmodding or linking it does not change, unlike its ctime.
      #
      # Ruby reads it from the stat where the platform has it, as macOS does. A Linux build can lack that, and then
      # GNU `stat` is asked, with an argv and no shell. Where that fails, or the filesystem keeps no birth time and
      # says 0, the ctime stands in, which those three do move.
      class Birth
        TIMEOUT = 5
        ENV_FOR_STAT = { "LC_ALL" => "C" }.freeze

        # @param native [#call] `(File::Stat) -> Time`, raising NotImplementedError where Ruby cannot
        # @param stat_output [#call] `(path) -> String, nil` what `stat --format=%.9W` printed, nil when it failed
        def initialize(native: :birthtime.to_proc, stat_output: method(:printed))
          @native = native
          @stat_output = stat_output
        end

        # @param path [String]
        # @return [Time]
        # @raise [SystemCallError] when the path cannot be read
        def of(path)
          stat = File.lstat(path)
          @native.call(stat)
        rescue NotImplementedError
          from_stat(@stat_output.call(path)) || stat.ctime
        end

        private

        def from_stat(text)
          born = Rational(text.to_s.strip)
          Time.at(born) if born.positive?
        rescue ArgumentError, TypeError, ZeroDivisionError
          nil
        end

        def printed(path)
          env = ENV_FOR_STAT.merge(::Lain::Exec::SecretNames.unset)
          out = Shell::Out.new("stat", "--format=%.9W", "--", path, environment: env, timeout: TIMEOUT).run_command
          out.stdout if Shell::Out.ok?(out)
        rescue Shell::Out::Timeout, SystemCallError
          nil
        end
      end
    end
  end
end
