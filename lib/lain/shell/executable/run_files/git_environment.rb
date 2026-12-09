# frozen_string_literal: true

module Lain
  module Shell
    class Executable
      class RunFiles
        # The GIT_ variables a call sets, read as the option that does the same is read. A name this does not know can
        # name a repository, a config or a program, so one a call sets reads as unknown.
        class GitEnvironment
          # `-c` and `--config-env` read through only for a key no command or file hangs off. Every other key can
          # name a program git then runs (fsmonitor, pager, an alias, sshCommand), so it reads as unknown.
          INERT_KEY = /\A(?:(?:color|advice|log|format)\.[a-z0-9.-]+|user\.(?:name|email)|core\.quotepath|
                          init\.defaultbranch|diff\.noprefix)\z/x

          # Names that leave the repository and its config alone, and run nothing.
          HARMLESS = [*GitEnv::IDENTITY_NAMES, "GIT_CONFIG_NOSYSTEM", "GIT_TERMINAL_PROMPT",
                      "GIT_OPTIONAL_LOCKS"].freeze

          # The variable and the option that names the same path.
          PATHS = { "GIT_DIR" => "git-dir", "GIT_WORK_TREE" => "work-tree" }.freeze

          # Not GIT_ names, but they decide which global config git reads, as GIT_CONFIG_GLOBAL does.
          LOCATING = %w[HOME XDG_CONFIG_HOME].freeze

          CONFIG_PAIR = /GIT_CONFIG_(?:COUNT|KEY_\d+|VALUE_\d+)\z/

          # What git runs, by the program it names rather than by a repository or a config.
          PROGRAMS = %w[GIT_PAGER GIT_EDITOR GIT_SEQUENCE_EDITOR GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS
                        GIT_EXTERNAL_DIFF GIT_PROXY_COMMAND].freeze

          # What a hook's `-c` settings arrive as: each a quoted key, and a quoted value after an `=`; a quote
          # inside either is escaped in a way this does not read.
          PARAMETERS = "GIT_CONFIG_PARAMETERS"
          PARAMETER = /'([^']*)'(?:='([^']*)')?/
          PARAMETER_LIST = /\A(?:'[^']*'(?:='[^']*')?(?: |\z))+\z/

          # @param setting [String, nil] `key=value`
          # @return [Boolean] whether the key is one no command or file hangs off
          def self.inert?(setting)
            key, separator, = setting.to_s.partition("=")
            !separator.empty? && key.downcase.match?(INERT_KEY)
          end

          # @param inherited [Hash{String=>String}] what the stage's env was before the call set anything, so a
          #   name the child merely inherits is the host's own and not the call's
          def initialize(inherited:)
            @inherited = inherited
            freeze
          end

          # @param env [Hash{String=>String}] what the stage inherits, the call's assignments laid over it
          # @return [Hash{String=>String}, nil] the paths the variables named, keyed as the options are; nil on one
          #   not known to be harmless
          def read(env)
            set = env.select do |name, value|
              (GitEnv.git_variable?(name) || LOCATING.include?(name)) && @inherited[name] != value
            end
            set.slice(*PATHS.keys).to_h { |name, value| [PATHS.fetch(name), value] } if sound?(set, env)
          end

          # @param env [Hash{String=>String}] as for {#read}
          # @return [Array<String>] what each program variable the call set says to run, the empty ones left out
          def programs(env)
            env.select { |name, value| PROGRAMS.include?(name) && @inherited[name] != value && !value.empty? }.values
          end

          private

          def sound?(set, env)
            rest = set.reject { |name, _| known?(name) }
            rest.except(*PATHS.keys).empty? && rest.values.none?(&:empty?) &&
              (set.keys.none? { _1.match?(CONFIG_PAIR) } || inert_pairs?(env)) &&
              (set[PARAMETERS].nil? || inert_parameters?(set[PARAMETERS]))
          end

          def known?(name)
            HARMLESS.include?(name) || PROGRAMS.include?(name) || name == PARAMETERS || name.match?(CONFIG_PAIR)
          end

          def inert_parameters?(value)
            value.match?(PARAMETER_LIST) &&
              value.scan(PARAMETER).all? { |key, setting| self.class.inert?(setting ? "#{key}=#{setting}" : key) }
          end

          def inert_pairs?(env)
            count = env["GIT_CONFIG_COUNT"].to_s
            count.match?(/\A\d+\z/) && count.to_i.times.all? { inert_pair?(env, _1) }
          end

          def inert_pair?(env, at)
            value = env["GIT_CONFIG_VALUE_#{at}"]
            !value.nil? && self.class.inert?("#{env["GIT_CONFIG_KEY_#{at}"]}=#{value}")
          end
        end
      end
    end
  end
end
