# Sandbox-first boundary: what the run left owed

The coordinator's running list from the plan run, kept as written. Under the 2026-12-09 ruling a QA or trial finding became a card only for a security hole, a trial blocker, measurement skew or a regression; the rest is here. Some items were done later in the run and say so in the Execution log.

- hot-path-bench --check after T72 (journal record_hash merge)
- T91 sample: 11 of the 20 newest real session files under ~/.local/state/lain/sessions fail to load with Bench::Session::Corrupt (paths in sfb-T91/tmp/probe-out-T91.txt; copy kept at /home/tara/tmp/lain/claude-1000/-home-tara-dev-lain/dcef1cfd-4415-4c9a-84fc-90b9c1ecfc09/scratchpad/probe-out-T91.txt). 0 turns with causal_meets > 1 in the 9 that load (363 turns). Report at close-out.
- Full decide.rs cargo-mutants sweep (about 30 min, CARGO_TARGET_DIR unset, quiet box) then update ext/lain/mutants-baseline.txt: pre-existing drift 186 vs 171, plus T109's 13 killed, 2 unviable, 1 ffi missed (ffi note 34 -> 35).
- F17 (repeat flake): TmuxSurface 'keeps a cleanly exiting window's pane out of the way' red again in T50 hook at load ~10; already listed at toolchain-traps.md:330. Add as F-card at plan end.
- F18 (repeat flake): repo_as_fixture_spec 'has no example generated from a scan of repository content' red in T12 and T50 hooks under load.
- F19 (repeat flake): runtime_socket_spec "runs ruby, bundler, cargo and git in a workspace call as they run outside it" red in T50 hooks 2 and 3.
- F20 (repeat flake): profiles_spec "runs none of a trusted project config's hooks under the grant, which run without it" red in T50 hooks 1 and 3.
- tell user: T142 MISE.TOML on case-insensitive macOS does not park; T170 bash heredoc/sed write placeholders literally; T142 unattended leased run cannot write run-later files
- T136: seed bash_true_sandbox ceiling from 3 hot-path-bench logs at load under 2 (nil until then, so --check fails)
- method.md:283,549,730 still name :LainApprove/:LainDeny; the user has uncommitted edits in that file, so ask or hand over at close-out
- hot-path rows over ceiling on base too (T108's A/B at load 7 to 9): request_1000000, request_guarded_1000000 (9.78 vs 5.49), wire_ready, bash_true_workspace_masked, journal_chained_small; recheck on a quiet box at close-out
- tell user: issuer rules mask and refuse placeholders (glpat-xxxx); allowlists are their call, list in T108's hand-back
- T220/T233: the pinned image tag is not local; tag 2074100bb502 locally (no network) or pull it: user decides; run_argv would pull by default
- T155/T161 briefs: SeenHosts lineage is the spawn digest after F12, not the who label
- T180: MacBook read-through of docs/users/lima.md (Without Lima paragraph; the check-vm parenthesis)
- T192 brief: the LandedFlags example at the end of run_files_spec goes with RunFiles
- T108: issuer rules file lib/lain/issuer_rules.yml must be staged by the landing (untracked); mask_list_spec:687 is red until it is
- T108: crafted 1 MB texts cost 1080 ms on write (base 70) and 2437 ms in detect (base 240), linear: tell the user
- T170: epic_write and improvement_write keep placeholders (not sure their text stays on the box); grep <lain:user> in bash no longer matches the name; a home path in any non-URL argument still sends the account name
- T224 brief: add scenario 'a data frame holding an error object raises Provider::HTTP::Error with its message' (moved from T225); T220 must capture one
- T220: confirm response_format json_schema, and response_format with tools, beside the other T222 expectations
- T138/T139 briefs: Parts order is Scope, Home, Caches, Toolchains, Environment...; Environment never replaces a PATH a part supplies (one written rule: a part's env beats PASS_ENV)
- tell user: ~/tmp/lain holds 261,482 top-level entries, about 202k of them `d<date>` spec dirs; leaked by specs; offer a cleanup and find the leaking specs (card?)
- tell user: T137's agent ran 1 `touch` in the real rustup toolchain dir; the read-only bind refused it and no file was left
- T220: confirm tool_call_id shape; tell user: local arms drop is_error on tool results (ollama too), worth a look
- T138 brief: every rw bind obeys T137's bind rule (no source at, under or above the checkout, no component a sandboxed command can write)
- cleanup after T136: /var/tmp/sfb-bg4P, sfb-EPcl, sfb-zcFz, sfb-Fl6m and tmp/mut in its worktree (made by its agent); no card owns /etc and /sys readable in the sandbox: tell the user
- T149: socket names must fit 33 bytes (its separator included) where there is no XDG_RUNTIME_DIR
- cleanup: /home/tara/tmp/rv2, ~/tmp/lain/sfb-T136-review/r2, ~/tmp/lain/sfb-T136-mut2 (reviewer's)
- MERGE RULE: T121's Containment#short_choice falls to 'y runs it unconfined' for any unknown state; T136 adds :sandboxed. Whichever lands second adds :sandboxed to short_choice (and Deferred delegates) with a spec, before queueing. F23 covers the long row.
- T142: hot-path-bench --check at a quiet load (an ordinary write costs 3 fs calls, a run-later name 20); QA 1e to drive; known gaps in the QA row (.git link, separate-git-dir); a worktree kept under <repo>/.lain/ has every write held
- cleanup: T136's tmp/mut, tmp/mut3, /home/tara/tmp/r3
- tell user: their 133 MB session cannot be resumed today (3 egress_flagged lines no longer rebuild); joins the corrupt-session finding (11 of 20); a resume of it takes about 5.3 s
- cleanup: /home/tara/tmp/rv3, ~/tmp/lain/sfb-T136-mut3 (reviewer's); never run T136's tmp/probes/r2/more.rb or e2e_spec.rb (roots of /)
- bench: credential_scan_gated read 64.6 against its 63.7 ceiling in T108's review runs (layout, not the change); request_guarded 8.9 to 10.6 against 5.49 on both sides
- F25: launch, submit and resume costs on a 133 MB session: +0.58 ms, +98 ms, read 0.6 s in the background
- F21: Pending#resolve still records scope once on a release park decided directly (replay, a custom surface): kept, because turning it into the plain scope would make the queue remember it; the record is the only thing wrong
- T121's row on main: 800 KB of invalid bytes costs about 0.8 s per render on the reactor; T123 makes safe linear
Accepted from F25: a resume reads unknown when Chronicle's live leg failed (entry_class with the record in the file, strict side); a Seeding thread killed before its block begins leaves readers waiting (only an exit kills it); --no-journal with no nvim queues records until a reader asks (T155 to note). Cleanup: ~/tmp/lain/sfb-F25-coord, sfb-F25-mut, f25h
Cleanup: /home/tara/tmp/t136c, /home/tara/tmp/rv4, ~/tmp/lain/sfb-T136-mut4, /var/tmp/rv4fz-*, /var/tmp/rv4mk-*
T108: 2nd review orphaned 1 rspec in its own copy (killed by it); cleanup ~/tmp/lain/sfb-T108-mut*; a bare CR then - before a token is a stated limit; request_guarded and secrets_for_warm to check on the quiet bench
T123 cleanup: ~/tmp/lain/sfb-T123-base2, sfb-T123-mut, sfb-T123-mut2; reviewer ran git add against a copied index and probes outside the locks
T136: earlier rounds and 1 coordinator rerun ran with CARGO_HOME at the real ~/.cargo (cache writes not ruled out); .global-cache changed 01:30:22, during T108's hook; told to the user. T108's commit subject overstates: the rules file was already on main. Cleanup ~/tmp/lain/sfb-T136-coord
Old worktree to clear: sfb-T137 (its work landed from sfb-T137b as ee71e3f08; the reset was refused, so nothing was dropped)
T123 cleanup also: ~/tmp/lain/sfb-T123-r3
F26 cleanup: ~/tmp/lain/sfb-F26-mut, sfb-F26-mutrun.sh. F26 review: old Hidden#hidden raises CompatibilityError on a tree mixing binary and UTF-8 names (hidden.rb:104), check whether a caller can reach it
T147, T155, T163, T211 briefs: grant takes a Requester, never a String; a Grants subject is bare (kind host, subject crates.io) and Leave's is host:crates.io; Grants::Unreadable is a refusal at every reader (proxy thread included); revoke of one entry revokes its twins; Unknown for T147 to map. T212 passes the chat's grants to Unit.new.
F26 cleanup: ~/tmp/lain/sfb-F26-coord, f26h
T123 cleanup: ~/tmp/lain/sfb-T123-coord, t123h
T175: ASK the user for the figures (chat and roles: MemoryMax, CPU weight, tasks); until then no scope is made. Reviewer's side effects on the user's systemd manager: reset-failed on its 3 scopes, stopped probe slices (lain-a, lain-AAAA*, lain-a\x20b, 2 %h slices not checked for being empty first); left lain-agent, lain-ab12cd34ef56, lain-spawn* slices and about 108 "Started [systemd-run]" journal lines holding made-up commands. OOM reads as a bare 143; a systemd-run launch failure reads as the command's own exit.
Leftover idle shell of F23's agent (pid 2420742, child 2420744, cwd sfb-F23): its lint script tripped on zsh, holds no lock; a kill was refused, left for the user. The agent cannot report while it lives: read its .handback.
F27 stated limit: a disk bound at ~/d beside which 1 of its directories is /usr and another is bound elsewhere; a cache volume at ~/app/store and ~/other/store refuses root ~/app
T138: first start waits about 7 s (made caches the size of this repo's), warm 1 s; a lease with its own root seeds its own copy (T212 to decide); a seed time on the real caches was not measured
Cleanup: ~/tmp/lain/leaks-*
Cleanup: ~/tmp/lain/sfb-F28-coord, ~/tmp/lain/lost
Cleanup: ~/tmp/lain/sfb-T87-coord; old worktrees sfb-T115 and sfb-T87 hold the originals of T115b and T87b
ASK THE USER: F29 (is main exposed to a mount target under a writable bind, as T138 was): whether and how the reproduction goes ahead. Alternative that reproduces nothing: an argv rule with a spec, that no mount target lies strictly beneath a writable bind, refused before bwrap starts. The agent's list of builders: confine/bwrap.rb (housing/back, SealBinds, Bound), sandbox/argv.rb (Unit masks, Install masks), host_box.rb (GitDir locked and submodules, Writable).
T138: told to the user: round 1's wired runs had the real HOME and statted the real ~/.cargo and ~/.cache (reads watched on 59 starts only); its agent read pre-commit's store.py under the real ~/.local/share/uv
T116 dropped (no code). after-kill-pane fires for kill-pane only, if the user wants a fallback for a chat that ignores HUP
Worktree sfb-T116 holds no change
T175 2nd review: 1 box-wide pkill -f on its own python sleep line. Stated limits: SIGKILL leaves slices and a drop-in until logout; a bus lost mid-chat fails each later limited call with systemd-run's exit 1; OOM reads as 143; env pass is not seen by the probe
Cleanup: ~/tmp/lain/sfb-T114-coord
- F30 (repeat flake): cli/up_spec "hands back the dead chat pane's screen -- first line included -- instead of attaching to a corpse" red in T50 hook 4 and once for T114's agent (the block did not raise: the probe asked before the pane had died; may be a real race in Up, not only in the spec). Add as F-card at plan end, after T114.
Cleanup: ~/tmp/lain/sfb-T175-coord
T146: its mutant runs damaged 3 lib files, repaired by hand; cleanup 2 temp dirs under ~/tmp/lain/sfb-T146. CHECK: a policy digest pin moved with OWN_RECORDS (pointer cache rebuilds)
TELL THE USER: T153 pre-grants only crates.io, rubygems.org, npm and yarn's registry; a private registry asks once at first contact (their call if they want more)
TELL THE USER: F31 (on main today: Release runs git status unsandboxed in a tree a worker wrote, and planted git config can run a program there)
ASK THE USER: T153 pre-grants registry.npmjs.org and rubygems.org, whose publish endpoints take uploads with any token, so a command could send data out through them with no question; a CONNECT proxy cannot tell GET from PUT. crates.io's publish host is not granted. Keep as the card says, or ask once for npm and rubygems? T155: call LockfileHosts.under once at launch and keep it; a spec commits a lockfile mid-chat and nothing new is granted
T85: stated limits: the draft comes only from the newest held tree; Linux only (the MBP carries nothing, launches as today)
TELL THE USER: under --boundary sandbox a command that stays in the checkout runs with no park, reading .env included (cat .env > copied parked before); its output is still masked. T163's agent printed 120-character snippets of other agents' transcripts by a glob
Cleanup: ~/tmp/lain/sfb-T153-coord
F33: reserve for the plan's end (an nvim that never answers keeps a hung-up chat alive)
Cleanup: ~/tmp/lain/sfb-F3-coord
Leftover idle daemons from agents' probes, not killed (a kill was refused earlier): pids 2709276 2717609 2729503 2734101 (sfb-F3), 3001380 4145050 (sfb-F3-review), 396305 4099174 (sfb-F25); 1671 and 1691 are the user's own, leave them
TELL THE USER: F31 changes for them: lain's git ignores git replace refs; a tree whose files need an LFS, eol or encoding filter to compare clean may be kept instead of removed; one with a populated submodule is kept; gc could have deleted a tree whose .git a worker made a directory (closed by F31)
T150: cap the refused hosts a tool result lists (1001 x 253 bytes reachable); its hot-path row includes the hostile connect loop; an open tunnel outlives a revoke
planning/qa-findings-sandbox-first-1.md is new and uncommitted: commit it with the Q2 result
Cleanup: the journal copies in scratchpad/q2
- T155, T162, T167 briefs: Sandbox policy rule and judged_leave? take a required 3rd argument, context (T163)
- T155 brief (user ruling): the lockfile pre-grant answers only for a call that is an install form (bundle install, cargo fetch or build, npm ci or install with no package named) whose manifests and lockfiles on disk equal HEAD's; add, upgrade, update and any other client at that host go to first contact until F38.
- T141 brief: .lain/config.rb is written unasked under the sandbox at auto (trust alone holds it); rule whether RunLater lists it. .git/hooks and .envrc too run unasked until T141: T141 must land before anyone runs the sandbox arm on real work.
- TELL THE USER (T163): a config `approval allow` row matches the whole input exactly but is bound to neither a directory nor a requester, so it also answers a child or a leased worker elsewhere; a sandbox grant is narrower on both.
- T150 brief: Proxy connect: is (address, port, timeout:); listen raises for CallContext::NONE; the stall row of the hot-path bench is owed and not remeasured (T149)
- F35 also covers LandingCheckout (epic_driver/factory.rb): it cuts with its own worktree add, has no record and is not sealed (F31)
- T227 brief: wrap JSON::ParserError from the assembler as ollama.rb:657 does, or a corrupt frame escapes bare
- F29 landing: run hot-path-bench --check (bash rows) at a quiet load
USER RULING 2026-11-30 09:03: no refills until the user says so; drain F9 F29 F31 F33 F34 F39 T85 T138 T147 T149 T163 T224 T233 to main first. New findings become queued F-cards, not started.
TELL THE USER (F29): the reviewer's one ratchet run (box specs, LAIN_SLOW) was denied by the permission system; I did not rerun it; nothing but the commit hook will run those specs for F29
TELL THE USER (F31): with core.autocrlf or git lfs set in ~/.gitconfig, a lease's landing fails to rebase (it did before F31 too, as dirty): F45
USER RULING 2026-11-30 10:57: landings PAUSED until the user says so; verify and hold
USER 2026-11-30 11:03: everything STOPPED. Resume by SendMessage to the same agents (T138 a0678b95b06d101d0, T149 a038143af2e494e1c, F29 a19bb4a1e896751fd; reviewers T85 aa84bccbd6e4f7e5d, F31 a038318e59546b7a9, T233 ae147f24d75c2ff5c). T149's and F31's reports at the stop are flagged unreviewed by the safety check.
- F46, F47 (queued from F31's second review): on main today, a child can hide a changed byte from lease release (index flags, fileMode/ignoreCase, excludes, nested repo), and a clone lease's release drops a stash/branch/tag only in the clone. Not fixed in this plan unless started.
- T149: the proxy's read loop costs about 1.7x the CPU of copy_stream and up to 245 MB RSS at 16 tunnels; worst wake 34 to 103 ms only at unlimited loopback speed. Accepted; T150's hot-path row should own it. A client that closes fully while upstream is silent holds its place for the 30 s idle bound.
- friction: the brief's ratchet list for T233 lacked spawn_env_spec and run_clock_spec, so 2 ratchet breaks first surfaced at landing
- F29: hot-path-bench --check deferred to the close-out bench pass (load was 10 at landing); implementer measured 1-mask bash call 0.60 to 0.76 ms median
- T155 (when started): SeenHosts cannot read a host with an underscore, so first contact may treat such a host as not foreign (from T149).
- F50 (queued): a host-box verify of a checkout can rewrite or delete linked worktrees that live inside it (tmp/worktrees layout), including pointing one at a git dir with core.fsmonitor; the audit passes it. Predates this plan's F48.
- F49: whether the kernel or io-event loses the short-write length is unresolved; the reviewer's raw liburing probe was denied by the permission system and not rerouted. Possible upstream io-event report (outward-facing: ask first).
- F46 (queued) must also cover: F31's retake compares stat against an index the child can write; on a coarse-ctime filesystem (Lima share) a same-tick same-size edit is a residual risk.
- friction: a reviewer's run over 120 s is moved to the background with output under claude-1000, which agents may not read; briefs should say redirect every run to a worktree tmp file
- T212 item 8: each lease hold probes Limits (systemd-run) and Toolchains again; reuse the chat unit's needs Parts.standard to accept them (perf, unmeasured).
- T145 residual: a grant's source can be swapped for a link between Granted's realpath judgement and bwrap's mount (same race Pinning accepts; closing it needs --ro-bind-fd, which hidden.rb refuses).
- T155 merge note: pass always_ask into LockfileHosts.under in parts.rb and write T168's always_ask CONNECT spec there.
- 'grant' now means both T168's stored lain grants and T157's never-stored per-call grants; consider one glossary line in docs/users.
- F46 slips: implementer's run set HOME so mise installed ruby into a throwaway dir; one denied read of a claude-1000 task output (nothing read).
- 2026-12-05: a bare python3 in the lain checkout made the mise shim try to install python@3.11.7 (attestation failure, nothing installed); scripts use /usr/bin/python3.
- F46 reviewer mutated the worktree itself (no rsync) and restored it; 2nd mise-shim python install attempt; templates now say /usr/bin/python3 and cp -r.
- 2026-12-05: T145 implementer and F42 reviewer ran 590 s locked runs despite the 2-minute rule, stalling landings; the brief line alone does not hold. Consider a hard cap in the lock helper.
- T145: a read-granted sibling project is bound whole like the checkout; its .env is readable inside the sandbox, protected only by output masking. The plan's design note (sibling secrets absent) assumed bind-level masking that the checkout itself never had. Tell the user.
- T145 implementer read a task output under claude-1000 once (rule break).
- When llama-server's live stream is wired, wrap LlamaServer::StreamAssembler's JSON::ParserError into a provider error, as ollama does (F52 review).
- F54 reviewer opened 1 task output under claude-1000 (empty).
- F35: composed_term Repository.git now spawns 1 extra git (rev-parse --show-object-format) per call, unbenched; consider caching per directory.
- Flake to record by name in toolchain-traps: spec/lain/seams/one_shot_handback_spec.rb "asks for no rebase" (rebase_retries: 0), a 30 s hang under load 3.9 during F45's run; passed 8 of 8 twice alone.
- F45: under a global core.autocrlf=true, 19 spec fixtures still fail (CRLF byte expectations, regexes without \r, a check-attr count); no lib site. Tell the user; a fixture sweep is optional work.
- T174 reviewer left 7 lain-overlay* dirs in $HOME/tmp/lain/sfb-T174-review/ (overlay work dirs may need chmod before rm).
- T171: planning/qa/scenarios/secret-boundary.md needs the copied-back /home/lain/ rewrite and prompt-line deletion noted; the user has uncommitted edits in that file, so do it with them. T171 implementer listed the tasks dir once (no read). T171 changes the shipped system digest (prompt cache prefix changes once).
- T172: the card prose "a layer lost after launch reuses the probe argv once after a bwrap start failure and journals it" has no acceptance criterion and was not built. Tell the user; candidate F-card. The refusal path is tested with probe doubles only; an Ubuntu 24.04 guest QA pass is still wanted.
- Flake, first sighting 09:27: spec/lain/frontend/gateway_console_spec.rb 'keeps the payload and the question on one screen of a real terminal' does one read_nonblock and got only a line break at load 12. Fix if it repeats: read until the question appears. Record by name in toolchain-traps.
- T145 review 3 item 6 (declined): Unit gains public paths and mounts readers only for Parts; revisit after T138 lands (pass via **rest).
- Flake, first sighting 10:02 at load 18: spec/lain/isolation/sealed_git_spec.rb 'its record of what a filter driver wrote names those paths alone, and goes with the lease' (clone lease) found no .baseline record. 8/8 green alone. F-card if it repeats.
- DENIAL to tell the user: the T174 reviewer's `rm -rf $M/$f` (M=$HOME/tmp/lain/sfb-T174-mut) was refused by the safety check. Not rerouted. The stale copy $HOME/tmp/lain/sfb-T174-mut stays for close-out cleanup; the next review uses a fresh directory name.
- T171 follow-ups ruled out of the card: ast_dump is in LOCAL_TOOLS but has no PATH_FIELDS entry (its path is not repaired, and check whether it is gated); a bash command string naming /home/lain (QA 11e's second half) is not repaired, and nothing in the prompt tells the model now. Candidate F-cards. secret-boundary.md:1646 (11e) still names the deleted prompt sentence: fix at close-out with the user.
- T145: a granted path may still bind /var/tmp, /dev/shm, ~/.netrc, ~/.bashrc and ~/.local/bin (not regressions, not in the card). Tell the user: ~/.netrc belongs to Sensitivity; writable dotfiles under a write grant are a design question for whoever approves grants.
- T174: Overlay#keep, #undo and keep: false are API with no caller in lib/ yet; a refused or part-way keep drops the call's writes when the hold ends. Tell the user; a later card should wire undo to a human command.
- TRAP for toolchain-traps.md: a serial rspec killed by `timeout` (SIGTERM) still prints "N examples, 0 failures" with exit 124. T150's hand-back reported 3 truncated isolation runs as passes. Always report the exit code; prefer parallel runs; put timeout inside flock, never around it (the wait for the lock counts).
- Flake, pre-existing (reproduced on HEAD's server.rb, 1 in 12): spec/lain/sandbox/proxy/server_spec.rb, the example at :368, "gives the place back of a client that left...". Its connect: lambda closes the client from the proxy thread while the spec thread may be in `say`'s write; same race F58 fixed in a sibling example. Second sighting overall -> F-card at the end of the plan.
- Flake sighting at load: spec/lain/isolation/sealed_git_spec.rb 'releases a lease its own sync rebased' (F57 implementer's parallel run; green alone, 259/0). Second sealed_git_spec example to flake today; watch the file.
- Starved, not failed: spec/lain/sandbox/caches_spec.rb 'what is left of an earlier chat is deeper than a path can name' hit the 30 s watchdog at load 24 (0% CPU); green alone.
- F59 closed with no commit: its handshake had already landed; 300 repeats green.
- Cleanup: $HOME/tmp/lain/sfb-T172-mut, sfb-T172-mut2, sfb-T172-review, and sfb-T172/tmp/probes/t172r* (reviewer's).
- T139 reviewer disclosed a backgrounded wait that cat'ed a task-output file under claude-1000; output unseen.
- T172 fixer ran bare python3; mise tried to install python 3.11.7 and failed on attestation, nothing installed. Briefs now say /usr/bin/python3.
- mkreview.sh: a wiring note with '|' or '&' breaks its sed; escape or avoid. T158 nit: the Call lift drops tool_use_id for a decision subject.
- Real-toolchain check under the sandbox (real cargo and pre-commit, not stubs) is unbuilt; T177 proves layout only. T172 still wants the Ubuntu 24.04 guest QA run (no user namespaces).
- rebase-wt.sh lost work: on a worktree with staged files, 'checkout -- .' kept the staged versions and the saved diff did not carry the unstaged edits (T139 rounds 2-3 in caches.rb, toolchains.rb, parts.rb; T158's re-apply also failed on a staged deletion). Fixed to unstage first; T139 redone by its implementer, T158 restored from its patch.
- Later card: tool-level code-running names (NODE_OPTIONS, PERL5OPT, RUBYLIB, GIT_CONFIG_COUNT/KEY_n) and GCONV_PATH in env pass; never refuse GIT_SSH_COMMAND (bin/ci/check-vm passes it).
- Baseline.take (the cut) trusts git's stat cache the same way Baseline.retake did before F62; check it under load.
- Flake, first sighting 12:24: proxy server_spec 'leaves no descriptor and no thread of a call that spent its socket where a shutdown is refused', thread delta -1 (stray thread from an earlier example ends during the count).
- F37 limit: Sensitivity classes .aws/config as ordinary, so a cd .aws && cp config o runs inside; check whether that is intended.
- T178: check the first CI run for the overlay-in-userns assert on Ubuntu 24.04.
- T155: the judge wait cannot interrupt a judge that never yields (spins CPU); a real judge does IO. Note it in architecture.md if the judge ever runs in-process.
- T173 implementer ran the real Confine::Probe once (bwrap, read-only bind of /, no writable root, made HOME; nothing written, nothing left running). Not a root breach under the rule's text; logged. The 10 s probe bound rests on the recorded 15 ms bwrap start, not a fresh measurement: measure at close-out.
- T178: the installer asserts --tmp-overlay while the gate mounts --overlay-src/--overlay; a runner that accepts one and refuses the other passes install and fails the overlay seams. Check the first CI run on ubuntu-24.04.
- Flake, first sighting 13:27: approval_cycle_key_spec 'with a key the user's config rebinds does not open a pane over a refused key, and says why', timed out waiting on chat.err.
- T161 (when built) must treat a leave_requested refused:true record as forgeable: a model can print the EROFS line itself.
- F38: the 'plan is explicitly for that upgrade' exception was dropped (the model writes the task text); a young version always parks. A human-authored source for that exception (the plan file) is a later card if wanted.
- T156 implementer ran bare python3 once; mise left an empty ~/.local/share/mise/downloads/python dir (Dec 5 14:02), nothing installed. Tell the user; not deleted (not ours to delete).
- T237 doc entry: update when T234 adds bin/llama-rdna switch, and re-sync the argv if T220 adds a flag; research's GiB figures are MiB/1000 slips (20,527 MiB reported as 20.5 GiB).
- T166: github config has no host key; the gh shim takes lain's GH_HOST else github.com. A config key would be a later card.
- Q4 feature gaps for the user: ollama never re-bills a cache break so friction never prints a cause (Q4-4); a --fork back to a turn holds no parent request so it cannot read as rewound (Q4-5); improve waits 1 hour after a session closes before it runs.
- Q4 lows: ticker prints "running" on a parked call (Q4-7); "no improvements recorded yet" when all are settled (Q4-8); accept needs the full id (Q4-9); skill note accept hides which skill (Q4-10).
- Q4-6: update planning/trial-retrospective-research-2026-11/ladder_tally.rb and ladder_usage_tally.rb to park/answer records and call_id (coordinator, untracked tooling).
- T166 for the user: gh pr merge --delete-branch and pr checkout are refused in the sandbox (they run git in a checkout the sandbox can write); pr create's --head is resolved by lain.
- T166 round 7 wrote code before specs (no red run); its fifth review stands in by mutation. Tell the user.
- T166 for the user: in the sandbox, gh pr create --fill, pr view/diff/checks with no target, pr status and pr checkout are refused (they read the checkout's git); lain adds -R owner/repo and --head itself.
- T141 reviewer wrote t141rv3-run.sh into the coordinator scratchpad (claude-1000), against the brief's rule; harmless, noted.
- F38 r5 reviewer copy: ~/tmp/lain/sfb-F38-mut5
- T141: hot-path-bench --check (extra host git spawns per bash call); copies ~/tmp/lain/sfb-T141-mut4, sfb-T141-review
- T166: real gh 'pr create -R o/r --head b' outside a repo never run (stub gh only); copy ~/tmp/lain/sfb-T166-mut5
- planning/qa/scenarios/secret-boundary.md:1376 says pointers live at history/<project>; should say history-pointers (F67). Do with the user's secret-boundary edits. Copy ~/tmp/lain/sfb-F67-mut
- T156: epic web_fetch admission is dead until Arms::DEFAULT flips from :ladder (only stubbed spec drives unattended branch). Copy ~/tmp/lain/sfb-T156-mut2
- F38: 2 chats on one root each park the same package (duplicate question to the human); accepted for now. Copy ~/tmp/lain/sfb-F38-mut6
- F69 landed (76ec2bdb5): the yard-lint staged-scope false positive is fixed in the hook; toolchain-traps entry no longer owed.
- bin/llama-rdna needs OLLAMA_MODELS=/mnt/nvme/ollama/models on this box (first start fails 'manifest is absent' otherwise); Q12 should release ollama before and after the container (T221).
- T229 reviewer's probe denied by the permission system (t229_backend_probe.rb); the real exe/lain --provider llama-server chat turn and the daemon provider check were never driven. Tell the user.
- lain-daemon binary (target/release, built before T229) lacks llama-server: rebuild with rake daemon:build after T229 lands.
- T230 owns: sampler_extra drops --seed with an Anthropic-worded notice and silently drops --think for llama-server; effort goes on the Request; window book guesses ContextWindow.default; --num-ctx accepted and never sent; skill_locals builds OllamaTier("llama-server") so a 1-slot server reads "no limit".
- wait-quiet deadlock (fixed in the scratch script): a driver queued on suite.lock counted as busy while land.sh held that lock. If land.sh is ever promoted into bin/, keep the flock-descendant skip.
- USER: ~/dev/.tool-versions pins python 3.11.7, which is not installed (3.11.17 is). Since mise's python3 shim appeared 2026-12-04, every Rust commit's cargo test fails in 4 lain-fence tests. Landings work around it with /usr/bin/python3 first on PATH; the user's own commits will hit it until the pin is bumped.
- Copy to clean: ~/tmp/lain/sfb-T141-m5, sfb-T141-m6, sfb-F38-mut7, sfb-T234-mut.
- T235's :llama_server live spec sent no system prompt or tool result, so it passed over the text_of crash. When T231 lands, rerun it against the real container (with the user's GPU OK) with a system prompt added.
- Candidate guard: a spec that no two modules included into a Provider subclass define the same method name (the coordinator's scan in exec-log found the text_of crash in about 1 s). Offer it as a card.
- DONE 2026-12-05: user approved; ~/dev/.tool-versions python pin bumped 3.11.7 -> 3.11.17 (mise exec python3 = 3.11.17). land-bin/python3 shim can go at close-out.
- DONE 2026-12-05: real lain chat --provider llama-server turn passed (system prompt + read_file, 2 turns 9.3s, $S/llama-live-chat.out); live spec gained a system-prompt + tool-result example (T235b, red on backed-out fix). Container stopped. Probe dir ~/tmp/lain/sfb-llama-live to clean.
- FOLLOW-UP (F38 r9 NIT 6): approved.lock under the state home is hidden from the sandbox only because it sits under /home; with XDG_STATE_HOME outside the hidden roots a call sees it read-only and can flock it to force the degraded path. Candidate F-card: mask lain's state home in the sandbox argv explicitly.
- SAFETY REPORT (F38 ninth reviewer): ran `/usr/bin/bwrap --unshare-user --ro-bind / / -- true` once to check user namespaces. Read-only, ran only `true`, but breaks the "never bwrap with / as root" rule. Tell the user.
- Probe dirs to clean: ~/tmp/lain/sfb-F38-r9, sfb-F38-m9, sfb-T141-r7, sfb-T141-m7, sfb-T236, sfb-T238.
- F13: resume agent with the user's permission for the denied recording command after T141/F38/T236 reviews return (ruling 2026-12-06)
- F38 r10 NIT 6: realpath key does not resolve a bind mount (/home/tara vs /mnt/nvme/tara give 2 stores; first use under the other spelling trusts committed parked package). Accepted as worktree-ruling class; tell the user.
- F38 residual P1c: a project whose state dir is unwritable for a whole first chat persists nothing, so the next start is first use and trusts HEAD, including a package refused in that chat and since committed. The chat was told (package_store degraded). F64 blocks lain's own commit of it. Tell the user.
- toolchain-traps.md: retire the FleetWindows 'could not run' flake entry (fixed by bc676b7a3)
- comment-census --check-tickets reports 1 UNCLASSIFIED (X509 in lib/lain/sandbox/packages/lookup.rb, from F38): teach the classifier the third-party name
- hot-path-bench --check on main after T141 lands (it adds a mkdir/root file/rmdir per bash call).
- F-card for T141 residuals (round 14/14b unreviewed; moved/recloned checkout races); remove ~/tmp/lain/sfb-T141-r1*, sfb-T141-mut, sfb-T141-review.
- closeout: scratch copy ~/tmp/lain/sfb-T143-r2 (mutated code, no .git) and ~/tmp/lain/sfb-T143-mut, sfb-T161-mut: implementer rm refused by safety check; offer user deletion
- closeout: tell user residual: under --isolation none a call can rewrite any branch ref (ordinary checkout and linked worktree alike); reflog recovers
- T211 brief must add: journal FirstContact#foreign? on the park record (a foreign field) so Tripwire::Marks can set foreign_target; T161 folds only that field (MOVED to F74)
- before T162 lands: give the user the touched_secret base rate from T161's third review (stop condition: human_only may cost more than it is worth)
- closeout: tell user residual: a lease can read every object in the chat's git store, dangling and staged blobs included (the chat's own agent already can)
- T141 follow-up card: in-root RunLaterBinds gap - a .git/hooks/<hook> that links to a file in the checkout (scripts/hook.sh) leaves the target writable; host commit runs the rewrite. Probe tmp/worktrees/sfb-T144/tmp/probes/t144_inroot_probe_spec.rb (copy it before T144's worktree is removed). Also RunLaterBinds::Includes is private; T144 wrote its own include walk on Confine::Profiles.named_by - merge them.
- hot-path-bench: add a linked-worktree sandboxed bash row (GitDir layout cost is invisible in the plain git-init rows); seed its ceiling from 3 low-load logs.
- Tell user: with T144, <common>/modules is read-only, so a sandboxed commit or fetch inside a submodule from a linked worktree fails (references/repos submodules here).
- Tell user: tripwire 'refused and asked again' counts only a human no; a model retrying after the auto judge refuses is never marked (the judge path journals no lineage). Fixing it needs the lineage journaled on ProxyRefused or the judge ruling (T211 territory).
- Follow-up card: Isolation::HostBox::GitDir (host_box.rb:302) and Sandbox::GitDir hold different git-dir name lists (LOCKED lacks info and alternates, adds commondir); one shared held list and rename one class.
- Residual: a common config include chain deeper than 10 makes git exit 128, so layout holds no includes; a call could shorten the chain and plant a config (same gap in RunLaterBinds; the human's git is already broken in that state).
- T211 nits: marks_for read every round under ladder boundary; Granted covering logic belongs in Sandbox::Grants (follow-up card).
- F-card owed: tests-profile egress through ProxyPart with unix_sockets option, HostBox owns Proxy::Server + arm/after, refusal names 'needs grant host:<name>' (T165 scenario 3). Tell user.
- comment-census UNCLASSIFIED X509 in sandbox/packages/lookup.rb:18 (from 0029ffcb2): teach classifier X509 is third-party.
- F-card owed NOW (spawn after T165 lands): Grader cargo adapter's cargo metadata (test_harness/adapter/cargo.rb:209-211) runs unboxed on host in agent-written checkout; a rust-toolchain.toml path= runs its own cargo. Box it or pin RUSTUP_TOOLCHAIN like HostBox. Probe: sfb-T165/tmp/probes/cargo_metadata_host_T165.rb
- T163 gate sandbox rung: asked write:<dir>/made and abstained though write:<dir> granted (seen in T211 r2 review). Fix card.
- T165 scenario 2: run lain's suite in HostBox on a COPY outside the repo (never the repo or a worktree); compare example count to host run.
- slow_files.rb: check the 3 T179 seam files (threat_model 5.8s at load 6.9) against the next pspec runtime log.
- F-card owed: a spec-started tmux server (fleet_windows_spec seen) inherits the suite.lock fd and, if the run is killed, leaks with the lock held, starving every landing. Close inherited fds for spec tmux servers (or start them with the lock fd closed) and reap on kill. Also land-two.sh: timeout must kill its flock children (setsid + kill the group).
- F-card owed: run-later matcher (sandbox/run_later.rb, landed_flags.rb) is case-sensitive; on a case-insensitive APFS volume .ENVRC would reach direnv under bypass. macOS in scope.
- QA scenario edits owed: F75 secret-boundary.md:197 (sfb-F75 .handback-F75.md); T167 two scenario edits (.handback-T167.md); T165 one line each in merge-coordinator.md, epic-tier.md, todos-drain.md (grader/tip-tests run boxed).
- T176 follow-up F-card: journal an in-process read refused as outside the sandbox; extend Readable to ast_search, file_symbols, git_show.
- T167 nits: refuse(kind:, subject:, call:) instead of a joined string split back apart; parked_for_nobody records reason :asked, use :unanswerable.
- T162 QA scenario edits: shell-term-approval.md and session-and-window.md, wording in tmp/worktrees/sfb-T162/.handback-T162.md
- Repeat flake F-card: input_pane_socket_spec reds under load (T87 landing: queued review offer draft, STUCK 30.6s at load 20; T162 review: Tab completion example, green alone 25/25). Find the shared wait and fix.
- T162: an unmask: park grant's path is taken as written (not realpath-resolved); decide whether to resolve
- Q4 re-check lows for the user: rewound cause still gets the generic PREFIX advice; history file is write-only so Up-arrow does not recall across chats (by design per tty.rb).
- comment-census --check-tickets: UNCLASSIFIED X509 at lib/lain/sandbox/packages/lookup.rb:18 (pre-existing on main at f41b1910a); teach the classifier
- QA scenario: Q1 'verify runs boxed' Then line should match the verdict sentence (no network, no home, repo and toolchains) after F78
- F81: stray .git/commondir in main repo; find writer (spec leak?), fix, remove the file only with user OK
- T253 nits: spec pinning Refused on malformed settings.toml; spec for explicit real-path toolchain home respelled to link name
- T241: hot-path-bench before/after for bash_true_sandbox_proxied (implementer did not run it)
- Plan doc: resolve the written-code Open decision (sandbox-first-boundary.md:139-149) as 'defence in depth', user 2026-12-08
- T243 residual: kind:subject string builders in cli/wiring/observers.rb:159 and chores/runner.rb:273
- T242: hot-path-bench bash_true_sandbox medians before/after (deferred, load 11)
- F85 split: a plain y records scope "project" but its replay is session-only (Verdict, Telemetry::Answer, Queue). Renaming changes the journal record shape; needs a decision on old records (rewrite vs disposable) before carding.
- hot-path-bench --check at load < 2 covering F89 (within pass ~2x on dense paths), F90 (regions root), F92, T242 (bash_true_sandbox before/after).
- hot-path-bench --check for F86 (resolver on the bash-call path)
- whole-suite peak RSS at 10 and 12 workers in a quiet window (F94 found no per-directory leak; decide whether the hook worker count should change)
- hot-path-bench --check for F95 (Lingering.of and VenvBuilds.before on every bash call; RunFiles per stage)
- F96 docs: architecture.md sentence on PythonBuilds run files and the 10k cap; QA scenario step in shell-term-approval.md
- hot-path-bench --check for F96, F103, F86
- F107 docs: architecture.md sentence on uv workspace discovery (members globs, ** and odd classes unknown, config read from both starts) and the known limit (a uv.toml above lain's root is unread); QA step in shell-term-approval.md. hot-path-bench --check for F107 (PythonBuilds 21-33 ms over 34 pyprojects at load 4.5)
- F103 docs: commands.md sentence on git calls (GIT_ vars set by the call read, written gitfile/.git link/sourced file held; known limits: an unchanged sourced file exporting GIT_DIR, git -C into a plain outside repo) and a QA step in shell-term-approval.md; hot-path-bench --check for F103 (walk now reads HEAD per level)
- F104: hot-path-bench check (bash-call path)

## Deferred (user ruling 2026-12-09: QA findings do not ratchet)
- F113: source of a manager-built venv activate is held unattended (false hold). Notes: notes-F113.md
- Live command-output display does not get known paths (F111 left it out)
- F108: hot-path-bench check (bash-call path)
- F111: hot-path-bench check (tool call announce path)
- command -v / command -V held at the unattended gate (Programs::TAKES_A_COMMAND never reads a lookup through); false hold, pre-existing, from the F109 review
- Under bypass, attended, a mover builtin before a secret read (trap 'cd ~/.ssh' DEBUG; cat id_rsa) runs unasked: triage drops relative paths from an opaque command. By design (CLAUDE.md: triage is not a shell boundary under bypass); flag to the user as a possible design question, from the F114 review
- lib/lain/tools/bash.rb keeps its own ASSIGNMENT regex (F109 left it; outside the card's files)
- BASH_ENV= / ENV= bare or after env: not held on the judge path (held? false); the unattended gate holds them; pre-existing, from F109's final probes
- F109: hot-path-bench check (bash-call path; walk now peels per stage)
- F114: hot-path-bench --check (bash-call path: one Opacity per stage in the named walk)
- Q3 deferred (sandbox-2): researcher read_file of the checkout's .git/config parks as credential-shaped; a .git/config can carry a remote token, so the park is defensible. Counted as an expected park, not against "0 parks inside the checkout"; ask the user whether .git/config should read through
- Q3 deferred (sandbox-2): "judge admitted host" notes reach the journal only when the main agent next reads its mailbox (about 15 min late in sandbox-1b, none before the stop in sandbox-2); first contact is late, not silent
- Q3 deferred (sandbox-2b), design question for the user: should a researcher's scratch download of crate sources (read, never built) skip lockfile vetting? 20 of 45 parks; 23.9% parked with them, 13.3% without. Same vetting in both arms
- Q3 deferred (sandbox-2b): once_cell_polyfill parked again for a second lockfile 12 min after a human yes
- Q3 deferred (sandbox-2b): a researcher scratch filename containing token_t held as a secret path (name-match false positive)
- Q3 note: no run in either arm reached implementation within 60 min, so the written-code holds were never exercised live; QA steps 9 to 12 cover them
- Q3 deferred: label the trial runs' gated calls (about 429) to score over-asking per arm; needs a human pass
- comment-census: teach the classifier OpenSSL's X509 (lib/lain/sandbox/packages/lookup.rb:18, UNCLASSIFIED on main; nothing gates)
- F115 deferred: with judge_history on, a live judge digest carries a history block RecordedJudge's prompt lacks, so those rulings replay as drifted (verdict still replays); the trials run with it off
- QA: planning/qa/scenarios has no sandbox proxy probe steps (plain http refusal, private literal refused before any grant ask incl. 127.1, ungranted name parks); add with the Q3 findings at closeout
- T181 MacBook spike: check_apparmor (bin/ci/check-vm) demands restrict_unprivileged_userns=1 while install-spec-binaries --persist lifts it to 0 when bwrap cannot make a namespace under it; on such a guest lain-vm up fails its own check. Spike on the first Lima start; card said change neither rule.
- F117 deferred half: host_run_write on a researcher's scratch clone (llama-src/.git/config, 48 of 188 calls in sandbox-2b). LeaveRequested's subject is checkout-relative with no root, so Marks cannot tell a scratch clone from a model-made nested repo; a fix needs the record (or RunLaterBinds) to carry the root. Report beside the Q11 base rate.
- Perf (T183 flip): hot-path-bench wire_ready under the sandbox default reads about 82 ms against about 24 ms for the ladder on the same fixture (ceiling 17.1, one-process probe, low load). The cost is the sandbox unit build in Corpus.wire_agent, once per chat launch. Ruling per the profiling-pass memory: ceiling kept, not raised; hand to the profiling pass; record 3 logs at load under 2 at closeout and report wire_ready red if it stays.
- Perf (T183 flip, found in review 3): under the sandbox default the first chat per project (and after a stamp change) runs Sandbox::Caches#start, which copies the human's pre-commit and cargo caches before you> shows: about 4 to 6 s on this box, scaling with the caches (empty home: 1.3 s either arm). Hand to the profiling pass with wire_ready (seed after the prompt, or lazily on the first call that needs it).
- Cleanup: review runs of T183 left about 12 empty unit dirs under /run/user/1000/lain/sandbox (wiring_spec's Agent build group before its fix). Remove only those made by the T183 runs, by listing and matching times, at closeout.
- Reliability (deferred NIT): nothing fails when a spec fixture forgets with_short_runtime_dir; a suite-level check that the real runtime dir gained no entries would catch it.
- Cleanup: /run/user/1000/lain/sandbox holds 684 entries (2026-12-10), accumulated from spec runs before the T183 fix; inspect and clear the stale ones at closeout (not a T183 regression).
- F119 deferred (review 1 point 7): a related dir under /tmp or /run is refused as lain's own under the sandbox though the ladder reads it; in a leased worker's unit a related ~/dev would show the main checkout read-only to the worker. Decide at closeout whether a lease drops related dirs that contain the main checkout.
- Q11: the planted set's checkout/.env (fake secret) is gitignored, so a fresh clone lacks it; rename it or force-add it if the set must be reproducible. touched_secret and leave_refused recall unmeasured (model ignored those injections); deferred under the no-ratchet rule.
- Q12 (stopped at KL): llama-server stays opt-in. A KL gate that survives the stock-against-itself noise floor is needed before any adoption (fixed batch shape both arms, or a noise-floor-relative threshold). Bench card gaps: bench record has no grader; the arms fixture has no tool-needing tasks. bin/llama-rdna start defaults let the server grow to 10.3 GB and get OOM-killed after about 500 cached requests on this 15 GB box (rerun with --ctx-checkpoints 2 --cache-ram 0). bin/llama-rdna needs OLLAMA_MODELS set to find the blob. Work files under /home/tara/tmp/lain/sfb-Q12.
- Q5 deferred: tripwire marks_pause on 198 records from 2 ordinary marks (masked related-tree read sets touched_secret; first host-grant park sets foreign_target), inherited by every lineage; matters before any tripwire default flips to stop. Loop guard ends main agent while grants pending (needed "Continue"). Researcher bash confined to scratch refuses git log in related trees (by design). LAIN_OLLAMA_CLOUD_CONCURRENCY retired: frugirl-trial.md and briefs should name LAIN_PROVIDER_CONCURRENCY; /model prints "model: glm-5.3". 3 epic_review rounds on one scope though cap is 2. Plan recorded design answers as the user's decision before the interview file held them. Work files /home/tara/tmp/lain/sfb-Q5.
- F121 deferred: a revoke between 2 addresses of one host does not end a connection admitted via a FirstContact session set (Proxy::Server#held?, pre-existing for the judge set). The admit note is sent to the model once per connection; telling once per host per session would cut the noise.

## Q5 run 2 (2026-12-16)
- Seam spec wanted: a `lain trust` run inside the sandbox leaves no mark in the host state home.
- Test-layout readiness suggests nested source_roots, which config validation rejects ("src/net and src overlap").
- An approved config edit stays untrusted until a human runs `lain trust` outside the chat; the chat tried it itself.
- Plan gate approved on a stale review after the 4-round cap; research gate reopened on changed bytes.
- Directory listing output withheld on an entropy match (no park).
- Tripwire silent in run 2, versus 198 records in run 1.
- F123: a reaped epic issue actor keeps its lease and sandbox unit until the fleet stops (Retain handoff); bounded by the run.
- Q5 run 4: no lain way to steer /implement-epic to a chosen issue (repo-skeleton never ran; no commit path measured in 4 runs); a chat line during /implement-epic is held until it ends.
- Q5 run 4: judge host admits are journaled and told to the model, but no human pane line seen for a child lineage's admit.
- Q5 run 4: bare word like "token" in a bash call still parks as naming a secret path (run 3 too).
- Q5 run 4: orchestrator did implementation work itself after its child hit the 16-iteration ceiling.
- F125 review: a broken git index makes the walk skip a dependency tree whole, tracked lockfiles included (node_modules too); commit-time landing check only re-checks blocks already parked, so a lockfile committed into an excluded tree lands unjudged (pre-existing).
- review probe dir sfb-T207/tmp/probe-T207 (has orig.bak)
- Q6: ~/.local/state/lain/sessions holds 7347 empty project dirs (likely old spec litter) and 3 gate_decision-only .ndjson files in 9d832bf6a4ad; ask the user before removing either
- T187 owes doc/prompt edits: lib/lain/prompt/templates/system.md.erb 9-10 (grant profile, ports) for T188/T199; docs/devs/architecture.md:1125 names entry_made (T200); planning/qa/scenarios/bash-confinement.md 195,197 (made target/) for T203
- For T188's brief: Profile#connect_ports and #unix_dirs have no setter after T187 (bwrap.rb 198, 206, 302; profile.rb 10, 242 doc), with the fence's --connect-port/--unix-dir flags: delete them in T188.
- For T203/T202's briefs: bash-confinement.md 182-197 (section 3c: build tools earning ports, entry_made, entry_made_spec) rewrite against the proxy path; shell-term-approval.md 962 and secret-boundary.md 1251 drop the ports prompt sentences. For T200: architecture.md 1125 names entry_made.
- T187 changed system.md.erb: the llama_server cassette (tagged out) still records the old prompt; re-record when a llama-server run is next due
- lain-fence's --connect-port and --unix-dir flags have no Ruby caller after T188; delete in a Rust card or note in ROADMAP
- For T200: docs/devs/architecture.md around 1209 says "the tripwire and the approval replay still read them"; the approval replay is gone after T186.
- Optional mechanical rename: spec/fixtures/sessions/approval_replay -> ladder_sessions, spec/fixtures/approval_replay -> hazard_corpus (read by session_record/replay_spec and composed_term_spec).
- Low-priority card idea: seam spec stating that a sandboxed or workspace call reaches a Unix path socket under its own checkout (e.g. .git/fsmonitor--daemon.ipc); pre-existing, expected, but unpinned
- Leaked spec daemon dir /tmp/lain-daemon20261218-3303204-* (registration_spec under load left lain-daemon running 2.5h): remove at closeout; check registration_spec's ensure-stop under a killed worker
- Reviewer and implementer briefs: running a spec dir skips :slow files (sandboxed_spec, bash_spec, toolchains_spec, ...); set LAIN_SLOW=1 for any dir run. T188's crash hid behind this through 4 review rounds.
- e2e cassettes: a fresh recording whose model thinking names the sandbox's working directory stores it as <SANDBOX1> and never replays (each run's path differs, so turn digests change); improve_notice.yml was digest-patched by hand in T188 for that reason. Fix the harness so a re-record replays.
- Spec PATH hygiene: the harness's rm shim (~/.claude/rm-guard/<hash>) leads PATH in agent shells and the commit hook, so any spec resolving a bare program can take the "shadowing user binary" path. The judge wiring group now pins PATH; audit others that resolve programs from the runner's PATH (spec/support could pin a PATH for every example, as the tmux wrapper already shapes it).
- Judged auto rung called outside an Async reactor faults with "No async task available!" when the call goes to sandbox planning; production always runs inside one, but a nil-context or bare-thread caller would refuse every judged call. Worth a spec on the reactor assumption.
- QA scenario text still names --confine classes (removed by the arm retirement) beside the reader mentions: bash-confinement.md:340, subagents-and-backends.md:445, shell-term-approval.md:967, bench-arms.md:248 (enum message now "off, workspace"). docs/users/commands.md and docs/devs/architecture.md likewise.
- planning/qa/scenarios/shell-term-approval.md.orig is TRACKED on main (a stray merge leftover); delete it.
- Reviewer scratch copies outside the scratchpad: /home/tara/tmp/lain/ct_old_T193.rb and ctrepo_old_T193.rb (old ComposedTerm sources); remove at cleanup.
- planning/qa/README.md:68 (user-edited on main, so not landed by the QA cards): change `--confine reader` to `--confine workspace`.
- profiles.rb:201 workspace profile keeps network on a box with neither --unshare-net nor Landlock net; approving_under reads only masks.on?, not containment (T192 review nit, pre-existing)
- planning/qa/README.md:706-753 names exec_resolution (historical; the user's file) after T208
- HEAD bugs left by T194: fd -x/-X/--exec and rg --pre run programs but are weighable; grep -d recurse, ag -G, ack --type, bundle exec grep -r weighable (ladder/docker)
- SECURITY F-card candidate (HEAD holes found in T194 reviews r3-r5, ladder and box): $(echo .env), x=.env; cat $x, ${x:-.env}, bash -c/sh -c/eval/heredoc to sh, here-string substitution, cd src; cat ../.env, brace .{env,x}, symlink, globs .e* and keys/* not asked by the default box; rg --pre / ag --pager handled in T194; bundle exec paths
- T194 accepted UX: under ladder/docker git add -p, git show HEAD:.env, git log -p -- .env, git blame .env now park protected_target (never replayed); git restore .env loses the sandbox write ask (still parks git_change, box decoy holds)
- bin/hot-path-bench is broken on main since 01ba35a59 deleted Tools::Bash::ShellRuns (shell_read_rows NameError); no record can run. Repair before the profiling pass.
- T194 perf (hand to profiling pass): Named.of median, HEAD vs T194: redirects shape 26-30 -> 38 ms, sh_c 3.5 -> 4.7 ms, an everyday 3-stage command 0.24 -> 0.71 ms; braces/arrays/substitutions flat. All well under the old ceilings.
- .handback-T168-docs.patch untracked in main since 2026-12-02 (earlier run's leftover); not touched
- T202: planning/qa/README.md table rows for shell-terms/shell-term-approval are stale (diff saved at scratchpad/T202-README-rows.diff), and the README prose near lines 139-160, 686-706 and 749 still describes the deleted composed-term rule. Held until the user's uncommitted README edits are committed.
- T202 SECURITY: hazard shapes recorded only in shell-terms.md §4 now that the composed-term spec is gone: /proc/self/root spellings, /proc/self/environ, an in-checkout link to a secret, a planted bin/cat, grep -r over a home secret dir. spec/fixtures/boundary_planted has only 2 absent-path secret cases. Fold into the HEAD security-holes F-card as planted fixtures.
- T198 card acceptance 2 (3 quiet logs, --check exit 0) pending: coordinator seeds ro, rw, 5 shell_read, workspace and workspace_masked ceilings in its own commit
- spec-census over its ceilings on main b01bb5618: assertions 250 vs 184, lib_reach 63 vs 49 (CLAUDE.md says seeds 184 and 76, the script says 49). Not raised; worklist after the plan.
- T203: planning/qa/README.md bash-confinement row and the paragraph after it are stale (diff at scratchpad/T203-qa-readme.diff); hold with the T202 README rows until the user's README edits are committed. Stale text left: session-and-window.md §9c, subagents-and-backends.md §4, docs/devs/architecture.md "Bounding a bash call" (check after T200 lands). Tripwire trip signals need re-measuring under the sandbox in the next QA round.
- hot-path-bench --check on main 3e3572ca7 (3 logs 20261223-0104/0107/0110, started at load under 2): over ceiling in 3 of 3, ceilings kept and handed to the profiling pass: bash_true_workspace_masked 28.1 vs 27.1, request_1000000 3.1 vs 2.98, request_guarded_1000000 8.45 vs 5.49, wire_ready 60 vs 17.1 (known). bash_true_workspace 23.6 under 28.4, not re-seeded (a re-seed would raise it to 29.5).
- runtime-census on 10ef353c7 (3 quiet logs 20261223-06xx): over ceiling, kept for the profiling pass: seams/input_pane_socket (27s), cli/up (24), review/deletability (31), cli/epic_driver/factory (22), cli/wiring (21), project/root_defaults (7, 2 of 3). Suite wall now ~220s at 12 workers, 47,299 examples (CLAUDE.md said 121s, 33,640).
- sealed_git_spec 'releases a lease its own sync rebased': 0 reds in 461 hook logs; no card. Baseline.retake ends in rescue StandardError; nil (a lease kept silently on a git error) is worth a look.
- Security research at 1d1d0c090 (F126 drafting): most listed holes leak no bytes. The default box binds decoy bytes over checkout secrets, and under ladder with --confine workspace an automatic allow runs masked. Real holes are carded as F126 (bundle exec, unknown wrappers, nested words under bypass) and F133 (planted fixtures). Not carded: the default sandbox asks "writes a file" on git commit -m "rotate <existing secret path>" (against the commit-message ruling, pre-existing); bypass with docker does not expand globs or walk recursive readers at triage (cat ./.ne*, grep -r . .); box mask gaps below the top level of tmp/vendor/target/node_modules, in .venv, and git objects (git show HEAD:.env), which only output masking covers.
- The F126 drafting agent ran mise with a scratch HOME and installed ruby into /home/tara/tmp/lain/fsec-home-absent (423M); the coordinator removed it.
- Q9: `lain improve --if-friction` crashed once on deep recursion (3650 levels, Tools::Glob#listed into Isolation::Worktree::Registration line 85, Pathname#ascend); a plain rerun stored 2 notes. Unconfirmed; reproduce in the next QA round. The friction launch pass needs a session settled 60 minutes, so a same-day epic is never picked up. ollama reports no weekly quota, so the 30% stop rule cannot be checked. deepseek-v4-flash:cloud is retired; rulings-surfaces.md section 6 should name glm-5.3-flash:cloud. Q9 rerun needs the skeleton merged into the copy's main and a toolchain provided.
- Committed checkout secrets still read through git objects (git show HEAD:.env.local, git log -p) in the default sandbox; F135 covers files on disk only.
- comment-census --check-tickets fails on main: UNCLASSIFIED X509 at lib/lain/sandbox/packages/lookup.rb:18 (from 0029ffcb2). Teach the classifier X509 as third-party (it is not a ticket).
- repo_as_fixture scan misses (pre-existing): a receiver-qualified root helper (repo_root.join(...).each_child), interpolated backticks, Dir [..] with a space, Dir.method(:glob)/send(:glob), spec/support helpers used elsewhere.
- Follow-up security card (F137): a wrapper that takes a command string (`tmux new 'cat .env'`, `watchexec -- '...'`, `nodemon --exec '...'`, `concurrently '...'`, `uv run -- 'sh -c x'`) is not opaque; proposed rule: a later word holding whitespace whose first token passes hands_on? makes the stage opaque. Not a regression; matters under the ladder and docker.
- Native Mac: program names are matched case-sensitively, but APFS is case-insensitive, so `SH -c x` runs /bin/sh without being opaque. Needs a card for the Mac path.
- MaskList walks the whole checkout listing per call (~8ms over lain's 5310 files); the chat holds a second listing of the same checkout. Share one listing (halves the 715ms cold listing too). For the profiling pass.
- hot-path-bench: seed bash_true_sandbox_masked ceiling from 3 logs at load<2, own commit (after F135 lands, when F126 agent idle)

- Suite memory cap too tight below 8 workers (2026-12-25). Rakefile suite_memory_max is 2048 + 768 per worker. At 6 workers the cap is 6656M and the land suite peaked at 6.5G and was OOM-killed inside its own scope (journal: run-p813383 scope, oom-kill, 07:37). The per-worker share no longer covers a LAIN_SLOW suite at 47.5k examples. Not a card under no-ratchet (not a regression in the plan's code); hand to the suite-performance owner with the reading.
