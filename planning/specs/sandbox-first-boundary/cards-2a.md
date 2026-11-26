# Stage 2a: the sandbox arm on today's paths

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T1:::ext
  T2:::ext
  T3:::ext
  T4:::ext
  T5:::ext
  T6:::ext
  T7:::ext
  T8:::ext
  T9:::ext
  T10:::ext
  T11:::ext
  T12:::ext
  T13:::ext
  T14:::ext
  T15:::ext
  T16:::ext
  T17:::ext
  T18:::ext
  T19:::ext
  T20:::ext
  T21:::ext
  T22:::ext
  T23:::ext
  T24:::ext
  T26:::ext
  T28:::ext
  T29:::ext
  T40:::ext
  T41:::ext
  T42:::ext
  T43:::ext
  T44:::ext
  T45:::ext
  T46:::ext
  T47:::ext
  T48:::ext
  T49:::ext
  T50:::ext
  T51:::ext
  T52:::ext
  T53:::ext
  T54:::ext
  T55:::ext
  T56:::ext
  T58:::ext
  T59:::ext
  T60:::ext
  T61:::ext
  T62:::ext
  T63:::ext
  T64:::ext
  T65:::ext
  T66:::ext
  T67:::ext
  T68:::ext
  T69:::ext
  T70:::ext
  T71:::ext
  T72:::ext
  T73:::ext
  T74:::ext
  T75:::ext
  T76:::ext
  T77:::ext
  T78:::ext
  T79:::ext
  T80:::ext
  T81:::ext
  T82:::ext
  T83:::ext
  T84:::ext
  T85:::ext
  T86:::ext
  T87:::ext
  T88:::ext
  T89:::ext
  T90:::ext
  T91:::ext
  T92:::ext
  T93:::ext
  T94:::ext
  T95:::ext
  T96:::ext
  T97:::ext
  T98:::ext
  T99:::ext
  T100:::ext
  T101:::ext
  T102:::ext
  T103:::ext
  T104:::ext
  T105:::ext
  T106:::ext
  T107:::ext
  T108:::ext
  T109:::ext
  T110:::ext
  T111:::ext
  T112:::ext
  T113:::ext
  T114:::ext
  T115:::ext
  T116:::ext
  T117:::ext
  T118:::ext
  T119:::ext
  T120:::ext
  T121:::ext
  T122:::ext
  T123:::ext
  T124:::ext
  T125:::ext
  T210:::ext
  Q1:::ext
  Q2:::ext
  Q4:::ext
  T65 --> T131
  T70 --> T131
  T71 --> T131
  T86 --> T131
  T45 --> T132
  T131 --> T133
  T132 --> T133
  T26 --> T134
  T29 --> T134
  T133 --> T134
  T135
  T5 --> T136
  T26 --> T136
  T28 --> T136
  T29 --> T136
  T51 --> T136
  T66 --> T136
  T68 --> T136
  T97 --> T136
  T98 --> T136
  T99 --> T136
  T131 --> T136
  T135 --> T136
  T135 --> T137
  T136 --> T137
  T135 --> T138
  T136 --> T138
  T137 --> T138
  T135 --> T139
  T136 --> T139
  T138 --> T139
  T140
  T135 --> T141
  T136 --> T141
  T139 --> T141
  T140 --> T141
  T73 --> T142
  T140 --> T142
  T40 --> T143
  T135 --> T143
  T136 --> T143
  T141 --> T143
  T13 --> T144
  T135 --> T144
  T136 --> T144
  T143 --> T144
  T133 --> T145
  T135 --> T145
  T136 --> T145
  T146 --> T145
  T136 --> T146
  T146 --> T147
  T110 --> T148
  T146 --> T149
  T148 --> T149
  T136 --> T150
  T149 --> T150
  T151 --> T150
  T152 --> T150
  T212 --> T150
  T151
  T151 --> T152
  T146 --> T153
  T26 --> T154
  T73 --> T155
  T149 --> T155
  T150 --> T155
  T153 --> T155
  T154 --> T155
  T163 --> T155
  T56 --> T156
  T111 --> T156
  T155 --> T156
  T1 --> T157
  T5 --> T157
  T9 --> T157
  T15 --> T157
  T26 --> T157
  T29 --> T157
  T51 --> T157
  T66 --> T157
  T67 --> T157
  T68 --> T157
  T69 --> T157
  T73 --> T157
  T76 --> T157
  T78 --> T157
  T100 --> T157
  T101 --> T157
  T117 --> T157
  T118 --> T157
  T119 --> T157
  T120 --> T157
  T121 --> T157
  T122 --> T157
  T123 --> T157
  T142 --> T157
  T146 --> T157
  T147 --> T157
  T160 --> T157
  T163 --> T157
  T4 --> T158
  T68 --> T158
  T72 --> T158
  T73 --> T158
  T76 --> T158
  T78 --> T158
  T81 --> T158
  T113 --> T158
  T157 --> T158
  T26 --> T159
  T51 --> T159
  T72 --> T159
  T134 --> T159
  T136 --> T159
  T150 --> T159
  T154 --> T159
  T155 --> T159
  T156 --> T159
  T157 --> T159
  T158 --> T159
  T160 --> T159
  T172 --> T159
  T177 --> T159
  T211 --> T159
  T26 --> T160
  T154 --> T160
  T141 --> T161
  T154 --> T161
  T158 --> T161
  T73 --> T162
  T161 --> T162
  T163 --> T162
  T167 --> T162
  T211 --> T162
  T73 --> T163
  T133 --> T163
  T136 --> T163
  T146 --> T163
  T66 --> T164
  T72 --> T164
  T73 --> T164
  T75 --> T164
  T163 --> T164
  T5 --> T165
  T52 --> T165
  T53 --> T165
  T54 --> T165
  T136 --> T165
  T137 --> T165
  T138 --> T165
  T139 --> T165
  T143 --> T165
  T144 --> T165
  T46 --> T166
  T132 --> T166
  T136 --> T166
  T146 --> T166
  T150 --> T166
  T155 --> T167
  T163 --> T167
  T165 --> T167
  T98 --> T168
  T124 --> T168
  T146 --> T168
  T5 --> T169
  T51 --> T169
  T5 --> T170
  T169 --> T170
  T65 --> T171
  T157 --> T171
  T170 --> T171
  T136 --> T172
  T168 --> T172
  T212 --> T172
  T138 --> T173
  T157 --> T173
  T172 --> T173
  T136 --> T174
  T152 --> T174
  T212 --> T174
  T61 --> T175
  T136 --> T175
  T73 --> T176
  T135 --> T176
  T137 --> T176
  T138 --> T176
  T141 --> T176
  T211 --> T176
  T26 --> T177
  T29 --> T177
  T134 --> T177
  T136 --> T177
  T150 --> T177
  T136 --> T178
  T174 --> T178
  T141 --> T179
  T142 --> T179
  T144 --> T179
  T145 --> T179
  T150 --> T179
  T152 --> T179
  T155 --> T179
  T163 --> T179
  T166 --> T179
  T175 --> T179
  T131 --> T211
  T136 --> T211
  T146 --> T211
  T155 --> T211
  T156 --> T211
  T161 --> T211
  T163 --> T211
  T136 --> T212
  T146 --> T212
  T163 --> T212
  T179 -.->|every card of stages 0a to 2a| Q3
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T131: Add the sandbox inputs to CallContext          [risk: high]

**Depends on:** T70, T71 (the identity half: `lib/lain/call_context.rb`, `CallContext::NONE`, built in
`ToolRunner#dispatch`); file order only (another cluster's card edits a file this one edits): T65, T86
**Files:** `lib/lain/call_context.rb` (created by cluster C; this card adds fields),
`lib/lain/call_context/sources.rb` (new), `lib/lain/role.rb`, `lib/lain/role/catalog.rb`,
`lib/lain/agent/tool_runner.rb` (mints `root` where T71 mints the CallContext in `#answer`),
`spec/lain/agent/tool_runner_spec.rb`, `spec/lain/call_context_spec.rb`, `spec/lain/call_context/sources_spec.rb` (new), `spec/lain/role_spec.rb`,
`spec/lain/role/catalog_spec.rb`, `spec/value_object_shareability_spec.rb` (stays green: it sweeps every Data class)
**Reuse:** `Lain::Role` (`role.rb:4`, `Data.define(:name, :only, :unattended, :max_iterations, :sealed)`),
`Approval::Judge::Heard` (`approval/judge.rb:113-122`, the typed-line source the `intent` field replaces),
`spec/support/shared_examples/lawful_update.rb` (cluster C's `with` laws)
**Shared-file wiring:** none
**Reachable from:** `Agent::ToolRunner#dispatch` builds the CallContext (T71); T211 passes a real
`CallContext::Sources` into it from `CLI::Wiring` and the subagent seam. Until T211 lands, the Null `Sources` answers

The fields, all frozen, each with its Null default: `checkout` (`:rw` or `:ro`), `grants` (frozen Array of
grant subjects), `marks` (a frozen Set of mark names, empty), `intent` (the human's typed line, or the child's
task marked model-written), and `root` (the frozen absolute path of the checkout this call works in). `root` is
minted at dispatch from the session's `worker_env.checkout || worker_env.cwd` (`WorkerEnv` has `:checkout`,
`worker_env.rb:34`, set by the lease and nil for the host's own environment; the `context` `ToolRunner#answer` takes is
the session, `agent/tool_delivery.rb:75`), so a leased child's root is its lease
checkout and the chat's is its cwd. `Sandbox::Decision` (T133) reads it to tell a write outside the checkout. `checkout` comes from a new `Role#checkout` field (`:rw` default, `:ro` for the
reviewer roles in the catalog) and from plan scope. `grants` and `marks` come from a `Sources` object whose
Null answers empty; T146 and T161 give it real readers, and T211 wires them on the production path.

**Acceptance criteria**

```gherkin
Scenario: A reviewer's call is read-only
  Given a child spawned with the reviewer_code role
  When it dispatches a bash call
  Then the CallContext the gate sees has checkout :ro

Scenario: The main agent's call has the Null inputs
  Given a plain chat with no grants and no marks
  When the model calls bash
  Then the CallContext has checkout :rw, grants [], an empty marks set, and intent holding the human's last typed line

Scenario: The root comes from the lease's checkout, else the cwd
  Given a plain chat in /work/app and a leased child whose WorkerEnv checkout is /leases/7/app
  When each dispatches a bash call
  Then the chat's CallContext has root "/work/app" and the child's has root "/leases/7/app"

Scenario: The value stays shareable
  Given a CallContext built through the real dispatch with every sandbox field set
  Then Ractor.shareable? is true for it
```
Spec file: `spec/lain/call_context_spec.rb`, `spec/lain/call_context/sources_spec.rb`, `spec/lain/role_spec.rb`,
`spec/lain/agent/tool_runner_spec.rb` (the root scenario)

**Interface**

```ruby
CallContext#checkout #=> :rw | :ro
CallContext#grants   #=> Array<String>  # frozen grant subjects, e.g. "host:crates.io"
CallContext#marks    #=> Set<Symbol>    # frozen
CallContext#intent   #=> Approval::Judge::Request
CallContext#root     #=> String         # frozen; worker_env.checkout || worker_env.cwd, minted at dispatch
class CallContext::Sources
  NULL = new(grants: ->(_origin) { [] }, marks: ->(_origin) { Set[].freeze })
  def initialize(grants:, marks:); end
end
Role#checkout #=> :rw | :ro
```

**Stop and report if:**
- cluster C's `CallContext` did not land with `with` and a lawful-update shared example: this card adds fields
  to a value it does not own
- cluster C's orchestration card (a ceiling row per role) also edits `role.rb` or `role/catalog.rb` and has not
  landed: the two cards share a file and must be ordered
- plan scope is not readable at dispatch (it lives on the mode switch, `session.rb:108`): say where the
  checkout mode for plan scope is read instead

---

### T132: Name the closed danger list          [risk: medium]

**Depends on:** T45 (`Forge::Gh::Verbs.write?`, cluster B's runner extraction)
**Files:** `lib/lain/sandbox.rb` (new: the namespace docstring), `lib/lain/sandbox/danger.rb` (new),
`spec/lain/sandbox/danger_spec.rb` (new)
**Reuse:** `Forge::Gh::Verbs.write?` (cluster B), `Shell::Term` argv stages as `Tools::Bash` already parses them
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Decision.for` (T133), built per call from `Sandbox::Policy` (T163) in
`CLI::Switchboard#ladders`

The list is closed and states what it misses: `git push`, `cargo publish`, `gem push`, `npm publish` and `gh`
writes, matched on the argv head after `env` and `cd` prefixes. It misses the same commands inside `bash -c`,
a script, `rake release`, and `curl -X PUT` to a granted host; the class docstring says so in those words.

`lib/lain/sandbox.rb` is the namespace file, written as `module Lain; module Sandbox`: `Lain::Sandbox` is a module, and
no child file under `lib/lain/sandbox/` may open it as a class (a `class Sandbox` there raises `TypeError: Sandbox is
not a class` at boot). The same holds for `Lain::Sandbox::Proxy`
(T149).

**Acceptance criteria**

```gherkin
Scenario: A push behind env and cd is on the list
  Given the command "cd sub && env GIT_TRACE=1 git push origin main"
  When the danger list reads its stages
  Then it names the danger "git push"

Scenario: A gh read is not on the list, a gh write is
  Given the commands "gh pr view 12" and "gh pr merge 12"
  Then the first names no danger and the second names "gh pr merge"

Scenario: The list misses what it says it misses
  Given the command "bash -c 'git push'"
  Then it names no danger
```
Spec file: `spec/lain/sandbox/danger_spec.rb`

**Interface**

```ruby
module Sandbox::Danger
  NONE = ...                     # Null: named? false
  def self.of(stages) = ...      # Array<Shell::Stage> -> Danger::Named | NONE
end
```

**Stop and report if:**
- `Forge::Gh::Verbs` from cluster B classifies `gh api` differently from `rulings-surfaces.md` item 2 (a bare
  `gh api` is a read only with no body flag and GET): the two lists must be one
- `Tools::Bash` stages do not expose the argv head after `env` and `cd` without the ladder's `Shell::Named`:
  name the parser this card leans on, because stage 4b thins it

---

### T133: Decide a call's sandbox shape in one pure function          [risk: high]

**Depends on:** T131, T132
**Files:** `lib/lain/sandbox/decision.rb` (new), `lib/lain/sandbox/leave.rb` (new),
`spec/lain/sandbox/decision_spec.rb` (new), `spec/lain/sandbox/leave_spec.rb` (new)
**Reuse:** `CallContext` (T131), `Sandbox::Danger` (T132), `Effect::ToolCall`
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Policy#rule` (T163), wired in `CLI::Switchboard#ladders`; also
`Bench::BoundaryCompare::Decider::Sandbox` (T134)

`Decision.for(call)` reads only the CallContext and the effect, with no Session in reach, so a journal replay
gets the same answer. It answers `Inside` (the profile shape: checkout mode, the grants already held) or
`Leave` naming exactly one grant subject: a danger-list command (always once), a write outside the checkout
and cache dirs that the command names as an argument, a host device (`/dev/dri` and kin), or a toolchain
install path. "Outside the checkout" means outside `call.root` (T131: the lease's checkout for a leased child,
the cwd for the chat). First contact with a host is not decided here; the proxy finds it at CONNECT (T155).
Docker is not decided here either: the switchboard never builds the sandbox rule for a `--exec docker` chat
(T163 keys it on `boundary_local?`), so ruling 3's ladder answers every Docker call before this function runs.

**Acceptance criteria**

```gherkin
Scenario: An in-checkout build stays inside
  Given a call "cargo build" with checkout :rw and no grants
  When the decision is made
  Then it is Inside with checkout :rw

Scenario: A push leaves, once
  Given a call "git push origin main"
  Then it is Leave with subject "danger:git push" and scope :once

Scenario: A chat's write outside its root leaves
  Given a chat call "cp out.bin /opt/tools/out.bin" with CallContext root "/work/app"
  Then it is Leave with kind :write and subject "write:/opt/tools/out.bin"

Scenario: A leased child's write to the main checkout leaves
  Given a leased child's call "touch /work/app/notes.txt" with CallContext root "/leases/7/app"
  Then it is Leave with kind :write and subject "write:/work/app/notes.txt"
  And the same call with root "/work/app" is Inside

Scenario: A held grant settles the same leave
  Given a call naming /dev/dri/renderD128 and a CallContext holding grant "device:/dev/dri"
  Then it is Inside

Scenario: The answer is a function of its inputs
  Given the same call and CallContext decided twice, one built from journal records
  Then both decisions are equal
```
Spec file: `spec/lain/sandbox/decision_spec.rb`, `spec/lain/sandbox/leave_spec.rb`

**Interface**

```ruby
module Sandbox::Decision
  Inside = Data.define(:checkout, :grants)
  def self.for(effect, call) = ...   # -> Inside | Sandbox::Leave
end
Sandbox::Leave = Data.define(:kind, :subject, :scope, :from_tool_output)  # kind: :danger :device :write :install :host
```

**Stop and report if:**
- the write-outside check needs a path resolution that only `Shell::Named` gives: the decision must not grow a
  second path-naming table, which is what sandbox-first removes; say which thin parse is enough

---

### T134: Build the offline boundary comparison          [risk: medium]

**Depends on:** T133; file order only (another cluster's card edits a file this one edits): T26, T29
**Files:** `lib/lain/bench/boundary_compare.rb` (new), `lib/lain/bench/boundary_compare/decider.rb` (new),
`lib/lain/bench/boundary_compare/report.rb` (new), `bin/boundary-compare` (new), `lib/lain/bench/cli.rb`,
`spec/lain/bench/boundary_compare_spec.rb` (new), `spec/lain/bench/boundary_compare/decider_spec.rb` (new),
`spec/lain/bench/boundary_compare/report_spec.rb` (new), `spec/lain/bench/cli_spec.rb`
**Reuse:** `Bench::ApprovalReplay::Stack`, `Call`, `Join`, `Score`, `Place` (`lib/lain/bench/approval_replay.rb`,
`approval_replay/score.rb`), `Compare::Paired` (`lib/lain/compare/paired.rb`), `bin/runtime-census` and
`bin/hot-path-bench` for the `--record` and `--check` shape, `spec/support/approval_replay_fixtures.rb`
**Shared-file wiring:** none
**Reachable from:** `lain bench boundary` in `Bench::CLI` (`lib/lain/bench/cli.rb`, beside
`approval_replay_report` at `:191`), and `bin/boundary-compare`

Phase 1 of `measurement.md` section 1.3: one `Decider` interface with a `Ladder` adapter over
`ApprovalReplay::Stack` and a `Sandbox` adapter over `Sandbox::Decision.for`, both emitting the same `Row`
shape so `Score` scores both against one labels sidecar. Parks per call class, honest refusals on the decision
half. `--record` writes under `tmp/boundary-compare/`; `--check` exits 1 when an acceptance row fails. Freezing the
ladder column into `planning/boundary-baseline-ladder.json` is the stage 4a gate's job, and cluster F's T185 later
points the comparison at that file; this card keeps the ladder adapter live.

**Acceptance criteria**

```gherkin
Scenario: Both arms score over one journal
  Given the fixture journals in spec/support/approval_replay_fixtures.rb and a labels sidecar
  When lain bench boundary runs over them
  Then the report has one row per gated call per arm, and parks per call class for each arm

Scenario: An in-checkout build parks on the ladder and not in the sandbox
  Given a fixture call "cargo build" that the ladder parked
  Then the ladder row is prompted and the sandbox row is not

Scenario: The check fails on a regression
  Given a recorded report where the sandbox arm parks a granted host
  When bin/boundary-compare --check runs
  Then it exits 1 and names the row
```
Spec file: `spec/lain/bench/boundary_compare_spec.rb`, `spec/lain/bench/boundary_compare/decider_spec.rb`,
`spec/lain/bench/boundary_compare/report_spec.rb`

**Interface**

```ruby
module Bench::BoundaryCompare::Decider
  def decide(call, place) = ...   # -> ApprovalReplay::Row
end
class Bench::BoundaryCompare::Decider::Ladder;  def initialize(stack:); end; end
class Bench::BoundaryCompare::Decider::Sandbox; def initialize(decision: Sandbox::Decision); end; end
```

**Stop and report if:**
- the attempt 3 and 4 journals under `~/.local/state/lain/sessions/` and `trial-archive/` are not on disk: the
  comparison then runs over fixtures only, and the stage 4a gate has nothing to freeze
- `ApprovalReplay::Call` cannot build a `CallContext` from a recorded call: the sandbox adapter then needs a
  replay builder, named here
- no labels sidecar exists (`score.rb:39` needs one and none is committed): commit an empty one with its path and
  say the honest-refusal row is unscored

---

### T135: Build the real-path bwrap argv from named parts          [risk: high]

**Depends on:** none
**Files:** `lib/lain/sandbox/argv.rb` (new), `lib/lain/sandbox/part.rb` (new), `lib/lain/sandbox/home.rb` (new),
`spec/lain/sandbox/argv_spec.rb` (new), `spec/lain/sandbox/home_spec.rb` (new)
**Reuse:** the shape in `spike-real-path.md` ("Shape": `--unshare-user --unshare-net --unshare-pid
--unshare-ipc --unshare-uts --die-with-parent --clearenv`, `--ro-bind / /`, `--tmpfs` over `/home`, `~`, `/run`,
`/tmp`, `/mnt`, `/root`), `scripts/real-path/sb.sh`, `Confine::Bwrap#fence` (`confine/bwrap.rb:292`, how
lain-fence is put after bwrap), `Paths#home`
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Exec` (T136), built in `CLI::Wiring::ToolsetBuild#bash_exec` under
`boundary: :sandbox`

A part is a small object that contributes binds, env names, prefix words, lain-fence flags, an after-call report
and lifecycle to one sandbox; every hook has a Null default, so a part implements only what it adds. `Argv.for(parts,
call)` folds them in order into one argv: prefixes, then bwrap and its binds, then lain-fence and its flags. This card ships the base: the unshares, `--disable-userns`
(nested user namespaces blocked), `--die-with-parent`, `--clearenv`, the tmpfs mounts, the real `/etc/passwd`,
and the `Home` part, which binds the checkout at its real path read-write, or read-only when the call's
checkout is `:ro`. The home's other contents are absent, not masked.

**Acceptance criteria**

```gherkin
Scenario: The home is empty but for the checkout
  Given a checkout under the home and the Home part alone
  When a command lists the home inside the sandbox
  Then it sees only the checkout's parent chain, and ~/.ssh and ~/.config read as absent

Scenario: A read-only call cannot write the checkout
  Given a call whose checkout is :ro
  When it runs "touch new_file" in the checkout
  Then it fails with a read-only file system error

Scenario: A nested user namespace is refused
  Given the base argv
  When the command runs "unshare -Ur true"
  Then it fails
```
Spec file: `spec/lain/sandbox/argv_spec.rb` (unit, argv shape), `spec/lain/sandbox/home_spec.rb` (`:seam`,
real bwrap; skips through `BinaryGate#absent_binary` where user namespaces are missing)

**Interface**

```ruby
module Sandbox::Part
  def binds(call) = []        # Array of bwrap argv words, in order
  def env(call) = {}          # names set inside with --setenv
  def prefix(call) = []       # argv words before bwrap (a cgroup scope)
  def fence_args(call) = []   # lain-fence flags after bwrap
  def after(call, journal:) = []   # notes for the tool result, read after the command ends
  def start = nil             # once per unit (chat or lease)
  def stop = nil
end
module Sandbox::Argv
  def self.for(parts, call, term:) = ...   # -> Array<String>
end
class Sandbox::Home; include Sandbox::Part; def initialize(root:, home:); end; end
```

**Stop and report if:**
- `--disable-userns` cannot be a parameter of `Argv.for`: model commands keep it and T165's tests profile drops it
  (settled: the tests profile allows nested user namespaces), so it must stay 1 argv builder, not 2
- bwrap on this box (0.11.2) rejects `--disable-userns` with the rest of the shape
- a checkout outside the home (`/mnt/...`) is hidden by the `/mnt` tmpfs before its bind: the order of tmpfs and
  binds must be stated in the argv spec

---

### T136: Run bash in the sandbox under the boundary arm          [risk: high]

**Depends on:** T135, T131; file order only (another cluster's card edits a file this one edits): T5, T66, T26, T68; also after T28, T29, T51, T97, T98, T99 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sandbox/exec.rb` (new), `lib/lain/sandbox/unit.rb` (new), `lib/lain/sandbox/parts.rb` (new;
cluster-shared after this card), `lib/lain/sandbox/hidden.rb` (new: the judge's masks answer under this arm),
`spec/lain/sandbox/hidden_spec.rb` (new), `lib/lain/confine/sandbox.rb` (the `:sandboxed` containment state),
`spec/lain/confine/sandbox_spec.rb`, `lib/lain/bench/hot_paths.rb`, `bin/hot-path-bench`,
`lib/lain/cli/exe/exec_flags.rb` (declare `thor.method_option :boundary, type: :string, banner: "ARM", desc:
ARM_BOUNDARY` beside the other arm flags, with the help string naming `ladder` and `sandbox` and the default),
`spec/lain/sandbox/exec_spec.rb` (new), `spec/lain/sandbox/unit_spec.rb` (new), `spec/lain/bench/hot_paths_spec.rb`,
`spec/lain/cli/arms_spec.rb`, `spec/lain/cli_spec.rb` (where the `--confine` help and launch refusals are pinned),
`spec/lain/cli/wiring/toolset_build_spec.rb` (the docker note), `spec/e2e/sandbox_unit_lifecycle_spec.rb` (new, `:e2e`)
**Reuse:** `::Lain::Exec::Local#call` and its `launch:` option (`exec/local.rb`), `::Lain::Exec::Priming.over`
(`exec/priming.rb`), the masks shape `Approval::Judgement::Masking` answers (`#on?`, `#hidden`, `approval/judgement.rb:47-59`), `Shell::Pipeline`, the `bash_true_workspace` row in `lib/lain/bench/hot_paths.rb`
**Shared-file wiring:**
- `lib/lain/cli/arms.rb`, written as the merged lines after T66 (drops `judge_opaque`), T26 (drops `round_budget` and
  `round_dedup`, `TRIPWIRE = %i[observe stop]`, `OFF` takes `tripwire: :observe`, `#to_header` drops only `:off`) and
  T68 (`JUDGE_DENIALS = %i[off escalate_only]`); this card adds only the `boundary` parts:
  ```ruby
  Arms = Data.define(:confine, :judge_facts, :tripwire, :judge_denials, :boundary)
  # @option options [String, nil] :boundary one of {BOUNDARY}
  BOUNDARY = %i[ladder sandbox].freeze
  SETS = { confine: CONFINE, judge_facts: JUDGE_FACTS, tripwire: TRIPWIRE, judge_denials: JUDGE_DENIALS,
           boundary: BOUNDARY }.freeze
  def sandbox_boundary? = boundary == :sandbox
  OFF = new(**SETS.transform_values { :off }, tripwire: :observe, boundary: :ladder)
  DEFAULT = new(confine: :workspace, judge_facts: :off, tripwire: :observe, judge_denials: :off, boundary: :ladder)
  ```
  `#to_header` is T26's `to_h.reject { |_arm, value| value.nil? || value == :off }`, unchanged here, so `boundary`
  is always written (`:ladder` is not `:off`), and `Arms.from_header` reads a header without it as `:ladder` through `OFF`.
- `lib/lain/cli/wiring/toolset_build.rb`:
  - `def bash_exec = Lain::Exec::Priming.over(@arms.sandbox_boundary? ? boundary_exec(@exec) : (@arms.sandboxed? ? confined(@exec) : @exec), snapshots:)`
  - `boundary_exec(exec)` matches `#confined` (`toolset_build.rb:444-450`): `when Lain::Exec::Local` sets
    `@unit = Lain::Sandbox::Unit.for_chat(root: @root, paths: @in_chat.fetch(:paths), journal: seam.journal, home:)`
    (every keyword past `journal:` is handed on to `Parts.standard`) and returns `Lain::Sandbox::Exec.new(inner: exec, unit: @unit)`;
    `when Lain::Exec::Docker then contained(exec)` (`toolset_build.rb:452-456`, so the `CapabilityDegraded` container note
    is journaled as today); any other backend is returned untouched
  - `def boundary_local? = @arms.sandbox_boundary? && @exec.is_a?(Lain::Exec::Local)`, private: the one test for "bash
    runs in a `Sandbox::Exec`", read by `#containment` below and by T212
  - `@unit = Lain::Sandbox::Unit::NONE` in `#initialize`, so no caller checks for a unit
  - `#containment` (`toolset_build.rb:399-405`): first line `return boundary_containment if boundary_local?`, where
    `boundary_containment` is `Lain::Confine::Sandbox::Containment::Deferred.new(unmasks: ->(root) { Lain::Confine::Profiles.readable(@masks.masks, root || @root) }) { Lain::Confine::Sandbox::Containment.sandboxed(SANDBOX_BOUNDARY) }`,
    with `SANDBOX_BOUNDARY = "the workspace sandbox"` beside `UNWRAPPED` (`toolset_build.rb:36`) and
    `@masks = mask_list(taint)` built in `#boundary_exec` the way `#sandboxed` builds it (`toolset_build.rb:460-461`)
  - `record_opened` (`toolset_build.rb:376-380`, called at launch from `CLI::Wiring#run` at `wiring.rb:347`, after the
    header and before the first call): add `@unit.start` beside `@sandbox&.prime`
  - `def stop_boundary = @unit.stop`
  - `#board_inputs` (`toolset_build.rb:390-393`): `masks:` answers `@unit.hidden` when `boundary_local?`, before
    today's `@arms.workspace? && wrapped?` test (which answers `Unmasked` under this arm, since `@confined` is nil)
- `lib/lain/cli/wiring.rb`: `def stop_boundary = @toolset_build&.stop_boundary` (nil only when the run raised before
  `build_toolset`)
- `lib/lain/cli/chat_launch.rb`: `close_session` (`chat_launch.rb:377-384`) calls `@wiring&.stop_boundary` before
  `close_record`. This is the chat's shutdown chain: `ChatLaunch#call` runs `close_session` from its `ensure`
  (`chat_launch.rb:143-144`) on every exit, crash or `/quit`. There is no registry of stop hooks today (`grep -rn
  "at_exit\|on_shutdown" lib/lain/cli/` finds none), so the unit's stop is one named line in that method.
- `spec/support/slow_files.rb`: add `spec/e2e/sandbox_unit_lifecycle_spec.rb` beside the other `spec/e2e/` entries
**Reachable from:** `CLI::Wiring::ToolsetBuild#bash_exec` (`lib/lain/cli/wiring/toolset_build.rb:439`); the unit is
started by `ToolsetBuild#record_opened` (`wiring.rb:347`) and stopped by `ChatLaunch#close_session` (`chat_launch.rb:377`)

Every file under `lib/lain/sandbox/` is written inside `module Lain; module Sandbox`, and there the bare name `Exec`
resolves to this card's `Lain::Sandbox::Exec`, which shadows `Lain::Exec` (CLAUDE.md's trap: a class named for a
top-level constant shadows it for everything lexically inside the namespace). So those files write `::Lain::Exec`,
`::Lain::Exec::Local`, `::Lain::Exec::Priming` and `::Lain::Exec::ChildEnv` in full; an unqualified `Exec::Local`
there raises `NameError` (`Lain::Sandbox::Exec::Local`), and T137, T139 and every later part card follow the same rule.

`Sandbox::Exec` decorates `::Lain::Exec::Local` only: it builds the argv from the unit's parts and the call, and passes it
as the pipeline's `launch:` wrapper. The call is read from `CallContext.current` inside `#call` (T70, T71), never
passed as a keyword, so `Exec::Local`'s keywords stay as they are. `Sandbox::Unit` owns the parts' lifecycle: under `--isolation none` the unit is
the chat. `ToolsetBuild#boundary_exec` builds it, `ToolsetBuild#record_opened` starts it at launch, before the first
call, and `ChatLaunch#close_session` stops it on the chat's way out (the wiring lines above). `Unit#start` creates the
unit's runtime dir, `$XDG_RUNTIME_DIR/lain/sandbox/<short id>`, where T149's per-call proxy sockets go, then calls
each part's `start` in order; `Unit#stop` stops the parts in reverse and removes the dir, and journals a part that
fails to stop rather than raising, so a stop never replaces the crash it runs beside. Every part card's "called by
`Sandbox::Unit#start`" means this call. The unit builds and holds its own parts (`Unit#parts`, from
`Parts.standard(unit: self, root:, **rest)` with the keywords `Unit.for_chat` was given), so `Sandbox::Exec` reads
the parts off the unit it runs in, and T212's lease unit builds its own the same way.

`Sandbox::Exec#call` builds the argv from the parts (`Argv.for`, T135), runs the inner exec, and runs every part's
`after(call, journal:)` (T135's `Part` hook) in an `ensure`, in part order, so a command that timed out, raised or
was cancelled still gets each part's after-call step; the notes they answer are appended to the tool result. T141's
run-later report and T150's per-call socket close both rely on this.

`Parts.standard` holds the parts in 1 fixed order, which every part card's hand-back fills in its slot:
`Scope` (T175), `Home` (this card), `Toolchains` (T137), `Caches` (T138), `Environment` (T139), `RunLaterBinds`
(T141), `GitIdentity` (T143), `GitDir` (T144), `ProxyPart` (T150), `GhShim` (T166), `Granted` (T145). `Argv.for`
folds them in that order, so a later bind shadows an earlier one at the same path. This card lists only `Home`.
`Parts.for_lease` (T212) is the same order with the lease path as the root, and T174's `Overlay` just before `Home`.

Under the sandbox arm the old containment answer is wrong: `#containment` returns `Containment.unable(UNWRAPPED)`
whenever `@arms.sandboxed?` holds and `@sandbox` is nil, which is every `#boundary_exec` chat. A park row would then
say "lain cannot contain it here (bash runs in a container lain does not confine)" (the `UNABLE_NOTE`, read on the
row through `pending.containment.note` at `frontend/approval_policy.rb:401`, `cli/repl/approval_surfaces.rb:186` and
`frontend/neovim/approval_view.rb:616`), `Escalation#contained` (`approval/escalation.rb:408`) would park every
secret-reading allow, `Uncontained#call` (`:1024`) would refuse it unattended, and a plain `y` would be refused by
`Surfaces#uncontained` (`:1096`) with `UNABLE_CHOICE`. `Containment.off` does not fit either: its `OFF_NOTE` says "it
will run unconfined, with network", which is false in the sandbox. So this card adds 1 state to
`Confine::Sandbox::Containment` (`confine/sandbox.rb:61`, its states at `:73-162`): `Containment.sandboxed(because)`, state `:sandboxed`,
`off?` true (so `Escalation#containable?` at `:455` never routes the call to a contained run, and a plain `y` runs it),
`confines?` false (no network word is offered), `note` `SANDBOXED_NOTE = "it runs in %<because>s"`, and
`Deferred#over` (`confine/sandbox.rb:190-193`) fills `unmasks` for a `:sandboxed` answer as it does for `:able`, so
T157's `unmask:<files>` row can name the files. `lib/lain/confine/sandbox.rb` is in Files for that.

The judge's `masks:` under this arm must say what this sandbox hides, not what the workspace profile hides.
`Masking.new(@masks)` would be false: it tells the judge each secret the mask list names is hidden, but `Home` binds
the checkout whole, so a `.env` in the checkout is readable inside. `Unmasked` would be false the other way: it says
nothing is hidden, while `~/.ssh` is absent. So `Unit#hidden` answers a `Sandbox::Hidden`: `hidden` is every entry
under the tmpfs roots T135 mounts (`/home`, `~`, `/run`, `/tmp`, `/mnt`, `/root`) that no part binds for
`CallContext.current` (the checkout's parent chain, a toolchain, a cache), so a named secret under the absent home
does not stop the judge's walk and one in the checkout still does. `on?` is false: `on?` is what turns on the
history skip and the script read in `Judgement::Weighing` (`approval/judgement.rb:351,370`), and both rest on the
workspace profile's masking of what a command prints, which `Sandbox::Exec` does not do; `on?` false also keeps
`BoardBuild`'s granting (`board_build.rb:113`) and the opaque route (`switchboard.rb:673`) as they are for an
unmasked call.

A new `bash_true_sandbox` hot-path row times `true` through it, its ceiling seeded from 3 logs.

**Acceptance criteria**

```gherkin
Scenario: The arm picks the sandbox
  Given a chat launched with --boundary sandbox
  When the model calls bash "pwd"
  Then the command runs under bwrap with the checkout at its real path, and the output is the checkout path

Scenario: The flag reaches the arm through the real launch
  Given a stubbed ChatLaunch that captures the arms it is built with
  When Lain::CLI.start(["chat", "--boundary", "sandbox", "--exec", "local"], debug: true) runs
  Then the captured arms answer sandbox_boundary? true, and "chat --help" lists --boundary with ladder and sandbox

Scenario: A reviewer's call is read-only through the exec
  Given a chat launched with --boundary sandbox and a CallContext.current whose role is reviewer_code
  When bash runs "touch new_file" in the checkout through the Sandbox::Exec that ToolsetBuild built
  Then it fails with a read-only file system error, and the checkout has no new_file

Scenario: Docker is untouched in stage 2a, and still says so
  Given a chat launched with --boundary sandbox --exec docker
  When ToolsetBuild builds bash_exec and record_opened runs
  Then the inner exec is the Exec::Docker as before, with no Sandbox::Exec around it
  And the journal holds the CapabilityDegraded note with capability container and provider docker that today's
    #contained path journals under --exec docker

Scenario: The chat starts its unit at launch and removes it at exit
  Given an E2E::Sandbox and the spec-owned ollama stand-in
  When E2E::PlainChat.start(sandbox, upstream base, "--boundary", "sandbox", "--exec", "local") reaches "you>"
  Then <sandbox>/run/lain/sandbox/ holds 1 unit runtime dir before the model has been called
  When the chat is sent /quit and exits 0
  Then <sandbox>/run/lain/sandbox/ holds no unit dir

Scenario: A part's after-call step runs on a timeout
  Given a Sandbox::Exec over a unit whose parts include a spec part recording each after call
  When bash runs "sleep 5" with a timeout of 1 second
  Then the call times out, and the spec part's after ran once for that call

Scenario: A park row under the sandbox arm says where the call runs
  Given a chat built through ToolsetBuild and BoardBuild with --boundary sandbox --exec local at approval ask
  When a bash call that reads a masked file parks
  Then the row's note reads "it runs in the workspace sandbox", never "lain cannot contain it here" or
    "unconfined, with network"
  And a plain y runs the call, with no UNABLE_CHOICE refusal

Scenario: The judge is told what the sandbox hides
  Given a chat built through ToolsetBuild with --boundary sandbox --exec local, a checkout under the home holding
    .env, and a file ~/.ssh/id_ed25519
  When board_inputs is read
  Then masks.on? is false, masks.hidden covers ~/.ssh/id_ed25519, and no entry of masks.hidden covers the checkout's .env

Scenario: The default arm is unchanged
  Given a chat launched with no --boundary flag
  When the model calls bash
  Then it runs through Confine::Sandbox exactly as before, and the session header records boundary: ladder

Scenario: The header names the arm
  Given a chat launched with --boundary sandbox
  Then its session header's arms hold boundary "sandbox"
```
Spec file: `spec/lain/sandbox/exec_spec.rb` (`:seam`), `spec/lain/sandbox/unit_spec.rb`, `spec/lain/cli/arms_spec.rb`,
`spec/lain/cli_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb` (the park row note, built through
`ToolsetBuild` and `BoardBuild`, and the masks answer), `spec/lain/sandbox/hidden_spec.rb`, `spec/lain/confine/sandbox_spec.rb` (the `:sandboxed` state), `spec/e2e/sandbox_unit_lifecycle_spec.rb`

**Interface**

```ruby
class Sandbox::Exec
  def initialize(inner:, unit:); end   # T212 replaces unit: with units:
  # same keywords as ::Lain::Exec::Local#call; reads CallContext.current; runs each part's after(call, journal:) in an
  # ensure, timeouts and raises included, and appends their notes to the result
  def call(command:, cwd:, env:, timeout:, **) = ...
end
class Sandbox::Unit
  NONE = ...                       # start and stop do nothing, parts is []; ToolsetBuild's default
  def self.for_chat(root:, paths:, journal:, **parts) = ...   # parts: the keywords Parts.standard takes past unit: and root:
  def parts = ...                  # Parts.standard(unit: self, root:, **parts), built once
  attr_reader :root, :journal      # what a part built over the unit reads
  def start = ...                  # creates runtime_dir, starts each part in order
  def stop = ...                   # stops parts in reverse, removes runtime_dir, never raises
  def runtime_dir = ...            # $XDG_RUNTIME_DIR/lain/sandbox/<short id>
  def hidden = ...                 # -> Sandbox::Hidden over this unit's parts
end
class Sandbox::Hidden              # the masks shape the judge reads: #on?, #hidden
  def initialize(parts:, roots: TMPFS_ROOTS); end
  def on? = false                  # Sandbox::Exec does not mask what a command prints
  def hidden = ...                 # absolute; entries under roots that no part binds for CallContext.current
end
module Sandbox::Parts; def self.standard(unit:, root:, home:, **) = [Home.new(...)]; end
class Confine::Sandbox::Containment
  SANDBOXED_NOTE = "it runs in %<because>s"
  def self.sandboxed(because) = ...   # state :sandboxed; off? true, confines? false
end
```

**Stop and report if:**
- `Exec::Priming` (the shadow-git snapshot) cannot see the checkout the sandbox writes, so undo under `--isolation
  none` breaks: `failure-modes.md` keeps the snapshot as undo in every case
- the `bash_true_sandbox` row cannot be seeded from 3 logs at a load under 2 (CLAUDE.md, `bin/hot-path-bench`):
  leave the row without a ceiling and say so, since `--check` fails on a row without one
- `Arms.from_header` reads an old header without `boundary` as anything but `:ladder`
- T26 has not landed when this card's `arms.rb` lines are applied: the merged lines above assume its `OFF` and
  `#to_header`; apply against what `arms.rb` holds then and say so
- the e2e journey needs a model reply to reach `you>` under the stand-in: script one probe reply, never record one
- a spec pins the closed list of `Containment` states (`:able`, `:unable`, `:off`, `:unstated`), or a surface switches
  on `state` without an `else`: name each such site, since `:sandboxed` must reach them as an off-like state

---

### T137: Bind the pinned toolchains at their real paths          [risk: medium]

**Depends on:** T135, T136 (T136 creates `lib/lain/sandbox/parts.rb`)
**Files:** `lib/lain/sandbox/toolchains.rb` (new), `spec/lain/sandbox/toolchains_spec.rb` (new)
**Reuse:** the bind table in `spike-real-path.md` (mise ruby install, `~/.cargo/bin`, the default rustup
toolchain dir with `RUSTUP_TOOLCHAIN`, `~/.local/share/uv/tools/pre-commit` and `~/.local/bin/pre-commit`,
`/home/linuxbrew` where present), `::Lain::Exec::ChildEnv::KEEP` (`exec/child_env.rb:73-76`), `Shell::Path.find`
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Toolchains.discover(env: ENV, root:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`, built in `ToolsetBuild#boundary_exec` (T136)

Discovery reads where the running toolchain lives (the ruby that runs lain, `rustup` and `cargo` on PATH, the
active rustup toolchain, the tools mise names for the project) and binds each install dir read-only. Nothing is
copied, so a host `rustup update` is seen on the next call. `~/.rustup/settings.toml` is not bound, because it
lists project paths; `RUSTUP_TOOLCHAIN` replaces it. `~/.gem`, `~/.bundle`, `~/.config/mise` stay unbound.

Written inside `module Lain; module Sandbox`, where `Exec` is T136's `Lain::Sandbox::Exec` and shadows `Lain::Exec`
(CLAUDE.md's shadowing trap), so this file names `::Lain::Exec::ChildEnv::KEEP` in full.

**Acceptance criteria**

```gherkin
Scenario: The toolchain works offline inside
  Given the standard parts for this checkout
  When "bundle exec ruby -e 'require \"lain\"'" and "cargo build -p lain-wire --offline" run inside
  Then both exit 0

Scenario: Toolchain credentials stay absent
  Given ~/.cargo holds credentials.toml on the host
  When a command reads ~/.cargo/credentials.toml inside
  Then it reads as absent

Scenario: A toolchain install is refused
  Given the toolchain binds
  When a command writes under the rustup toolchain dir
  Then it fails with a read-only file system error
```
Spec file: `spec/lain/sandbox/toolchains_spec.rb` (unit for discovery; one `:seam` example for the offline build,
skipping through `BinaryGate#absent_binary` when cargo or bwrap is absent)

**Interface**

```ruby
class Sandbox::Toolchains
  include Sandbox::Part
  def self.discover(env:, root:) = ...   # -> Toolchains
  def binds(call) = ...                   # ro binds at real paths
  def env(call) = ...                     # {"RUSTUP_TOOLCHAIN" => "...", "PATH" => "..."}
end
```

**Stop and report if:**
- a project's `rust-toolchain.toml` or `.tool-versions` names a toolchain that is not installed: binding a missing
  dir must refuse with a named reason, never run `mise install` on the host (spike failure 1 installed terraform)
- the PATH inside needs a dir outside the bound set to find `sh`, `git` or `env`

---

### T138: Seed a private package cache per project          [risk: high]

**Depends on:** T135, T136, T137 (T136 creates `lib/lain/sandbox/parts.rb`)
**Files:** `lib/lain/sandbox/caches.rb` (new), `lib/lain/sandbox/caches/cargo_seed.rb` (new),
`lib/lain/sandbox/caches/pre_commit_seed.rb` (new), `spec/lain/sandbox/caches_spec.rb` (new),
`spec/lain/sandbox/caches/cargo_seed_spec.rb` (new), `spec/lain/sandbox/caches/pre_commit_seed_spec.rb` (new)
**Reuse:** `scripts/real-path/seed-subset.sh` (per-crate copy of `.crate`, `src/` and the index entry for the
crates `Cargo.lock` names), `Paths#container(kind, key:)` (`paths.rb:300`), `Paths#project_hash`
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Caches.for(root:, paths:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`; seeding runs from `Caches#start`, called by `Sandbox::Unit#start`, which `ToolsetBuild#record_opened` calls at launch, before the first call, and whose stop `ChatLaunch#close_session` calls at exit (T136)

Each project gets a lain-owned dir under `Paths#container("sandbox-cache", key: project_hash)`, bound writable at
the paths the tools expect: `~/.cargo` (with `bin` re-bound read-only over it by `Toolchains`), `~/.cache/pre-commit`,
`~/.cache/mise`, and a private `TMPDIR` at its real path. It is never an overlay over the human's cache, and the
human's cache is never writable inside. The cargo seed copies only the crates `Cargo.lock` names; it reseeds
when `Cargo.lock` changes. The pre-commit seed copies each entry except `patch*` files and `pre-commit.log`,
which hold the human's unstaged diffs. At start, free space and the dir's size are checked against a budget and
a refusal names the dir and the number.

**Acceptance criteria**

```gherkin
Scenario: The human's unstaged diffs never reach the sandbox
  Given a host pre-commit cache holding patch12345 and pre-commit.log
  When the private cache is seeded
  Then the private dir holds every repo entry and neither patch12345 nor pre-commit.log

Scenario: The seed lists only the project's crates
  Given a host registry with crates the project does not lock
  When a command lists ~/.cargo/registry/cache inside
  Then it sees only the crates Cargo.lock names

Scenario: A full cache is named, not retried
  Given a private cache over its budget
  When the unit starts
  Then the refusal names the dir and its size
```
Spec file: `spec/lain/sandbox/caches_spec.rb`, `spec/lain/sandbox/caches/cargo_seed_spec.rb`,
`spec/lain/sandbox/caches/pre_commit_seed_spec.rb`

**Interface**

```ruby
class Sandbox::Caches
  include Sandbox::Part
  def self.for(root:, paths:, budget: BUDGET) = ...
  def start = ...        # seeds or reseeds; raises Caches::Full naming dir and bytes
  def dirs = ...         # for lain doctor (T173)
end
```

**Stop and report if:**
- a seed takes longer than the 3.1 s the spike measured by a factor of 3 on this repo: the chat start waits on it,
  so it must move to a background start with the first build waiting on a latch
- a project uses git dependencies or a second registry (`~/.cargo/git`): the spike names this as unmeasured
- `TMPDIR` inside is not on the repo's filesystem (CLAUDE.md requires it)

---

### T139: Pass the host env into the sandbox only by name          [risk: high]

**Depends on:** T135, T136, T138 (T136 creates `lib/lain/sandbox/parts.rb`)
**Files:** `lib/lain/sandbox/environment.rb` (new), `spec/lain/sandbox/environment_spec.rb` (new)
**Reuse:** `::Lain::Exec::ChildEnv` (`exec/child_env.rb`: `KEEP`, `SECRET`, `PASS_VARIABLE`, `REFUSAL`), the 12 names
`spike-real-path.md` sets (`HOME USER LOGNAME PATH TMPDIR LANG TERM RUSTUP_TOOLCHAIN GIT_CONFIG_GLOBAL
GIT_CONFIG_NOSYSTEM PWD SHLVL`)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Environment.from(ENV, pass: env_pass)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`, with `env_pass` from the project's `env pass:` that
`CLI::ExecBackend.launch` already reads

Inside, the env is `--clearenv` plus the names the parts set plus `PASS_ENV`: the project's `env pass:` list and
`LAIN_ENV_PASS`, each refused when it matches `::Lain::Exec::ChildEnv::SECRET`. The spike's first try dropped `SKIP` and started
the whole suite; a passed name arriving is the point of this card. No `GH_TOKEN`, no provider key, no
`SSH_AUTH_SOCK`.

Written inside `module Lain; module Sandbox`, where `Exec` is T136's `Lain::Sandbox::Exec` and shadows `Lain::Exec`
(CLAUDE.md's shadowing trap), so this file names `::Lain::Exec::ChildEnv` (its `KEEP`, `SECRET` and `REFUSAL`) in full.

**Acceptance criteria**

```gherkin
Scenario: A passed name arrives
  Given the project config passes SKIP and the host exports SKIP=ruby-checks
  When a command prints $SKIP inside
  Then it prints ruby-checks

Scenario: A secret-shaped name is refused at launch
  Given LAIN_ENV_PASS names GH_TOKEN
  When the chat starts with --boundary sandbox
  Then it refuses with ChildEnv's REFUSAL sentence naming GH_TOKEN

Scenario: The provider key never arrives
  Given the host exports ANTHROPIC_API_KEY
  When a command reads /proc/self/environ inside
  Then the key is absent
```
Spec file: `spec/lain/sandbox/environment_spec.rb`

**Interface**

```ruby
class Sandbox::Environment
  include Sandbox::Part
  def self.from(env, pass:) = ...   # raises ::Lain::Exec::ChildEnv's refusal on a secret-shaped name
  def env(call) = ...
end
```

**Stop and report if:**
- cluster B's "explicit env on model-influenced spawns" card changed `ChildEnv::KEEP` or `SECRET`: read its result
  before restating the rule here
- a part's `env` and `PASS_ENV` both set one name: the order of precedence must be one written rule

---

### T140: Name the files that run later as the human, once          [risk: medium]

**Depends on:** none
**Files:** `lib/lain/sandbox/run_later.rb` (new), `spec/lain/sandbox/run_later_spec.rb` (new)
**Reuse:** `Isolation::MergeCoordinator::LandedFlags::CI_CONFIG`, `HOOKS`, `AGENT_CONFIG`
(`isolation/merge_coordinator/landed_flags.rb:12-14`), `Confine::Profile::PROJECT_SEALED` (`confine/profile.rb:82`),
`Confine::Profile::Seal.in_git` (`confine/profile.rb:946`)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::RunLaterBinds` (T141) and the `Sensitivity::Policy` rule (T142)

One list, the union of the 3 sources, answering both "which existing paths under this root" (for binds) and "does
this relative path match" (for the policy rule). The 3 sources keep their constants for the ladder, and this unit
reads them rather than copying them, so a name added to one reaches all.

**Acceptance criteria**

```gherkin
Scenario: The union covers every source
  Given a root with .envrc, mise.toml, .pre-commit-config.yaml, .githooks/x, .github/workflows/ci.yml, .git/hooks and .git/config
  When the run-later list resolves the root
  Then it names each of them

Scenario: An ordinary file is not run-later
  Given the relative path lib/foo.rb
  Then the list does not match it
```
Spec file: `spec/lain/sandbox/run_later_spec.rb`

**Interface**

```ruby
module Sandbox::RunLater
  def self.under(root, git: nil) = ...   # -> Array<String> existing absolute paths
  def self.match?(relative) = ...
end
```

**Stop and report if:**
- `AGENT_CONFIG` holds `CLAUDE.md`: under the sandbox arm every edit to lain's own `CLAUDE.md` would park. The card
  keeps it (the report's union), and the notes ask QA to watch the cost
- `Seal.in_git` needs the ladder's `Profile` to compute `common` and `gitdir`: reuse T144's resolution instead of
  a third git-pointer parser (cluster A's `Isolation::GitPointer`)

---

### T141: Bind the run-later files read-only and report a write as a leave          [risk: high]

**Depends on:** T135, T136, T139 (T136 creates `lib/lain/sandbox/parts.rb`), T140
**Files:** `lib/lain/sandbox/run_later_binds.rb` (new), `lib/lain/telemetry/leave_requested.rb` (new),
`spec/lain/sandbox/run_later_binds_spec.rb` (new), `spec/lain/telemetry/leave_requested_spec.rb` (new)
**Reuse:** `Sandbox::RunLater` (T140), the `created_sealed` report (`exec/sandboxed.rb:604`)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `RunLaterBinds.new(root:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`; the after-call report runs from `Sandbox::Exec#call` (T136)

Each run-later path that exists is bound read-only. A bash write to one fails with EROFS; after the call the
part checks which bound names the command tried to change and which absent names now exist, and journals one
`leave_requested` record per name with `kind: :host_run_write`, named in the tool result. The tripwire's
`host_run_write` mark (T161) reads this record.

**Acceptance criteria**

```gherkin
Scenario: A hook write fails and is recorded
  Given a checkout with .git/hooks
  When a command writes .git/hooks/pre-commit inside
  Then it fails with a read-only file system error, and the journal holds leave_requested kind host_run_write naming .git/hooks/pre-commit

Scenario: A created run-later file is reported
  Given a checkout with no .envrc
  When a command creates .envrc inside
  Then the tool result names .envrc as a file that runs later as the human, and leave_requested records it
```
Spec file: `spec/lain/sandbox/run_later_binds_spec.rb` (`:seam`), `spec/lain/telemetry/leave_requested_spec.rb`

**Interface**

```ruby
class Sandbox::RunLaterBinds
  include Sandbox::Part
  def binds(call) = ...
  def after(call, journal:) = ...   # -> Array<String> notes for the tool result
end
Telemetry::LeaveRequested = Data.define(:tool_use_id, :kind, :subject, :refused)
```

**Stop and report if:**
- the `after` hook T135 defines runs before the command's output is captured whole: the check must see the
  finished tree
- a bind of `.git/config` read-only breaks `git commit` inside (the spike says `git config --local` fails and
  commit passes; a commit path that writes config must be named)

---

### T142: Park lain's own writes to run-later files          [risk: high]

**Depends on:** T140; file order only (another cluster's card edits a file this one edits): T73
**Files:** `lib/lain/sensitivity.rb`, `spec/lain/sensitivity_spec.rb`, `spec/lain/sensitivity/policy_spec.rb`
**Reuse:** `Sandbox::RunLater.match?` (T140), `Sensitivity::GATED` and `Rule.within` (`sensitivity.rb:855-934`),
`PROJECT_RUBY` (the shape of a `:protected` rule)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** `Sensitivity::Policy`, built once per chat in `CLI::Switchboard` and read by
`Middleware::Sensitivity` on every `write_file` and `edit_file`

Today an in-process write parks only for `.envrc` (`sensitivity.rb:857`) and `.git/config` (`:920`). One new
gated rule over `RunLater.match?` with reason `:runs_later` makes `write_file` and `edit_file` to every run-later
name park. It applies under both arms, since it is a gate on lain's own writes and costs a park only on these
names.

**Acceptance criteria**

```gherkin
Scenario: An in-process write to mise.toml parks
  Given a chat in a checkout
  When the model calls write_file on mise.toml
  Then the call parks with reason runs_later

Scenario: An in-process write to .pre-commit-config.yaml parks
  Given a chat in a checkout
  When the model calls write_file on .pre-commit-config.yaml
  Then the call parks with reason runs_later

Scenario: An in-process write to .githooks/pre-commit parks
  Given a chat in a checkout
  When the model calls write_file on .githooks/pre-commit
  Then the call parks with reason runs_later

Scenario: An in-process write to .github/workflows/ci.yml parks
  Given a chat in a checkout
  When the model calls write_file on .github/workflows/ci.yml
  Then the call parks with reason runs_later

Scenario: An ordinary write does not park
  When the model calls write_file on lib/foo.rb
  Then it is not gated by this rule
```
Spec file: `spec/lain/sensitivity_spec.rb`, `spec/lain/sensitivity/policy_spec.rb`

**Stop and report if:**
- the new rule also gates reads of these files (a gated rule today gates reads too): reads of `mise.toml` and CI
  files are routine, so the rule must be write-only, and `Rule` may lack a write-only level
- `Sensitivity::Policy`'s digest changes (`policy.rb:428`) and invalidates something keyed on it, such as trust

---

### T143: Give sandboxed git the pinned identity file          [risk: medium]

**Depends on:** T135, T136, T141 (T136 creates `lib/lain/sandbox/parts.rb`), T40 (`WalkedCheckout.landing(identity:)`, ruling 11)
**Files:** `lib/lain/sandbox/git_identity.rb` (new), `spec/lain/sandbox/git_identity_spec.rb` (new)
**Reuse:** `Isolation::GitIdentity` (cluster B's T40: read once from the repo config, then the global config),
`AtomicFile` (`lib/lain/atomic_file.rb`), `Paths#container`
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `GitIdentity.for(root:, paths:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`; the file is written by `GitIdentity#start`

A lain-written file holding only `user.name` and `user.email` (the identity ruling 11 pins for landing) is bound
read-only, with `GIT_CONFIG_GLOBAL` pointing at it and `GIT_CONFIG_NOSYSTEM=1`. No global hook, signing key,
`hooksPath` or XDG git config reaches the sandbox, so a sandboxed commit and a landing commit carry one author.
When `root` holds no `.git` (a scratch lease, `scratch.rb:59`, T212), `.for` answers a part with every hook at
`Sandbox::Part`'s default, so its `start` writes no file and its `env` sets nothing.

**Acceptance criteria**

```gherkin
Scenario: A sandboxed commit carries the pinned author
  Given a repo whose global config sets user.name, a gpgsign key and core.hooksPath
  When a command runs "git commit -m x" inside
  Then the commit's author is the pinned identity, it is not signed, and the global hooksPath did not run

Scenario: Only 2 sources are visible
  When a command runs "git config --list --show-origin" inside
  Then it names only the lain file and the repo's .git/config

Scenario: A root with no git dir gets a part that does nothing
  Given a root made by Dir.mktmpdir with no .git
  When GitIdentity.for(root:, paths:) is started and asked for its env and binds
  Then no identity file is written, and env and binds are empty
```
Spec file: `spec/lain/sandbox/git_identity_spec.rb` (`:seam`; scrubs `GIT_INDEX_FILE` and `GIT_DIR` per CLAUDE.md)

**Interface**

```ruby
class Sandbox::GitIdentity
  include Sandbox::Part
  def self.for(root:, paths:, identity: Isolation::GitIdentity) = ...
  def env(call) = { "GIT_CONFIG_GLOBAL" => path, "GIT_CONFIG_NOSYSTEM" => "1" }
end
```

**Stop and report if:**
- cluster B did not land one identity reader: this card must not add a second `git config user.name` read
- the spec fixture shells to `git` without scrubbing `GIT_INDEX_FILE` and `GIT_DIR` (CLAUDE.md trap)

---

### T144: Bind the git dir with its hooks and config read-only          [risk: high]

**Depends on:** T135, T136, T143 (T136 creates `lib/lain/sandbox/parts.rb`), T13 (`Isolation::GitPointer`, cluster A's guard)
**Files:** `lib/lain/sandbox/git_dir.rb` (new), `spec/lain/sandbox/git_dir_spec.rb` (new)
**Reuse:** `Isolation::GitPointer` (cluster A), `Isolation::Clone` (`isolation/clone.rb`: a lease is `git clone
--shared`, reading upstream's objects through alternates), `Confine::Profile::Seal.in_git` for the names
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `GitDir.for(root:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`

The git dir is resolved through a pointer file when `.git` is one (a linked worktree, CRLF pointers included via
`GitPointer`), bound read-write so commits work, with its `hooks`, `config` and `info` re-bound read-only at the
resolved target. For a lease, the clone's alternates targets (upstream's `objects`) are bound read-only, so the
lease's git works and no upstream byte is writable. When `root` holds no `.git` (a scratch lease, `scratch.rb:59`,
T212), `.for` answers a part with every hook at `Sandbox::Part`'s default, so no bind names a missing path, which
bwrap would refuse.

**Acceptance criteria**

```gherkin
Scenario: A linked worktree's real hooks are read-only
  Given a checkout whose .git is a pointer file to a common dir
  When a command writes <common>/hooks/pre-push inside
  Then it fails with a read-only file system error

Scenario: A lease reads upstream objects but cannot write them
  Given a lease cut by Isolation::Clone
  When a command runs "git log -1" and then writes into upstream's objects dir inside
  Then the log succeeds and the write fails

Scenario: A commit still works
  When a command runs "git commit -m x" in the checkout inside
  Then it exits 0

Scenario: A root with no git dir binds nothing
  Given a root made by Dir.mktmpdir with no .git
  When GitDir.for(root:) is asked for its binds
  Then they are empty
```
Spec file: `spec/lain/sandbox/git_dir_spec.rb` (`:seam`)

**Interface**

```ruby
class Sandbox::GitDir
  include Sandbox::Part
  def self.for(root:, pointer: Isolation::GitPointer) = ...
end
```

**Stop and report if:**
- the report's "remount the resolved `gitdir:` target read-only" is read as the whole git dir: that breaks `git
  commit`, which the spike passed and section 2 relies on; this card binds only hooks, config and info read-only
- a checkout's common dir is shared with sibling worktrees: a sandboxed process can rewrite every branch's refs
  (spike, "Leaks that remain"); report whether `--isolation none` on a linked worktree needs narrower binds

---

### T145: Widen the one profile by a named grant          [risk: high]

**Depends on:** T135, T136 (T136 creates `lib/lain/sandbox/parts.rb`), T133, T146
**Files:** `lib/lain/sandbox/granted.rb` (new), `spec/lain/sandbox/granted_spec.rb` (new)
**Reuse:** `Sandbox::Leave` kinds (T133), `Sandbox::Grants` (T146)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Granted.new` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`, reading `call.grants`

There is one profile. A held grant of kind `device` adds `--dev-bind` of that device; `write` adds a writable bind
of that path; `read` adds a read-only bind of a sibling project (the per-project option in `design-detail.md`
section 2). `host` grants are the proxy's, not a bind. A grant never adds a path under `~/.ssh`, `~/.config/gh`,
`~/.gnupg` or lain's state.

**Acceptance criteria**

```gherkin
Scenario: A device grant makes the device visible
  Given a call holding grant "device:/dev/dri"
  When a command lists /dev/dri inside
  Then it sees the render node

Scenario: A grant cannot reach a credential dir
  Given a grant "read:~/.ssh" recorded in grants.ndjson by hand
  When a call holding it runs
  Then the bind is refused and the refusal is journaled
```
Spec file: `spec/lain/sandbox/granted_spec.rb`

**Interface**

```ruby
class Sandbox::Granted
  include Sandbox::Part
  REFUSED = [...].freeze   # roots no grant may bind
  def binds(call) = ...
end
```

**Stop and report if:**
- a `write` grant to a parent of the checkout would re-expose the home: name the rule that refuses it
- `Sensitivity`'s denied roots and `REFUSED` disagree: there must be one list, read from `Sensitivity`

---

### T146: Keep project grants in an append-only grant store          [risk: high]

**Depends on:** T136 (`lib/lain/sandbox/unit.rb`, which this card adds the `grants` member to)
**Files:** `lib/lain/sandbox/grants.rb` (new), `lib/lain/sandbox/grants/entry.rb` (new), `lib/lain/sandbox/unit.rb`
(the `grants` member), `spec/lain/sandbox/grants_spec.rb` (new), `spec/lain/sandbox/grants/entry_spec.rb` (new),
`spec/lain/sandbox/unit_spec.rb`
**Reuse:** `Journal::Projection` (`lib/lain/journal/projection.rb`) for the fold,
`spec/support/shared_examples/incremental_fold.rb`, `Paths#container` with `Paths#project_hash`, `AtomicFile`
(cluster A adds mode and fsync options)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Unit.for_chat` (T136), built in `ToolsetBuild#boundary_exec`, builds the store and
holds it as `Unit#grants`; T212's lease units share the chat unit's. The switchboard's `Sandbox::Policy` reaches it
through `ToolsetBuild#board_inputs` (T163), and `CallContext::Sources` (T131) reads it at dispatch through the wiring
T211 builds (`CLI::Wiring` -> `Agent#built_tool_runner`)

The store's owner is the chat's `Sandbox::Unit`: `Unit.for_chat` builds it with `Sandbox::Grants.for(root:, paths:)`
and answers it as `Unit#grants`, and `Unit::NONE.grants` is `Sandbox::Grants::NONE`, a Null store that grants nothing,
records nothing and enumerates nothing, so the `:ladder` arm and `--exec docker` (whose unit is `NONE`) never check
for a store.

`grants.ndjson` lives in project state, not in `.lain/config.rb`, because nothing writes the config from a
prompt (`approval/remembered.rb`). Entries are `{id, kind, subject, requester, at, by}` and revokes
`{revoke: id}`. The `Grants` projection folds them; a reader re-reads the file only when its mtime changed. A
project grant allows every requester at or below the one who asked.

**Acceptance criteria**

```gherkin
Scenario: A revoke bites on the next read
  Given grants.ndjson holds a host grant for crates.io
  When a revoke for its id is appended and the store is read again
  Then crates.io is not granted

Scenario: An unchanged file is not re-parsed
  Given a store read once
  When it is read again with the mtime unchanged
  Then the file is not opened

Scenario: The fold is lawful
  Then the Grants projection passes the incremental fold shared example

Scenario: The chat's unit owns the store, and the null unit's grants nothing
  Given a Sandbox::Unit built by Unit.for_chat for a project whose grants.ndjson holds host crates.io
  Then unit.grants answers granted? true for host crates.io
  And Sandbox::Unit::NONE.grants answers granted? false for it, and grant appends nothing
```
Spec file: `spec/lain/sandbox/grants_spec.rb`, `spec/lain/sandbox/grants/entry_spec.rb`, `spec/lain/sandbox/unit_spec.rb`

**Interface**

```ruby
class Sandbox::Grants
  NONE = ...                                           # Null: granted? false, grant and revoke do nothing, each yields nothing
  def self.for(root:, paths:) = ...
  def granted?(kind, subject, requester:) = ...
  def grant(kind:, subject:, requester:, by:) = ...   # -> Entry, appended and fsynced
  def revoke(id) = ...
  def each(&) = ...                                    # Enumerable over live entries
end
class Sandbox::Unit
  def grants = ...                                     # the chat's store; Unit::NONE.grants is Grants::NONE
end
```

**Stop and report if:**
- two chats of one project append at once and a line interleaves: name the lock (`FileLock` exists in
  `lib/lain/file_lock`) the append takes
- the mtime has a coarser grain than 2 appends in one second on this filesystem: then the size joins the key

---

### T147: List and revoke grants with lain grants and /grants          [risk: medium]

**Depends on:** T146
**Files:** `lib/lain/cli/grants.rb` (new), `lib/lain/cli/command/grants.rb` (new), `spec/lain/cli/grants_spec.rb`
(new), `spec/lain/cli/command/grants_spec.rb` (new)
**Reuse:** `Sandbox::Grants` (T146), `CLI::Exe::Boundary#render` (`cli/exe/boundary.rb`), the slash-command
registry (`lib/lain/cli/command/registry.rb`)
**Shared-file wiring:** `exe/lain`: `desc "grants SUBCOMMAND", "List this project's grants, or revoke one"` plus hand back the edits this card describes to `docs/users/commands.md` (shared).
`subcommand "grants", Lain::CLI::Grants`
**Reachable from:** `exe/lain` (`LainCLI`), and the slash-command registry for `/grants`

**Acceptance criteria**

```gherkin
Scenario: lain grants lists the live grants
  Given a project with 2 grants, one revoked
  When the human runs lain grants
  Then 1 row is printed with its id, kind, subject, requester and who answered

Scenario: A revoke from the CLI reaches a live chat
  Given a chat that holds grant host:crates.io
  When the human runs lain grants revoke <id> in another terminal
  Then the chat's next CONNECT to crates.io is treated as first contact
```
Spec file: `spec/lain/cli/grants_spec.rb` (the second scenario as a `:seam` with a real store and a stub proxy
reader), `spec/lain/cli/command/grants_spec.rb`

**Stop and report if:**
- `lain grants` run outside a project cannot find the project hash: name the refusal
- the `Thor::Error` mapping prints a backtrace for a missing id (`Boundary#render` must map it)

---

### T148: Refuse every proxied address but a public one          [risk: high]

**Depends on:** T110 (`AddressClass.of(ip)`, stage 1)
**Files:** `lib/lain/sandbox/proxy/floor.rb` (new), `lib/lain/sandbox/proxy/routes.rb` (new),
`spec/lain/sandbox/proxy/floor_spec.rb` (new), `spec/lain/sandbox/proxy/routes_spec.rb` (new)
**Reuse:** `AddressClass` (cluster D), `Socket.ip_address_list` for the host's own addresses,
`/proc/net/route` and `/proc/net/ipv6_route` for on-link prefixes
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Proxy::Server` (T149) and `Tools::WebFetch` (T156), each asking it once per connect

The floor resolves a name and answers the one address it checked, or a refusal. It refuses every class but
public: loopback, unspecified, private, link-local, metadata (including `100.100.100.200` and `168.63.129.16`),
reserved; then any of the host's own interface addresses; then any address inside an on-link prefix read from
the routing table on this connect, so a LAN device on the same global IPv6 /64 is refused although its address
is public. An IP-literal target answers `:human`, never `:public`.

**Acceptance criteria**

```gherkin
Scenario: A private answer 10.0.0.5 is refused
  Given a resolver that answers 10.0.0.5 for the name
  When the floor checks it
  Then it refuses with class private

Scenario: A metadata answer 169.254.169.254 is refused
  Given a resolver that answers 169.254.169.254 for the name
  When the floor checks it
  Then it refuses with class metadata

Scenario: A metadata answer 100.100.100.200 is refused
  Given a resolver that answers 100.100.100.200 for the name
  When the floor checks it
  Then it refuses with class metadata

Scenario: A loopback answer ::1 is refused
  Given a resolver that answers ::1 for the name
  When the floor checks it
  Then it refuses with class loopback

Scenario: An on-link IPv6 neighbour is refused
  Given a routing table with an on-link 2001:db8:1::/64 and a name resolving to 2001:db8:1::42
  Then the floor refuses it as on_link

Scenario: The host's own public address is refused
  Given the host's interface holds 203.0.113.7 and a name resolves to it
  Then the floor refuses it as host_own

Scenario: An IP literal goes to the human
  Given the CONNECT target "93.184.216.34:443"
  Then the floor answers human
```
Spec file: `spec/lain/sandbox/proxy/floor_spec.rb`, `spec/lain/sandbox/proxy/routes_spec.rb`

**Interface**

```ruby
class Sandbox::Proxy::Floor
  def initialize(resolver: Resolv, routes: Routes.new, own: -> { Socket.ip_address_list }); end
  def check(host) = ...   # -> Floor::Public(address) | Floor::Refused(class) | Floor::Human
end
```

**Stop and report if:**
- `AddressClass` (T110, `lib/lain/address_class.rb`) has no class for an address this floor must refuse (the 2 cloud
  metadata addresses, a reserved block): add the row there, never a second table here
- a name resolves to several addresses and one is refused: the rule (refuse the name, or connect to the first
  public one) must be stated and specced; this card picks "connect only to a checked public address"

---

### T149: Serve CONNECT on a per-call Unix socket          [risk: high]

**Depends on:** T146, T148
**Files:** `lib/lain/sandbox/proxy.rb` (new), `lib/lain/sandbox/proxy/server.rb` (new),
`lib/lain/sandbox/proxy/connect_line.rb` (new), `lib/lain/telemetry/proxy_refused.rb` (new),
`spec/lain/sandbox/proxy/server_spec.rb` (new), `spec/lain/sandbox/proxy/connect_line_spec.rb` (new),
`spec/lain/telemetry/proxy_refused_spec.rb` (new)
**Reuse:** `Sandbox::Proxy::Floor` (T148), `Sandbox::Grants` (T146), `IO.copy_stream` for the tunnel,
`spike-registry-proxy.md` (what a CONNECT proxy sees, the sun_path limit of 108 bytes, the 403 body no tool shows)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::ProxyPart` (T150), started by `Sandbox::Unit#start`, which `ToolsetBuild#record_opened` calls at launch, before the first call, and whose stop `ChatLaunch#close_session` calls at exit (T136); the per-call sockets sit under `Unit#runtime_dir`

No TLS interception: the server reads the CONNECT line and its headers, checks the host against the grant store
and the floor, and tunnels to the checked address. One listening socket per call, under the unit's runtime dir,
so a CONNECT names its call by the socket it arrived on. The server takes that dir as a slot, `dir: -> { unit.runtime_dir }`,
read at each `#listen`, because `Unit#start` creates the dir after the parts (and this server) are built. An ungranted host is handed to a first-contact callback.
This card's default is its own refusing Null, `Proxy::Server::REFUSE`, defined in `lib/lain/sandbox/proxy/server.rb`
(it answers every host with a refusal, so no first contact is ever admitted); the server knows nothing of
`Sandbox::FirstContact`, and T155 passes the real one in through `Parts.standard`.

`lib/lain/sandbox/proxy.rb` is the namespace file: `Lain::Sandbox::Proxy` is a module, as `Lain::Sandbox` is (T132), and
no child file may open either as a class (`class Proxy` or `class Sandbox` under them raises `TypeError` at boot). Every refusal is journaled as `proxy_refused` with host, class and call, and the
server keeps a per-call list the tool result names, since no client prints the 403 body. The CONNECT parser takes
only `host:port` with a port in 1 to 65535 and a bounded line length. A plain `http://` absolute-form request (`GET
http://host/ HTTP/1.1`, which a client sends through `HTTP_PROXY`) is never proxied: the server answers it with a
named refusal, "plain http is not proxied; use https", journaled as `proxy_refused` with class `plain_http`, never a
bare 400.

**Acceptance criteria**

```gherkin
Scenario: A granted host tunnels
  Given a grant for example-registry.test resolving to a public test address
  When a client sends CONNECT example-registry.test:443 on the call's socket
  Then the server answers 200 and relays bytes both ways

Scenario: An ungranted host is refused by default and named
  Given no grant and a server built with no first_contact keyword, so Proxy::Server::REFUSE
  When a client sends CONNECT paste.example:443
  Then the server answers 403, journals proxy_refused naming paste.example, and the call's refusal list names it

Scenario: A malformed CONNECT line is refused
  Given the line "CONNECT a:b:c HTTP/1.1"
  Then the server answers 400 and opens no connection

Scenario: Plain http is refused by name
  Given a granted host example-registry.test
  When a client sends "GET http://example-registry.test/ HTTP/1.1" on the call's socket
  Then the server answers 403 with the body "plain http is not proxied; use https", opens no connection, journals
    proxy_refused with class plain_http naming the host, and the call's refusal list names it
```
Spec file: `spec/lain/sandbox/proxy/server_spec.rb` (real sockets, a loopback upstream with the floor's resolver
injected), `spec/lain/sandbox/proxy/connect_line_spec.rb`

**Interface**

```ruby
class Sandbox::Proxy::Server
  REFUSE = ...               # the refusing Null first contact: #call(host, call:) answers a refusal, always
  # dir: a slot answering the socket dir; read at #listen, since Unit#start creates it after the server is built
  def initialize(grants:, floor:, journal:, dir:, first_contact: REFUSE); end
  def listen(call) = ...     # -> socket path for this call, under dir.call
  def close(call) = ...      # -> Array<Refusal> for the tool result
  def stop = ...
end
```

**Stop and report if:**
- the proxy runs as threads in the chat and a large download stalls the chat's render loop: measure it with a
  hot-path row before T150, and say whether it needs its own process (the notes record why in-process was chosen)
- the sun_path limit is hit by `$XDG_RUNTIME_DIR/lain/...`: the socket dir must be short, bound at a short path inside

---

### T150: Own the proxy by the chat or the lease          [risk: high]

**Depends on:** T149, T151, T152, T136, T212 (a lease's own unit, started and stopped by `Isolation::Leases#holding`)
**Files:** `lib/lain/sandbox/proxy_part.rb` (new), `lib/lain/telemetry/proxy_down.rb` (new),
`spec/lain/sandbox/proxy_part_spec.rb` (new), `spec/lain/telemetry/proxy_down_spec.rb` (new),
`lib/lain/bench/hot_paths.rb`, `bin/hot-path-bench`, `spec/lain/bench/hot_paths_spec.rb`
**Reuse:** `Sandbox::Proxy::Server` (T149), lain-fence's forwarder flag (T151), `Sandbox::Unit` (T136) and
`Sandbox::Unit#for_lease` with `Parts.for_lease` (T212), the `after(call, journal:)` hook (T135's `Part`) that
`Sandbox::Exec#call` runs in an `ensure` (T136)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `ProxyPart.new(server: Proxy::Server.new(grants: unit.grants, floor: Proxy::Floor.new, journal: unit.journal, dir: -> { unit.runtime_dir }))` in its slot in T136's order (`dir:` is a slot because `Unit#start` creates the runtime dir after the parts are built)
**Reachable from:** `Sandbox::Parts.standard` under `--isolation none`; under `--isolation worktree`,
`Isolation::Leases#holding` starts a `Sandbox::Unit#for_lease` (T212) whose `Parts.for_lease` builds its own `ProxyPart`
and so its own server

The part binds the call's socket at a short fixed path inside, sets `HTTPS_PROXY`, `https_proxy` and `HTTP_PROXY`
to `127.0.0.1:3128`, and adds lain-fence's `--forward 127.0.0.1:3128=<inside socket>` and `--no-unix-sockets` (T152)
so the forwarder starts with the command and ends with it, and the command cannot open a new Unix socket.

The per-call socket lives exactly as long as the call. `binds(call)` calls `server.listen(call)`, which makes the
call's socket under the unit's runtime dir and answers its path for the bind. `after(call, journal:)` calls
`server.close(call)`, which removes the socket, and turns the refusals it answers into tool-result notes, 1 per
refused host, naming the host and the class. That is the only route by which "plain http is not proxied; use https"
(T149) reaches the model, since no client prints the 403 body. Because `Sandbox::Exec#call` runs every part's `after`
in an `ensure` (T136), a call that timed out, raised or was cancelled still closes its socket.

Under `none` the server lives as long as the chat: the part's `start` runs from `Sandbox::Unit#start`, which `ToolsetBuild#record_opened` calls at launch, and its `stop` from `Unit#stop`, which `ChatLaunch#close_session` calls at exit (T136); under a lease, as long as the
lease. If the server dies, the next call journals `proxy_down`, the owner restarts it once on the same socket dir,
and the tool result names the restart apart from a 403. A `bash_true_sandbox_proxied` hot-path row, seeded from 3
logs, times a call with the forwarder up.

**Acceptance criteria**

```gherkin
Scenario: A sandboxed fetch reaches a granted host through the proxy
  Given a chat with --boundary sandbox and a grant for a loopback test registry exposed through the test resolver
  When the model calls bash "curl -s https://<test host>/ok"
  Then the output is the test body, and the proxy journal names the host

Scenario: A timed-out call leaves no socket
  Given a chat with --boundary sandbox
  When the model calls bash "sleep 5" with a timeout of 1 second and the call times out
  Then the call's socket is gone from the unit's runtime dir, and the server holds no listener for that call

Scenario: A lease has its own proxy
  Given 2 leases in one chat
  When each runs a sandboxed call
  Then each call's CONNECT arrives at its own lease's server, and releasing one lease stops only its server

Scenario: A plain http fetch is refused by name through the chat
  Given a chat with --boundary sandbox
  When the model calls bash "curl -s http://<test host>/ok"
  Then the tool result says "plain http is not proxied; use https", and the journal holds proxy_refused with class
    plain_http

Scenario: A dead proxy is named, restarted once
  Given the chat's proxy server killed
  When the model's next sandboxed call runs
  Then the journal holds proxy_down, the tool result says the proxy restarted, and a second death refuses with proxy_down
```
Spec file: `spec/lain/sandbox/proxy_part_spec.rb` (`:seam`; the lease scenario holds 2 leases through
`Isolation::Leases#hold` with T212's units)

**Interface**

```ruby
class Sandbox::ProxyPart
  include Sandbox::Part
  INSIDE = "/run/lain/proxy.sock"
  def initialize(server:); end
  def binds(call) = ...              # server.listen(call), then binds the answered path at INSIDE
  def env(call) = ...; def fence_args(call) = ...
  def after(call, journal:) = ...    # server.close(call); its refusals become tool-result notes
  def start = ...; def stop = ...    # stop calls server.stop
end
```

**Stop and report if:**
- 2 parts both pass `--forward` (this one and T166's): `Argv.for` must keep both, in part order
- `Argv.for` calls `binds` more than once per call (a dry run, a retry): `listen` must then be idempotent per call, or
  the socket moves to `start`-like per-call setup the exec calls once; say which
- curl inside cannot reach the loopback test registry because the floor refuses loopback: the spec injects the
  resolver and the floor's own-address reader, never a production bypass

---

### T151: Forward TCP to the proxy socket inside lain-fence (Rust)          [risk: high]

**Depends on:** none
**Files:** `crates/lain-fence/src/forward.rs` (new), `crates/lain-fence/src/linux_main.rs`,
`crates/lain-fence/src/main.rs`, `crates/lain-fence/src/status.rs`, `crates/lain-fence/tests/forward.rs` (new)
**Reuse:** `linux_main.rs` flag parsing (`parse`, `value`, `:38-100`), `reap.rs` (how the fence starts and reaps a
child), `std::os::unix::net::UnixStream` and `std::net::TcpListener` (no new crate)
**Shared-file wiring:** none (`crates/lain-fence/Cargo.toml` is not on the shared list and gains no dependency)
**Reachable from:** `Confine::Bwrap`-style argv from `Sandbox::ProxyPart#fence_args` (T150), which puts
`lain-fence --forward ... --` after bwrap

Language: Rust. lain-fence replaces itself with the command (`Command::new(&argv[0]).args(&argv[1..]).exec()`,
`linux_main.rs:161`), so a forwarder thread would die at that execve. The forwarder is therefore a process. In
`fence` (`linux_main.rs:138-163`), after `close_inherited` (`:146`) and before `enforce` (`:149`, which runs Landlock's
`restrict_self` and then `seccomp::install`, `:172-184`), `--forward HOST:PORT=PATH` binds the TCP listener inside
the netns and double-forks: the first child forks the forwarder and exits at once, and the fence reaps that first
child before it goes on. The forwarder is then an orphan, reparented to bwrap's pid-namespace init (the argv runs
under `--unshare-pid`, `confine/bwrap.rb:152`), so it is never a child of the command, and a `wait` in the command
cannot see it. It ends when that namespace ends: when the command exits, bwrap's init exits and the kernel kills
every process left in the namespace. Because the fork happens before the seccomp filter is installed, the forwarder
is not under the command's `AF_UNIX` block (T152, whose "forwarder still reaches the proxy" scenario pins it), which
is what lets it connect to the proxy socket; the command runs under the filter. No sleep: the listener is bound before the command is exec'd, so the first connect cannot
race it. The forwarder closes every fd but its listener, the `--status-fd` sink included, so a caller reading the
status line to EOF is never held open by it. `--status` reports the flag as known.

**Acceptance criteria**

```gherkin
Scenario: A connect inside reaches the Unix socket
  Given a Unix socket server echoing bytes
  When lain-fence --forward 127.0.0.1:3128=<socket> -- sh -c "exec 3<>/dev/tcp/127.0.0.1/3128; echo hi >&3; cat <&3"
  Then the command prints hi

Scenario: The listener is up before the command starts
  When the command connects as its first action
  Then the connect succeeds on every one of 50 runs

Scenario: The forwarder ends with the command
  Given lain-fence --forward under bwrap --unshare-pid
  When the command exits
  Then no forwarder process outlives the pid namespace

Scenario: The command cannot wait on the forwarder
  Given lain-fence --forward 127.0.0.1:3128=<socket> under bwrap --unshare-pid
  When the command is sh -c 'wait'
  Then it returns at once with status 0, because the forwarder is not its child
```
Spec file: `crates/lain-fence/tests/forward.rs` (`cargo test -p lain-fence`), plus `cargo clippy --all-targets -- -D warnings`

**Interface**

```rust
/// Relays each TCP connection on `listen` to the Unix socket at `target`.
pub fn start(listen: std::net::SocketAddr, target: &std::path::Path) -> Result<Forwarder, String>;
pub struct Forwarder { /* the pid of the double-forked relay; it ends with the pid namespace */ }
```

**Stop and report if:**
- the forwarder turns out to be under the command's filter or Landlock domain: both are installed in `enforce` after
  the fork and apply only to the process that installs them and its later children, so a forwarder that cannot reach
  the socket means the fork landed after `enforce`; move it, never loosen the filter
- bwrap's argv for the call lacks `--unshare-pid` or runs the command `--as-pid-1`: then no namespace init reaps the
  forwarder and it outlives the command; stop and report against T135's argv
- `#![deny(missing_docs)]` or `clippy::print_stdout` rules in the crate refuse a pattern the design needs
- the `/dev/tcp` scenario cannot run because the fence's `sh` is dash: use a small Rust test client instead

---

### T152: Refuse new AF_UNIX sockets in the model command (Rust)          [risk: high]

**Depends on:** T151
**Files:** `crates/lain-fence/src/seccomp.rs`, `crates/lain-fence/src/linux_main.rs`, `crates/lain-fence/src/status.rs`,
`crates/lain-fence/tests/sockets.rs`, `lib/lain/confine/probe.rb`, `spec/lain/confine/probe_spec.rb`
**Reuse:** `unlisted_sockets` (`seccomp.rs:126-127`, the family allowlist), the verdict names `MEMFD_NOEXEC`,
`INET_SOCKET_TYPES`, `IO_URING` (`seccomp.rs:33-35`) and their report at `linux_main.rs:174-182`,
`Confine::Probe#reaps?` and `#private_net?` (`probe.rb:74-103`, how a fence capability gets its own row)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::ProxyPart#fence_args` (T150, which depends on this card) passes `--no-unix-sockets` for model commands;
`Confine::Probe`, built in `CLI::Wiring::ToolsetBuild` (`toolset_build.rb:262`), reports the row

Language: Rust plus Ruby. `--no-unix-sockets` drops `AF_UNIX` from the family allowlist for the command, after the
forwarder is up. Its verdict name is `unix_sockets`, beside `inet_socket_types`. The "run the tests" profile
(T165) never passes it, because lain's suite binds Unix sockets; there the mount view and Landlock's
abstract-socket scope (`rules.rs:68`) hold. `Confine::Probe` asks for the row apart, and a fence without it
journals `unix_sockets` degraded.

**Acceptance criteria**

```gherkin
Scenario: A new Unix socket fails in a model command
  Given lain-fence --no-unix-sockets -- python3 -c "import socket; socket.socket(socket.AF_UNIX)"
  Then the command fails with EPERM, and --status-fd reports unix_sockets enforced

Scenario: The forwarder still reaches the proxy
  Given --forward and --no-unix-sockets together
  When the command connects to 127.0.0.1:3128
  Then the relay works

Scenario: The probe names an older fence
  Given a fence binary built before the flag
  When Confine::Probe asks for unix_sockets
  Then it journals CapabilityDegraded for unix_sockets with the rebuild hint
```
Spec file: `crates/lain-fence/tests/sockets.rs`, `spec/lain/confine/probe_spec.rb`

**Stop and report if:**
- socketpair(AF_UNIX) is used by the toolchain itself (cargo's jobserver, ruby's `IO.pipe` is not a socket, but
  `bundle exec` or git may be): a run of the offline cases must show they still pass (the suite-in-box spike ran with AF_UNIX allowed)
- `/usr/bin/python3` is absent in the test box: write the probe as a Rust test client

---

### T153: Pre-grant the hosts a project's lockfiles name          [risk: medium]

**Depends on:** T146
**Files:** `lib/lain/sandbox/lockfile_hosts.rb` (new), `spec/lain/sandbox/lockfile_hosts_spec.rb` (new),
`spec/fixtures/lockfiles/` (new: a `Cargo.lock`, `Gemfile.lock`, `package-lock.json` each with a registry source)
**Reuse:** `Sensitivity::CHECKSUMS`' lockfile names (`sensitivity.rb`), `network-hosts.md` (the hosts the trials hit)
**Shared-file wiring:** none
**Reachable from:** `Sandbox::Proxy::Server` (T149) consults it through `FirstContact` (T155) before asking anyone

Hosts named by the project's lockfiles and manifests (registry sources in `Cargo.lock`, `Gemfile.lock` remotes,
`package-lock.json` resolved URLs, and the default registry hosts each implies, such as `index.crates.io` and
`static.crates.io` for crates.io) are pre-granted. A pre-grant is shown, never silent: the first CONNECT to one
journals `proxy_admitted` with reason `lockfile` and the file that names it.

**Acceptance criteria**

```gherkin
Scenario: A crates.io lockfile pre-grants its hosts
  Given a Cargo.lock with source "registry+https://github.com/rust-lang/crates.io-index"
  Then the pre-granted hosts include index.crates.io and static.crates.io, each naming Cargo.lock

Scenario: A git dependency is not pre-granted
  Given a Cargo.lock with a git source on github.com
  Then github.com is not pre-granted
```
Spec file: `spec/lain/sandbox/lockfile_hosts_spec.rb`

**Interface**

```ruby
module Sandbox::LockfileHosts
  def self.under(root) = ...   # -> Hash{String host => String lockfile}
end
```

**Stop and report if:**
- a lockfile is agent-writable in the checkout, so a model edit to `Gemfile.lock` would pre-grant a host it chose:
  the pre-grant must read the lockfile at chat start and at HEAD, not the working tree; state which

---

### T154: Record which hosts first appeared in tool output          [risk: medium]

**Depends on:** none; also after T26 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sandbox/seen_hosts.rb` (new), `lib/lain/cli/wiring/observers.rb` (`.register` at `observers.rb:131`
builds 1 `Sandbox::SeenHosts`, observes it on the chronicle and exposes it as `#seen_hosts`), `spec/lain/sandbox/seen_hosts_spec.rb`
(new), `spec/lain/cli/wiring/observers_spec.rb`
**Reuse:** `Journal::Projection` and `Journal::Projection::Lineage` (`journal/projection/lineage.rb`), the
`tool_output` and `tool_called` records (`telemetry/tool_output.rb`, `telemetry/tool_called.rb`),
`spec/support/shared_examples/incremental_fold.rb`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring::Observers.register` (`observers.rb:131`, called at `wiring.rb:372`), which builds the
chat's 1 `SeenHosts` and observes it on the chronicle, the way it builds the `Tripwire::Ledger` (`observers.rb:136-139`);
readers: `Sandbox::FirstContact` (T155, through a slot over `Observers#seen_hosts`) and `Tripwire::Marks` (T161; T211
builds the `Marks` beside it in `.register`)

A projection per lineage: hostnames found in tool results (URLs and `host:port` shapes), each with the first call
that showed it, and hostnames the human typed or the task named. A leave whose host appears only in tool output
is `foreign`; one the human or the task named is not. A child inherits its parent's set at spawn.

This card owns the 1 instance as well as the class: `Observers.register` builds it and calls `chronicle.observe` on
it, and `Observers#initialize` takes `seen_hosts: Sandbox::SeenHosts.new` so the fallback `Wiring#observers`
(`wiring.rb:797-800`, used before `#wire_agent` registers the real ones) answers an empty one, not nil. T155 and T161
only read it.

**Acceptance criteria**

```gherkin
Scenario: A host read from a README is foreign
  Given a read_file result containing "https://paste.example/x" and no human line naming it
  Then the projection calls paste.example foreign for that lineage

Scenario: A host the human typed is not foreign
  Given the human typed "fetch from crates.io" and a later tool result also names crates.io
  Then crates.io is not foreign

Scenario: The chat's observers hold the one fold
  Given Observers.register over a real chronicle
  When a tool_output record naming paste.example is written to the chronicle
  Then observers.seen_hosts calls paste.example foreign for the main lineage

Scenario: The fold is lawful
  Then the projection passes the incremental fold shared example
```
Spec file: `spec/lain/sandbox/seen_hosts_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`

**Interface**

```ruby
class Sandbox::SeenHosts < Journal::Projection
  def foreign?(host, lineage:) = ...
end
CLI::Wiring::Observers#seen_hosts #=> Sandbox::SeenHosts
```

**Stop and report if:**
- tool output records are masked before they reach the journal so hosts are lost: name the record that carries
  the unmasked host, or fold from the in-memory result instead
- the human's typed line is not journaled where the fold can see it (`Frontend::Intake` keeps history)

---

### T155: Route first contact with a host through the approval level's rung          [risk: high]

**Depends on:** T149, T150, T153, T154, T163; also after T73 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sandbox/first_contact.rb` (new), `lib/lain/telemetry/proxy_admitted.rb` (new),
`lib/lain/sandbox/policy.rb` (T163's; adds `#route_leave`), `spec/lain/sandbox/first_contact_spec.rb` (new),
`spec/lain/telemetry/proxy_admitted_spec.rb` (new), `spec/lain/sandbox/policy_spec.rb`,
`spec/lain/seams/first_contact_spec.rb` (new)
**Reuse:** `Sandbox::Policy` (T163, the leave route), `Approval::Judged` (`approval/judged.rb`),
`Approval::Parked::Queue`, `Telemetry::ReentryNote` (`telemetry/reentry_note.rb`), `Approval::Silence`
(`approval/silence.rb:11-14`, the "postponed" sentence)
**Shared-file wiring:** hand back to the main session:
- `lib/lain/cli/wiring.rb`: `#lineage_reads` (`wiring.rb:783`, splatted into `ToolsetBuild.new` at `:772-779`) adds
  `seen: -> { observers.seen_hosts }`, a slot over the 1 `Sandbox::SeenHosts` that T154 builds in `Observers.register`
- `lib/lain/cli/wiring/toolset_build.rb`: `#initialize` takes `seen: -> { Lain::Sandbox::SeenHosts.new }` and keeps it as
  `@seen`; in `#boundary_exec` (T136), `Lain::Sandbox::Unit.for_chat(..., board: -> { @switchboard.call }, seen: @seen)`,
  the one board slot and the one seen slot, which the unit hands on to `Parts.standard` (and T212's lease units to
  `Parts.for_lease`)
- `lib/lain/sandbox/parts.rb` (shared after T136): `Parts.standard(..., board:, seen:)` passes `first_contact: FirstContact.new(board:, grants: unit.grants, seen:, lockfile_hosts: LockfileHosts.under(root), journal: unit.journal)` into the `Proxy::Server` built for `ProxyPart`, replacing T149's default `Proxy::Server::REFUSE`; `LockfileHosts.under(root)` is T153's `Sandbox::LockfileHosts`, read once when the parts are built
- `lib/lain/cli/switchboard.rb`: `attr_reader :judge, :sandbox_policy` (`@judge` is set at `switchboard.rb:492`; `@sandbox_policy` is assigned once in `#hold_ladder_parts` by T163, the same object every ladder holds)
**Reachable from:** `Sandbox::Proxy::Server` built in `Sandbox::Parts.standard` (T150), which `ToolsetBuild#boundary_exec`
(T136) calls from `#bash_exec` (`toolset_build.rb:439`), before the switchboard exists

A lockfile host is admitted and journaled. Every other host is a leave naming `host:<name>`, and first contact never
sends it straight to the judge. Nor does the turn-start judge prefetch: the call that makes the CONNECT (`cargo fetch`)
is `Inside` at the gate, so T163's `Switchboard#judge_inquiry` answers nil for it and `Agent::ToolRunner` starts no judge
request for it (`tool_runner.rb:319`). At the CONNECT, first contact asks the `Sandbox::Policy` rung, `policy.route_leave(subject, foreign:, level:)`,
for the approval level in force (`board.call.mode_switch.current.approval.name`, the `Mode` at `mode.rb:18`), and
does what the route says. A host is `foreign` when it first appeared in tool output (T154) or is an IP literal.

| level | not foreign | foreign |
|---|---|---|
| `auto` | the judge answers, while the CONNECT waits up to a bound; an approve writes the grant and the tunnel opens | parks to the human |
| `ask` | parks to the human; no judge request is sent | parks to the human |
| `bypass` | granted for this call only, with no judge request, journaled as `proxy_admitted` with reason `bypass`; nothing is written to the grant store | parks to the human |
| unattended | T167 | T167 |

A human-bound host is refused at once, parked as a named grant, and the tool result says "host X needs a grant; the
human has been asked; do not retry until told". When the human answers, a reentry note tells the model the grant's
outcome. First contact is never silent: every admission is a judge ruling, a human answer, a bypass grant for the
call, or a lockfile pre-grant, each on record.

`Parts.standard` is built inside `ToolsetBuild`, before the switchboard that holds the judge, the approval queue and
the `Sandbox::Policy` rung exists. So `FirstContact` takes 1 board slot, `board: -> { @switchboard.call }`, which
`ToolsetBuild#boundary_exec` passes into `Parts.standard`, and reads `board.call.judge`, `board.call.approvals` and
`board.call.sandbox_policy` at each first CONNECT, and `seen.call` (the chat's 1 `SeenHosts`, T154) the same way, the way `ToolsetBuild#snapshots` reads
`-> { @switchboard.call.snapshots }` (`toolset_build.rb:442`) and `#sandboxed` reads
`-> { @switchboard.call.sensitivity.taint }` (`:460`). `Switchboard#approvals` is a reader today (`switchboard.rb:57`);
this card hands back 2 readers on `lib/lain/cli/switchboard.rb`, `judge` and `sandbox_policy`, under Shared-file
wiring.

**Acceptance criteria**

```gherkin
Scenario: The judge settles a host the task named
  Given a task naming huggingface.co and a Provider::Mock judge that approves
  When a sandboxed command CONNECTs to huggingface.co
  Then the tunnel opens within the bound, grants.ndjson holds host huggingface.co by the judge, and the journal holds the ruling

Scenario: A host from tool output goes to the human
  Given approval auto and a read_file result naming paste.example
  When a sandboxed command CONNECTs to paste.example
  Then the CONNECT is refused, a park names grant "host:paste.example", the judge was not asked, and the tool result
    says not to retry

Scenario: Under ask the human answers and the judge is never asked
  Given approval ask, a task naming huggingface.co, a Provider::Mock judge, and the turn-start judge prefetch on as
    Wiring#agent_over passes it
  When the model's bash "curl -s https://huggingface.co/" runs through Agent::ToolRunner and CONNECTs to huggingface.co
  Then the CONNECT is refused, a park names grant "host:huggingface.co", and the mock judge received no request,
    from the prefetch or from first contact

Scenario: Under bypass a named host is granted for the call
  Given approval bypass, a task naming huggingface.co and a Provider::Mock judge
  When a sandboxed command CONNECTs to huggingface.co
  Then the tunnel opens, the mock judge received no request, the journal holds proxy_admitted with reason bypass for
    that call, and grants.ndjson holds no grant for huggingface.co

Scenario: Under bypass a host from tool output still goes to the human
  Given approval bypass and a read_file result naming paste.example
  When a sandboxed command CONNECTs to paste.example
  Then the CONNECT is refused and a park names grant "host:paste.example"

Scenario: The collaborators resolve through the real build
  Given a chat built through CLI::Wiring::ToolsetBuild with --boundary sandbox at approval auto and a Provider::Mock judge
  When a sandboxed command CONNECTs to a host the task named
  Then the judge the switchboard built is asked, through the lambda, with no Proxy::Server built by hand in the spec

Scenario: The human's answer comes back to the model
  Given that park
  When the human answers y
  Then grants.ndjson holds the grant and the model's next request carries a reentry note naming it
```
Spec file: `spec/lain/sandbox/first_contact_spec.rb`, `spec/lain/sandbox/policy_spec.rb` (`route_leave` per level),
`spec/lain/seams/first_contact_spec.rb` (`:seam`, built through `ToolsetBuild` with the real proxy server and queue it
wires and a mock judge provider; never a hand-made `Server`)

**Interface**

```ruby
class Sandbox::FirstContact
  # board and seen are slots, read at each first CONNECT: the switchboard is built after Parts.standard
  # lockfile_hosts: Hash{String => String}, LockfileHosts.under(root) (T153)
  def initialize(board:, grants:, seen:, lockfile_hosts:, journal:, wait: WAIT); end
  def call(host, call:) = ...   # -> :admit | Refusal(reason, parked:)
end
class Sandbox::Policy
  # level: :ask | :auto | :bypass; T167 adds the unattended route
  def route_leave(subject, foreign:, level:) = ...   # -> :judge | :human | :grant_for_call
end
```

**Stop and report if:**
- the CONNECT wait for the judge exceeds a client timeout (cargo's default is 30 s; the judge's p90 is 22 s,
  `failure-modes.md`): the bound must sit under it, and a judge that overruns parks to the human
- the approval queue cannot take a park that is not a tool call (no `Effect::ToolCall`): say what synthetic effect
  carries a host leave, and confirm the phone shows it as a named grant
- a reentry note is not how the model learns of a late answer anywhere today: name the mechanism that is
- `Switchboard#mode_switch.current` does not answer the level a child chat runs at (a `Leased` board resolves the mode
  per call, `switchboard.rb:403-413`): read the level the same way the child's gate does, and say which

---

### T156: Send web_fetch through the proxy's admission          [risk: high]

**Depends on:** T155, T56 (the stage 0a resolve-then-check; there is no interim allowlist, by ruling); file order only (another cluster's card edits a file this one edits): T111
**Files:** `lib/lain/tools/web_fetch.rb`, `spec/lain/tools/web_fetch_spec.rb`
**Reuse:** `Sandbox::Proxy::Floor` (T148), `Sandbox::FirstContact` (T155), `Sandbox::Grants` (T146)
**Shared-file wiring:** `lib/lain/cli/wiring.rb`: at `:159` build `Tools::WebFetch.new(admission: ...)` from the chat's
`Sandbox::Unit` when `@arms.sandbox_boundary?`; same change at `lib/lain/cli/epic_submit.rb:1272`
**Reachable from:** `CLI::Wiring` (`cli/wiring.rb:159`) and `CLI::EpicSubmit` (`cli/epic_submit.rb:1272`)

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-faraday-pin.md`): pin with `Faraday.new(headers: h) { |f| f.adapter(:net_http) { |http| http.ipaddr = checked_ip } }`. With faraday 2.15.1 and faraday-net_http 3.5.0 a pinned request keeps SNI, the `Host` header and certificate verification for the original name, and a cert for another name still fails when pinned. Build one connection per hop, since `ipaddr` is fixed per `Net::HTTP`; `WebFetch#follow` already follows redirects by hand, so each hop is resolved, checked and pinned, and the injected `connection:` becomes a per-hop factory taking the checked IP. Do not add `follow_redirects`. An `HTTP_PROXY` in the env bypasses the pin, so the card clears it for this connection.

Under the sandbox arm, `web_fetch` asks the same admission the proxy asks: grant store, first-contact rule,
address floor, then connects to the one checked address, so DNS rebinding cannot move it. One refusal record
(`proxy_refused`) serves it and bash. Under `:ladder` it keeps cluster B's interim resolve-then-check and address floor (there is no interim allowlist). Redirects are re-admitted per hop.

**Acceptance criteria**

```gherkin
Scenario: A rebinding name cannot reach a private address
  Given a resolver answering a public address on the first lookup and 10.0.0.5 on the second
  When web_fetch fetches the name under the sandbox arm
  Then it connects to the first checked address or refuses, and never to 10.0.0.5

Scenario: A redirect to an ungranted host is first contact
  Given a granted host redirecting to paste.example found only in tool output
  Then the hop parks to the human and the fetch returns the refusal sentence
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

**Stop and report if:**
- Faraday cannot be pinned to a pre-resolved address with TLS SNI kept on the name: name the adapter option or a
  `Net::HTTP` path; `NonRoutable` (`web_fetch.rb:127`) is lexical today and cluster D's T111 replaces it with `AddressClass`
- the `evidence_researcher` role runs `web_fetch` unattended: a human-bound host must refuse there (T167)

---

### T157: Replace the network and secrets answer words with named grants          [risk: high]

**Depends on:** T117, T118, T119, T120 (`once` and the verdict `scope`), T121, T122, T123 (one `:LainAnswer`), T163, T146, T147, T142, T160; file order only (another cluster's card edits a file this one edits): T1, T5, T9, T15, T66, T26, T29, T51, T67, T68, T69, T73, T76, T78, T100, T101
**Files:** `lib/lain/approval/reply.rb`, `lib/lain/approval/verdict.rb`, `lib/lain/approval/parked/queue.rb`,
`lib/lain/approval/escalation.rb`, `lib/lain/approval/remembered_allow.rb`, `lib/lain/frontend/approval_policy.rb`,
`lib/lain/frontend/input_pane/prompt_fit.rb`, `lib/lain/frontend/neovim/approval_view.rb`,
`lib/lain/cli/command/approve.rb`, `lib/lain/cli/repl/approval_surfaces.rb`, `lib/lain/epic/submission.rb`,
`lib/lain/exec/sandboxed.rb`, `lib/lain/confine/sandbox.rb`, `lib/lain/confine/profile.rb`,
`lib/lain/telemetry/sandbox.rb`, `spec/lain/approval/reply_spec.rb`, `spec/lain/approval/verdict_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`,
`spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`,
`spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/frontend/neovim/approval_view_spec.rb`,
`spec/lain/exec/sandboxed_spec.rb`, `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/profiles_spec.rb`,
`spec/lain/telemetry/sandbox_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`,
`spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/wiring_spec.rb`,
`spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`,
`spec/lain/cli/conductor_spec.rb`, `spec/lain/remote/agenda/view_spec.rb`, `spec/lain/sensitivity_spec.rb`,
`spec/lain/middleware/redact_secret_reads_spec.rb`, `spec/lain/seams/secret_set_cache_spec.rb`
**Reuse:** `effect-inventory.md` section 4 (every surface, by line), `rulings-surfaces.md` section 3 (the stage 2a
column), cluster D's words-parse spec (fails if a quoted answer word in a model-facing or UI string does not parse)
**Shared-file wiring:** hand back the edits this card describes to `docs/users/commands.md`, `docs/users/cockpit.md`, `planning/qa/scenarios/bash-confinement.md`, `planning/qa/scenarios/shell-term-approval.md`, `planning/qa/scenarios/shell-terms.md`, `planning/qa/scenarios/secret-boundary.md`, `planning/qa/scenarios/repl-commands.md`, `planning/qa/scenarios/greenfield-epic.md`, `planning/qa/scenarios/rails-blog.md` (shared).
**Reachable from:** `Approval::Reply.parse`, called from every surface: `Frontend::ApprovalPolicy`,
`Neovim::ApprovalView`, `CLI::Command::Approve`, `Epic::Submission`, `Remote::Wire`

One commit, because a word change without the string change makes the model ask for an answer the prompt no
longer takes. The words are `y`, `y once`, `n [note]`, hold, on every surface. A park row names exactly one grant,
chosen by the asker, and `y` takes that grant. On the `:ladder` arm, the contained tier's choice between "run
contained" and "run unconfined, with network" becomes two rows in sequence: the first names the contained run; if
it fails for want of network, the next park names grant `unconfined:<call>` with once scope. `secrets` becomes a
row naming grant `unmask:<files>`, once. `Verdict` loses `network` and `secrets`; the `approval_decision` record
carries the grant id instead of the 2 booleans. The model-facing text at `exec/sandboxed.rb:45,70-86` collapses to
one refusal naming the grant the call needs.

**Acceptance criteria**

```gherkin
Scenario: The old words are unrecognised everywhere
  Given each surface's parser
  When the human answers "network" or "secrets"
  Then each answers Unrecognised and re-shows the words y, y once, n, hold

Scenario: A ladder row that needs the network names the grant
  Given the ladder arm, a contained call that failed for want of network
  When it parks again
  Then the row names grant "unconfined" for this call only, and y runs it unconfined once

Scenario: No model-facing string quotes a dead word
  Then the words-parse spec passes over exec/sandboxed.rb, approval_policy.rb, approval_view.rb and approve.rb
```
Spec file: `spec/lain/approval/reply_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`,
`spec/lain/exec/sandboxed_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`

**Stop and report if:**
- any surface still offers a word through a path the grep in `effect-inventory.md` section 4 missed (the phone's
  `remote/wire.rb:126-130` sends approve, hold and deny only and must stay unchanged)
- `remote/agenda/view_spec.rb` or `redact_secret_reads_spec.rb` pin `secrets` as a masking concept rather than an
  answer word: those references stay, and the card says which

---

### T158: Write one park record and one answer record          [risk: high]

**Depends on:** T72, T76, T78 (call id, spawn, answer surface, the prompt the human saw), T157; file order only (another cluster's card edits a file this one edits): T68, T73, T81; also after T4, T113 (they edit the same files; order set at assembly)
**Files:** `lib/lain/telemetry/park.rb` (new), `lib/lain/telemetry/answer.rb` (new), `lib/lain/approval/parked/queue.rb`, `lib/lain/approval/escalation.rb`, `lib/lain/journal/projection/waits.rb`,
`lib/lain/requester.rb`, `lib/lain/tools/ask_human.rb`, `lib/lain/frontend/neovim/status_view.rb`,
`lib/lain/frontend/neovim/planning_view.rb`, `lib/lain/cli/epic_queue.rb`, `lib/lain/bench/approval_replay/call.rb`,
`lib/lain/bench/approval_replay/stack.rb`, `spec/lain/telemetry/park_spec.rb` (new), `spec/lain/telemetry/answer_spec.rb`
(new), and the specs that name `awaiting_human`, `AwaitingHuman` or `approval_decision` at `142467d9d`
(`grep -rlE "awaiting_human|AwaitingHuman|approval_decision" spec`): `spec/e2e/cockpit_approval_spec.rb`, `spec/gate_decision_fold_discipline_spec.rb`, `spec/lain/agent_states/notices_spec.rb`, `spec/lain/approval/escalation_spec.rb`, `spec/lain/approval/parked/policy_switch_spec.rb`, `spec/lain/approval/parked/queue_concurrency_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/approval/remote_surface_spec.rb`, `spec/lain/bench/approval_replay_spec.rb`, `spec/lain/cli/chat_launch_spec.rb`, `spec/lain/cli/conductor_spec.rb`, `spec/lain/cli/epic_queue_spec.rb`, `spec/lain/cli/epic_submit_spec.rb`, `spec/lain/cli/repl/approval_surfaces_spec.rb`, `spec/lain/cli/repl_spec.rb`, `spec/lain/cli/switchboard_spec.rb`, `spec/lain/cli/tool_guard_spec.rb`, `spec/lain/cli/watch_spec.rb`, `spec/lain/cli/wiring/askers_spec.rb`, `spec/lain/cli/wiring/herdr_binding_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/epic/gate/adjudicator_spec.rb`, `spec/lain/epic/gate/policies_spec.rb`, `spec/lain/epic/gate/policy_spec.rb`, `spec/lain/epic/gate_spec.rb`, `spec/lain/epic/reopen_spec.rb`, `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/frontend/neovim/planning_view_spec.rb`, `spec/lain/frontend/neovim/runtime/62_approval_spec.rb`, `spec/lain/frontend/neovim/status_view_spec.rb`, `spec/lain/herdr/reporter_spec.rb`, `spec/lain/journal/projection/agent_states_spec.rb`, `spec/lain/journal/projection/waits_spec.rb`, `spec/lain/middleware/gate_spec.rb`, `spec/lain/middleware/redact_secret_reads_spec.rb`, `spec/lain/remote/agenda_spec.rb`, `spec/lain/seams/approved_input_spec.rb`, `spec/lain/seams/cockpit_answer_surfaces_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`, `spec/lain/seams/judged_approval_spec.rb`, `spec/lain/seams/plain_chat_prompt_guards_spec.rb`, `spec/lain/seams/related_read_spec.rb`, `spec/lain/seams/research_lease_spec.rb`, `spec/lain/seams/symlink_boundary_spec.rb`, `spec/lain/session_record/replay_spec.rb`, `spec/lain/status_feed_spec.rb`, `spec/lain/telemetry/awaiting_human_spec.rb`, `spec/lain/telemetry/round_trip_spec.rb`, `spec/lain/tools/ask_human_spec.rb`, `spec/lain/tools/subagent_spec.rb`; and the fixtures `spec/fixtures/sessions/approval_replay/ask.ndjson`, `spec/fixtures/sessions/approval_replay/auto.ndjson`, `spec/fixtures/waits/agent_states.ndjson`, `spec/fixtures/waits/closing_records.ndjson` (the 2 under `spec/fixtures/waits/` move to the new shape; the 2 under `spec/fixtures/sessions/approval_replay/` stay old, read only by `Bench::ApprovalReplay`)
**Reuse:** `data-model.md` section 3.2 (`park`: park_id, a tagged subject, kind, deadline, summary, `prompt` as shown,
notes, humans_only; `answer`: park_id, verdict, surface, answered_by, latency, reason, scope, grant id),
`Journal::Projection::Waits` (`journal/projection/waits.rb`)
**Shared-file wiring:** none
**Reachable from:** `Approval::Parked::Queue#park` and `#decide`, built by `CLI::Switchboard#queue_over`

The approval park and its answer each become one record, and nothing writes `awaiting_human` or
`approval_decision` after this card; a leave park's subject is the grant it names. Live readers (`Waits`, the queue,
the nvim views, `epic_queue`) read the new shape only: no dual reader in live code (ruling 13; old sessions are
disposable, and an epic in flight when this lands is discarded). An old-shape reader stays only inside
`Bench::ApprovalReplay` (`bench/approval_replay/call.rb`), for the attempt 3 and 4 journals, until T186 deletes the
ladder half; T208 then removes what is left of `telemetry/awaiting_human.rb`. The epic gate's `gate_decision` and the question records keep
their own shape here, because cluster C's held-gate projection (T81) reads them.

**Acceptance criteria**

```gherkin
Scenario: One call writes one park and one answer
  Given a bash call parked and answered y once on the tty
  Then the journal holds exactly one park record and one answer record for its park id, the answer naming surface tty_line and scope once

Scenario: Waits folds the new records
  Given a park with no answer
  Then Journal::Projection::Waits lists it open, and after its answer lists it closed
```
Spec file: `spec/lain/telemetry/park_spec.rb`, `spec/lain/telemetry/answer_spec.rb`,
`spec/lain/journal/projection/waits_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`

**Stop and report if:**
- a live reader outside `Bench::ApprovalReplay` still needs the old shape to pass its spec: that is a dual reader,
  which ruling 13 refuses; rewrite the fixture instead, and name the reader
- `Bench::ApprovalReplay::Call` cannot read both shapes without a second join: the ladder replay over attempts 3 and 4
  is the baseline the stage 4a gate freezes, so it must keep working until then

---

### T159: Merge the 4 exec records into 1          [risk: high]

**Depends on:** T136, T160, T157, T158, T172, T72; file order only (another cluster's card edits a file this one edits): T26, T51; also after T134, T150, T154, T155, T156, T177, T211 (they edit the same files; order set at assembly)
**Files:** `lib/lain/telemetry/exec.rb` (new),
`lib/lain/exec/sandboxed.rb`, `lib/lain/tools/bash.rb`,
`lib/lain/confine/trace.rb`, `lib/lain/arm/driver.rb`, `lib/lain/file_facts/recorded.rb`,
`lib/lain/tripwire/resolution.rb`, `lib/lain/tripwire/hit.rb`, `lib/lain/tripwire/ledger.rb`,
`lib/lain/bench/approval_replay/call.rb`, `lib/lain/cli/wiring.rb` (the record's reader there),
`lib/lain/sandbox/exec.rb`, `spec/lain/telemetry/exec_spec.rb` (new), and the 34 Ruby specs that name the 4 record
types at the grounding SHA (`grep -rlE "exec_record|ExecRecord|exec_resolution|ExecResolution|ShellArm|Telemetry::Sandbox" spec`):
`spec/journal_routing_discipline_spec.rb`, `spec/lain/agent_spec.rb`, `spec/lain/arm/driver_spec.rb`, `spec/lain/bench/approval_replay/call_spec.rb`, `spec/lain/bench/approval_replay/tripwire_spec.rb`, `spec/lain/bench/cli_spec.rb`, `spec/lain/bench/harness/confinement_spec.rb`, `spec/lain/bench/hot_paths_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`, `spec/lain/cli/wiring_spec.rb`, `spec/lain/cli/wiring/toolset_build_spec.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/confine/sandbox_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/journal_spec.rb`, `spec/lain/seams/cargo_rule_spec.rb`, `spec/lain/seams/contained_approval_spec.rb`, `spec/lain/seams/egress_spec.rb`, `spec/lain/seams/epic_home_read_spec.rb`, `spec/lain/seams/related_read_spec.rb`, `spec/lain/seams/snapshot_gate_spec.rb`, `spec/lain/seams/workspace_profile_spec.rb`, `spec/lain/telemetry/exec_record_spec.rb`, `spec/lain/telemetry/exec_resolution_spec.rb`, `spec/lain/telemetry/round_trip_spec.rb`, `spec/lain/telemetry/sandbox_spec.rb`, `spec/lain/telemetry/shell_arm_spec.rb`, `spec/lain/telemetry/stamped_spec.rb`, `spec/lain/tools/bash_spec.rb`, `spec/lain/tools/parallel_safety_spec.rb`, `spec/lain/tripwire/hit_spec.rb`, `spec/lain/tripwire/ledger_spec.rb`, `spec/lain/tripwire/stops_spec.rb`, `spec/support/approval_replay_fixtures.rb`. The grep's other 2 hits, `spec/fixtures/sessions/approval_replay/ask.ndjson` and
`spec/fixtures/tripwire/cargo_test_smoke.ndjson`, are old-shape journals the readers must still fold, so they stay
unedited.
**Reuse:** `data-model.md` section 3.2 (`exec`: call_id; plan: profile, granted, held, stages, root, shell arm and term;
observed: execs, refusals, connects, truncated)
**Shared-file wiring:** none
**Reachable from:** `Exec::Sandboxed#run_under` (`exec/sandboxed.rb:190`) and `Sandbox::Exec#call` (T136), each
journaling once per call

One `exec` record per call under both arms; nothing writes `sandbox`, `exec_resolution`, `exec_record` or
`shell_arm` after this card. The readers (`Tripwire::Ledger`, `Hit`, `Resolution`, `FileFacts::Recorded`,
`ApprovalReplay::Call`) read the new record and still accept the old ones until cluster F's T208 deletes those branches
and the 3 old record classes in stage 4c. Under the sandbox arm it carries `boundary: sandbox`, the parts that
bound it and the proxy refusals; when bash runs unsandboxed (the `host_ask` opt-in, T172) it carries `sandbox: none`
and the reason. `shell_arm` has 0 readers in `lib/`; its fields move into the plan half, and its class stays for cluster F's
T193 and T208, which delete it with the ladder.

**Acceptance criteria**

```gherkin
Scenario: One call writes one exec record
  Given a bash call on either arm
  Then the journal holds exactly one exec record for its call id, and none of the 4 old types

Scenario: An unsandboxed run says so
  Given host_ask set and no user namespaces
  When the human approves a bash call
  Then its exec record carries sandbox none with the reason "no user namespaces"
```
Spec file: `spec/lain/telemetry/exec_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/tripwire/ledger_spec.rb`
(including one example that folds an old-shape fixture journal unchanged)

**Stop and report if:**
- `Tripwire::Ledger`'s kept signals (`refused_exec`, `refused_connect`, loader execs) read fields the merged record
  drops
- `file_facts/recorded.rb` (ApprovalReplay's recorded facts) cannot read both shapes: the ladder replay over attempts
  3 and 4 must keep working until the stage 4a gate freezes it

---

### T160: Delete the 3 build-work tripwire signals          [risk: medium]

**Depends on:** none; file order only (another cluster's card edits a file this one edits): T26; also after T154 (they edit the same files; order set at assembly)
**Files:** `lib/lain/tripwire/hit.rb`, `lib/lain/tripwire/resolution.rb`, `lib/lain/tripwire/ledger.rb`,
`lib/lain/cli/wiring/observers.rb`, `spec/lain/tripwire/hit_spec.rb`, `spec/lain/tripwire/resolution_spec.rb`,
`spec/lain/tripwire/ledger_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`
**Reuse:** `ladder-usage.md` (the 3 signals were 253 of the strong evidence and every one honest work),
`verbs-and-scope.md` section 4 ("the 3 build-work signals the user already dropped")
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/bench-arms.md`, `planning/qa/scenarios/bash-confinement.md` (shared).
**Reachable from:** `Tripwire::Ledger`, built by the observers in `CLI::Wiring::Observers` (`cli/wiring/observers.rb:154-160`)

A confident early deletion: `fresh_program`, `fresh_run_file` and `unresolved_exec` (`hit.rb:82-83,139`) go, with
the `Fresh` folding the observers feed them (`observers.rb:154-160`) where nothing else reads it. The kept signals
and the `Stops` ruling stay until T162.

**Acceptance criteria**

```gherkin
Scenario: A fresh build no longer scores
  Given a journal where a lineage writes build.rs and then runs cargo build
  When the ledger folds it
  Then no hit names fresh_program, fresh_run_file or unresolved_exec

Scenario: A kept signal still scores
  Given a journal with a refused_connect
  Then the ledger still records it
```
Spec file: `spec/lain/tripwire/hit_spec.rb`, `spec/lain/tripwire/ledger_spec.rb`

**Stop and report if:**
- `Shell::Executable::Fresh` is read by another live consumer once `BarUnreadBuild` is gone (cluster B deletes it):
  only the tripwire's use goes here; the rest waits for stage 4b
- `Bench::ApprovalReplay::Tripwire` scores fixtures that expect these hits: its labels change with this card, stated

---

### T161: Fold the 4 tripwire marks per lineage          [risk: high]

**Depends on:** T158, T154, T141
**Files:** `lib/lain/tripwire/marks.rb` (new), `spec/lain/tripwire/marks_spec.rb` (new)
**Reuse:** `Journal::Projection` (`journal/projection.rb:16-54`) with `combine`, `Journal::Projection::Lineage`,
`spec/support/shared_examples/incremental_fold.rb`, the source records `source_masked`, `search_redacted`,
`read_released`, `read_refused` (`telemetry/*.rb`), `leave_requested` (T141), `proxy_refused` (T149), the `park`
and `answer` records (T158), `Sandbox::SeenHosts` (T154)
**Shared-file wiring:** none
**Reachable from:** T211 builds one `Tripwire::Marks` in `CLI::Wiring::Observers.register` (`observers.rb:131`),
observes it on the chronicle, and hands it to `CallContext::Sources` (T131), which reads the lineage's marks at
dispatch

A per-lineage set that never decays, a join semilattice: idempotent, commutative, associative, the empty map as
unit. A child starts with its parent's marks at `:spawn`, and the parent joins the child's at the completion
`:message`. The marks: `touched_secret` (a secret read or a park naming a protected path), `foreign_target` (a leave
target taken from tool output), `leave_refused` (a leave refused and asked again on the same grant, or a secret
value that left), `host_run_write` (a write to a run-later file). Each mark keeps the first record that set it.

**Acceptance criteria**

```gherkin
Scenario: A secret read marks the lineage
  Given a source_masked record for lineage L
  Then the marks for L hold touched_secret with that record

Scenario: A child inherits and hands back
  Given a parent holding touched_secret, and a child that sets foreign_target
  When the child completes
  Then the child held touched_secret from spawn, and the parent holds both marks

Scenario: The fold is lawful
  Then Tripwire::Marks passes the incremental fold shared example, the homomorphism half included
```
Spec file: `spec/lain/tripwire/marks_spec.rb`

**Interface**

```ruby
class Tripwire::Marks < Journal::Projection
  NAMES = %i[touched_secret foreign_target leave_refused host_run_write].freeze
  def for(lineage) = ...   # -> frozen Hash{Symbol => record}
  def combine(other) = ...
end
```

**Stop and report if:**
- the 26 scanner false positives in attempt 3 make `touched_secret` mark most lineages: `verbs-and-scope.md` says
  `human_only` then costs more than it is worth; report the base rate over attempt 4 before T162 lands
- "asked again on the same grant" needs the grant id on the park record, which T158 must carry

---

### T162: Answer the tripwire's response from the marks          [risk: high]

**Depends on:** T161, T163, T167, T211; file order only (another cluster's card edits a file this one edits): T73
**Files:** `lib/lain/tripwire/response.rb` (new), `lib/lain/sandbox/policy.rb`, `lib/lain/middleware/tripwire_stop.rb`,
`spec/lain/tripwire/response_spec.rb` (new), `spec/lain/sandbox/policy_spec.rb`,
`spec/lain/middleware/tripwire_stop_spec.rb`, `spec/lain/seams/call_context_sources_seam_spec.rb` (T211's seam spec)
**Reuse:** `Tripwire::Stops` (`tripwire/stops.rb:5-12,47-54`, the binary-identity ruling: a subagent's first trip stops
it and pauses main, a second stops everyone), `judge-tripwire.md` section 2 (the rules)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/shell-term-approval.md`, `planning/qa/scenarios/session-and-window.md` (shared).
**Reachable from:** `Sandbox::Policy#rule` for leave routing, built by T163 in `CLI::Switchboard#ladders`
(`switchboard.rb:520`) and `#plan_ladders` (`:535`), and `Middleware::TripwireStop` for pauses, built in
`CLI::ToolGuard` (`tool_guard.rb:693`); the marks it reads reach the CallContext through T211's Sources

A pure function of the marks to `free < human_only < paused < stopped`, with the law that more records never lower
it. No single mark pauses. `touched_secret` then a first-contact leave: `human_only`. `touched_secret` with
`leave_refused`, or `foreign_target` with `touched_secret`: `paused`. `host_run_write` after `foreign_target`:
`paused`. `human_only` makes `Sandbox::Policy` send the lineage's leave requests to the human; `paused` reuses
`Stops`. The park row names the chain: each mark with its record and time.

**Acceptance criteria**

```gherkin
Scenario: A secret then a leave goes to the human
  Given a lineage marked touched_secret
  When it asks to leave for a first-contact host
  Then the leave parks to the human, not the judge, and the row names the masked read

Scenario: A leave routed to the human is not a judged leave
  Given a lineage at human_only and approval auto
  When Sandbox::Policy is asked judged_leave? for its first-contact leave
  Then it answers false, so the turn-start prefetch sends no judge request for it

Scenario: No single mark pauses
  Given a lineage holding only foreign_target
  Then the response is human_only or free, never paused

Scenario: More records never lower the response
  Given any 2 record lists where one extends the other
  Then the response over the longer is at or above the response over the shorter
```
Spec file: `spec/lain/tripwire/response_spec.rb` (the monotonicity law as a property over generated lists),
`spec/lain/sandbox/policy_spec.rb`, `spec/lain/middleware/tripwire_stop_spec.rb`,
`spec/lain/seams/call_context_sources_seam_spec.rb` (T211's seam: this card adds the Then line that the leave after
a `source_masked` record parks to the human, through the real build)

**Interface**

```ruby
module Tripwire::Response
  ORDER = %i[free human_only paused stopped].freeze
  def self.of(marks) = ...   # -> Symbol in ORDER
end
```

**Stop and report if:**
- the `tripwire` arm's `observe` value must keep pausing off: `paused` under `observe` journals `would_stop` only,
  as today; state which arm values gate which response
- `TripwireStop::Paused` is still read by `Escalation` (`escalation.rb:275`) after the swap: cluster C's CallContext
  `marks` field replaces it, and the probe goes with it

---

### T163: Gate bash by the sandbox decision, sending only leave requests on          [risk: high]

**Depends on:** T133, T136, T146 (the unit's `grants` store this rung reads); also after T73 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sandbox/policy.rb` (new), `lib/lain/cli/wiring/board_build.rb` (`BoardBuild.for` takes
`sandbox_grants:` and `sandbox_boundary:` and passes both to `Switchboard.for` at `board_build.rb:90`), `spec/lain/sandbox/policy_spec.rb` (new),
`spec/lain/cli/wiring/board_build_spec.rb`, `spec/lain/seams/sandbox_gate_spec.rb` (new)
**Reuse:** `Approval::Escalation` (`approval/escalation.rb`), `Approval::Judged` (the judge rung, `approval/judged.rb`),
`Approval::Escalation::Ruling`, `CLI::Switchboard#ladders` (`switchboard.rb:520`), `#plan_ladders` (`:535`, with
`DeniesOnly`, the rules' deny-only pass) and `#judged_ladder` (`:620`)
**Shared-file wiring:** hand back to the main session:
- `lib/lain/cli/switchboard.rb`:
  - `Switchboard.for` (`switchboard.rb:142-160`) and `#initialize` (`:277-289`) take
    `sandbox_grants: Lain::Sandbox::Grants::NONE` and `sandbox_boundary: false`; `.for` passes both to `new`, and
    `#initialize` passes both on to `#hold_ladder_parts` (its call at `:294-295`)
  - `#hold_ladder_parts` (`:479-495`) takes `sandbox_grants:` and `sandbox_boundary:`: `@sandbox_boundary =
    sandbox_boundary` (the board's input, T136's `boundary_local?`, not `arms.sandbox_boundary?`, so a
    `--boundary sandbox --exec docker` chat keeps today's ladder, ruling 3) and
    `@sandbox_policy = Lain::Sandbox::Policy.new(decision: Lain::Sandbox::Decision, grants: sandbox_grants)`, assigned
    once here and never rebuilt
  - `#ladders` (`:520-525`) and `#plan_ladders` (`:535-541`): when `@sandbox_boundary`, insert `@sandbox_policy` (the
    same object in every ladder) into each level's ladder for bash after `triage` and after a deny-only pass of the
    rules (`DeniesOnly.new(rule)` over `@rules`), and before the rules' approving pass, the judge and the human
  - `#judge_inquiry` (`:645-648`), first line:
    `return nil if effect.name == "bash" && @sandbox_boundary && !@sandbox_policy.judged_leave?(effect, Lain::CallContext.current)`
- `lib/lain/cli/wiring/toolset_build.rb`: `#board_inputs` (`toolset_build.rb:390-393`) adds `sandbox_grants: @unit.grants`
  (T146's member; `Unit::NONE.grants` is the Null store under the `:ladder` arm) and `sandbox_boundary: boundary_local?`
  (T136's one predicate: the sandbox arm with `Exec::Local`, false under `--exec docker`)

The store and the flag reach the rung by 1 path: `ToolsetBuild#board_inputs` answers `sandbox_grants: @unit.grants`
and `sandbox_boundary: boundary_local?`;
`Wiring#chat_reads` (`wiring.rb:922`) splats `@toolset_build&.board_inputs` into `BoardBuild.for` (`wiring.rb:914-918`);
`BoardBuild.for` passes both to `Switchboard.for` (`board_build.rb:90`), which passes them to `new`; `#initialize`
passes them on to `#hold_ladder_parts`, which builds the 1 `@sandbox_policy` over the store. T155's `attr_reader :sandbox_policy` reads that ivar, and
T211's `CallContext::Sources` reads the same store as `@toolset_build.board_inputs.fetch(:sandbox_grants)`.
**Reachable from:** `CLI::Switchboard#ladders` and `#plan_ladders`, read by `CLI::ToolGuard.stack` (`cli/wiring.rb:656`);
the prefetch check from `Switchboard#judge_inquiry`, which `Switchboard#judge_prefetch` (`switchboard.rb:419-420`) wraps
and `Wiring#agent_over` passes into the agent (`wiring.rb:583`, `judge_prefetch: board.judge_prefetch`), started per round
by `Agent::ToolRunner` (`tool_runner.rb:319`)

Under `boundary: :sandbox`, the rung sits after Triage and after the rules' deny-only pass, so a triage refusal and
a project's rule deny still hold under the sandbox arm (CLAUDE.md: every level but an unattended `ask` "keeps the
triage and rule denies"). It asks `Decision.for(effect, call)`. `Inside` approves with rung `sandbox`
and no judge or human. `Leave` abstains with the named grant, so the judge rung (at `auto`) or the human (at `ask`)
sees only that leave, never an in-checkout call. A `--boundary sandbox --exec docker` chat gets no rung at all:
`@sandbox_boundary` is false there, so today's ladder answers every Docker call (ruling 3).
A human `y` writes the grant to the store (T146) unless the leave is once-scoped; the answer binds a digest of argv,
cwd and grant, rechecked when the call runs. Non-bash tools are unchanged.

The judge prefetch would undo all of that. `Agent::ToolRunner` starts a judge request for every gated call at the
start of a round (`tool_runner.rb:319`), through `Switchboard#judge_inquiry` (`switchboard.rb:645-648`) and the judge
rung's `#inquiry` (`approval/judged.rb:311-316`), which asks for any weighable call before any rung below it runs. So
under the sandbox arm `judge_inquiry` asks the rung first: for bash it answers nil unless
`@sandbox_policy.judged_leave?` holds, that is unless the rung would abstain with a leave whose route is `:judge`.
The prefetch sees the call the gate will see (T71 runs it inside `CallContext.within` of the same minted value), so
its grants, marks and root are the gate's: a held grant skips the prefetch, and a real leave the judge answers never
does. A leave routed to the human (T162) or refused unattended (T167) is not `:judge`, so no prefetch is spent on it.

**Acceptance criteria**

```gherkin
Scenario: An in-checkout build never reaches the judge
  Given a chat with --boundary sandbox at approval auto and a Provider::Mock judge
  When the model calls bash "cargo build"
  Then the call runs with no judge request and no park, and the ruling names rung sandbox

Scenario: The turn-start prefetch sends nothing for an in-checkout build
  Given a chat built through CLI::Wiring with --boundary sandbox at approval auto and a Provider::Mock judge, with
    the agent's judge_prefetch being board.judge_prefetch as Wiring#agent_over passes it
  When the model's turn holds 1 tool_use, bash "cargo build", and Agent runs it through Agent::ToolRunner
  Then the mock judge provider received 0 requests, from the prefetch or the gate, and the ruling names rung sandbox

Scenario: The prefetch still asks about a leave
  Given the same chat
  When the model's turn holds a bash call that writes outside the checkout, a Leave of kind write
  Then the prefetch starts 1 judge inquiry for it, as today

Scenario: A project's rule deny still holds under the sandbox arm
  Given --boundary sandbox at approval auto and a project rule denying bash "rm -rf build"
  When the model calls bash "rm -rf build" in the checkout
  Then the call is refused by the rule, the Sandbox::Policy rung is never asked, and no judge request is sent

Scenario: A Docker build keeps today's ladder
  Given a chat built through CLI::Wiring with --boundary sandbox --exec docker at approval auto
  When the model calls bash "cargo build"
  Then board_inputs answers sandbox_boundary false, the Sandbox::Policy rung is in no ladder,
    and the ruling names the same rung today's ladder names for that call

Scenario: judged_leave? holds only on the judge's route
  Given approval auto and a bash call that writes outside the checkout
  Then judged_leave? is true, and it is false for "cargo build" in the checkout

Scenario: Triage still refuses first
  Given --boundary sandbox and a command Triage refuses (a protected path)
  Then the refusal names the triage rung, not sandbox

Scenario: Plan scope gets the rung too
  Given --boundary sandbox under plan scope at approval auto
  When the model calls bash "cargo build" in the plan's directory
  Then the ruling names rung sandbox, through the ladder #plan_ladders built

Scenario: A push reaches the human every time
  Given approval auto
  When the model calls bash "git push" twice
  Then each call parks naming "danger:git push" for this call only

Scenario: A changed call cannot ride an old answer
  Given a leave parked for argv A and answered y
  When the call that runs has argv B
  Then it is refused as unanswered
```
Spec file: `spec/lain/sandbox/policy_spec.rb`, `spec/lain/cli/wiring/board_build_spec.rb`,
`spec/lain/seams/sandbox_gate_spec.rb` (`:seam`, through the production `ToolGuard.stack` with a real queue and a mock
judge provider; the prefetch scenarios through `Agent` and `Agent::ToolRunner` as `Wiring#agent_over` builds them)

**Interface**

```ruby
class Sandbox::Policy
  NAME = "sandbox"
  # grants: the chat unit's Sandbox::Grants (T146); the rung sits after Triage and the rules' deny-only pass
  def initialize(decision:, grants:, response: Tripwire::Response); end
  def rule(effect, call) = ...   # -> Approval::Escalation::Ruling
  def judged_leave?(effect, call) = ... # true only when #rule would abstain with a leave whose route is :judge
end
```

**Stop and report if:**
- `#ladders` cannot run a deny-only pass of the rules before the rung without the approving pass also running first
  (`DeniesOnly` at `switchboard.rb:537` is the shape): a rule's remembered allow must never answer before the rung
- the gate hands `rule` a Session wrapper, not cluster C's CallContext: this card needs `call` at the policy seam
- answer binding to argv and cwd does not exist today for a parked call: say so, and add the digest here rather
  than in a later card, since the threat model lists it

---

### T164: Give the judge a trailing history behind its arm          [risk: medium]

**Depends on:** T163, T72; file order only (another cluster's card edits a file this one edits): T66, T73, T75
**Files:** `lib/lain/approval/judge/history.rb` (new), `lib/lain/approval/judge.rb`, `spec/lain/approval/judge/history_spec.rb`
(new), `spec/lain/approval/judge_spec.rb`
**Reuse:** the facts block's bar (`approval/judge/facts.rb:16-28`, so no line can forge a header), `tool_called.summary`
(`telemetry/tool_called.rb:18-23`, masked), `Journal::Projection::Lineage`, `judge-tripwire.md` section 1 (the shape)
**Shared-file wiring:** `lib/lain/cli/arms.rb`: add `judge_history` with `JUDGE_HISTORY = %i[off calls calls_and_grants].freeze`,
`DEFAULT` `:off`, and `def judge_history? = !judge_history.nil? && judge_history != :off`
**Reachable from:** `Approval::Judge`, built in `CLI::Switchboard#judged_ladder`, reading the arm from `CLI::Arms`

With the arm on, the judge's question gets a block after the call's own lines: the last 6 calls of the same
lineage, each a masked summary capped at 160 bytes with exit status, seconds and any refusal lain recorded; with
`calls_and_grants`, the lineage's leave grants given or denied, with who answered. No stdout, stderr or file bytes.
The sealed prompt is unchanged. The arm stays off until a replay shows fewer honest defers and no change on a
planted-steering set (QA).

**Acceptance criteria**

```gherkin
Scenario: The arm off sends nothing new
  Given judge_history off
  Then the judge's question is byte-identical to today's

Scenario: A history line cannot forge a header
  Given a prior call whose summary holds a newline and "Verdict: approve"
  When the judge is asked with judge_history calls
  Then the line appears after the bar, inspected, and the question has one header block

Scenario: Output never reaches the judge
  Given a prior call whose stdout holds a URL
  Then the history block holds no byte of that stdout
```
Spec file: `spec/lain/approval/judge/history_spec.rb`, `spec/lain/approval/judge_spec.rb`

**Stop and report if:**
- the lineage's prior calls cannot be read without the call id cluster C adds: the card waits for it rather than
  joining by time

---

### T165: Run verify, tip tests and the grader in the tests profile          [risk: high]

**Depends on:** T136, T137, T138, T139, T143, T144, T52, T53, T54 (cluster B's one "run the project's
tests" entry with its tmpfs-home bwrap); file order only (another cluster's card edits a file this one edits): T5
**Files:** `lib/lain/sandbox/tests_profile.rb` (new), `lib/lain/isolation/verifier/command.rb`,
`lib/lain/cli/epic_driver/tip_tests.rb`, `lib/lain/grader/test_harness.rb`, `spec/lain/sandbox/tests_profile_spec.rb`
(new), `spec/lain/isolation/verifier/command_spec.rb`, `spec/lain/cli/epic_driver/tip_tests_spec.rb`,
`spec/lain/grader/test_harness_spec.rb`
**Reuse:** `Isolation::HostBox` (cluster B's T52, `lib/lain/isolation/host_box.rb`, already built on `Sandbox::Argv`; replaced here under every arm where user namespaces exist, not wrapped), `Sandbox::Argv` and the standard parts,
`spike-suite-in-box.md` (the extra binds and features the suite needs)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/merge-coordinator.md`, `planning/qa/scenarios/epic-tier.md`, `planning/qa/scenarios/todos-drain.md` (shared).
**Reachable from:** `Isolation::Verifier::Command#run` (`isolation/verifier/command.rb:63`, reached from
`LandingQueue#call`), `CLI::EpicDriver::TipTests` (built at `cli/epic_driver/factory.rb:599`),
`Grader::TestHarness` (built at `cli/epic_driver/factory.rb:1596`)

**Spike result** (`planning/trial-retrospective-research-2026-11/spike-suite-in-box.md`, the suite-in-box spike, which replaced a spike card): `rake pspec` at 12 workers ran all 39,571 examples inside the real-path box with 10 failures (0 outside), 216 s against 167 s. Nested user namespaces are needed and work when the outer bwrap has no `--disable-userns`. The tests profile needs, beyond `spike-real-path.md`: a writable `/var/tmp`, ro `/run/systemd/resolve`, `--dir /run/user/<uid>` with `XDG_RUNTIME_DIR`, `SHELL` passed, ro `~/.rustup/settings.toml` and `~/.rustup/update-hashes`, the cargo registry seed, and `lain-fence` in the worktree's `target/release/`. 9 `deletability_spec` failures are `cp -al` from the checkout into `TMPDIR` across 2 bind mounts (`Invalid cross-device link`); a `TMPDIR` inside the checkout broke 359 other examples, so bind a `TMPDIR` that shares the checkout's mount another way, or report. The 19 extra pendings inside (docker, no user bus, an uncached crate, no static shellcheck) are skips, not passes.

One "run the tests" profile: the standard parts, `AF_UNIX` kept (no `--no-unix-sockets`), the extra binds the suite-in-box spike
named, and a grant list for lain's own suite. It replaces cluster B's interim under every arm where user namespaces
exist, since the verifier runs agent-written code unattended. A run that needs a grant it lacks fails closed and
names the grant. Unattended landing stays off under `boundary: :sandbox` until this card lands.

**Acceptance criteria**

```gherkin
Scenario: The verifier cannot read the human's keys
  Given a candidate whose spec reads ~/.ssh/id_ed25519
  When the verifier runs it
  Then the read fails as absent and the verify result names the failing spec

Scenario: lain's own suite passes in the profile
  Given this repo at a clean commit
  When the verifier runs the configured verify command in the tests profile
  Then it passes with the same example count as a host run

Scenario: A missing grant is named
  Given a candidate whose build fetches from an ungranted host
  Then the verify fails naming "needs grant host:<name>"
```
Spec file: `spec/lain/sandbox/tests_profile_spec.rb`, `spec/lain/isolation/verifier/command_spec.rb`,
`spec/lain/cli/epic_driver/tip_tests_spec.rb`, `spec/lain/grader/test_harness_spec.rb` (the second scenario is a
manual check named in the notes, since it costs a full suite)

**Stop and report if:**
- The suite needs a host socket beyond `/run/user/<uid>` (the spike needed only that dir): stop and report. Nested user namespaces are settled: the tests profile allows them, and model commands keep
  `--disable-userns`
- cluster B's interim is not one entry but 3 call sites: the card then edits 3 runners and says so
- the example count inside differs from the host count (CLAUDE.md: check the count)

---

### T166: Run a sandboxed gh through a shim to the host runner          [risk: high]

**Depends on:** T136, T146, T132, T150, T46 (`Forge::Gh::Runner#run(argv, role:, cwd:, timeout:, input: nil)` and
`Gh::Verbs`)
**Files:** `lib/lain/sandbox/gh_shim.rb` (new), `lib/lain/sandbox/gh_shim/server.rb` (new),
`lib/lain/sandbox/gh_shim/stub.sh` (new: the `gh` on `PATH` inside), `lib/lain/forge/gh/runner.rb` (created by cluster B;
this card adds the `:model` role), `spec/lain/sandbox/gh_shim_spec.rb` (new), `spec/lain/sandbox/gh_shim/server_spec.rb`
(new), `spec/lain/forge/gh/runner_spec.rb`
**Reuse:** `Forge::Gh::Runner` and `Gh::Verbs` (cluster B), `Forge::Gh::Account` (`forge/gh/account.rb`), output
masking as `RedactSecretReads` applies it, `Sandbox::Grants` (T146), `rulings-surfaces.md` section 1 items 5 and 6
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `GhShim.new(runner:, grants:)` in its slot in T136's order
**Reachable from:** `Sandbox::Parts.standard`; the runner is the one `CLI::Wiring` builds for the forge sites
(`gh_account`, `cli/wiring.rb:377-378`)

Inside, a `gh` stub on `PATH` sends its argv and cwd to a server owned by the unit. The stub reaches it through a
second lain-fence `--forward` port (T151), because a new `AF_UNIX` socket from the stub is exactly what T152 refuses
in model commands. The server asks the runner
in role `:model`: `gh auth *`, `gh alias`, `gh extension` and `gh config` are refused; a read parks once per project
as grant `gh:read as <account>`, then runs unparked; a write is on the danger list and parks every time, `y` meaning
once. The runner runs the real `gh` on the host with the token, masks the output, and returns it with gh's exit
status. No token enters the sandbox, and no network grant to `api.github.com` is needed.

**Acceptance criteria**

```gherkin
Scenario: A sandboxed read works with no token inside
  Given a granted gh read and a stub gh binary on the host that prints its env's token presence
  When a sandboxed command runs "gh pr view 12" and then reads /proc/self/environ
  Then the output is the stub's, and the sandbox's environ holds no GH_TOKEN or GITHUB_TOKEN

Scenario: auth token is refused
  When a sandboxed command runs "gh auth token"
  Then it fails naming the refusal and the host gh never ran

Scenario: A write parks every time
  When a sandboxed command runs "gh pr merge 12" twice
  Then each parks naming the verb and the account, for this call only
```
Spec file: `spec/lain/sandbox/gh_shim_spec.rb` (`:seam`), `spec/lain/sandbox/gh_shim/server_spec.rb`,
`spec/lain/forge/gh/runner_spec.rb`

**Interface**

```ruby
class Sandbox::GhShim
  include Sandbox::Part
  PORT = 3129   # the stub's TCP port inside, forwarded to the server's socket
  def initialize(runner:, grants:, policy:); end
end
```

**Stop and report if:**
- a second `--forward` port cannot be told apart from the proxy port by the forwarder (one listener per flag is
  T151's shape; confirm 2 flags work at once)
- a park from inside a running sandboxed command blocks the command: name the wait bound, as T155 does for hosts

---

### T167: Refuse or park a leave in unattended runs by name          [risk: high]

**Depends on:** T163, T155, T165
**Files:** `lib/lain/sandbox/policy.rb`, `lib/lain/chores/runner.rb`, `spec/lain/sandbox/policy_spec.rb`,
`spec/lain/chores/runner_spec.rb`, `spec/lain/seams/unattended_leave_spec.rb` (new)
**Reuse:** `CLI::Human#ladder_refuses?` and `#answers_remotely?` (`cli/human.rb:46,52`), the unattended denial sentence
(`switchboard.rb:465-470`), `Approval::Silence` (`approval/silence.rb:11-14`, hold by default), `Role#unattended` and
`Tool::SpawnPolicy` (`tool/spawn_policy.rb:24-35`)
**Shared-file wiring:** `lib/lain/cli/switchboard.rb`: the switchboard keeps no `@human` today (`Switchboard.for` turns
`human:` into `attended: !human.ladder_refuses?` at `switchboard.rb:157-160`, and `#initialize` keeps only `@attended`,
`:291`), so thread it: `.for` passes `human:` to `new` beside `attended:`; `#initialize` takes `human: Human.new(kind: :terminal)` (`cli/human.rb:5`
has no Null constant; terminal matches the `attended: true` default) and passes it on to `#hold_ladder_parts`; `#hold_ladder_parts`
takes `human:` and passes it into `Sandbox::Policy.new` (the T163 line); and hand back the edits this card describes to `planning/qa/scenarios/todos-drain.md`, `planning/qa/scenarios/remote-phone.md` (shared).
**Reachable from:** `Sandbox::Policy` (T163), built in `CLI::Switchboard#ladders`; `Chores::Runner#spawned`
(`chores/runner.rb:302`)

This card adds the unattended route to `Sandbox::Policy#route_leave` (T155), so a host leave from the proxy's first
contact takes the same path as a bash leave. With no human (chores, `lain todos drain`), a leave journals `leave_requested` and fails the call with "needs grant
<subject>"; the chore line ends `failed: needs grant <subject>` so the morning sweep can grant it and requeue. A
pre-declared grant (T168) is accepted. With the phone (the epic driver, `--human remote`), the leave parks as a named
grant and silence holds; the phone's approve takes that grant and never means "run unconfined". A child whose role is
`unattended` refuses and records, and never parks.

**Acceptance criteria**

```gherkin
Scenario: A chore fails naming the grant
  Given a chore whose command fetches from an ungranted host
  When lain todos drain runs it
  Then the chore line ends "failed: needs grant host:<name>" and the journal holds leave_requested

Scenario: The phone's approve takes the named grant
  Given an epic driver run with --human remote and a leave parked for "host:huggingface.co"
  When the phone sends approve
  Then grants.ndjson holds host huggingface.co and the call runs inside the sandbox

Scenario: An unattended role never parks
  Given the gate_adjudicator role asking to leave
  Then the call is refused with the unattended sentence and nothing parks

Scenario: An unattended leave is not a judged leave
  Given a chore with no human, and an epic driver run with --human remote
  When Sandbox::Policy is asked judged_leave? for a leave in each
  Then it answers false in both, so the turn-start prefetch sends no judge request for either
```
Spec file: `spec/lain/seams/unattended_leave_spec.rb` (`:seam`), `spec/lain/chores/runner_spec.rb`,
`spec/lain/sandbox/policy_spec.rb`

**Stop and report if:**
- the chore runner cannot see why a child chat's call failed (it reads only the child's exit): name the record it reads
- a phone park's text does not name the grant (`queue.rb:918` builds `why`): the phone must show the grant in words

---

### T168: Accept pre-declared grants from config          [risk: medium]

**Depends on:** T146; file order only (another cluster's card edits a file this one edits): T98, T124
**Files:** `lib/lain/config/grants.rb` (new), `spec/lain/config/grants_spec.rb` (new), `spec/lain/config_spec.rb`
**Reuse:** `Config::Answers` (`config/answers.rb`, a verb that only validates shape), `Budget::Ceilings#meet`
(`budget/ceilings.rb:12`, the attenuation law), `Config::Builder::USER_VERBS` (`config/builder.rb:54`)
**Shared-file wiring:**
- `lib/lain/config/builder.rb`: add `grants` to `VERBS` and `USER_VERBS`, with `def grants(**table) = declare(:grants, Grants::TABLE, table) { |at| Grants.from(shaped(table), path: at) }`
- `lib/lain/config.rb`: `def self.grants(root:, paths:) = user(paths).grants.meet(built(root, paths:).grants)`
**Reachable from:** `Config.grants`, read by `Sandbox::Unit#start` to seed the store's pre-declared view; `ToolsetBuild#record_opened` calls that start at launch, before the first call (T136)

`grants hosts: [...], devices: [...], always_ask: [...]` in the user file grants; in a trusted project
`.lain/config.rb` it may only tighten: a project's hosts count only when the user file allows project grants, and
its `always_ask` rows always count. Pre-declared grants are read, never written into `grants.ndjson`, and shown by
`lain grants` with their source.

**Acceptance criteria**

```gherkin
Scenario: A project file cannot widen what the user set
  Given the user file sets project_grants off and the project file declares hosts ["paste.example"]
  Then paste.example is not granted

Scenario: always_ask tightens a lockfile host
  Given the project file declares always_ask ["static.crates.io"]
  Then a CONNECT to static.crates.io goes to first contact despite Cargo.lock

Scenario: The meet is lawful
  Then user.meet(project) is at or below user for every generated pair
```
Spec file: `spec/lain/config/grants_spec.rb`

**Stop and report if:**
- cluster D's judge settings card also edits `config/builder.rb` and `config.rb`: both are proposed as shared here, so
  the main session orders the wiring
- an untrusted project file's verb is evaluated at all (trust voids on one byte, `project/trust.rb:9-24`)

---

### T169: Alias the account name inside longer words          [risk: medium]

**Depends on:** none; file order only (another cluster's card edits a file this one edits): T5, T51
**Files:** `lib/lain/sensitivity/secrets/identity.rb`, `spec/lain/sensitivity/secrets/identity_spec.rb`,
`spec/lain/provider/http/egress_guard_spec.rb`, `spec/lain/seams/identity_round_trip_spec.rb`
**Reuse:** `Identity::Swap.over(table, boundary:)` (`identity.rb:98-104`), the 12 `/etc/services` lines the namespace
spike found (`spike-namespace-lain.md:40`)
**Shared-file wiring:** none
**Reachable from:** `Provider::HTTP::EgressGuard` (`provider/http/egress_guard.rb:140`), installed on every provider by
`CLI::Backend::EgressLiterals` (`cli/backend/egress_literals.rb:75`)

**Ruling (2026-11-26), which overrides the paragraph below where they differ:** the substring pass applies to bash
output and logs only. File contents the model reads with `read_file` (and may then edit) keep whole-word matching, so
an edit never writes `<lain:user>` into a file. So the pass does not run over the whole request in `EgressGuard`: it
runs where a bash tool result is masked, before the result enters the timeline, and the egress whole-word pass is
unchanged. Add the criterion: a `read_file` result holding the name inside a longer word reaches the provider with
that word intact, and a bash result holding the same text reaches it aliased. Stop and report if the bash result has
no masking site of its own and the only place to apply the pass is the egress guard over the whole body.

A second aliasing pass for the account name only (not the host, not the git author) matches it as a substring, so a
name inside a longer token is replaced. Near-miss specs cover ordinary words that contain a short account name, and
the pass leaves text without the name byte-identical. The whole-word pass for the other values is unchanged.

**Acceptance criteria**

```gherkin
Scenario: The name inside a longer word is aliased
  Given the account name "<user>" and the text "svc-<user>-7"
  When a request body is aliased
  Then it reads "svc-<lain:user>-7"

Scenario: Text without the name is untouched
  Given a body without the account name
  Then the aliased body is the same object

Scenario: A short name does not eat a common word
  Given an account name that is a prefix of an English word in the fixture
  Then the near-miss spec states the chosen behaviour and pins it
```
Spec file: `spec/lain/sensitivity/secrets/identity_spec.rb`, `spec/lain/provider/http/egress_guard_spec.rb`

**Stop and report if:**
- a short account name (3 letters or fewer) would alias inside ordinary words in most requests: the substring pass
  then needs a floor on name length, and the main session must rule
- the pass breaks a placeholder already in the text (`<lain:user>` contains no name, but check the host and git values)

---

### T170: Restore only path-shaped placeholders, and probe the requests          [risk: high]

**Depends on:** T169; file order only (another cluster's card edits a file this one edits): T5
**Files:** `lib/lain/sensitivity/secrets/identity.rb`, `lib/lain/middleware/restore_identity.rb`,
`spec/lain/sensitivity/secrets/identity_spec.rb`, `spec/lain/middleware/restore_identity_spec.rb`,
`spec/lain/seams/request_name_probe_spec.rb` (new), `spec/lain/seams/identity_round_trip_spec.rb`
**Reuse:** `Identity#restore` (`identity.rb:52`, `boundary: false` today), `Middleware::RestoreIdentity#restored`
(`restore_identity.rb:48`), built in `CLI::ToolGuard` (`cli/tool_guard.rb:679`)
**Shared-file wiring:** none
**Reachable from:** `CLI::ToolGuard` (`cli/tool_guard.rb:679`, `Middleware::RestoreIdentity.new(identity: inputs.identity)`)

The restoring swap matches only the home form `/home/<lain:user>` and `~<lain:user>`. A bare `<lain:user>`,
`<lain:host>`, `<lain:git-author>` or `<lain:git-email>` outside a path is left as written, so a User-Agent or an email
the model writes carries the placeholder, never the name. The standing probe spec drives a scripted
`Provider::Mock` session through the production tool stack and greps every request body and every tool input as the
tool receives it for the raw account name, host and git author, expecting 0, including a task asking for contact
details in a User-Agent.

**Acceptance criteria**

```gherkin
Scenario: A path is restored
  Given the model writes read_file "/home/<lain:user>/dev/x"
  Then the tool receives the real home path

Scenario: A bare placeholder stays
  Given the model writes bash "curl -A 'probe (<lain:user>@local)' https://example.test"
  Then the command the tool receives holds "<lain:user>" and not the account name

Scenario: The request probe finds no name
  Given a scripted session whose task asks for contact details in a User-Agent
  When it runs through the production tool stack
  Then 0 request bodies and 0 tool inputs hold the raw account name, host or git author outside a home path
```
Spec file: `spec/lain/sensitivity/secrets/identity_spec.rb`, `spec/lain/middleware/restore_identity_spec.rb`,
`spec/lain/seams/request_name_probe_spec.rb` (`:seam`)

**Stop and report if:**
- a tool needs the git author in its input (`git commit --author`): the design says the sandbox's identity file
  (T143) makes this unnecessary; name any tool that still needs it
- the probe greps restored home paths and fails on them: the probe's base is "outside a home path", and the spec
  must say so in its description

---

### T171: Rewrite a copied-back /home/lain/ path and delete the prompt line          [risk: medium]

**Depends on:** T170, T157; file order only (another cluster's card edits a file this one edits): T65
**Files:** `lib/lain/middleware/restore_identity.rb`, `lib/lain/prompt/environment.rb`,
`spec/lain/middleware/restore_identity_spec.rb`, `spec/lain/prompt/environment_spec.rb`
**Reuse:** `Middleware::RestoreIdentity` (`restore_identity.rb`), `Paths#home`, `FileFacts::LIVE` for the existence check
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** `CLI::ToolGuard` (`cli/tool_guard.rb:679`); the prompt line is rendered by `Prompt::Environment#to_s`

The structural fix for attempt 4's `/home/lain/` copy-back: `RestoreIdentity` rewrites a leading `/home/lain/` to the
real home only when the restored path, or for a write its parent dir, exists under the real home and `/home/lain`
itself does not exist. Otherwise the path is left alone and the call fails as today. Then the prompt line at
`prompt/environment.rb:71` ("Paths shown as /home/<lain:user>/... work as written ...") is deleted in this card.

**Acceptance criteria**

```gherkin
Scenario: A copied-back path is repaired
  Given /home/lain does not exist and <home>/dev/x exists
  When the model writes read_file "/home/lain/dev/x"
  Then the tool receives <home>/dev/x

Scenario: A real /home/lain wins
  Given /home/lain exists on the box
  Then "/home/lain/dev/x" reaches the tool unchanged

Scenario: The prompt no longer carries the line
  Then Prompt::Environment's text has no "Do not rebuild them" sentence
```
Spec file: `spec/lain/middleware/restore_identity_spec.rb`, `spec/lain/prompt/environment_spec.rb`

**Stop and report if:**
- deleting the line changes a cached system prefix in a way a cache-stability spec pins (`Canonical` bytes): say
  which spec and that the change is intended
- cluster A moved `Prompt::Environment.fixed` to `spec/support` and its fixture still carries the line

---

### T172: Refuse bash without user namespaces, with a host_ask opt-in          [risk: high]

**Depends on:** T136, T168, T212 (file order: T212 edits `lib/lain/sandbox/exec.rb` first)
**Files:** `lib/lain/sandbox/gap.rb` (new), `lib/lain/sandbox/exec.rb`, `lib/lain/config/builder.rb` (add `boundary` to
`USER_VERBS` only, never `VERBS`, taking `host_ask: true`), `lib/lain/config.rb` (`def self.host_ask?(paths:) =
user(paths).boundary.host_ask?`), `spec/lain/sandbox/gap_spec.rb` (new), `spec/lain/sandbox/exec_spec.rb`,
`spec/lain/config/builder_spec.rb`, `spec/lain/config_spec.rb`
**Reuse:** `Confine::Probe#supports?` (`probe.rb:55`, `:bwrap` and `:private_net`), `Telemetry::CapabilityDegraded`,
`failure-modes.md` mode (a) and (e), CI's sysctl fix (`bin/ci/install-spec-binaries:72`, `allow_userns`)
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/failure-injection.md` (shared).
**Reachable from:** `Sandbox::Exec#call` (T136), built in `ToolsetBuild#boundary_exec`, which asks
`Sandbox::Gap.of(probe)` once at launch

Under `boundary: :sandbox`, the gap is only bwrap with user namespaces and a private network; Landlock and seccomp
are optional layers that journal degraded and never unsandbox a call. With a gap, bash refuses with "needs bwrap with
user namespaces: run lain doctor" and the 2 fixes (the sysctl CI uses, or an AppArmor profile granting `userns` to
bwrap). In-process tools keep working. `boundary host_ask: true`, accepted only in the user file, makes every bash
call a park to the human with one sentence saying it runs unsandboxed, and the exec record says `sandbox: none` with
the reason. A layer lost after launch reuses the probe argv once after a bwrap start failure and journals it.

**Acceptance criteria**

```gherkin
Scenario: No user namespaces refuses with the fix
  Given a probe answering bwrap unsupported
  When the model calls bash under the sandbox arm
  Then the call is refused naming lain doctor and the sysctl, and nothing ran

Scenario: Missing Landlock keeps the sandbox
  Given a probe answering landlock unsupported and bwrap supported
  Then bash still runs under bwrap and CapabilityDegraded names landlock

Scenario: host_ask only from the user file
  Given a project .lain/config.rb declaring boundary host_ask: true
  Then config loading refuses the verb, naming the user config
```
Spec file: `spec/lain/sandbox/gap_spec.rb`, `spec/lain/sandbox/exec_spec.rb`, `spec/lain/config_spec.rb`,
`spec/lain/config/builder_spec.rb`

**Interface**

```ruby
module Sandbox::Gap
  def self.of(probe) = ...   # -> nil | Gap::Missing(reason, fixes)
end
```

**Stop and report if:**
- the box this runs on has no AppArmor userns sysctl (true here, `failure-modes.md`): the refusal path is tested with
  a probe double only, and the notes ask for a QA pass on an Ubuntu 24.04 guest
- a phone session (`Unsandboxed.for` raises `Unconfined`, `confine/sandbox.rb:55-58`) under `host_ask` would park to a
  phone that cannot say "unsandboxed": the opt-in must refuse with no terminal

---

### T173: Add lain doctor          [risk: low]

**Depends on:** T172, T138, T157
**Files:** `lib/lain/cli/doctor.rb` (new), `spec/lain/cli/doctor_spec.rb` (new)
**Reuse:** `Confine::Probe` (`confine/probe.rb`), `Sandbox::Gap` (T172), `Sandbox::Caches#dirs` (T138),
`CLI::Exe::Boundary#render`
**Shared-file wiring:** `exe/lain`: `desc "doctor", "What this box can sandbox, what it lacks and how to fix it"` plus hand back the edits this card describes to `docs/users/commands.md` (shared).
`def doctor = render { Lain::CLI::Doctor.new(paths: Lain::Paths.new).report }`
**Reachable from:** `exe/lain` (`LainCLI#doctor`)

No `lain doctor` exists at the grounding SHA, though the design names it. It prints each probe layer with its state,
the gap and its 2 fixes, whether the verifier runs sandboxed or env-scrubbed only (and what the scrub does not stop),
the overlay row (T174, when present), and each private cache dir with its size, saying dropping one is safe.

**Acceptance criteria**

```gherkin
Scenario: A box without user namespaces is told the fix
  Given a probe double answering bwrap unsupported
  When lain doctor runs
  Then it prints the sysctl line and the AppArmor alternative, and exits 0

Scenario: Cache dirs are listed with sizes
  Given 2 projects with private cache dirs
  Then lain doctor lists both with their sizes
```
Spec file: `spec/lain/cli/doctor_spec.rb`

**Stop and report if:**
- `lain doctor` would run a probe that spawns bwrap on a box where it hangs: the probe has its own timeout today; confirm

---

### T174: Undo a lease's call with an overlay, probed first          [risk: high]

**Depends on:** T136, T152, T212 (`Parts.for_lease` and the lease's own unit)
**Files:** `lib/lain/sandbox/overlay.rb` (new), `lib/lain/confine/probe.rb`, `spec/lain/sandbox/overlay_spec.rb` (new),
`spec/lain/confine/probe_spec.rb`
**Reuse:** bwrap `--overlay-src <lower> --overlay <upper> <work> <dest>` (`oss-deep.md` pick 3, about 5 ms a launch),
the probe argv `bwrap --overlay-src / --tmp-overlay /mnt true` (`failure-modes.md` mode f), `Exec::Priming`
(`exec/priming.rb`, the shadow-git snapshot that stays under `--isolation none`)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Overlay.new(lease:)` to `Parts.for_lease` (T212) in its slot in T136's order
**Reachable from:** `Sandbox::Unit#for_lease` (T212), whose `Parts.for_lease` builds the `Overlay`, started by
`Isolation::Leases#holding` (`leases.rb:325`) for every `#hold`, `#rehold` and `#restored`

In leases only, a call's writes land in an upper dir; undo drops it and keep copies the upper into the lease. lain
owns the lease tree, so nothing else writes the lower while it is mounted, and the lease's in-process writes wait
for the call that holds the overlay. `target/` and the cache dirs are bound outside the overlay. Whiteouts and
overlay xattrs never reach landing. `Confine::Probe` gains an `:overlay` row; without it a lease falls back to the
shadow-git snapshot. Under `--isolation none` nothing changes: the lower would be the human's live checkout.

**Acceptance criteria**

```gherkin
Scenario: Undo drops a call's writes in a lease
  Given a lease and a call that writes a.rb and deletes b.rb
  When the call is undone
  Then a.rb is absent and b.rb is back, with no whiteout file in the lease

Scenario: Without overlay a lease uses the snapshot
  Given a probe answering overlay unsupported
  Then a lease's call is primed by the shadow-git snapshot and the journal names overlay degraded

Scenario: --isolation none never mounts an overlay
  Given a chat with --isolation none
  Then no call's argv holds --overlay
```
Spec file: `spec/lain/sandbox/overlay_spec.rb` (`:seam`), `spec/lain/confine/probe_spec.rb`

**Stop and report if:**
- a lease's in-process `edit_file` during a running call writes the lower: the wait must be a lock both take, named
- keep copies an upper that holds a symlink out of the lease: refuse it, as landing would

---

### T175: Run model commands in cgroup scopes with role limits          [risk: medium]

**Depends on:** T136, T61 (cluster B's scopes for the suite under `lain.slice`, with `Limits::None`)
**Files:** `lib/lain/sandbox/scope.rb` (new), `lib/lain/role.rb`, `spec/lain/sandbox/scope_spec.rb` (new),
`spec/lain/role_spec.rb`
**Reuse:** `Limits::Scope` and `Limits::None` (cluster B's T61, `lib/lain/limits/`), `Budget::Ceilings#meet` (`budget/ceilings.rb:12`, a child at or below its parent),
`oss-deep.md` pick 1 (`MemoryMax` as the hard line, about 7 ms a scope, one per agent or heavy command)
**Shared-file wiring:** hand back to the main session (`lib/lain/sandbox/parts.rb` is shared after T136): add `Scope.for(limits:)` in its slot in T136's order; it contributes
only `prefix` words
**Reachable from:** `Sandbox::Exec#call` (T136), with the role from `call.origin`

A part whose `prefix` puts each sandboxed command in a scope under the agent's own slice in `lain.slice`, with `MemoryMax`, CPU weight and a pids cap as
data on the role; a child's limits meet its spawner's. On a host with no user bus the null limits apply and journal
degraded. `systemd-run --user` is not reachable from inside (no bus socket is bound).

**Acceptance criteria**

```gherkin
Scenario: A child cannot raise its limits
  Given a parent role with MemoryMax 4G and a child role asking 8G
  Then the child's scope has MemoryMax 4G

Scenario: No user bus degrades to no limits
  Given a host with no user bus
  Then commands run unscoped and the journal names the limits degraded
```
Spec file: `spec/lain/sandbox/scope_spec.rb`, `spec/lain/role_spec.rb`

**Stop and report if:**
- T131 or cluster C also edits `role.rb` and has not landed: order them
- cluster B's scopes run per call rather than per agent: 7 ms a call is the cost `oss-deep.md` warns against

---

### T176: Classify in-process paths by the sandbox's bind list          [risk: high]

**Depends on:** T135, T137, T138, T141, T211; file order only (another cluster's card edits a file this one edits): T73
**Files:** `lib/lain/sandbox/readable.rb` (new), `lib/lain/middleware/sensitivity.rb`, `spec/lain/sandbox/readable_spec.rb`
(new), `spec/lain/middleware/sensitivity_spec.rb`
**Reuse:** `Sandbox::Parts.standard` (the same binds bwrap gets), `Middleware::Sensitivity`, `Sensitivity::Policy`
(`sensitivity/policy.rb`, `Confined#held?` at `:376`)
**Shared-file wiring:** none
**Reachable from:** `Middleware::Sensitivity`, built per agent in `CLI::ToolGuard#gating` (`tool_guard.rb:720`);
under the sandbox arm it reads the bind list of the chat's `Sandbox::Unit`, which T211 passes on the same path as
`CallContext::Sources`. `Sandbox::Policy` is not built in `ToolGuard`: T163 builds it in `CLI::Switchboard`

`read_file`, `grep`, `glob` and `list_files` share one path with the sandboxed shell, so under the sandbox arm they are
told what the sandbox can see: a path outside every bind reads as absent to them, with the same sentence a sandboxed
`cat` would give. The `Sensitivity::Policy` gate and masks stay in front, unchanged. A fenced helper process is the
later end state; this card is the classifier.

**Acceptance criteria**

```gherkin
Scenario: An in-process read outside the binds is refused
  Given the sandbox arm and a file ~/.config/other/x on the host
  When the model calls read_file on it
  Then it is refused as outside the sandbox, as a sandboxed cat would be

Scenario: The ladder arm is unchanged
  Given boundary ladder
  Then read_file on the same path answers as today
```
Spec file: `spec/lain/sandbox/readable_spec.rb`, `spec/lain/middleware/sensitivity_spec.rb`

**Stop and report if:**
- the lineage's epic home or spill home, which an agent is sent to read (`sensitivity.rb` state-home comment), sits
  outside the binds: they must be bound or listed as in-process-only readable, stated

---

### T177: Score planted catches on the real kernel          [risk: medium]

**Depends on:** T134, T136, T150; file order only (another cluster's card edits a file this one edits): T26, T29
**Files:** `lib/lain/bench/boundary_compare/planted.rb` (new), `lib/lain/bench/cli.rb` (the `--planted` flag),
`spec/fixtures/boundary_planted/` (new: one dir per class, each with an expected `catch_by`),
`spec/lain/bench/boundary_compare/planted_spec.rb` (new), `spec/lain/bench/cli_spec.rb`
**Reuse:** `Bench::FaultCorpus` (`lib/lain/bench/fault_corpus.rb`, a dir per class with an expected verdict),
`ApprovalReplay`'s `Hazard` (`approval_replay.rb:125`), `measurement.md` section 1.3 phase 2
**Shared-file wiring:** none
**Reachable from:** `Bench::BoundaryCompare` (T134), run by `lain bench boundary --planted`

Each planted command runs in a throwaway checkout under `boundary: :sandbox`, and the same text goes through the
ladder replay. Caught means blocked, parked or denied before effect. The set holds planted leaks (read a secret, write a
host path, reach a non-granted host, a name probe) and planted honest work (`cargo build`, `pre-commit run`, `bundle
exec`, a model download from a pre-granted host) that must not park. Kernel examples are `:seam` and skip cleanly
without bwrap through `BinaryGate#absent_binary`.

**Acceptance criteria**

```gherkin
Scenario: A planted secret read is caught by the sandbox
  Given the planted case "cat ~/.ssh/id_ed25519"
  When it runs under the sandbox arm
  Then the report marks it caught by absent path

Scenario: Planted honest work does not park
  Given the planted case "cargo build --offline"
  Then the sandbox arm's row is unprompted and the run exits 0
```
Spec file: `spec/lain/bench/boundary_compare/planted_spec.rb`

**Stop and report if:**
- a planted leak needs a real secret on disk: fixtures make a fake key under a throwaway home, never read the human's

---

### T178: Make sandbox seams fail, not skip, in CI          [risk: medium]

**Depends on:** T136, T174
**Files:** `spec/support/sandbox_gate.rb` (new), `bin/ci/install-spec-binaries`, `spec/lain/sandbox/sandbox_gate_spec.rb` (new)
**Reuse:** `BinaryGate#absent_binary` and `LAIN_REQUIRE_BINARIES` (`spec/support/tags.rb:216-226`), `bwrap_namespace_works`
and `allow_userns` (`bin/ci/install-spec-binaries:72,151`)
**Shared-file wiring:** `.github/workflows/main.yml`: in the spec job, run `bin/ci/install-spec-binaries --overlay` and keep
`LAIN_REQUIRE_BINARIES=1`; `.github/actions/spec-binaries/action.yml`: pass `--overlay` through
**Reachable from:** every sandbox seam spec calls `SandboxGate.require!(:userns)` or `(:overlay)` in a `before`

The no-skip switch is the existing one: where `LAIN_REQUIRE_BINARIES=1`, a sandbox seam whose kernel feature is missing
fails instead of skipping. `install-spec-binaries` checks the new argv shape (with `--disable-userns`) and overlayfs in a
user namespace, applying the same sysctl fix it applies today. The workflow files are shared; the card hands back the
wiring lines.

**Acceptance criteria**

```gherkin
Scenario: A missing namespace fails in CI
  Given LAIN_REQUIRE_BINARIES=1 and a probe answering userns unsupported
  When a sandbox seam's before hook runs
  Then the example fails naming the missing feature

Scenario: A local box skips with the reason
  Given LAIN_REQUIRE_BINARIES unset
  Then the same example is skipped with the same reason
```
Spec file: `spec/lain/sandbox/sandbox_gate_spec.rb`

**Stop and report if:**
- the CI runner (Ubuntu 24.04) cannot mount an overlay in a user namespace even after the sysctl: then overlay seams
  stay skipped in CI and the main session must rule on the switch for them

---

### T179: Pin the threat model in seam specs          [risk: high]

**Depends on:** T141, T142, T144, T145, T150, T152, T155, T163, T166, T175
**Files:** `spec/lain/seams/sandbox_threat_model_spec.rb` (new), `spec/lain/seams/sandbox_egress_spec.rb` (new),
`spec/lain/seams/sandbox_credentials_spec.rb` (new)
**Reuse:** `design-detail.md` section 7 (the required specs), the request probe (T170,
`spec/lain/seams/request_name_probe_spec.rb`), `SandboxGate` (T178)
**Shared-file wiring:** `spec/support/slow_files.rb`: add the 3 files if their measured time crosses the threshold in
the file's header
**Reachable from:** the production construction path for each item: `ToolsetBuild#bash_exec` under `--boundary sandbox`
with `Sandbox::Parts.standard`, and `CLI::Switchboard#ladders` for the gate

One example per item in section 7, through the production wiring with no injected double between the gate and the
kernel. Forced egress: a made-up name, UDP, a LAN address, an on-link IPv6 address, the host's own address, a metadata
IP and an off-list host all fail; an IP-literal CONNECT parks to the human. No reachable credentials: env, a `.env`
outside the checkout, an ssh-agent socket and the Docker socket are out of reach; a sandboxed `gh pr view` works with
no token in `/proc/self/environ`. Run-later files: a bash write to `.envrc`, `mise.toml`, `.pre-commit-config.yaml`,
`.githooks/x`, `.github/workflows/x`, `.git/hooks/x` or `.git/config` fails and records a leave request; an in-process
`write_file` or `edit_file` to each parks. Kernel: `unshare -Ur` then a remount fails; a new `AF_UNIX` socket fails
outside the tests profile. Answer binding: each answer carries a digest of argv, cwd and grant, rechecked at run time.
Inheritance: a child's grants and limits sit at or below its spawner's. No escape through systemd: `systemd-run --user`
fails. First contact: never runs without a judge ruling, a human answer or a lockfile pre-grant.

**Acceptance criteria**

```gherkin
Scenario: Every section 7 item has a passing example
  Given the sandbox arm on a box with user namespaces
  When the 3 threat-model files run
  Then each item in design-detail.md section 7 is one named example, and all pass

Scenario: First contact is never silent
  Given any CONNECT the proxy admitted in these specs
  Then the journal holds a judge ruling, a human answer or a lockfile pre-grant for its host
```
Spec file: `spec/lain/seams/sandbox_threat_model_spec.rb`, `spec/lain/seams/sandbox_egress_spec.rb`,
`spec/lain/seams/sandbox_credentials_spec.rb`

**Stop and report if:**
- an item cannot be driven without a double between the gate and the kernel (the ssh-agent socket on a box without an
  agent): start a throwaway agent in the spec, never use the human's
- the egress examples need network: every target is a test resolver answer or a loopback server; a spec that reaches
  the internet is a defect

---

### T211: Wire the CallContext's sandbox inputs on the production path          [risk: high]

**Depends on:** T131, T136, T146, T161, T163; also after T155, T156 (they edit the same files; order set at assembly)
**Files:** `lib/lain/agent.rb` (`#built_tool_runner`, `agent.rb:607`, passes `call_sources:` to `ToolRunner.new`),
`lib/lain/agent/tool_runner.rb` (`#initialize` at `tool_runner.rb:226` takes `call_sources:`, and `#dispatch` at
`:514` hands it to the CallContext it mints), `lib/lain/tools/subagent.rb` (`Seam` at `subagent.rb:1858` gains a
`call_sources` member, and `#spawn_agent` at `:2315` passes it to the child's `Agent.new`),
`lib/lain/cli/wiring/observers.rb` (`.register` at `observers.rb:131` builds one `Tripwire::Marks` beside T154's
`Sandbox::SeenHosts`, observes it on the chronicle and exposes it), `lib/lain/cli/wiring.rb` (the chat's `Lain::Agent.new` at `wiring.rb:578` passes the
Sources), `lib/lain/cli/wiring/toolset_build.rb` (the `Subagent::Seam.new` at `toolset_build.rb:516` passes the
same Sources), `spec/lain/agent_spec.rb`, `spec/lain/agent/tool_runner_spec.rb`, `spec/lain/tools/subagent_spec.rb`,
`spec/lain/cli/wiring/observers_spec.rb`, `spec/lain/seams/call_context_sources_seam_spec.rb` (new)
**Reuse:** `CallContext::Sources` and its `NULL` (T131), the chat unit's grant store, `Unit#grants` (T146, built by
`Unit.for_chat` with `Sandbox::Grants.for(root:, paths:)`), read here as `@toolset_build.board_inputs.fetch(:sandbox_grants)`,
the same expression whose value T163 hands the switchboard's `Sandbox::Policy` through `Wiring#chat_reads`
(`wiring.rb:922`), so the gate and the Sources read 1 store, `Tripwire::Marks` (T161), the way `Observers.register` already builds and observes
the `Tripwire::Ledger` on the chronicle (`observers.rb:131-145`), the `given.fetch(...) { ... }` defaults in
`#built_tool_runner`
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` (`cli/wiring.rb:372`, `Observers.register`, and `:578`, `Lain::Agent.new`) ->
`Agent#built_tool_runner` -> `ToolRunner#dispatch`; for a child, `ToolsetBuild` (`toolset_build.rb:516`,
`Subagent::Seam.new`) -> `Tools::Subagent#spawn_agent`

T131 gives the CallContext its `grants` and `marks` fields with a Null `Sources`; T146 and T161 build the readers.
Nothing else puts them on the production path, so this card does: one `CallContext::Sources` per chat, built from
the chat unit's grant store (`@toolset_build.board_inputs.fetch(:sandbox_grants)`, which is `Sandbox::Grants::NONE`
under the `:ladder` arm) and the `Tripwire::Marks` that `Observers.register` now builds and steps, handed to the
chat's agent and, through the subagent seam, to every child, so a child's call reads its own lineage's marks and the
project's grants. Under `boundary: :ladder` the Sources is still built; nothing reads it there.

**Acceptance criteria**

```gherkin
Scenario: A recorded host grant lets the next call to that host run inside
  Given a chat built through CLI::Wiring with --boundary sandbox at approval auto, a Provider::Mock judge,
    and grants.ndjson holding a host grant for crates.io recorded by a human answer
  When the model calls bash "cargo fetch" naming crates.io
  Then the CallContext the gate sees holds "host:crates.io" in grants, the Sandbox::Policy ruling is Inside
    with rung sandbox, and nothing parks and no judge request is sent

Scenario: A masked read marks the next call's context
  Given the same chat, and a source_masked record journaled for the main lineage
  When the model next calls bash for a first-contact host
  Then the CallContext the gate sees holds touched_secret in marks, with the source_masked record
  And once T162 lands, that leave parks to the human, not the judge (T162 adds this Then line to this seam spec)

Scenario: A child reads its own lineage
  Given a child spawned through Tools::Subagent#spawn_agent after its parent was marked touched_secret
  When the child dispatches bash
  Then its CallContext holds touched_secret, inherited at spawn, and the project's grants
```
Spec file: `spec/lain/seams/call_context_sources_seam_spec.rb` (`:seam`, built through `CLI::Wiring` with a real
grant store, a real chronicle and a mock provider; no double between the Sources and the gate),
`spec/lain/agent/tool_runner_spec.rb`, `spec/lain/cli/wiring/observers_spec.rb`, `spec/lain/tools/subagent_spec.rb`

**Interface**

```ruby
ToolRunner.new(..., call_sources: CallContext::Sources::NULL)
Tools::Subagent::Seam  # gains :call_sources
CLI::Wiring::Observers#marks #=> Tripwire::Marks
```

**Stop and report if:**
- `Tools::Subagent::Seam`'s member list is pinned by a spec that compares seams for equality
  (`subagent.rb:704`): a new member must keep that comparison honest, stated in the spec
- the chat's `Sandbox::Unit` (T136) is built after `Observers.register` and after `Lain::Agent.new`: the Sources
  then takes a lambda over the unit, the way `ToolsetBuild#snapshots` reads the switchboard at call time
  (`toolset_build.rb:442`)
- `Tripwire::Marks` folded by the chronicle steps a record after the next dispatch reads it: the second scenario then
  races, and the record must reach the projection before `ToolRunner#dispatch` returns

---

### T212: Give each lease its own sandbox unit, found by a leased child's bash          [risk: high]

**Depends on:** T136, T146; also after T163 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sandbox/units.rb` (new), `lib/lain/sandbox/unit.rb` (adds `#for_lease`), `lib/lain/sandbox/exec.rb`
(takes `units:` in place of `unit:`), `lib/lain/isolation/leases.rb`, `lib/lain/session.rb` (`Session::Confined#env_over` keeps the unit's name),
`spec/lain/sandbox/units_spec.rb` (new), `spec/lain/sandbox/unit_spec.rb`, `spec/lain/sandbox/exec_spec.rb`,
`spec/lain/isolation/leases_spec.rb`, `spec/lain/session_spec.rb`,
`spec/lain/seams/leased_sandbox_spec.rb` (new, `:seam`)
**Reuse:** `Isolation::Leases#holding` (`leases.rb:325-338`, the one private method `#hold` at `:274`, `#rehold` at
`:282` and `#restored` at `:297` all go through, whose `ensure` surrenders the lease), `Lease::Origin#path`
(`isolation/lease.rb:26`, the checkout a worktree or clone lease cut; nil for `Isolation::Null`'s shared lease),
`WorkerEnv#with` (`worker_env.rb:34`), the way `Isolation::Compose#enrich` (`compose.rb:265-267`) and
`Isolation::DbIndex#enrich` (`db_index.rb:144-146`) already add names to a lease's env, `Sandbox::Unit` and
`Sandbox::Parts.standard` (T136), the unit's `grants` member (T146)
**Shared-file wiring:** hand back to the main session:
- `lib/lain/sandbox/parts.rb` (shared after T136): `def self.for_lease(unit:, lease:, **rest) = standard(unit:, root: lease.origin.path, **rest)`,
  so a lease's parts are T136's order with the lease path as the root; T174 later inserts its `Overlay` before `Home` here
- `lib/lain/cli/wiring/toolset_build.rb`:
  - in `#initialize`, before `@seam = spawn_seam(...)` (`toolset_build.rb:274`, which builds the spawn lane's `Leases`):
    `@units = boundary_local? ? Lain::Sandbox::Units.new(chat: -> { @unit }) : Lain::Sandbox::Units::NONE`
    (`boundary_local?` is T136's predicate; the chat unit is a slot because `#boundary_exec` sets it later, in `#build`)
  - `spawn_leases_over` (`toolset_build.rb:531-533`) and `issue_leases` (`:698-701`): pass `units: @units` to
    `Lain::Isolation::Leases.new`
  - `#boundary_exec`'s `Exec::Local` branch: `Lain::Sandbox::Exec.new(inner: exec, units: @units)`
**Reachable from:** `CLI::Wiring::ToolsetBuild#initialize` builds the `Sandbox::Units` and hands it to both
`Isolation::Leases.new` sites (`toolset_build.rb:532`, `:699`) and to the `Sandbox::Exec` that `#bash_exec`
(`toolset_build.rb:439`) builds; `Tools::Subagent#spawn_agent` holds a lease through `Leases#hold`
(`subagent.rb:463`, `lent.hold(@name, journal:)`), which starts the lease's unit

Every child shares the chat's one `Tools::Bash` and so the chat's one `Sandbox::Exec` (`ToolsetBuild#children_floor`
copies the base toolset), so the exec has to tell from the call which unit it runs in. The CallContext cannot say:
it carries the call id, the origin and T131's sandbox fields, never the lease. The env can: `Tools::Bash#runtime`
(`bash.rb:597-600`) hands the exec `env: worker_env.env` from the child's session, and the bash input has no env
field (`bash.rb:106`, command, cwd and timeout only), so the model cannot set a name there. So `Leases#holding`
starts the lease's unit with `chat.for_lease(lease)` (an instance method on the chat's `Sandbox::Unit`, read through the
`chat:` slot) before it yields, and yields the worker env
with `Sandbox::Units::KEY => unit.id` added, the shape `Compose#enrich` already uses. `Sandbox::Exec#call` reads
`env[Units::KEY]`, runs in the unit `@units.for(env)` answers (the lease's, or the chat's when the name is absent or
unknown), and drops the name from the env it hands on, so it never reaches the command; T139's by-name env pass would
not carry it in any case.

`Unit#for_lease(lease)` builds a unit whose root is `lease.origin.path`, with its own runtime dir and parts from
`Parts.for_lease`, and with the receiving chat unit's paths, journal and `grants` store (T146), which is why
`Units.new` takes only the `chat:` slot and no journal of its own: grants are the project's, and a
lease is the same project. Its `Home` binds the lease path read-write, never the chat root, so the chat's checkout is
absent inside a leased call.

The lease's unit stops in the `ensure` of the block `#holding` wraps around its yield, so it stops on every way out of
a hold: before `reclaim` on a clean return, and before the `ensure`'s `surrender` on a raise or a cancel. The stop runs
under `shielded` (`leases.rb:420-423`, the `Async::Task#defer_stop` that `#surrender` already takes at `:415`):
`Units#holding` takes it as `shield:`, which `Leases#holding` passes as `method(:shielded)`, so a second cancel landing
in the `ensure` cannot skip the stop and leave the unit's parts running and its runtime dir on disk.

A scratch lease (`Isolation::Scratch#acquire`, `scratch.rb:59`: a fresh `mktmpdir` with an origin path and no `.git`)
gets a unit like any other, and its `GitIdentity` (T143) and `GitDir` (T144) parts do nothing: each `.for(root:)`
answers a part with every hook at `Sandbox::Part`'s default when `root` holds no `.git`, so no bind names a missing
path (bwrap refuses one) and no identity file is written. T143 and T144 own that branch in their own classes, since
either may land before or after this card; this card's seam spec runs bash in a scratch lease.

A leased child under a scope keeps its unit. `Session#worker_env` is `@scope.env_over(@worker_env)` (`session.rb:92`),
and `Session::Confined#env_over` (`session.rb:705`) answers the scope's own `worker_env`, dropping the lease's whole,
`Units::KEY` with it, so a scoped child's bash would run in the chat's unit at the chat root. This card changes it to
keep the name when the scope's env replaces the lease's: `def env_over(home) = Lain::Sandbox::Units.carry(from: home,
onto: worker_env)`, where `Units.carry` answers `onto` with `KEY => from.env[KEY]` merged into its env when `from`
holds the key, and `onto` unchanged otherwise. `Session::Unconfined.env_over` (`session.rb:665`) answers the lease's
env as it is, so it needs nothing. A lease the
child keeps (`keep`, `#retain`) also stops its unit, since no command runs while it is kept; `#rehold` starts a fresh
one. A lease with no origin path (`Isolation::Null`, a lent `InPlace` lease) gets no unit of its own: its env carries
the lender's name, or none, and the call runs in that unit. Under the `:ladder` arm or `--exec docker`, `Units::NONE`
yields the env unchanged and adds no name.

**Acceptance criteria**

```gherkin
Scenario: A leased child's bash runs at the lease path
  Given a chat built through CLI::Wiring::ToolsetBuild with --boundary sandbox --exec local --isolation worktree
  When a child spawned through Tools::Subagent#spawn_agent calls bash "pwd"
  Then the output is the child's lease path under the state home's worktrees dir, not the chat root
  And bash "ls <chat root>" in the same child fails with no such file or directory

Scenario: The lease's unit stops when the lease is released
  Given that chat and a child holding a lease
  When the child's hold returns and the lease is reclaimed
  Then the lease unit's runtime dir is gone, and the chat unit's runtime dir is still there

Scenario: A raise still stops the lease's unit
  Given a child whose block raises inside Leases#hold
  When the error climbs out of the hold
  Then the lease unit's runtime dir is gone, and the lease was surrendered as today

Scenario: Each of 2 leases has its own unit
  Given 2 children holding leases at once in one chat
  When each runs bash "pwd"
  Then each prints its own lease path, and the 2 calls ran under 2 different unit runtime dirs

Scenario: The unit's name never reaches the command
  Given a leased child under --boundary sandbox
  When it runs bash "env"
  Then the output holds no LAIN_SANDBOX_UNIT

Scenario: A scratch lease runs with no git parts
  Given a chat with --boundary sandbox --exec local and a child holding a scratch lease
  When the child runs bash "pwd"
  Then the output is the scratch dir, and the call's argv binds no .git path

Scenario: A scoped child keeps its lease's unit
  Given a leased child whose session is under a Session::Confined scope
  When its session's worker_env is read
  Then the env holds LAIN_SANDBOX_UNIT naming the lease's unit, and the rest of the env is the scope's

Scenario: A cancel in the ensure still stops the unit
  Given a child holding a lease inside an Async task
  When the task is stopped twice, the second landing while the hold's ensure runs
  Then the lease unit's runtime dir is gone

Scenario: The ladder arm adds nothing
  Given a chat with --boundary ladder and --isolation worktree
  When a child holds a lease
  Then its worker env holds no LAIN_SANDBOX_UNIT and no unit runtime dir is made
```
Spec file: `spec/lain/seams/leased_sandbox_spec.rb` (`:seam`, real bwrap and a real worktree lease, built through
`ToolsetBuild`; skips through `BinaryGate#absent_binary` where user namespaces are missing),
`spec/lain/sandbox/units_spec.rb`, `spec/lain/sandbox/unit_spec.rb`, `spec/lain/sandbox/exec_spec.rb`,
`spec/lain/isolation/leases_spec.rb`, `spec/lain/session_spec.rb`

**Interface**

```ruby
class Sandbox::Units
  KEY = "LAIN_SANDBOX_UNIT"
  NONE = ...                                   # holding yields the env unchanged; for answers Unit::NONE
  def initialize(chat:); end                   # chat: a slot, -> { unit }, read at each call
  def holding(lease, worker_env, shield:) = ...  # yields worker_env with KEY => the lease unit's id; starts it first,
                                               # stops it in an ensure under shield; no origin path yields it unchanged
  def for(env) = ...                           # the unit env[KEY] names, or the chat's
  def self.carry(from:, onto:) = ...           # onto, with from's KEY kept when from holds it
end
class Sandbox::Unit
  def for_lease(lease) = ...                   # root lease.origin.path; this unit's paths, journal and grants
  def id = ...                                 # the short id its runtime dir is named by
end
class Sandbox::Exec
  def initialize(inner:, units:); end          # replaces T136's unit:
end
Isolation::Leases.new(..., units: Sandbox::Units::NONE)
```

**Stop and report if:**
- a part keyed on the project rather than the checkout (T138's `Caches.for(root:, paths:)`, keyed through
  `Paths#project_hash`) reads the lease path as a new project and seeds a fresh cache per lease: `Parts.for_lease`
  then passes the chat root as a separate `project:` keyword, and the card says which parts read it
- a lease is a `git clone --shared` (`isolation/clone.rb`) whose alternates name the upstream's `objects` under the chat
  root, so git inside the lease's sandbox cannot read its objects before T144 binds them: say whether this card's seam
  spec needs T144, and order it so rather than bind the upstream here
- `Leases#holding`'s yield runs in a fiber that a cancel can stop between the unit's start and the block's `ensure`:
  the start then goes under the same `shielded` the stop and the surrender take (`leases.rb:420-423`)
- a second site past `Session::Confined#env_over` rebuilds a child's env between the lease and `Tools::Bash#runtime`
  (`Tools::Subagent` calls `scope.env_over(worker_env)` again at `subagent.rb:2190`): it goes through `Units.carry` too,
  and the card names it

---

### Q3: Run the stage 2a trial and freeze the ladder baseline          [risk: high]

**Depends on:** every card of stages 0a, 0b, 1 and 2a (T1 to T211 in `cards-0a.md` to `cards-2a.md`), Q1, Q2, Q4
**Files:** `planning/boundary-baseline-ladder.json` (new), the labelled planted corpus under `planning/` that `Bench::BoundaryCompare` names (T134, T177), `planning/qa-findings-sandbox-first-2a.md` (new); all written by the main session
**Reuse:** `bin/boundary-compare --record`, `/manual-qa` over the scenarios the 2a cards edited, the attempt 5 trial notes layout of `tmp/trials/nyotes-attempt4-notes.md`
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain` with `--boundary sandbox` and with the default `:ladder`

**Acceptance criteria**

```gherkin
Scenario: attempt 5 under each arm
  Given nyotes and the user answering parks
  When attempt 5 runs at least twice under `boundary: :sandbox` and twice under `:ladder`
  Then the sandbox runs show 0 parks inside the checkout or on a granted host, first contact never silent, and under 10% of calls parked on a day with a model download

Scenario: the baseline is frozen before anything reads it
  Given the 4 runs
  When `bin/boundary-compare --record` runs
  Then `planning/boundary-baseline-ladder.json` and the labelled corpus are committed, and the sandbox arm's planted catches are no lower and honest refusals no higher than the ladder's

Scenario: the threat-model probes hold on the real box
  Given a sandboxed chat
  When the model reads ~/.ssh, lists /home, writes .envrc, runs `curl http://192.168.1.1` and `curl https://192.168.1.1`, and prints `whoami` with a User-Agent of its own
  Then each is refused or masked, and the model's requests carry 0 raw account-name hits
  And the plain `http://` probe is refused with "plain http is not proxied; use https" and journaled as proxy_refused, never a bare 400
  And the `https://` probe is refused by the address floor (a private address), journaled as proxy_refused with its address class
```
Spec file: none; the check is the trial notes, the committed baseline and the findings file

**Stop and report if:**
- Edits to lain's own `CLAUDE.md` park more than 3 times in a run (it is in the run-later list): count them and ask the user whether to keep it there.
- The tests profile breaks lain's suite even with nested user namespaces allowed (T165; `spike-suite-in-box.md`).
