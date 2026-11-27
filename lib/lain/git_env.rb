# frozen_string_literal: true

module Lain
  # The one owner of which git variables lain scrubs from a git it spawns.
  module GitEnv
    # The names a caller sets on purpose to stamp a commit; the spec helper
    # lets a caller restore only these.
    IDENTITY_NAMES = %w[GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE
                        GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE].freeze

    # The git-context env vars that change which repository, objects, index,
    # work tree, namespace or history a git command sees. A Lain process
    # launched from a git hook -- pre-commit exports these -- would otherwise
    # have its shelled `git` resolve them against the HOOK's repository (or
    # replacement refs, grafts and shallow file) rather than the leased
    # worktree's, so every git call scrubs them. Mapping each to `nil`
    # deletes it in the child (`Process.spawn` semantics, which {Shell::Out}
    # follows), leaving `-C <repository>` the sole authority.
    # GIT_CONFIG_PARAMETERS and GIT_CONFIG_COUNT are how a hook's `-c`
    # settings reach its children; without COUNT, the KEY_n/VALUE_n pairs
    # are ignored, so scrubbing it is enough. The author and committer
    # variables outrank every config file, so an inherited one would stamp
    # lain's commits with the parent's identity; a caller that wants one
    # merges it over the scrub. Never a blanket `GIT_*`:
    # GIT_CONFIG_GLOBAL is set on purpose in specs.
    SCRUB = {
      "GIT_DIR" => nil, "GIT_INDEX_FILE" => nil, "GIT_WORK_TREE" => nil,
      "GIT_PREFIX" => nil, "GIT_COMMON_DIR" => nil,
      "GIT_OBJECT_DIRECTORY" => nil, "GIT_ALTERNATE_OBJECT_DIRECTORIES" => nil,
      "GIT_NAMESPACE" => nil, "GIT_CEILING_DIRECTORIES" => nil,
      "GIT_DISCOVERY_ACROSS_FILESYSTEM" => nil, "GIT_REPLACE_REF_BASE" => nil,
      "GIT_NO_REPLACE_OBJECTS" => nil, "GIT_GRAFT_FILE" => nil, "GIT_SHALLOW_FILE" => nil,
      "GIT_IMPLICIT_WORK_TREE" => nil,
      "GIT_CONFIG_PARAMETERS" => nil, "GIT_CONFIG_COUNT" => nil,
      **IDENTITY_NAMES.to_h { [_1, nil] }
    }.freeze

    # In a partial clone a read that meets a missing object fetches it through
    # the program the repository's own `remote.<name>.uploadpack` names, so a
    # cloned repository could run code through lain's reads; with this set the
    # read fails instead. Only lain's own git gets it: a project's checks and
    # suite run under the bare scrub, and may fetch as their author's do.
    NO_LAZY_FETCH = { "GIT_NO_LAZY_FETCH" => "1" }.freeze

    # The env every git lain spawns runs under, but for the sites that merge only {NO_LAZY_FETCH}: an approval
    # asks git what a model's command would see (ComposedTerm::Repository, LeaseCommit), and the shadow
    # repository keeps the user's global config and merges GIT_NO_REPLACE_OBJECTS=1 onto this, so each
    # scrubs to its own rule.
    SPAWN = SCRUB.merge(NO_LAZY_FETCH).freeze

    # {SPAWN} for a git whose hooks, filters and credential helpers a model can influence: it also loses every
    # secret-shaped name the process holds. Read per call, because the process env changes.
    # @return [Hash{String => String, nil}]
    def self.scrubbed_spawn = SPAWN.merge(Exec::SecretNames.unset)

    TRUE_WORDS = %w[true yes on].freeze
    FALSE_WORDS = %w[false no off].freeze
    INT64 = (-(2**63)..((2**63) - 1))
    UNITS = ["", "k", "m", "g"].freeze
    private_constant :TRUE_WORDS, :FALSE_WORDS, :INT64, :UNITS

    # git reads a variable such as GIT_CONFIG_NOSYSTEM through git_env_bool: a
    # word, else an integer with an optional k, m or g suffix, so "2" and "0x10"
    # are true. A value git refuses dies there; lain reads it as false.
    # @param value [String, nil]
    # @return [Boolean]
    def self.set?(value)
      word = value.to_s.downcase
      TRUE_WORDS.include?(word) || (!FALSE_WORDS.include?(word) && nonzero_integer?(value.to_s))
    end

    # @param name [String]
    # @return [Boolean]
    def self.git_variable?(name)
      name.start_with?("GIT_")
    end

    # @param except [Array<String>] names to leave alone, such as one set on purpose
    # @param env [Hash{String=>String}]
    # @return [Hash{String=>nil}] a nil entry (delete in the child) for each GIT_ variable
    def self.ambient(except: [], env: ENV)
      env.keys.select { git_variable?(_1) }.difference(except).to_h { [_1, nil] }
    end

    # git parses with strtoimax, which skips leading space, reads 0x and 0 prefixes and
    # dies on overflow.
    def self.nonzero_integer?(text)
      match = text.match(/\A\s*([+-]?(?:0[xX]\h+|\d+))([kKmMgG]?)\z/)
      number = match && Integer(match[1], exception: false)
      !number.nil? && number != 0 && INT64.cover?(number * (1024**UNITS.index(match[2].downcase)))
    end
    private_class_method :nonzero_integer?
  end
end
