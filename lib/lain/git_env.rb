# frozen_string_literal: true

module Lain
  # The one owner of which git variables lain scrubs from a git it spawns.
  module GitEnv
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
    # are ignored, so scrubbing it is enough. Never a blanket `GIT_*`:
    # GIT_CONFIG_GLOBAL is set on purpose in specs.
    SCRUB = {
      "GIT_DIR" => nil, "GIT_INDEX_FILE" => nil, "GIT_WORK_TREE" => nil,
      "GIT_PREFIX" => nil, "GIT_COMMON_DIR" => nil,
      "GIT_OBJECT_DIRECTORY" => nil, "GIT_ALTERNATE_OBJECT_DIRECTORIES" => nil,
      "GIT_NAMESPACE" => nil, "GIT_CEILING_DIRECTORIES" => nil,
      "GIT_DISCOVERY_ACROSS_FILESYSTEM" => nil, "GIT_REPLACE_REF_BASE" => nil,
      "GIT_NO_REPLACE_OBJECTS" => nil, "GIT_GRAFT_FILE" => nil, "GIT_SHALLOW_FILE" => nil,
      "GIT_IMPLICIT_WORK_TREE" => nil,
      "GIT_CONFIG_PARAMETERS" => nil, "GIT_CONFIG_COUNT" => nil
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
  end
end
