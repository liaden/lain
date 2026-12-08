# Stage 3c: cleanup before the deletions

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

These 13 cards carry out the simplification that 2 read-only reviews found on 2026-12-08 (a growth audit and a critique of the sandbox tree), checked against `9ec924e2b` and revised after the plan critique of the same day. None waits on a trial gate. Each depends only on another card here where it changes the same file or builds on its new unit. T240 must land before T187 and T188 delete the Confine tables the sandbox still reads, and T252 before they edit the Confine files it rewrites. T244 was merged into T243; its id stays retired. Stage 4d (in `cards-3-4.md`) holds T251, the one finding that waits for stage 4.

Between them the 13 cards cut about 550 lib and 900 spec lines, and they let T187 and T188 delete about 1,100 lines that the sandbox would otherwise still read. The estimates are the reviews', checked against the line counts at `9ec924e2b`; each card restates its own.

## Dependency graph

```mermaid
flowchart LR
  T183:::ext
  T185:::ext
  T187:::ext
  T188:::ext
  T198:::ext
  T208:::ext
  T209:::ext
  T251:::ext
  Q10:::ext
  T248
  T253 --> T240
  T254 --> T240
  T254 --> T241
  T240 --> T242
  T240 --> T243
  T240 --> T252
  T241 --> T245
  T242 --> T245
  T252 --> T245
  T252 --> T246
  T245 --> T247
  T241 --> T249
  T245 --> T249
  T242 --> T250
  T252 --> T250
  T240 --> T187
  T252 --> T187
  T240 --> T188
  T252 --> T188
  T243 --> T188
  T243 --> T185
  T254 --> T185
  T245 --> T198
  T243 --> T208
  T243 --> T251
  T240 --> T209
  T241 --> T209
  T242 --> T209
  T243 --> T209
  T245 --> T209
  T246 --> T209
  T248 --> T209
  T249 --> T209
  T250 --> T209
  T252 --> T209
  T253 --> T209
  T240 --> Q10
  T241 --> Q10
  T242 --> Q10
  T243 --> Q10
  T245 --> Q10
  T246 --> Q10
  T248 --> Q10
  T249 --> Q10
  T250 --> Q10
  T252 --> Q10
  T253 --> Q10
  classDef ext stroke-dasharray: 4 3
```

T247 deletes nothing; it is a split, and nothing measures it after. T254 deletes nothing either; it makes 5 spec files fail where they now skip. T183 shares `spec/lain/cli/wiring/board_build_spec.rb` with T243 and has no edge to it: T183 rebases over T243 if T243 has landed.

T253 and T254 are small and can start now; T240 and T241 wait on them only because they edit the same files. T248 can start now too.

A card here whose file an in-flight card outside this graph holds waits for that card; the main session orders those by hand. Stage 2a cards share files with these (T136 to T139, T141, T143 to T146, T149, T150, T153, T155 to T159, T161 to T163, T166, T167, T172, T174 to T178, T211, T212). None is logged landed in the main plan's Execution log, though many read as landed from the commit subjects on `main` at `9ec924e2b`; check the run's Execution log before starting. Every card of stages 0a, 0b and 1 that shares a file with these is logged landed. Also known at drafting: F26 (`lib/lain/sandbox/hidden.rb`, ahead of T246) if it has not landed, and F77 (`lib/lain/cli/tool_guard.rb`, `lib/lain/cli/switchboard.rb`), which T243 edits at 1 line of `switchboard.rb`.

## Tasks

### T240: Move the sandbox's reads of Confine's tables and git config reader into the sandbox          [risk: high]

**Depends on:** none; also after T253 and T254 (T253 edits `lib/lain/isolation/host_box.rb`, T254 `spec/lain/sandbox/run_later_binds_spec.rb`; order set at assembly)
**Files:** `lib/lain/sandbox/git_config.rb` (new), `lib/lain/isolation/git_pointer.rb`, `lib/lain/sandbox/decision.rb`, `lib/lain/sandbox/argv.rb`, `lib/lain/sandbox/includes.rb`, `lib/lain/sandbox/run_later.rb`, `lib/lain/sandbox/run_later_binds.rb`, `lib/lain/sandbox/git_dir.rb`, `lib/lain/sandbox/toolchains/mise.rb`, `lib/lain/sandbox/toolchains/rust.rb`, `lib/lain/confine/profile.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/isolation/host_box.rb`, `lib/lain/sensitivity/policy.rb`, `lib/lain/tools/git_show/repository.rb`, `spec/lain/sandbox/git_config_spec.rb` (new), `spec/lain/isolation/git_pointer_spec.rb`, `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/sandbox/decision_spec.rb`, `spec/lain/sandbox/run_later_spec.rb`, `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/sandbox/toolchains_spec.rb`
**Reuse:** `Isolation::GitPointer` (`target`, `read`), `Confine::Profiles::Sealed`'s config read (`profiles.rb:757-941`), `Confine::Profile::Seal`'s git names and git ask (`profile.rb:957-1101`), `Sandbox::Caches::CARGO` (`caches.rb:59-61`), `Sandbox::Toolchains::Host` (`toolchains/host.rb`: `rustup`, `installs`, `cargo`)
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::ToolsetBuild` (`toolset_build.rb:516`) -> `Sandbox::Unit.for_chat` -> `Parts.standard` -> `Toolchains.discover` (the mise pin files), `GitDir.for`, `RunLaterBinds.new`; `CLI::Switchboard` (`switchboard.rb:513`) -> `Sandbox::Policy` -> `Decision.for`

T187 and T188 delete Confine's per-program tables and tiers, and the sandbox still reads Confine at these sites (checked at `9ec924e2b`):
- `sandbox/decision.rb:20-22`: `INSTALLS`, `CACHES` and `SYSTEM_WRITES` are built from `Confine::Profile::HOME_EXEC`, `INSTALLS`, `CARGO_WRITES` and `SYSTEM_WRITE`. T187 deletes `CARGO_WRITES`; T188 deletes the reader profile, the only other reader of `HOME_EXEC`.
- `sandbox/toolchains/mise.rb:11`: `Confine::Profiles::MisePins::CONFIGS` and `TOOL_VERSIONS`. T187 deletes `MisePins`.
- `sandbox/toolchains/rust.rb:54`: `Confine::Profile::TOOLCHAIN_FILES`.
- `sandbox/git_dir.rb:30,166,169` and `sandbox/run_later_binds.rb:191-201,274,283`: `Profile::Seal::ALTERNATES`, `Profiles.read`, `Profiles::Unreadable` and `Seal.git_dirs`.
- `sandbox/includes.rb:32`: `Profiles.named_by`.
- `sandbox/run_later.rb:13,30,40,49`: `Seal::ALTERNATES`, `PROJECT_SEALED` and `Seal.git_names`.

`Profile.landing` is a Confine read too; T252 moves it, separately, because it reaches the secret boundary.

Put each constant with the unit that reads it, so the sandbox names nothing T187 or T188 deletes and no grab-bag module holds them:
- `RunLater::SEALED` (was `PROJECT_SEALED`, `profile.rb:92-94`): `RunLater` reads it at `run_later.rb:30,40`; `sensitivity/policy.rb:160` and Confine's `Seal` read it from there. It keeps its value and order (`profile_spec.rb:368` pins them), and it spells its toolchain names by splicing the 2 constants below, so each name is written once.
- `Toolchains::Rust::TOOLCHAIN_FILES` and `Toolchains::Rust.toolchain_file?` (were `profile.rb:81-87`): `rust.rb:54` reads them; `host_box.rb:209` and `profiles.rb:269` read them from there.
- `Toolchains::Mise::FILES` holds the mise pin names as its own list (today it is built from `MisePins`, `mise.rb:11`, which is built from `PROJECT_SEALED`); `MisePins` reads it until T187 deletes `MisePins`.
- `Sandbox::GitConfig`: `read(root)` (was `Profiles.read`), `named_by(file)` (was `Profiles.named_by`), `Unreadable` (was `Profiles::Unreadable`), `ALTERNATES` (was `Seal::ALTERNATES`), and for now `dirs(root, tmpdir:)` (was `Seal.git_dirs`, `profile.rb:1072-1101`) and `git_names(root, common, gitdir)` (was `Seal.git_names` and its private `in_git`, `profile.rb:998-1007`). It takes the config half of `Sealed` (`DEADLINE`, `CONFIG_ASKS`, the include keys, `Configs`, the git ask); Confine's `Sealed` keeps only its profile cache and reads `GitConfig` for the rest. T242 moves `dirs`, `git_names` and `ALTERNATES` on into `GitLayout`, where the git dir's names are one table; they stop here first so T187 and T188 are not held for T242.
- `Isolation::GitPointer` takes `linked_admin` and `common_of` from `Confine::Profile::GitPointer` (`profile.rb:728-795`), which `GitConfig.dirs` needs and which `sensitivity/policy.rb:266-269` and `tools/git_show/repository.rb:144-146` also read. The module of that name already exists with `read` and `target`; this joins the two. Their rules do not change here; T242 changes `common_of`.
- `Decision` derives its dirs from the parts that mount them, with no literal: `CACHES` from `Caches::CARGO.map(&:at)` under the cargo home, `INSTALLS` from `Toolchains::Host`'s `rustup` (its `toolchains`), `installs` and `cargo` (its `bin`) for the home it is given, and `SYSTEM_WRITES` from one `Argv` constant that names what the argv builder leaves writable (`/tmp` from `Argv::TMPFS_ROOTS`, `/dev/null` under `Argv::ROOT`'s `--dev /dev`). A literal list would freeze a drift that is already there: `Caches::CARGO` mounts `.package-cache-mutate` and `CARGO_WRITES` lacks it, so a write there is a leave today though the box lets it land.

What stays a Confine read in the sandbox after this card: `Confine::Bwrap` and `Confine::Probe`, whole classes that T188 keeps (`argv.rb:31`, `proxy_part.rb:37`, `unit.rb:338`, `gap.rb:63`, and the specs that build a real probe, such as `gap_spec.rb:38-39`); `Confine::Sandbox::Containment` (`policy_spec.rb:604`), which T188 keeps or deletes by its own grep; and `Confine::Profile.landing`, which T252 moves.

This is a move with one behaviour change, the cargo cache drift, which gets a failing spec first. The existing specs guard the rest, plus the grep criteria below. About 0 lines net in lib (the moved code is about 250 lines), and it is what lets T187 and T188 delete about 1,100 lines.

**Acceptance criteria**

```gherkin
Scenario: the sandbox names no Confine constant that stage 4b deletes
  Given the tree after the card
  When "grep -rnE 'Confine::' lib/lain/sandbox lib/lain/sandbox.rb spec/lain/sandbox" runs
  Then every match names Confine::Bwrap, Confine::Probe, Confine::Sandbox::Containment or Confine::Profile.landing
```
Spec file: `spec/lain/sandbox/git_config_spec.rb` (the grep goes in the report)

```gherkin
Scenario: a write to cargo's mutate lock is inside, as the box mounts it
  Given a home whose cargo home holds .package-cache-mutate
  When Decision answers a bash call that writes <home>/.cargo/.package-cache-mutate
  Then no write leave is answered, where at 9ec924e2b a write leave was
  And "grep -nE '\"\\.(rustup|cargo|local|bundle)|\"/tmp\"|\"/dev/null\"' lib/lain/sandbox/decision.rb" matches nothing
```
Spec file: `spec/lain/sandbox/decision_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: the git config read moved whole
  Given a checkout whose config includes a file that includes another
  When Sandbox::GitConfig.read runs over it
  Then it names both included files and the hooks dir, as Confine::Profiles.read did
  And a fifo named as an include raises GitConfig::Unreadable within the deadline
```
Spec file: `spec/lain/sandbox/git_config_spec.rb` (the examples move from `spec/lain/confine/profiles_spec.rb` and `spec/lain/sandbox/run_later_binds_spec.rb:363,374,1247`; none is rewritten)

```gherkin
Scenario: each moved constant is written once, beside its reader
  Given the tree after the card
  When "grep -rnE 'PROJECT_SEALED|Profile::TOOLCHAIN_FILES|Profile\\.toolchain_file\\?|MisePins::(CONFIGS|TOOL_VERSIONS)|Seal::ALTERNATES|Profile::GitPointer' lib spec" runs
  Then it matches nothing
  And RunLater::SEALED equals the value and order PROJECT_SEALED held at 9ec924e2b
```
Spec file: `spec/lain/sandbox/run_later_spec.rb` (the value example moves from `spec/lain/confine/profile_spec.rb:368`)

**Interface**

```ruby
module Lain
  module Isolation
    module GitPointer
      def self.linked_admin(root, tmpdir: Dir.tmpdir) = ...
      def self.common_of(admin) = ...
    end
  end

  module Sandbox
    module GitConfig
      class Unreadable < Error; end
      ALTERNATES = ...
      def self.read(root) = ...            # Configs: globals, origins, named, includes, hooks
      def self.named_by(file) = ...        # Array<String>
      def self.dirs(root, tmpdir: Dir.tmpdir) = ...      # moves on into GitLayout
      def self.git_names(root, common, gitdir) = ...     # moves on into GitLayout
    end

    module RunLater
      SEALED = ...
    end
  end
end
```

**Stop and report if:**
- `Sealed`'s config read cannot be cut from its profile cache (`Kept`, `profiles.rb:763`) without changing what the workspace profile caches. Move what separates cleanly and name what did not.
- `.bundle/cache` (in `Decision::CACHES` at `9ec924e2b`) has no part that mounts it (`grep -rn '\.bundle' lib/lain/sandbox` finds only `decision.rb:21` and a seed list in `caches/pre_commit_seed.rb`). Dropping it makes a write there ask for a grant, which is the user's call: keep it as the one named exception, with a comment saying why, and report it.
- Deriving `INSTALLS` from `Toolchains::Host` would need the host env inside `Decision` to answer as today (a moved `CARGO_HOME`). Build the host from the home alone, as today's literals assume, and report the env case for a later card.
- `bin/zeitwerk-census --check` names a new orphan: `GitConfig` must live at its own path.
- A Confine read in `lib/lain/sandbox` is not in the list above (the list is from `grep -rn "Confine::" lib/lain/sandbox` at `9ec924e2b`). Move it the same way and name it in the report.
- The card goes past about 35 changed call sites outside `lib/lain/confine`. The count at drafting is about 30; a larger one means a reader was missed, so list it before going on.

---

### T241: Give the proxy and the gh shim one per-call socket registry and one forwarded part          [risk: medium]

**Depends on:** none; also after T254 (both edit `spec/lain/sandbox/gh_shim_spec.rb`; order set at assembly)
**Files:** `lib/lain/sandbox/call_sockets.rb` (new), `lib/lain/sandbox/forwarded_socket.rb` (new), `lib/lain/sandbox/proxy/server.rb`, `lib/lain/sandbox/gh_shim/server.rb`, `lib/lain/sandbox/proxy_part.rb`, `lib/lain/sandbox/gh_shim.rb`, `spec/lain/sandbox/call_sockets_spec.rb` (new), `spec/lain/sandbox/forwarded_socket_spec.rb` (new), `spec/lain/sandbox/proxy/server_spec.rb`, `spec/lain/sandbox/gh_shim/server_spec.rb`, `spec/lain/sandbox/proxy_part_spec.rb`, `spec/lain/sandbox/gh_shim_spec.rb`
**Reuse:** `Proxy::Server`'s registry: `path` (`proxy/server.rb:95-100`), `listen` with its CLOSING guard (`:108-117`), `close`, which forgets the call last (`:124-129`), `stop`, the cancel-safe `calls` lock (`:147-157`), `shut`, `settled`; its specs at `proxy/server_spec.rb:1028-1201` (named, cancelled close, lock held by a thread, lock never spun)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Unit.for_chat` -> `Parts.standard` -> `Parts.proxy` (`parts.rb:87-93`) -> `Proxy::Server.new`, and `Parts.gh` (`parts.rb:73-80`) -> `GhShim.new` -> `GhShim::Server.new`

Both servers keep a socket per call, named by the call id, under the unit's runtime dir. The proxy's registry was hardened and the gh shim's copy was not. `GhShim::Server#close` (`gh_shim/server.rb:100-105`) takes the listener out of its table first, under the lock, then closes it, then forgets the name:
- A close cancelled inside `Listener#close` (`:336-344`), after the table delete, leaves the gh processes it started unkilled (`end_process`, `:339`), the socket file on disk (`File.unlink`, `:341`) and the call's name kept. A later close of that call finds no listener and does nothing, and a later listen gets the same name and binds over a path that still exists, which fails with `UNBOUND`. The proxy keeps the listener in its table until it is settled and forgets the call last (`proxy/server.rb:124-129`), so a cancelled close can be asked for again.
- A listen that arrives during that call's close, after the table delete and before the name is forgotten, binds a fresh socket at the closing name. The close then forgets the name, and nothing will close the fresh listener. The proxy refuses a listen on a closing listener (`CLOSING`, `proxy/server.rb:113`).

Extract `Sandbox::CallSockets`, the per-call registry with the proxy's lock, its forget-last close and its CLOSING guard, and have both servers use it. Extract `Sandbox::ForwardedSocket`, a mixin for a part whose call socket is bound at a fixed path inside and reached through lain-fence `--forward` (`proxy_part.rb` `binds`, `fence_args`, `arm`, `stop`; `gh_shim.rb` the same 4). `ProxyPart` keeps its restart logic and `GhShim` its stub bind; what they share goes in the mixin.

Tests first: the 2 gh shim defects each get a spec that is red on `9ec924e2b` and shown red before the extraction. The proxy's registry specs move to `call_sockets_spec.rb` and run once there; each server's spec keeps only what is its own. The CLOSING message names the proxy (`proxy/server.rb:39`), so each server hands the registry its own words. This is on the proxied bash path. About 120 lib and 100 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: a gh shim close cancelled after it took the listener can be asked for again
  Given call "c1" listening on the gh shim server, with a gh process it started still running
  When c1's close is cancelled inside the listener's close, after the listener left the table
  Then a later close of "c1" kills that gh process, removes the socket file and forgets the name
  And a listen for "c1" after that opens a new socket, where at 9ec924e2b it raised UNBOUND
```
Spec file: `spec/lain/sandbox/gh_shim/server_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: a gh shim listen during that call's close is refused
  Given call "c1" whose close has begun and has not forgotten its name
  When listen is asked for "c1"
  Then it raises the CLOSING error, where at 9ec924e2b it bound a fresh socket that no close then reached
```
Spec file: `spec/lain/sandbox/gh_shim/server_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: both servers keep their sockets in the one registry
  Given the tree after the card
  When "grep -nE 'synchronize|try_lock|@listeners|@names' lib/lain/sandbox/proxy/server.rb lib/lain/sandbox/gh_shim/server.rb" runs
  Then no match is a per-call table or its lock, and CallSockets holds the only copy
```
Spec file: `spec/lain/sandbox/call_sockets_spec.rb` (the proxy's moved examples, run against CallSockets)

```gherkin
Scenario: a forwarded part binds and forwards its socket the same way for both
  Given a ProxyPart and a GhShim over the same call
  When binds and fence_args are read
  Then each binds its call socket at its INSIDE path and forwards its loopback address there with --no-unix-sockets
  And a call that is none gets no binds, no env and no fence args from either
```
Spec file: `spec/lain/sandbox/forwarded_socket_spec.rb`

```gherkin
Scenario: the proxied bash call did not slow
  Given 3 logs from bin/hot-path-bench --record before the card and 3 after, each at a load under 2, after rake compile
  When the bash_true_sandbox_proxied medians are compared
  Then the median after is at or under the median before
```
Spec file: not a spec; the 6 log names and both medians go in the report (the row has no ceiling, so `--check` cannot be the test)

**Stop and report if:**
- The gh shim's listener (`gh_shim/server.rb:300-370`) cannot answer the registry's `closed?`, `shut` and `settle` without a change to how it ends a running gh. Report the shape; do not change gh's ending in this card.
- The registry's cancel-safety specs need the proxy's `Refusal` data to pass. Keep refusals in `Proxy::Server` and give the registry a hook that answers them.
- Moving the specs changes the example count by more than the examples deleted as duplicates; say which were dropped and why each was a duplicate.
- The proxied median rises. Do not seed or raise a ceiling here (seeding one is its own commit); report both medians.

---

### T242: Read the git layout once per call, shared by GitDir and RunLaterBinds          [risk: high]

**Depends on:** T240
**Files:** `lib/lain/sandbox/git_layout.rb` (new), `lib/lain/sandbox/git_config.rb`, `lib/lain/isolation/git_pointer.rb`, `lib/lain/sandbox/git_dir.rb`, `lib/lain/sandbox/run_later_binds.rb`, `lib/lain/sandbox/run_later.rb`, `lib/lain/sandbox/nested_repos.rb`, `spec/lain/sandbox/git_layout_spec.rb` (new), `spec/lain/sandbox/git_config_spec.rb`, `spec/lain/isolation/git_pointer_spec.rb`, `spec/lain/sandbox/git_dir_spec.rb`, `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/sandbox/run_later_spec.rb`, `spec/lain/sandbox/nested_repos_spec.rb`
**Reuse:** `Sandbox::GitConfig.read`, `.dirs` and `.git_names` (T240), `Isolation::GitPointer.common_of` (T240), `GitDir.layout_of` and `.linked_common` (`git_dir.rb:57-82`), `RunLaterBinds#layout_of_git` and `#plain_dirs` (`run_later_binds.rb:273-291`), `Isolation::Clone::Guard.git_dirs`
**Shared-file wiring:** `lib/lain/sandbox/parts.rb`: build one `GitLayout::Reader.new(root:)` in `Parts.standard` and pass it as `layout:` to `GitDir.for` (in `granted_and_held`) and to `RunLaterBinds.new` (in `run_later`); hand back the diff
**Reachable from:** `Sandbox::Exec#call` -> each part's `arm(call)` (`exec.rb:102`): `GitDir#arm` (`git_dir.rb:126`) and `RunLaterBinds#arm` (`run_later_binds.rb:74`), both built by `Parts.standard`

Each bash call asks git for the checkout's layout more than once. `RunLaterBinds#arm` reads the config through `GitConfig.read` (1 git process) and, in a linked worktree that is not a lease clone, asks `git rev-parse` through `GitConfig.dirs` (a 2nd). `GitDir#arm` reads the config again in `GitDir#layout` (`git_dir.rb:165-170`) whenever the common dir lies outside the checkout. A plain checkout spawns git once at arm; a linked worktree spawns it 3 times. Add `Sandbox::GitLayout`: one read per call id, which both parts are handed, that answers the common dir, the git dir, the hooks dir and the includes. One git process per bash call in both shapes. `RunLater::GitDirs` (`run_later.rb:10`) folds into it, and `GitConfig.dirs`, `GitConfig.git_names` and `GitConfig::ALTERNATES` move into it from T240.

**How the reader is shared.** `Exec` arms a call's parts in order on one thread (`exec.rb:102`), so `GitDir` and `RunLaterBinds` of one call never read at once: the first to arm reads and stores, the second finds it. One `Mutex` guards the table only, never a git read, so different call ids read at the same time. Two threads asking for one call id is not reachable today; if it happens, the later read is dropped when it is stored, which costs a git process and never a wrong answer. `RunLaterBinds#after` (`run_later_binds.rb:96`) forgets the call: `Parts.standard` puts that part last (`parts.rb:42`), and `Exec#after` reaches every part's `after` through `Unit#in_turn` even when an earlier part's raised (`exec.rb:154-158`). `GitDir#after` does not forget. `GitDir#start` (`git_dir.rb:112-118`) runs outside any call and reads a layout that is not stored.

**Which common dir is believed.** The commondir file is parsed 4 ways in the tree, and 3 of them are in this card's scope:
- `GitDir.linked_common` (`git_dir.rb:68-77`) believes a `commondir` only when the common dir's `worktrees/<name>/gitdir` names the `.git` back.
- `GitPointer.common_of` (moved by T240 from `profile.rb:783-791`) believes it only when the git dir is laid out at `<common>/worktrees/<name>` and the common dir has no `commondir` of its own.
- `NestedRepos#common_of` (`nested_repos.rb:299-304`) follows any `commondir`, since it asks which config files git will read in a repo a call made.

These are 2 questions, so `GitLayout` answers them with 2 names:
- `vouched_common`, an instance answer: the common dir lain may bind writable for this checkout. It holds only when both of the first 2 rules hold. A common dir whose own `commondir` resolves to that common dir itself is not a redirect, and does not refuse it: lain's own common dir holds such a file (`/home/tara/dev/lain/.git/commondir`, holding `.`, written 2026-11-27 05:36), and the second rule refuses it today, for every linked worktree on this box. Today that refusal is quiet: `Seal.git_dirs` answers nothing for these worktrees (its `one_repository?`, `profile.rb:1098-1100`), so `RunLaterBinds` binds none of the common dir's run-later names, and only `GitDir`'s back-reference rule keeps the common dir bound. Under the stricter rule without this exception, `GitDir` would lose it too, the common dir would go unbound, and every commit in a sandboxed worktree would fail. With the exception, both parts get the common dir, which also restores `RunLaterBinds`' binds over it. The rule lives in `GitPointer.common_of`, so `sensitivity/policy.rb:266-269` and `tools/git_show/repository.rb:144-146`, which read nil for these worktrees today, read the common dir after.
- `GitLayout.named_common(gitdir)`, a class function over any git dir: the common dir git itself will follow, by git's own rule. `NestedRepos` reads it for nested git dirs. Following any `commondir` there is safe for 2 reasons the card must keep: a config is read only inside the checkout (`within?`, `nested_repos.rb:235`), and a pointer out of it is trimmed only where it is writable and was written since the call began (`pointed`, `:174-179`); a gitlink-forced config is rewritten with every key removed (`:125`, `:322`).

The stray `.git/commondir` is noted here only: a separate card the main session files traces where it came from. This card neither deletes nor writes it.

The 4th parse, `HostBox::GitDir#common_of` (`host_box.rb:355-358`), moves in T250.

**One table of git dir names.** Six lists name the files under a git dir that git reads or runs later; they merge into 1 table in `GitLayout`, each name tagged with what it is (config, hooks, redirect, object store pointer, worktree admin), and each reader takes the tags it needs:
- `RunLater::GIT_STATE` (`run_later.rb:14-15`)
- the `%w[hooks config]` of `RunLater.git_paths` (`run_later.rb:45`)
- `GitConfig.git_names` (moved by T240 from `Seal.in_git`, `profile.rb:1000-1006`)
- `GitDir::HELD`, `HOOKS` and `#own` (`git_dir.rb:29-31,262`)
- `RunLaterBinds::REDIRECTS` (`run_later_binds.rb:30`)
- `NestedRepos::CONFIGS` (`nested_repos.rb:25`)

`HostBox::GitDir::LOCKED` and `Audit::WATCHED` (`host_box.rb:306,437`) are a 7th and 8th; T250 moves them. `Clone::Guard::TAMPERED` (`clone/guard.rb:26`) is a lease tamper check, not a run-later list, and stays.

**The spec's own constructor.** `run_later_binds_spec.rb` builds the part 42 times with `described_class.new`, 9 of them in identical `let(:part)` blocks (`:405`, `:455`, `:685` and 6 more). This card changes that constructor, so first make the spec build the part through one method, with the 9 `let`s as one, and then add `layout:` in that one place.

This is on the bash hot path. Tests first: a spec that counts git spawns per armed call in a linked worktree (3 today, red), one for a `commondir` that only 1 of the 2 rules refuses, and one for a common dir whose own `commondir` is `.` (refused today, red). About 100 lib and 210 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: one git process per bash call
  Given a linked worktree whose common dir lies outside the checkout, under the sandbox arm
  When one bash call is armed and run, with git's spawns counted through the Shell::Out seam
  Then git was spawned once for the layout, where it was spawned 3 times at 9ec924e2b
  And a plain checkout's call also spawns it once
```
Spec file: `spec/lain/sandbox/git_layout_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: a commondir only one rule believes is not vouched for
  Given a git dir whose commondir names a common dir that names it back, but which is not laid out under
    that common dir's worktrees
  When GitLayout reads the checkout
  Then vouched_common is nil and the git dir is held read-only whole
  And GitLayout.named_common of that git dir answers the named dir, which NestedRepos reads for configs
```
Spec file: `spec/lain/sandbox/git_layout_spec.rb`

```gherkin
Scenario: a common dir whose commondir names itself is not a redirect
  Given a linked worktree laid out under its common dir, whose common dir holds a commondir file reading "."
  When GitLayout reads the checkout
  Then vouched_common is that common dir, and RunLaterBinds binds its hooks and config read-only
```
Spec file: `spec/lain/sandbox/git_layout_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: lain's own worktrees keep the layout GitDir gives them today
  Given each entry "git worktree list --porcelain" names for /home/tara/dev/lain, read without writing anything
  When GitLayout reads it after the card, and GitDir.layout_of read it at the card's base
  Then the common dir and git dir are the same for every entry
```
Spec file: not a spec (it reads this box's worktrees); the script, its entry count and any difference go in the report

```gherkin
Scenario: a forced repo pointing out of the checkout is not rewritten
  Given a call that adds a gitlink whose repo's commondir names a directory outside the checkout
  When NestedRepos audits the call
  Then no config outside the checkout is rewritten, and the finding names the pointer
```
Spec file: `spec/lain/sandbox/nested_repos_spec.rb`

```gherkin
Scenario: the run-later git names live in one table
  Given the tree after the card
  When "grep -nE 'config\\.worktree|commondir' lib/lain/sandbox" runs
  Then every match is in git_layout.rb, or is a comment
  And "grep -c 'let(:part)' spec/lain/sandbox/run_later_binds_spec.rb" counts 1
```
Spec file: `spec/lain/sandbox/git_layout_spec.rb` (the greps go in the report; the spec pins each tag's names)

```gherkin
Scenario: the sandboxed bash call did not slow
  Given 3 logs from bin/hot-path-bench --record before the card and 3 after, each at a load under 2, after rake compile
  When the bash_true_sandbox medians are compared
  Then the median after is at or under the median before
```
Spec file: not a spec; the 6 log names and both medians go in the report. The bench's checkout is a plain `git init` (`bench/hot_paths.rb:79,105-106`), so it cannot show the linked-worktree saving; the spawn count spec above carries that.

**Interface**

```ruby
module Lain::Sandbox
  class GitLayout
    # One read per call id; RunLaterBinds#after forgets it.
    class Reader
      def initialize(root:, config: GitConfig) = ...
      def for(call) = ...      # GitLayout, read once per call id
      def forget(call) = ...
    end

    # @return [String, nil] the common dir git would follow from this git dir, by git's own rule
    def self.named_common(gitdir) = ...

    def vouched_common = ...   # nil unless the common dir names this worktree back and lays it out
    def gitdir = ...
    def hooks = ...
    def includes = ...
    def names(*tags) = ...     # absolute paths under the git dirs, by tag
  end
end
```

**Stop and report if:**
- A difference between 2 of the 6 lists is deliberate (one holds a name another must not bind). Keep it as a tag and name the name.
- The spawn count cannot be observed without a double on git itself. Count through `Shell::Out` or `Open3` as the existing specs do; do not add a production counter.
- The box check finds a worktree whose layout differs from `GitDir.layout_of`'s. Report the entry and both answers; do not land a rule that unbinds a common dir the human commits through.
- `sensitivity/policy.rb` or `git_show/repository.rb` answers differently for a plain checkout after the `common_of` change. Only linked worktrees whose common dir holds a self-naming `commondir` should change.
- The `bash_true_sandbox` median rises. Do not seed or raise a ceiling here (seeding one is its own commit); report both medians.
- A lease clone (`Isolation::Clone::Guard.git_dirs`) answers a layout `GitLayout` would refuse. The guard's record is lain's own and wins; say so in the report.

---

### T243: Make Decision answer every leave a call needs, parse the command once, and carry a grant subject as a value          [risk: high]

**Depends on:** T240
**Files:** `lib/lain/sandbox/decision.rb`, `lib/lain/sandbox/policy.rb`, `lib/lain/sandbox/policy/secrets.rb` (new, moved from `policy.rb:210-271`), `lib/lain/sandbox/policy/answers.rb` (new, moved from `policy.rb:547-603`), `lib/lain/sandbox/first_contact.rb`, `lib/lain/sandbox/grants/subject.rb` (new), `lib/lain/sandbox/grants.rb`, `lib/lain/sandbox/grants/entry.rb`, `lib/lain/sandbox/granted.rb`, `lib/lain/sandbox/leave.rb`, `lib/lain/tripwire/marks.rb`, `lib/lain/cli/switchboard.rb`, `lib/lain/bench/boundary_compare/decider.rb`, `spec/lain/sandbox/decision_spec.rb`, `spec/lain/sandbox/policy_spec.rb`, `spec/lain/sandbox/first_contact_spec.rb`, `spec/lain/sandbox/grants/subject_spec.rb` (new), `spec/lain/sandbox/grants_spec.rb`, `spec/lain/sandbox/grants/entry_spec.rb`, `spec/lain/sandbox/granted_spec.rb`, `spec/lain/sandbox/leave_spec.rb`, `spec/lain/sandbox/packages_spec.rb`, `spec/lain/sandbox/packages/ruling_spec.rb`, `spec/lain/tools/web_fetch_spec.rb`, `spec/lain/tripwire/marks_spec.rb`, `spec/lain/bench/boundary_compare/decider_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`
**Reuse:** `Decision.leaves_of` (`decision.rb:38-44`), `Sandbox::Danger.of`, `Shell::Parse`, `Shell::Named.from` and `.stages`, `Policy::Decided`, `Leave`, `Leave::KINDS`, `Grants::Entry`'s subject check (`entry.rb:76`), `Bench::BoundaryCompare::Planted`
**Shared-file wiring:** none
**Reachable from:** `CLI::Switchboard` (`switchboard.rb:513`) and `Sandbox::FirstContact` (`first_contact.rb:54`) -> `Sandbox::Policy.new` -> `Policy#call` -> `Decision.leaves`; `Grants#granted?`; `Granted#binds` (`granted.rb:76`); `Tripwire::Marks` folded by `CLI::Wiring::Observers`

This card decides, for every bash call, whether it leaves the sandbox. It is high risk for that reason; the planted-set criterion below is its guard.

**One pass over the leaves.** `Decision.for` (`decision.rb:31-36`) answers 1 leave, or an `Inside`, given a list of held grants. `Policy` then asks it again and again with a growing held list to find the next leave a held grant uncovers (`settled` and `left`, `policy.rb:496-512`; `revoked?`, `:470-477`), capped at `HELD` (32, `:34`) and with `UNKNOWN` (`:40`) for an answer that is neither, and `TOO_MANY` (`:47`) for the cap. Replace it with `Decision.leaves(parsed, root:, home:) -> Array<Leave>`: every leave the call needs, in order, none held back. `Policy` asks once and takes the first leave no held grant covers. The `decision:` keyword (`policy.rb:280`, and its 2 production callers `switchboard.rb:513` and `first_contact.rb:54`) goes, as do `UNKNOWN`, `HELD`, `TOO_MANY`, `Inside` and `unplaced` (`policy.rb:529-536`): the danger read on the raw stages that `unplaced` makes moves into `leaves`, so a call has 1 danger read. `Secrets` and `Answers` move to `policy/secrets.rb` and `policy/answers.rb`, unchanged.

**One parse per decide.** One `Policy#decide` (`policy.rb:373-378`) parses a command 2 or 3 times: `undecidable` parses (`:452`), `Decision.leaves_of` parses (`decision.rb:42`), and `unplaced` parses a 3rd time, on an inside call only (`policy.rb:531`). So "cat /dev/dri/card0 > ..." parses twice per decide and an inside command 3 times. After the card, `decide` parses once and hands the result to `Decision.leaves`. A gated call still runs `decide` up to 4 times (the rule; `judged_leave?` at `switchboard.rb:687`; `below` at `:689`; `shown` and `unchanged` at `policy.rb:192-194`), and that stays: a memo across them would defeat `unchanged`, whose job is to see whether the answer moved.

**A subject is a value.** A grant subject is a string `"<kind>:<name>"`, built in 7 places and taken apart in 4:
- built: `decision.rb:50,61,68,75`, `policy.rb:535`, `first_contact.rb:101,128,150`, `tripwire/marks.rb:41,42,173`
- taken apart: `granted.rb:76` (`split(":", 2)`), `policy.rb:362` (`split(":", 2)`), `policy.rb:543` (`bare`, a `delete_prefix`), and `entry.rb:76` refuses a subject that repeats its kind

Add `Grants::Subject = Data.define(:kind, :name)`, with `to_s` giving today's string and `.parse` for the one place a string comes in from outside (a config grant line, a CallContext grant). `Leave` holds a `Subject`; the builders and the 4 readers use it. The bytes written to the grants file and the journal do not change.

**The decision spec as a table.** About 15 examples in `decision_spec.rb` each give a command and expect its leaves. They become one table of command, root and expected leaves, read by one example per row, so the next leave kind adds a row and not an example.

`Bench::BoundaryCompare::Decider` (`decider.rb:66`) injects `decision:` too; it reads `Decision.leaves` directly after the card. In `switchboard.rb` the card changes 1 line (`:513`) and no spec of the switchboard.

Tests first: the parse count and the 33-leave call are red where marked; the subject bytes spec is written first and stays green through the change. There is no bench row for the gate path, so the parse count is the cost test. About 70 lib and 130 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: one decide parses the command once
  Given a bash call "cat /dev/dri/card0 > ~/.local/share/mise/installs/x" gated by the sandbox policy
  When Policy#decide runs once on it, with Shell::Parse#call counted
  Then the parse ran once, where it ran 2 times at 9ec924e2b
  And for an inside command, "ls", it also ran once, where it ran 3 times
```
Spec file: `spec/lain/sandbox/policy_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: every leave is answered in one pass
  Given a call that writes 33 paths outside the checkout, each held as a session grant
  When the policy rules on it
  Then it is inside, and no ruling says "needs more than 32 grants"
  And with the 20th grant revoked, the ruling names write:<the 20th path>
```
Spec file: `spec/lain/sandbox/policy_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: danger is read once and the same way for both stages
  Given "dd if=/dev/zero of=/dev/sda" run from a subdirectory of the checkout
  When Decision.leaves reads it
  Then it answers one danger leave, scope once, and the policy parks it as before
```
Spec file: `spec/lain/sandbox/decision_spec.rb`

```gherkin
Scenario: the planted set is decided as before
  Given bin/boundary-compare run over Bench::BoundaryCompare::Planted's set at the card's base
  When it runs over the same set after the card
  Then every row is identical, decision and leave subject both
```
Spec file: `spec/lain/bench/boundary_compare/decider_spec.rb` (the 2 reports' paths go in the report)

```gherkin
Scenario: a subject is one value, written as before
  Given Grants::Subject.new(kind: :host, name: "crates.io")
  When it is written to the grants file and to a LeaveRequested record
  Then the bytes equal what "host:crates.io" wrote at 9ec924e2b
  And Grants::Subject.parse("write:/a:b") answers kind :write and name "/a:b"
```
Spec file: `spec/lain/sandbox/grants/subject_spec.rb`

```gherkin
Scenario: the removed names and the hand-made subjects are gone
  When "grep -rnE 'decision:|TOO_MANY|UNKNOWN|Decision::Inside|def unplaced|Decision\\.for\\b' lib/lain/sandbox lib/lain/cli/switchboard.rb lib/lain/bench spec/lain" runs
  Then it matches nothing that names the sandbox decision
  And "grep -rnE 'split\\(\":\", 2\\)|\"(danger|device|install|write|host):#' lib/lain/sandbox lib/lain/tripwire" matches nothing
```
Spec file: `spec/lain/sandbox/decision_spec.rb` (the greps go in the report)

```gherkin
Scenario: the decision examples are one table
  Given the tree after the card
  When spec/lain/sandbox/decision_spec.rb is read
  Then each command-to-leaves case is a row of one table, and the example count is the row count plus the
    examples that are not such a case
```
Spec file: `spec/lain/sandbox/decision_spec.rb` (both counts go in the report)

**Interface**

```ruby
module Lain::Sandbox
  module Decision
    # @param parsed [Shell::Parse::Result]
    # @return [Array<Leave>] every leave, none filtered by a held grant
    def self.leaves(parsed, root:, home: Dir.home) = ...
  end

  class Grants
    Subject = Data.define(:kind, :name)   # to_s is "<kind>:<name>"; .parse reads one
  end
end
```

**Stop and report if:**
- `spec/lain/cli/switchboard_spec.rb` must change for the keyword to go. T183, T188 and T196 edit that file; report it so the main session orders them, rather than editing it here.
- A held grant really can uncover a leave the first pass did not name (a write grant that moves where a later path resolves). Then a second pass is real; keep it, bounded, and name the case.
- A planted row decides differently after the card. That is a change in what the sandbox lets out; stop and report the row.
- `Secrets` reads `Policy` private state that a move to its own file cannot reach. Pass it in; do not widen `Policy`'s public API.
- A journal record's bytes would change (`spec/lain/telemetry/round_trip_spec.rb` is a ratchet). Keep the string on the record and convert at the edge.
- A kind outside `Leave::KINDS` reaches a subject (the gh shim's `gh:` grants in `gh_shim/park.rb`). Give `Subject` the kinds the grants file holds, not only a leave's, and say which.
- `Subject` is not deeply frozen (`Ractor.shareable?` answers false), which CLAUDE.md requires of a value object.

---

### T244: Carry a leave's grant subject as a Grants::Subject value          [risk: medium]

**Merged into T243** on 2026-12-08, after the plan critique found 7 of its 9 lib files were T243's. Its files, criteria and stop conditions are in T243. The id is not reused. The Execution log records it `landed | merged into T243`, so `ready.rb` lists it as neither ready nor blocked.

---

### T245: Give Unit a parts builder, and Parts a Fold with null parts          [risk: medium]

**Depends on:** T241, T242, T252
**Files:** `lib/lain/sandbox/unit.rb`, `lib/lain/sandbox/parts/fold.rb` (new), `lib/lain/sandbox/gh_shim.rb`, `lib/lain/sandbox/proxy_part.rb`, `lib/lain/sandbox/overlay.rb`, `spec/lain/sandbox/parts/fold_spec.rb` (new), `spec/lain/sandbox/parts_spec.rb` (new), `spec/lain/sandbox/unit_spec.rb`, `spec/lain/sandbox/units_spec.rb`, `spec/lain/sandbox/exec_spec.rb`, `spec/lain/sandbox/overlay_spec.rb`, `spec/lain/sandbox/caches_spec.rb`, `spec/lain/sandbox/git_dir_spec.rb`, `spec/lain/sandbox/git_identity_spec.rb`, `spec/lain/sandbox/gh_shim_spec.rb`, `spec/lain/sandbox/proxy_part_spec.rb`, `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/bench/hot_paths_spec.rb`, `spec/lain/tools/subagent_spec.rb`, `spec/lain/seams/bwrap_pinning_spec.rb`
**Reuse:** `Parts.standard`, `Parts.for_lease`, `GhShim`, `ProxyPart`, `Overlay`, `GitDir::None` and `GitIdentity::None` (the existing null-part shape, `git_dir.rb:21`, `git_identity.rb:12`)
**Shared-file wiring:** `lib/lain/sandbox/parts.rb`: `standard` and `for_lease` return a `Parts::Fold`; `gh` answers `GhShim::None` instead of `[]`, and `network` a `ProxyPart::None` where it has no proxy; the trailing bare `**` of `standard` (`parts.rb:32`) goes; hand back the diff
**Reachable from:** `CLI::Wiring::ToolsetBuild` (`toolset_build.rb:516`) -> `Sandbox::Unit.for_chat(parts: Parts.method(:standard))`, the default; `Unit#parts` (`unit.rb:453-455`)

`Unit` builds its own parts by calling `Parts.standard` (`unit.rb:453`), passing through whatever keywords it was given (`**rest`, `unit.rb:338,362,453,455`), and `Parts.standard` swallows unknown keywords with a bare `**` (`parts.rb:32`), so a misspelt keyword is dropped with no error. There are 19 spec sites that stub `Parts.standard` to put their own parts in a unit (`grep -rn "receive(:standard)" spec`), and `unit.rb` finds a part by class (`parts.grep(ProxyPart).first`, `unit.rb:440`; `parts.grep(Overlay).first`, `:415`).

`Unit.for_chat` and `Unit.new` take `parts:`, a builder `(unit:, root:, home:) -> Fold`, defaulting to `Parts.method(:standard)` with the chat's keywords bound in. `Parts::Fold` is `Enumerable` over the parts in fold order and names the 3 a unit asks for (`proxy`, `overlay`, `gh`). None of the 3 has a null part today, so this card adds them, beside the 2 that exist: `GhShim::None`, `ProxyPart::None` and `Overlay::None`, each with empty binds, env and fence args and a `stop` that does nothing. The `**rest` pass-through and the bare `**` go, so a wrong keyword raises. The 19 stubs become a `parts:` argument.

**The fold order is a security rule, and only a class list pins it.** `parts.rb:5-7` and `:45` say why the order matters: the run-later binds come after `Home`, which binds the checkout writable, and after `Granted`, so no write grant makes a run-later path writable; `GitDir` comes after `Granted`, so no grant makes the git dir's hooks or config writable. The only spec of that order is the class list at `unit_spec.rb:75-83`, and no `parts_spec.rb` exists. Add `spec/lain/sandbox/parts_spec.rb`, which asserts the 2 rules as rules (each named part's index against the others'), and drop the class list, so adding a part does not break the spec and moving one of these does.

About 10 lib and 40 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: a wrong keyword is refused
  Given Parts.standard called with "sensitivty:" misspelt
  When it runs
  Then it raises ArgumentError naming the keyword, where at 9ec924e2b it was dropped
```
Spec file: `spec/lain/sandbox/parts/fold_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: a unit with no gh, proxy or overlay asks a null part
  Given a unit built with a Fold holding only a Home
  When the unit's proxy, overlay and gh are asked for
  Then each answers a null part whose binds, env and fence args are empty, and no caller checks for nil
```
Spec file: `spec/lain/sandbox/parts/fold_spec.rb`

```gherkin
Scenario: the run-later binds and the git dir fold after what could make them writable
  Given the parts Parts.standard builds for a checkout with a git dir
  When their fold order is read
  Then RunLaterBinds comes after Home and after Granted
  And GitDir comes after Granted
```
Spec file: `spec/lain/sandbox/parts_spec.rb`

```gherkin
Scenario: no spec stubs Parts.standard or lists its classes
  When "grep -rn 'receive(:standard)' spec" runs
  Then it matches nothing
  And unit_spec.rb holds no example that matches the whole list of part classes
```
Spec file: `spec/lain/sandbox/unit_spec.rb` (the grep goes in the report)

**Stop and report if:**
- A production caller passes a keyword `Parts.standard` does not take today (the bare `**` hid it). Name it; fix the caller or the keyword, whichever is wrong.
- `Hidden.new(parts:)` (`unit.rb:420`) or `Pinning` needs an Array rather than an `Enumerable`. Give `Fold#to_a`; do not make it an Array subclass.
- A null part would need a method its real part has and no caller asks for. Give it only what a caller asks for.
- `spec/lain/bench/hot_paths_spec.rb` is being edited by T198 at the same time (T198 waits on this card for that reason).

---

### T246: Have Hidden read bwrap words through Pinning::Words          [risk: low]

**Depends on:** T252; also after F26 if it has not landed (it edits `hidden.rb`)
**Files:** `lib/lain/sandbox/hidden.rb`, `lib/lain/sandbox/pinning/words.rb`, `spec/lain/sandbox/hidden_spec.rb`, `spec/lain/sandbox/pinning_spec.rb`
**Reuse:** `Pinning::Words` (`pinning/words.rb`: `PUTS`, `PASSED`, `HOSTED`, `Mount`)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Unit#hidden` (`unit.rb:420`) -> `Hidden.new(parts:)` -> `#view` and `#hidden`

`Hidden` keeps its own table of bwrap flags: `BINDS`, `LAYERS`, `COVERS` and `DESCRIPTORS` (`hidden.rb:11-21`), read in `#mounted` (`:193-200`). `Pinning::Words` (`pinning/words.rb:10-31`) is the full table: every flag that mounts, how many words it takes, and whether its first word is a host directory. Have `Hidden` take its mounts from `Words`. `Words` reads an argv that starts with `bwrap` (`words.rb:38-43`); a part's words do not, so `Words` gains a constructor over bare part words.

One behaviour changes: `Hidden` skips a flag it does not know, and `Words` refuses one. `Hidden` then refuses that part's words with its own error, as it already does for a descriptor or a relative path (`UNNAMED`, `RELATIVE`). Write that spec first. About 35 lib lines go.

**Acceptance criteria**

```gherkin
Scenario: the hidden list is unchanged for today's parts
  Given the parts Parts.standard builds for a checkout under the user's home
  When Hidden#hidden and Hidden#hides? are asked about the home, the checkout and the TMPDIR
  Then the answers equal those at 9ec924e2b
```
Spec file: `spec/lain/sandbox/hidden_spec.rb`

```gherkin
Scenario: a part word Hidden cannot place is refused by name
  Given a part whose words hold "--frobnicate /x"
  When Hidden#view runs
  Then it raises Sandbox::Error naming the words, where at 9ec924e2b it skipped them
```
Spec file: `spec/lain/sandbox/hidden_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: one table of bwrap flags
  When "grep -nE '\"--(ro-)?bind|--tmpfs|--overlay' lib/lain/sandbox/hidden.rb" runs
  Then it matches nothing
```
Spec file: `spec/lain/sandbox/pinning_spec.rb` (the grep goes in the report)

**Stop and report if:**
- A part emits a flag that is in neither `PUTS` nor `PASSED` (`--chdir`, `--setenv` are in `PASSED`). Add it to `Words` and name it.
- `Hidden`'s rule that a source counts as shown for the judge's list (`hidden.rb:5-8`) needs a field `Mount` lacks. Add the field to `Mount`; do not keep a second table.
- F26 changed `Hidden#covers?` or `#listing` in a way this card's spec does not cover; rebase on it first.

---

### T247: Move unit.rb's nested classes into their own files          [risk: low]

**Depends on:** T245
**Files:** `lib/lain/sandbox/unit.rb`, `lib/lain/sandbox/unit/runtime_dir.rb` (new), `lib/lain/sandbox/unit/bindable.rb` (new), `lib/lain/sandbox/unit/apart.rb` (new), `spec/lain/sandbox/unit_spec.rb`, `spec/lain/sandbox/unit/runtime_dir_spec.rb` (new), `spec/lain/sandbox/unit/bindable_spec.rb` (new), `spec/lain/sandbox/unit/apart_spec.rb` (new)
**Reuse:** the classes as they are
**Shared-file wiring:** none expected; if a split spec file crosses the slow threshold, hand back its line for `spec/support/slow_files.rb`
**Reachable from:** `Sandbox::Unit.for_chat` -> `RuntimeDir.for` (`unit.rb:306`), `Bindable.new` (`:339`), `Apart.new` (`:446`)

`unit.rb` (513 lines) holds 3 classes besides `Unit` and its `None`: `RuntimeDir` (`unit.rb:38-115`), `Bindable` with its 2 errors (`:116-258`), and `Apart` (`:259-296`). `unit_spec.rb` (1,456 lines) covers all of them, which is most of why its spec-to-code ratio is high. Move each class to its own file at its mirrored path, and split the spec to match: one spec file per public entry point. The guarded walk `in_turn` (`:431`) with `each_guarded` and `surface` stays on `Unit`: moving it out would change how it reaches the unit's journal, and this card is a pure move. The existing examples are guarded by the grep criterion and the count criterion. About 0 lines net.

**Acceptance criteria**

```gherkin
Scenario: each nested class lives at its own path
  When "grep -nE '^      class (RuntimeDir|Bindable|Apart)' lib/lain/sandbox/unit.rb" runs
  Then it matches nothing
  And bin/zeitwerk-census --check reports no orphan
```
Spec file: `spec/lain/sandbox/unit/runtime_dir_spec.rb` (the grep and the census go in the report)

```gherkin
Scenario: no example was lost in the split
  Given the example count of the 4 spec files after the card, and of unit_spec.rb before it
  When both are counted with rspec --dry-run
  Then they are equal
```
Spec file: not a spec; both counts go in the report

**Stop and report if:**
- `Unit::LEAVING` or another constant of `Unit` is read at class-body time by a moved class. Leave it in `unit.rb` (an index file keeps a unit-level constant several children read; CLAUDE.md, Requires) and say which.
- A moved class reaches a private method of `Unit`. Then it is not a pure move; leave that class in `unit.rb` and name it.

---

### T248: Read lockfiles at HEAD through one reader          [risk: low]

**Depends on:** none
**Files:** `lib/lain/sandbox/packages/head_lockfiles.rb` (new), `lib/lain/sandbox/lockfile_hosts.rb`, `lib/lain/sandbox/packages/changes.rb`, `lib/lain/sandbox/packages/lockfile.rb`, `spec/lain/sandbox/packages/head_lockfiles_spec.rb` (new), `spec/lain/sandbox/lockfile_hosts_spec.rb`, `spec/lain/sandbox/packages/changes_spec.rb`, `spec/lain/sandbox/packages/lockfile_spec.rb`
**Reuse:** `Packages::Changes.plain` and `.contents` (`changes.rb:164-183`), `LockfileHosts.lockfiles`, `.plain` and `.contents` (`lockfile_hosts.rb:99-131`), `Packages::Lockfile.gems` (`lockfile.rb:61-95`)
**Shared-file wiring:** none
**Reachable from:** `Parts.contact` (`parts.rb:105`) -> `LockfileHosts.under`; `Sandbox::Packages` (`packages.rb:119,167`) -> `Changes.head`, `Changes.read`

Two readers list lockfiles at HEAD with `git ls-tree`, read them in one `git cat-file --batch`, and walk the batch output by header. `LockfileHosts.plain` and `.contents` (`lockfile_hosts.rb:114-131`) and `Changes.plain` and `.contents` (`changes.rb:164-183`) are the same code with a different name filter (and the listing split on newlines in one, NUL in the other). `LockfileHosts.gem_remotes` (`lockfile_hosts.rb:69-75`) reads the `remote:` lines that `Lockfile.gems` (`lockfile.rb:61-95`) also reads. Extract `Packages::HeadLockfiles`, which lists and reads lockfiles at HEAD by a name filter, and have both callers use it; `LockfileHosts` reads gem remotes through `Lockfile`. The reader lists with `-z`, as `Changes.at_head` does (`changes.rb:153`); `LockfileHosts` lists only the root names today, so a newline cannot reach it, and the `-z` listing costs it nothing. About 70 lib and 50 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: the hosts and the changes read the same blobs
  Given a checkout whose HEAD holds Cargo.lock, Gemfile.lock and yarn.lock, one of them over the size bound
  When LockfileHosts.under and Changes.head read it
  Then both read the blobs through HeadLockfiles, the oversized one is skipped by both, and their answers equal
    those at 9ec924e2b
```
Spec file: `spec/lain/sandbox/packages/head_lockfiles_spec.rb`

```gherkin
Scenario: one batch reader
  When "grep -rn 'cat-file' lib/lain/sandbox" runs
  Then it matches only head_lockfiles.rb
```
Spec file: `spec/lain/sandbox/packages/head_lockfiles_spec.rb` (the grep goes in the report)

**Stop and report if:**
- `yarn.lock` (`lockfile_hosts.rb:14`) has no ecosystem in `Lockfile::ECOSYSTEMS` (`lockfile.rb:31`). The filter is by name, so the reader takes both lists; do not add a yarn ecosystem here.
- The 2 callers come to need different timeouts (both are 10 s at `9ec924e2b`: `lockfile_hosts.rb:28`, `changes.rb:40`). Pass the timeout in rather than keep 2 constants.

---

### T249: Share one "part under a real unit" spec context          [risk: low]

**Depends on:** T241, T245
**Files:** `spec/support/sandbox_unit.rb` (new), `spec/lain/sandbox/gh_shim_spec.rb`, `spec/lain/sandbox/git_dir_spec.rb`, `spec/lain/sandbox/git_identity_spec.rb`, `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/sandbox/proxy_part_spec.rb`, `spec/lain/sandbox/overlay_spec.rb`, `spec/lain/sandbox/caches_spec.rb`, `spec/lain/sandbox/exec_spec.rb`
**Reuse:** `SandboxGate.require!(:userns)` (`spec/support/sandbox_gate.rb:88`, which T254 puts in every part spec first), the shared context `"with a sandbox chat"` (`spec/support/sandbox_chat.rb`) for its shape, `proxy_part_spec.rb:17-40`
**Shared-file wiring:** none
**Reachable from:** the spec suite: `rake pspec`, as the commit hook and CI run it

The 8 part specs that build a real unit around their part each make a home and a checkout, a `Unit.for_chat` with their own parts, the gate, and the stop of the unit after each example. Add the shared context `"with a part under a real unit"`, which does that once and takes the parts through the `parts:` builder T245 adds, and have the 8 files use it: `gh_shim_spec.rb`, `git_dir_spec.rb`, `git_identity_spec.rb`, `run_later_binds_spec.rb`, `proxy_part_spec.rb`, `overlay_spec.rb`, `caches_spec.rb`, `exec_spec.rb`. This is a spec refactor guarded by the count criterion. About 200 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: the part specs build their unit one way
  When "grep -rln 'Unit.for_chat' spec/lain/sandbox" runs
  Then none of the 8 files is listed, and each includes the context "with a part under a real unit"
```
Spec file: `spec/lain/sandbox/exec_spec.rb` (the grep goes in the report)

```gherkin
Scenario: no example was lost
  Given the example count of the 8 spec files before the card
  When they are counted after it with rspec --dry-run
  Then the count is equal
```
Spec file: not a spec; both counts go in the report

**Stop and report if:**
- A spec needs a unit shape the context cannot give (a lease unit, `overlay_spec.rb`). Give the context a keyword for it; do not fork a second context.
- A file still builds its unit for a reason the context cannot carry. Leave that file out and name the reason.

---

### T250: Move HostBox's git dir protection onto GitLayout          [risk: high]

**Depends on:** T242, T252; also after T253 (all 3 edit `lib/lain/isolation/host_box.rb`; order set at assembly)
**Files:** `lib/lain/isolation/host_box.rb`, `lib/lain/sandbox/git_layout.rb`, `lib/lain/sandbox/nested_repos.rb`, `spec/lain/isolation/host_box_spec.rb`, `spec/lain/sandbox/git_layout_spec.rb`, `spec/lain/sandbox/nested_repos_spec.rb`
**Reuse:** `Sandbox::GitLayout` (T242: `vouched_common`, `GitLayout.named_common`, the tagged name table)
**Shared-file wiring:** none
**Reachable from:** `Isolation::HostBox.detect`, built by `Isolation::Verifier::Command` (`verifier/command.rb:32`), `Isolation::WorkerChecks` (`worker_checks.rb:90`), `Grader::TestHarness` (`test_harness.rb:63`) and `CLI::EpicDriver::Factory` (`factory.rb:1634`) -> `HostBox#wrap` -> `GitDir#binds`; `HostBox#audit` -> `Audit`; `Sandbox::NestedRepos` (`nested_repos.rb:205`)

The host-run box that verify, worker checks and the test harness run in keeps a third copy of git dir protection. `HostBox::GitDir` and `Audit` (`host_box.rb:302-625`) hold the git dir read-only and watch it for change, with their own name lists (`LOCKED`, `host_box.rb:306`; `WATCHED`, `:437`) and their own `commondir` read (`common_of`, `:355-358`), which follows a `commondir` without checking it names the worktree back. `Sandbox::NestedRepos` reaches into it for the index's gitlinks (`nested_repos.rb:205`). After T242 the sandbox reads all of this through `GitLayout`. Have `HostBox::GitDir` and `Audit` read their names from `GitLayout`'s table by tag, and their common dir from `vouched_common` for what they bind and `GitLayout.named_common` for what they watch; move the gitlink listing that `NestedRepos` borrows to `GitLayout` too. The box's toolchain drifts are T253's.

Tests first: the planted `commondir` case is red on `9ec924e2b`. This card runs in verify's box, so every lain worktree must keep its binds: the box check from T242 runs again here. About 90 lib and 150 spec lines go (the audit counted about 200 lib and 300 spec for the 3 copies of git dir protection, part of which T242 removes).

**Acceptance criteria**

```gherkin
Scenario: a planted commondir does not move the box's binds
  Given a linked worktree whose commondir names a directory that does not name it back
  When HostBox::GitDir builds its binds
  Then it binds no common dir from that file, and Audit still watches the file it names
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: lain's own worktrees keep the box's binds
  Given each entry "git worktree list --porcelain" names for /home/tara/dev/lain, read without writing anything
  When HostBox#wrap's argv is built for it after the card, and was built at the card's base
  Then the git dir binds are the same for every entry
```
Spec file: not a spec (it reads this box's worktrees); the script, its entry count and any difference go in the report

```gherkin
Scenario: one copy of git dir protection
  When "grep -nE 'commondir|config\\.worktree' lib/lain/isolation/host_box.rb" runs
  Then it matches nothing outside comments
  And "grep -n 'HostBox' lib/lain/sandbox" matches nothing
```
Spec file: `spec/lain/sandbox/git_layout_spec.rb` (the greps go in the report)

**Stop and report if:**
- `Audit` watches a name for change that `GitLayout`'s table has no tag for (`rebase-merge`, `sequencer`, `gitdir` in `WATCHED`). Add a tag; do not keep a list in `host_box.rb`.
- The box's binds for a lease or a verify change shape beyond the planted case (`bin/hot-path-bench` has no HostBox row; compare `HostBox#wrap`'s argv for the main checkout before and after, and put both in the report).
- A QA scenario names how verify protects the git dir (`grep -rln "verify" planning/qa/scenarios`). Hand back the edit.

---

### T252: Fold ResolvedPath and Profile.landing into Landing.real          [risk: high]

**Depends on:** T240
**Files:** `lib/lain/landing.rb`, `lib/lain/resolved_path.rb` (deleted), `lib/lain/sandbox/unit.rb`, `lib/lain/sandbox/exec.rb`, `lib/lain/sandbox/argv.rb`, `lib/lain/sandbox/hidden.rb`, `lib/lain/confine/profile.rb`, `lib/lain/confine/profiles.rb`, `lib/lain/confine/bwrap.rb`, `lib/lain/exec/sandboxed.rb`, `lib/lain/isolation/host_box.rb`, `lib/lain/agent/snapshot_slot.rb`, `lib/lain/session.rb`, `lib/lain/middleware/redact_secret_reads.rb`, `lib/lain/middleware/sensitivity.rb`, `lib/lain/cli/wiring/observers.rb`, `spec/lain/landing_spec.rb`, `spec/lain/resolved_path_spec.rb` (deleted; its examples move to `spec/lain/landing_spec.rb`), `spec/lain/sandbox/hidden_spec.rb`, `spec/lain/sandbox/unit_spec.rb`, `spec/lain/sandbox/caches_spec.rb`
**Reuse:** `Lain::Landing` (`lib/lain/landing.rb`: `lexical`, `under?`, `walk`)
**Shared-file wiring:** none
**Reachable from:** `Session#masked?` (`session.rb:1124`) and `Middleware::RedactSecretReads` (`redact_secret_reads.rb:541,600,621,636`) -> `Landing.real`; `Sandbox::Unit.for_chat` -> `Bindable.new` (`unit.rb:339`) -> `Landing.real`

`Landing.real(path)` is one function for "where an absolute path really leads, or the path as given". `ResolvedPath.of` (`resolved_path.rb`, 17 lines) and `Confine::Profile.landing` (`profile.rb:691-695`) are the same function with 2 small differences: `ResolvedPath` takes `#to_s` and also rescues `ArgumentError` (a NUL in the path). `Landing.real` keeps both. Delete `ResolvedPath` and `Profile.landing`, and move every caller: the 8 `ResolvedPath.of` sites (`session.rb:850,1124`, `redact_secret_reads.rb:541,600,621,636`, `middleware/sensitivity.rb:151`, `observers.rb:320`); the 7 sandbox sites (`unit.rb:162,163,165,461`, `exec.rb:93`, `argv.rb:45`, `hidden.rb:214`) and the 3 spec sites (`hidden_spec.rb:308`, `unit_spec.rb:689`, `caches_spec.rb:901`); `exec/sandboxed.rb:304,431,491`, `isolation/host_box.rb:146,149,221` and `agent/snapshot_slot.rb:147`; and Confine's own calls in `profile.rb`, `profiles.rb` and `bwrap.rb` (23 named, plus the bare `landing(` calls inside `Profile`). No forwarder stays behind.

This is split from T240 because it reaches the secret boundary: `Session#masked?` and `RedactSecretReads` decide, through `ResolvedPath`, whether a read lands on a withheld path. Their behaviour must not change, and their existing specs are the guard.

One behaviour change is for the Confine and sandbox callers: `Landing.real` answers a path with a NUL as given, where `Profile.landing` raised `ArgumentError`. One caller relies on that raise: `Bindable#initialize` (`unit.rb:159-168`) rescues `ArgumentError` to raise `Uncompared` for a root or home it cannot compare. `Landing.real` would swallow that, so `Bindable` checks for the NUL itself and keeps raising `Uncompared`. Both changes get a failing spec first. About 20 lib and 20 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: one function says where a path leads
  Given the tree after the card
  When "grep -rnE 'ResolvedPath|Profile\\.landing' lib spec" runs
  Then it matches nothing
  And "grep -rnE 'def self\\.landing\\b' lib/lain/confine" matches nothing
  And Landing.real answers an absolute link with its target, a relative path as given, a missing path as given,
    and a path holding a NUL as given
```
Spec file: `spec/lain/landing_spec.rb` (the NUL example is written first and shown red against `Profile.landing`)

```gherkin
Scenario: a root Bindable cannot compare is still refused
  Given a checkout root holding a NUL byte
  When Unit::Bindable is built for it
  Then it raises Uncompared, as it did at 9ec924e2b
```
Spec file: `spec/lain/sandbox/unit_spec.rb` (written before the swap, green on `9ec924e2b`; it goes red if the check is left out)

```gherkin
Scenario: the secret boundary answers as before
  Given the tree after the card
  When spec/lain/middleware/redact_secret_reads_spec.rb, spec/lain/middleware/sensitivity_spec.rb and spec/lain/session_spec.rb run
  Then they pass with no example changed
```
Spec file: `spec/lain/middleware/redact_secret_reads_spec.rb`

**Interface**

```ruby
module Lain
  module Landing
    # @param path [String, #to_s]
    # @return [String] the real path of an absolute one; the path as given when it is relative or cannot be resolved
    def self.real(path) = ...
  end
end
```

**Stop and report if:**
- A caller other than `Bindable` relies on `Profile.landing` raising `ArgumentError` (`grep -rn "rescue ArgumentError" lib/lain/confine lib/lain/sandbox lib/lain/exec lib/lain/isolation`). Keep the raise at that site and say which.
- A secret-boundary spec needs a change to pass. That is a change in what is withheld; stop and report the example.
- The card goes past about 60 changed call sites. The count at drafting is about 55; a larger one means a reader was missed, so list it before going on.

---

### T253: Make HostBox find toolchains where the sandbox finds them          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/isolation/host_box.rb`, `spec/lain/isolation/host_box_spec.rb`
**Reuse:** `Sandbox::Toolchains::Host` (`toolchains/host.rb`: `checked`, `cargo`, `rustup`, `installs`, `uv_tools`, `moved`), `Sandbox::Toolchains::Rust`'s reading of `settings.toml` (`toolchains/rust.rb:19`)
**Shared-file wiring:** none
**Reachable from:** `Isolation::HostBox.detect`, built by `Isolation::Verifier::Command` (`verifier/command.rb:32`), `Isolation::WorkerChecks` (`worker_checks.rb:90`), `Grader::TestHarness` (`test_harness.rb:63`) and `CLI::EpicDriver::Factory` (`factory.rb:1634`) -> `HostBox#wrap` -> `Toolchains#binds`

`HostBox::Toolchains` (`host_box.rb:182-249`) copies `Sandbox::Toolchains::Host` and has drifted from it. These are live in verify's box today:
- the mise home is `MISE_DATA_DIR` or `~/.local/share/mise` (`:195`); the sandbox reads `XDG_DATA_HOME` too (`toolchains/host.rb:53`).
- `UV_TOOL_DIR` is not read at all; the sandbox reads it for uv's tools (`host.rb:38`).
- a relative `CARGO_HOME`, `RUSTUP_HOME` or `MISE_DATA_DIR` is used as given (`:195-197`); the sandbox refuses it (`host.rb:21-27`), since lain and the tool would read it from different directories.
- rustup's default toolchain is read from `settings.toml` with a regex (`DEFAULT_LINE`, `:187`; `read_default`, `:238-241`); the sandbox parses it as TOML (`toolchains/rust.rb:19`).

Build `HostBox::Toolchains` on `Toolchains::Host` and the sandbox's `settings.toml` read. The box keeps its own bind shape (a tmpfs over each home, then read-only `bin`, `registry` and `git`); only where the homes are and what the default is come from the sandbox. It needs nothing another card adds, so it can start now.

Tests first: each of the 4 drifts gets a spec that is red on `9ec924e2b`. About 60 lib and 50 spec lines go.

**Acceptance criteria**

```gherkin
Scenario: the box finds toolchains where the sandbox finds them
  Given a host env with XDG_DATA_HOME=/x/data and UV_TOOL_DIR=/x/uv
  When HostBox::Toolchains builds its binds
  Then it binds /x/data/mise/installs and /x/uv read-only, where at 9ec924e2b it bound ~/.local/share/mise/installs
    and no uv dir
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: a relative toolchain home is refused
  Given a host env with CARGO_HOME=rel/cargo
  When HostBox::Toolchains is built
  Then it raises the sandbox's Refused naming CARGO_HOME and saying it is not an absolute path
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: rustup's default is read as TOML
  Given a settings.toml whose default_toolchain line is written with single quotes and a trailing comment
  When HostBox::Toolchains reads the default
  Then RUSTUP_TOOLCHAIN is that toolchain, where at 9ec924e2b the regex missed it
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (red on `9ec924e2b`)

```gherkin
Scenario: one copy of the toolchain homes
  When "grep -nE 'DEFAULT_LINE|MISE_DATA_DIR|RUSTUP_HOME|CARGO_HOME' lib/lain/isolation/host_box.rb" runs
  Then it matches nothing outside comments
```
Spec file: `spec/lain/isolation/host_box_spec.rb` (the grep goes in the report)

**Stop and report if:**
- `Toolchains::Host#checked` refusing a relative home stops verify on this box (`env | grep -E 'CARGO_HOME|RUSTUP_HOME|MISE_DATA_DIR|UV_TOOL_DIR|XDG_DATA_HOME'`). Report it; the user decides whether the box refuses or warns.
- The box's binds for the main checkout change beyond the 4 drifts (compare `HostBox#wrap`'s argv before and after, and put both in the report).
- A QA scenario names how verify finds a toolchain (`grep -rln "verify" planning/qa/scenarios`). Hand back the edit.

---

### T254: Gate the part specs on the sandbox gate, not a bare bwrap probe          [risk: low]

**Depends on:** none
**Files:** `spec/lain/sandbox/gh_shim_spec.rb`, `spec/lain/sandbox/git_dir_spec.rb`, `spec/lain/sandbox/git_identity_spec.rb`, `spec/lain/sandbox/run_later_binds_spec.rb`, `spec/lain/bench/boundary_compare/planted_spec.rb`, `spec/lain/sandbox/sandbox_gate_spec.rb`
**Reuse:** `SandboxGate.require!(:userns)` (`spec/support/sandbox_gate.rb:88-95`), `proxy_part_spec.rb:17-40` (the one part spec that already uses the gate)
**Shared-file wiring:** none
**Reachable from:** the spec suite: `rake pspec` with `LAIN_REQUIRE_SANDBOX=1`, as the commit hook and CI run it

Five spec files decide whether bwrap works with a bare probe, `system("/usr/bin/bwrap", "--unshare-user", "--ro-bind", "/", "/", "--", "true")`: `gh_shim_spec.rb:38`, `git_dir_spec.rb:41`, `git_identity_spec.rb:56`, `run_later_binds_spec.rb:26` and `bench/boundary_compare/planted_spec.rb:36`. `SandboxGate` says why that is wrong (`sandbox_gate.rb:16-18`): a bare `--unshare-user` passes on hosts that refuse the argv a sandbox builds, and the bare probe skips where `LAIN_REQUIRE_SANDBOX=1` should fail the example by name. So under CI and the commit hook those 5 files can skip silently. Swap each probe for `SandboxGate.require!(:userns)`. It needs nothing another card adds, so it can start now, and T240, T241 and T249 edit these files after it.

Tests first: with `LAIN_REQUIRE_SANDBOX=1` and the gate's probe forced to answer false, each of the 5 files skips today and must fail by name after. About 0 lines net.

**Acceptance criteria**

```gherkin
Scenario: a box without user namespaces fails the part specs by name under the gate
  Given LAIN_REQUIRE_SANDBOX=1 and SandboxGate's probe answering false
  When gh_shim_spec.rb, git_dir_spec.rb, git_identity_spec.rb, run_later_binds_spec.rb and planted_spec.rb run
  Then each example that needs bwrap fails naming "bwrap cannot make a user namespace on this host"
  And none is skipped, where at 9ec924e2b each was
```
Spec file: `spec/lain/sandbox/sandbox_gate_spec.rb` (drives the 5 files in a child rspec with the probe stubbed; red on `9ec924e2b`)

```gherkin
Scenario: no spec probes bwrap by hand
  When "grep -rn '\"--unshare-user\", \"--ro-bind\"' spec" runs
  Then it matches only spec/support/sandbox_gate.rb
```
Spec file: `spec/lain/sandbox/sandbox_gate_spec.rb` (the grep goes in the report)

```gherkin
Scenario: no example was lost
  Given the example count of the 5 spec files before the card
  When they are counted after it with rspec --dry-run
  Then the count is equal
```
Spec file: not a spec; both counts go in the report

**Stop and report if:**
- Driving 5 files in a child rspec costs more than about 10 s. Drive 1 file per probe shape and name the rest in the report.
- A file's probe guards something other than user namespaces (an overlay, a fence). Use the gate's key for that feature, and name it.

---
