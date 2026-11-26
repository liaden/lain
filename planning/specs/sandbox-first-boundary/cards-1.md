# Stage 1: narrow fixes in the ladder

Part of `planning/specs/sandbox-first-boundary.md`. Read that file first: it holds the rules, shared files, rulings and the Execution log for every card here. A dashed node in the graph is a card in another card file or a QA gate.

## Dependency graph

```mermaid
flowchart LR
  T9:::ext
  T15:::ext
  T51:::ext
  T56:::ext
  T67:::ext
  T72:::ext
  T73:::ext
  T76:::ext
  T77:::ext
  T79:::ext
  T94:::ext
  T98:::ext
  T99:::ext
  T15 --> T100
  T9 --> T101
  T100 --> T101
  T67 --> T102
  T77 --> T103
  T103 --> T104
  T104 --> T105
  T106 --> T105
  T103 --> T106
  T104 --> T106
  T107
  T105 --> T108
  T106 --> T108
  T107 --> T108
  T109 --> T108
  T51 --> T109
  T103 --> T109
  T104 --> T109
  T106 --> T109
  T110
  T56 --> T111
  T110 --> T111
  T110 --> T112
  T79 --> T113
  T98 --> T114
  T99 --> T114
  T113 --> T114
  T116 --> T114
  T122 --> T114
  T115
  T98 --> T116
  T99 --> T116
  T115 --> T116
  T122 --> T116
  T117
  T67 --> T118
  T72 --> T118
  T73 --> T118
  T117 --> T118
  T76 --> T119
  T117 --> T119
  T117 --> T120
  T119 --> T120
  T67 --> T121
  T73 --> T121
  T117 --> T121
  T119 --> T121
  T120 --> T121
  T67 --> T122
  T98 --> T122
  T99 --> T122
  T117 --> T122
  T118 --> T123
  T121 --> T123
  T94 --> T124
  T98 --> T124
  T124 --> T125
  T100 --> Q2
  T101 --> Q2
  T102 --> Q2
  T103 --> Q2
  T104 --> Q2
  T105 --> Q2
  T106 --> Q2
  T107 --> Q2
  T108 --> Q2
  T109 --> Q2
  T110 --> Q2
  T111 --> Q2
  T112 --> Q2
  T113 --> Q2
  T114 --> Q2
  T115 --> Q2
  T116 --> Q2
  T117 --> Q2
  T118 --> Q2
  T119 --> Q2
  T120 --> Q2
  T121 --> Q2
  T122 --> Q2
  T123 --> Q2
  T124 --> Q2
  T125 --> Q2
  classDef ext stroke-dasharray: 4 3
```

## Tasks

### T100: Add a capability order to Confine::Profile and a property spec for the tier law          [risk: medium]

**Depends on:** none; also after T15 (they edit the same files; order set at assembly)
**Files:** `lib/lain/confine/profile.rb`, `spec/lain/confine/profile_spec.rb`, `spec/lain/confine/profiles_order_law_spec.rb` (new)
**Reuse:** `Confine::Profile` (a `Data.define`, `profile.rb:9`), `Confine::Profiles#for` and `#unrunnable` (`profiles.rb:188,203`), `Approval::Escalation::Ruling.allow` (`escalation.rb`), the ruling and request builders at the top of `spec/lain/confine/profiles_spec.rb` (`ruling(rung, authority:, builds:)`, `request(...)`), `prop_check` (Gemfile, used in `spec/lain/usage_spec.rb`).
**Shared-file wiring:** none
**Reachable from:** `Confine::Profiles#for`, built by `CLI::Wiring` for every bash call; the new method is read only by the spec in this card and by T101.

**Acceptance criteria**

```gherkin
Scenario: a profile that grants more covers one that grants less
  Given a workspace profile and the same profile with one read dir removed
  When the first is asked whether it covers the second, and the second whether it covers the first
  Then the answers are true and false

Scenario: masks order the other way
  Given 2 profiles equal except that the first masks one more path
  When each is asked whether it covers the other
  Then the one with fewer masks covers the one with more

Scenario: the order is reflexive and transitive over generated profiles
  Given a prop_check generator of profiles built from random subsets of exec dirs, read dirs, write dirs, ports and masks
  When covers? is checked on a profile with itself and on chains of 3
  Then every generated case holds

Scenario: a human's allow never gets less than the unparked tier (the law, over the real Profiles)
  Given a Profiles built through its production constructor with a stub probe that supports private_net and a real tmpdir
  And generated requests over rung (judged, rules, bypass), builds, composed or not, workspace on or off
  When the same request is made once with an automatic allow and once with a human allow
  Then profiles.for(human) covers profiles.for(automatic) for every generated pair, or the spec names the first pair that fails
```
Spec file: `spec/lain/confine/profile_spec.rb` (order), `spec/lain/confine/profiles_order_law_spec.rb` (the law). Show the third and fourth scenarios failing first if HEAD violates them.

**Interface**

```ruby
class Profile
  # @param other [Profile]
  # @return [Boolean] whether this profile lets a call do everything the other does and masks nothing the other shows.
  #   Compared: exec_dirs, exec_files, read_dirs, write_dirs, connect_ports, unix_dirs (superset), masks (subset),
  #   private_net (a profile without it covers one with it), trace (true covers false). Not compared: name, call_tmpdir,
  #   homes, hidden, sealed, tmpfs_bytes, mise_data, ignored_configs, unread, unmasked.
  def covers?(other)
end
```

**Stop and report if:**
- the law spec is green on HEAD for every generated request. The code read at `profiles.rb:222-224` sends a human non-contained allow to `Profile::TRACED` (unconfined, the strongest) and a contained one to `workspace` or `reader.with(private_net: true)`, so the trial's cargo failure may come from `workspace` being off (a nil `@workspace`) or from `unrunnable`/the park in `approval/escalation.rb`, not from the `!ruling.human?` clause. Report the generated cases and do not invent a violation.
- `Profile` has no stable way to compare `unix_dirs` or `masks` (they hold resolved paths): report which fields are lists of strings versus structs before choosing the subset rule.

### T101: Give a human y at least the tier an unparked allow gets          [risk: high]

**Depends on:** T100; also after T9 (they edit the same files; order set at assembly)
**Files:** `lib/lain/confine/profiles.rb`, `spec/lain/confine/profiles_spec.rb`, `spec/lain/confine/profiles_order_law_spec.rb`
**Reuse:** `Profiles#workspace?` (`profiles.rb:222`), `Profiles#contained`, `WORKSPACE_RUNGS` (`profiles.rb:76`), the T100 law spec.
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` builds `Confine::Profiles` and `Sandboxed#call` asks `profiles.for(request)` for every approved bash call, including a parked one a human answered `y`.

**Acceptance criteria**

```gherkin
Scenario: a human y on a cargo call runs where the unparked cargo call runs
  Given a bash call `cargo build` that parked and a human answered y
  And the same call in a chat where the judge allows it unparked
  When Profiles#for is asked for each
  Then the human's profile covers the unparked profile and its unrunnable list for `~/.cargo/bin/cargo` is empty

Scenario: the T100 law holds for every generated request
  Given the generated requests of the T100 law spec
  When the human and the automatic profile are compared
  Then no generated pair fails

Scenario: a human y never gains the network or a mask lift it did not ask for
  Given a human y without network and without secrets on a call that reads secrets
  When Profiles#for is asked
  Then the profile has private_net, the masks of the unparked tier, and no connect_ports beyond a build grant's

Scenario: the phone's y is still refused where lain cannot trace it
  Given --human remote and a call a phone approved
  When Profiles#for and Sandboxed refuse as before
  Then the UNCONFINED refusal text is unchanged
```
Spec file: `spec/lain/confine/profiles_spec.rb` (the first, third and fourth), `spec/lain/confine/profiles_order_law_spec.rb` (the second). The existing examples at `profiles_spec.rb:123,267,1130` assert a human approval is TRACED; keep them green or say in the commit why one changed.

**Stop and report if:**
- the T100 law spec found no violation (this card then has nothing to fix; report and close it).
- the fix needs a change in `approval/escalation.rb` or `exec/sandboxed.rb` beyond one line: that is a different card, and the phone-answered refusal pinned by `spec/lain/exec/sandboxed_spec.rb` and `spec/lain/seams/` must not move.
- `profiles_spec.rb:1130` (`never grants a human's approval or a ComposedTerm read`) must change: that example is the reader tier's tamper guard, and widening a human allow past it needs the main session's decision.

### T102: Never scan a binary as text          [risk: medium]

**Depends on:** none; also after T67 (they edit the same files; order set at assembly)
**Files:** `lib/lain/approval/disclosure.rb`, `spec/lain/approval/disclosure_spec.rb`
**Reuse:** `Disclosure::Binary` (`disclosure.rb:78-100`: `MAGICS`, `of?`, `mostly_binary?`, the printable-runs scan), `Disclosure::Count` with `binary:`, the `BINARY` sentence at `disclosure.rb:43`.
**Shared-file wiring:** none
**Reachable from:** `Approval::Escalation` asks `Disclosure` for a call's executables when it parks a bash call (`approval/escalation.rb`), built in `CLI::Wiring`.

**Acceptance criteria**

```gherkin
Scenario: a cargo-built test binary reports no regions
  Given an ELF file whose printable runs hold rustc path fragments and GL symbols (a 4-line generated fixture, not a copy of any binary)
  When Disclosure counts the executable a call runs
  Then the count has 0 regions, binary true, and the park text says the file is binary and names no region count

Scenario: the same bytes with a trailing secret-shaped line are still caught as text
  Given the same ELF bytes followed by a text block holding an AKIA key id
  When Disclosure counts it
  Then the file is not judged binary and the key id is reported

Scenario: a shell script is scanned as text
  Given a script with a high-entropy literal
  When Disclosure counts it
  Then the region is reported as before
```
Spec file: `spec/lain/approval/disclosure_spec.rb`

**Stop and report if:**
- the trial's "18 sensitive regions" on `.scratch/probe-run/target/debug/build/...` does not come from `Disclosure` at all (the evidence is `ledger-late.md` A4:196): grep which surface counts regions for an exec target (`Approval::Escalation`, `Sensitivity::Ledger`, the bash output mask) and report before editing a surface the evidence does not name.
- removing the printable-runs scan makes `disclosure_spec.rb` examples about "text appended to a binary is found by the runs scan" fail: keep the second scenario's behavior and report.

### T103: Exempt a run of plain path words from the entropy arm          [risk: medium]

**Depends on:** none; also after T77 (they edit the same files; order set at assembly)
**Files:** `lib/lain/sensitivity/entropy.rb`, `spec/lain/sensitivity/entropy_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`, `spec/fixtures/sensitivity/public_corpus.yml`
**Reuse:** `Entropy::WORD_SEGMENT`, `CONTENT_ADDRESSED`, `Decision.rules` in `rust_shapes.rb` (the Ruby constants are translated into the Rust `Decider`, so a new rule is a new constant added to `Decision.rules` there, which makes `rust_shapes.rb` part of this card), the allowlist style of the existing public-corpus rows.
**Shared-file wiring:** none
**Reachable from:** `Sensitivity::Regions.detect`, called by `Sensitivity::TextMask` on every bash result and by the read mask for `read_file`.

**Acceptance criteria**

```gherkin
Scenario: the trial's config line is not masked
  Given the text `source_roots %w[crates/core/src crates/ports/src crates/capture-linux/src]`
  When Regions.detect scans it
  Then it reports 0 regions

Scenario: a URL path of plain words is not masked
  Given the text `https://github.com/rust-lang/rust/blob/master/LICENSE-MIT` inside a LICENSE file
  When Regions.detect scans it
  Then it reports 0 regions

Scenario: a slash-joined run with one random segment is still a secret
  Given `crates/core/Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E/src`
  When Regions.detect scans it
  Then it reports 1 region

Scenario: bash output and read_file agree on the same file
  Given the config line above in a file that is not secret-classified
  When it is read through the bash output mask and through the read mask
  Then neither masks it
```
Spec file: `spec/lain/sensitivity/entropy_spec.rb` (the segment rule), `spec/lain/sensitivity/regions_spec.rb` (the corpus rows and the surface agreement, through `Sensitivity::TextMask`). Add rows to `public_corpus.yml`: 3 clean rows above, 2 near-miss rows that must still be found (a random segment inside a path, a path whose last segment is a 40-char random base64).

**Interface**

```ruby
# entropy.rb: a new constant the Rust decider reads through Decision.rules, named for what it states
PATH_RUN = # a regexp or the existing WORD_SEGMENT applied per `/` segment of a token that also holds `.` host labels
```

**Stop and report if:**
- the line is already clean on HEAD through `Regions.detect` (probe it first): then the trial's mask came from the bash path with `hinted: true` or from a different arm (`TextMask` over the `.lain/config.rb` classification, `Sensitivity::PROJECT_RUBY` with reason `:protected`, per `masking-scope.md` section 2); report which, and do not add a rule for a path that does not run.
- `ext/lain/corpus/detect.ndjson` or `regions.ndjson` records an answer the new rule changes: re-record that row on purpose through `spec/conformance/corpus_generator.rb`, update `ext/lain/corpus/MANIFEST.json` digests, and name each changed label in the commit body.

### T104: Exempt identifier runs (C, C++ and Rust names) from the entropy arm          [risk: medium]

**Depends on:** T103
**Files:** `lib/lain/sensitivity/entropy.rb`, `lib/lain/sensitivity/rust_shapes.rb`, `spec/lain/sensitivity/entropy_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`, `spec/fixtures/sensitivity/public_corpus.yml`
**Reuse:** `Entropy::WORD_SEGMENT`, `REAL_WORD`, `CAMEL_PIECE`, T103's constant, `Decision.rules`.
**Shared-file wiring:** none
**Reachable from:** `Sensitivity::Regions.detect` (bash output mask and read mask), as T103.

Measured at HEAD, read-only, over the whisper-rs 0.16.0 and whisper-rs-sys 0.15.0 sources in `~/.cargo/registry/src` (418 files): 34 files still flag, 572 `high-entropy token` regions, all of them identifiers of the shape below (the sort of text the 20 spike `secrets` answers were for). The 3 classes by count: lowercase snake names with digit groups (`kai_matmul_clamp_f32_qsi8d32p1x8_qsi4c32p4x8_1x4x32_neon_dotprod`), CamelCase and UPPER_SNAKE (`VkPhysicalDeviceShaderBfloat16FeaturesKHR`, `SQ4BIT_KERNEL_COMP_1x8x2_4X8X4`), and bindgen names (`ggml_ftype_GGML_FTYPE_MOSTLY_Q4_0`, `whisper_alignment_heads_preset_WHISPER_AHEADS_N_TOP_MOST`).

**Acceptance criteria**

```gherkin
Scenario: a long snake name with digit groups is not a secret
  Given the text `kai_matmul_clamp_f32_qsi8d32p1x8_qsi4c32p4x8_1x4x32_neon_dotprod`
  When Regions.detect scans it
  Then it reports 0 regions

Scenario: bindgen and Vulkan names are not secrets
  Given `ggml_ftype_GGML_FTYPE_MOSTLY_Q4_0`, `VkPhysicalDeviceShaderBfloat16FeaturesKHR` and `SQ4BIT_KERNEL_COMP_1x8x2_4X8X4`, each on its own line
  When Regions.detect scans them
  Then it reports 0 regions

Scenario: random base62 cut by underscores is still a secret
  Given `Qm9vT2s3x9_ZpL1aBc7Yw2_RtUv5NhGd8E_kJ4mQ6xP`
  When Regions.detect scans it
  Then it reports 1 region

Scenario: a secret hidden as one long unbroken run beside an identifier is still found
  Given `whisper_params_ctx AiNMeWhSal36gt8Sf4y31W79aI4joMeUjxJditW`
  When Regions.detect scans it
  Then it reports 1 region, on the second token only

Scenario: the whisper sources replay clean (local probe, not a committed spec)
  Given the sources under ~/.cargo/registry/src/*/whisper-rs-0* and whisper-rs-sys-0*
  When a throwaway script runs Regions.detect over every file
  Then no file reports a high-entropy token (the implementer states the before and after counts in the commit body)
```
Spec file: `spec/lain/sensitivity/entropy_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`; rows (4 clean, 3 near-miss) in `spec/fixtures/sensitivity/public_corpus.yml`. The probe script lives in the scratchpad, not the repo.

**Interface**

```ruby
# entropy.rb: IDENTIFIER_RUN, judged per `_` piece: a piece is a lowercase word, an ALLCAPS word, a Capitalised word,
# or a short alphanumeric group of at most 8 characters with at most 2 case changes; a run needs at least 3 pieces and
# no piece may mix 3 character classes. Written to be the statement Decision.rules translates.
```

**Stop and report if:**
- a candidate rule lets a near-miss row through (the random underscore-cut base62 above): tighten the piece rule, never loosen the near-miss.
- the hinted corpus (`spec/fixtures/sensitivity/hinted_corpus.yml`) loses a secret it finds today: `regions_spec.rb` fails on a count, and the rule is too wide.
- a detect or regions corpus row changes: handle as T103 says (re-record deliberately, digests, named rows).

### T105: Pin the release-JSON and license-text cases with near-miss rows          [risk: low]

**Depends on:** T104; also after T106 (they edit the same files; order set at assembly)
**Files:** `spec/fixtures/sensitivity/public_corpus.yml`, `spec/lain/sensitivity/regions_spec.rb`, `lib/lain/sensitivity/regions.rb` (only if a row fails)
**Reuse:** the existing rows `a GitHub release listing`, `a pretty-printed GitHub release and review comment`, the 0dba90d85 allowlists (digest hex, `node_id`, `_id`, `$oid`).
**Shared-file wiring:** none
**Reachable from:** `Sensitivity::Regions.detect` (as T103).

This card closes the first group of the 26 false `secrets` answers (6 answers, `jq` and `grep` over public GitHub release JSON and public license text). Measured at HEAD: 1,497 license files in the cargo registry, 3 flag, all on one shape that T103 removes. The release JSON could not be fetched in this planning session.

**Acceptance criteria**

```gherkin
Scenario: a real public release document is clean
  Given the JSON `gh api repos/ggml-org/whisper.cpp/releases/latest` returns (fetched by the implementer, trimmed to 3 assets, committed as a row)
  When Regions.detect scans it
  Then it reports 0 regions

Scenario: the same document with one asset digest replaced by a random 64-char base64 value under `digest` is still found
  Given that row edited
  When Regions.detect scans it
  Then it reports 1 region

Scenario: license text with a copyright URL and a SPDX line is clean
  Given the Apache-2.0 and MIT texts as shipped in a crate (rows)
  When Regions.detect scans them
  Then 0 regions
```
Spec file: `spec/lain/sensitivity/regions_spec.rb`

**Stop and report if:**
- the release JSON row reports regions of a shape other than digest, node id or URL: that shape needs its own allowlist and near-miss row, and is a new card (say which shape, with a value-free description).
- the fetch of the release JSON needs the network and the box has none: commit a hand-built row with the same keys (`digest`, `node_id`, `url`, `browser_download_url`) and say so.

### T106: Add Slack and JWT issuer prefixes to the credential shapes          [risk: medium]

**Depends on:** none; also after T103, T104 (they edit the same files; order set at assembly)
**Files:** `lib/lain/credential_patterns.rb`, `lib/lain/sensitivity/rust_shapes.rb`, `spec/lain/credential_patterns_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`, `spec/lain/sensitivity/rust_shapes_spec.rb`, `ext/lain/corpus/regions.ndjson` and `ext/lain/corpus/MANIFEST.json` (only if the generator needs the rows)
**Reuse:** `CredentialPatterns::ISSUED` (`credential_patterns.rb:128`), `Regions::ISSUER_FIXED` (derives from `ISSUED`, so the Rust `issuer` rule picks the new shapes up with no Rust edit), `RustShapes::LITERALS` (the prefilter table: a shape with no entry runs on every text), `spec/fixtures/sensitivity/hinted_corpus.yml` rows `slack` and `jwt` (`masking-scope.md` c1 rows).
**Shared-file wiring:** none
**Reachable from:** `CredentialPatterns.for(:content)` feeds `Sensitivity::Regions`, and `for(:write)` feeds `Middleware::RefuseSecretWrites` and `Frontend::ApprovalPolicy`'s credential check.

**Acceptance criteria**

```gherkin
Scenario: a bare Slack bot token is found by its prefix
  Given the hinted corpus's slack value
  When Regions.detect scans it with no key name beside it
  Then 1 region is reported with the detector `pattern` and the shape name `slack token`

Scenario: a bare three-part JWT is found by its prefix
  Given the hinted corpus's jwt value (header.payload.signature, header starting eyJ)
  When Regions.detect scans it bare
  Then 1 region is reported, shape `jwt`

Scenario: a header alone and prose are not
  Given the public JWT header constant `eyJhbGciOiJIUzI1NiJ9` alone, and the sentence `see xoxb-style tokens in the docs`
  When Regions.detect scans each
  Then 0 regions

Scenario: a note holding a Slack token is refused on write, a note about JWTs is not
  Given memory_write with the slack value, and with the sentence `a JWT starts with eyJ`
  When RefuseSecretWrites runs
  Then the first is refused under `slack token` and the second is stored

Scenario: the frozen detect answers change only for the 2 re-recorded rows
  Given ext/lain/corpus/detect.ndjson
  When spec/conformance_corpus_spec.rb and cargo test run
  Then every row passes, the labels `hinted bare: slack` and `hinted bare: jwt` are re-recorded with reason pattern, and MANIFEST digests match
```
Spec file: `spec/lain/credential_patterns_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`, `spec/conformance_corpus_spec.rb` (existing, must stay green)

**Interface**

```ruby
# credential_patterns.rb, added to ISSUED:
"slack token" => /(?<![\w-])xox[abposr]-[0-9A-Za-z-]{10,}/
"jwt"         => /(?<![\w-])eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![\w-])/
# rust_shapes.rb LITERALS: "slack token" => %w[xoxa- xoxb- xoxp- xoxo- xoxs- xoxr-], "jwt" => %w[eyJ]
```

**Stop and report if:**
- `RustShapes::Translation` refuses either regexp (it names the first unsupported Onigmo feature): rewrite without that feature, never skip the shape.
- `ext/lain/corpus/detect.ndjson` changes for a row other than the 2 named: a new prefix is over-matching a corpus row; fix the regexp.
- `mutants-baseline.txt` changes (only if Rust source changed; this card should change none).

### T107: Extract gitleaks issuer-prefix rules into a counted data table          [risk: medium]

**Depends on:** none
**Files:** `bin/gitleaks-issuers` (new script), `lib/lain/credential_patterns/issuer_rules.yml` (new data), `spec/lain/credential_patterns/issuer_rules_spec.rb` (new), `spec/fixtures/sensitivity/issuer_corpus.yml` (new)
**Reuse:** the gitleaks config the pre-commit hook already pins (v8.30.1, cached under `~/.cache/pre-commit/*/config/gitleaks.toml`, 222 rules, `oss-deep.md` pick 2), `.gitleaks.toml`, the `toml-rb`-free reader `Ext::TomlTable` (`ext/lain/src/toml_table.rs`) for parsing.
**Shared-file wiring:** none
**Reachable from:** deferred: this card builds the data and its counts; T108 wires it. (Listed in notes as the one data-only card.)

An issuer-prefix rule here is a gitleaks rule that has a `keywords` entry and a regex that begins with a fixed literal prefix and a bounded character class (for example `ghp_`, `glpat-`, `xoxb-`, `AIza`), no lookaround, no entropy gate. The card keeps those and drops the rest (keyword-gated generic rules, the 130 entropy rules, the rules the 5 existing shapes already cover).

**Acceptance criteria**

```gherkin
Scenario: the script emits only prefix rules
  Given the gitleaks config
  When bin/gitleaks-issuers runs
  Then issuer_rules.yml lists each kept rule as {id, prefixes, regex}, every regex starts with one of its prefixes, none has lookaround or an entropy gate

Scenario: every kept rule compiles in lain's dialect
  Given issuer_rules.yml
  When each regex goes through Sensitivity::RustShapes::Translation
  Then none raises Untranslatable (a rule that does raise is listed under `skipped` with its Onigmo feature)

Scenario: hits over the repo and the fixtures are counted before anything is enabled
  Given the committed tree, spec/fixtures/ and the e2e cassettes under spec/fixtures/vcr_cassettes/
  When the script scans them with every kept rule
  Then it writes per-rule hit counts into the yml, and the spec fails if any rule hits a file that is not on a named allowlist of known test tokens

Scenario: each kept rule has one positive and one near-miss row
  Given issuer_corpus.yml
  When the spec replays it through Regions.detect once T108 lands (here: through the rule's own regexp)
  Then the positive matches and the near-miss does not
```
Spec file: `spec/lain/credential_patterns/issuer_rules_spec.rb`

**Interface**

```yaml
# issuer_rules.yml
- id: "gitlab-pat"
  prefixes: ["glpat-"]
  regex: '(?<![\w-])glpat-[0-9A-Za-z_-]{20}(?![\w-])'
  repo_hits: 0
```

**Stop and report if:**
- the gitleaks config is not on the box (pre-commit cache cleared): run `pre-commit run gitleaks --all-files` once to refill it, or stop.
- more than 5 kept rules hit committed fixtures: list them, because enabling them needs allowlist rows first and the count decides whether T108 enables all or a subset.
- a kept rule's regex is not Rust-translatable and more than 10 are skipped: report the count; the main session decides whether to widen `Translation`.

### T108: Wire the counted issuer rules into the credential shapes          [risk: high]

**Depends on:** T106, T107; also after T105, T109 (they edit the same files; order set at assembly)
**Files:** `lib/lain/credential_patterns.rb`, `lib/lain/sensitivity/rust_shapes.rb`, `lib/lain/sensitivity/regions.rb` (if `ISSUER_FIXED` needs the loaded rules), `spec/lain/credential_patterns_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`, `spec/fixtures/sensitivity/issuer_corpus.yml`, `bench/` rows only if `bin/hot-path-bench` has a masking row to refresh
**Reuse:** T107's `issuer_rules.yml`, `ISSUED`, `RustShapes::LITERALS` (the gitleaks `keywords` become the prefilter literals, so a text without the prefix pays no regex), `ISSUER_FIXED`.
**Shared-file wiring:** none
**Reachable from:** `CredentialPatterns.for(:content)` and `for(:write)` as T106.

**Acceptance criteria**

```gherkin
Scenario: an issuer token of a kept rule is masked bare
  Given one positive row per kept rule
  When Regions.detect scans each
  Then 1 region is reported and the shape name is the rule id

Scenario: the near-miss row of each rule is clean
  Given one near-miss per rule (wrong length, glued to a word, in a hyphenated phrase)
  When Regions.detect scans them
  Then 0 regions

Scenario: no committed fixture gains a region
  Given the corpora under spec/fixtures/sensitivity/
  When regions_spec.rb replays them
  Then every count equals what it was before this card, except the rows T106 re-recorded

Scenario: the write side refuses a pasted token and stores prose
  Given memory_write with a kept rule's positive row, and with a sentence that names the issuer
  When RefuseSecretWrites runs
  Then the first is refused and the second stored

Scenario: masking is not slower on text with no prefix
  Given bin/hot-path-bench masking rows
  When `bin/hot-path-bench --check` runs after rake compile
  Then no row is over its ceiling in 2 of 3 logs
```
Spec file: `spec/lain/credential_patterns_spec.rb`, `spec/lain/sensitivity/regions_spec.rb`

**Stop and report if:**
- `bin/hot-path-bench --check` is over a ceiling: raising a ceiling is its own commit (CLAUDE.md), so report the numbers instead.
- the `:write` side now refuses a string an existing spec stores (`spec/lain/credential_patterns_spec.rb:196` list of must-store strings): restrict that rule to `:content` only and say so.
- the data file's load cost shows in boot time (`spec/lain/cli/boot_spec.rb` or the boot probes under `bin/`): load it lazily with the compiled set.

### T109: Move Entropy.hinted? into the Rust decider, batched          [risk: high]

**Depends on:** T103; also after T51, T104, T106 (they edit the same files; order set at assembly)
**Files:** `ext/lain/src/regions/decide.rs`, `lib/lain/sensitivity/entropy.rb`, `lib/lain/sensitivity/literals.rb`, `lib/lain/sensitivity/rust_shapes.rb`, `spec/lain/sensitivity/entropy_spec.rb`, `spec/lain/sensitivity/literals_spec.rb`, `spec/lain/rust/regions_spec.rb`, `ext/lain/mutants-baseline.txt`, `ext/lain/corpus/entropy.ndjson` and `MANIFEST.json` (only to add rows, never to change a recorded answer)
**Reuse:** `Decider#predictable`, `Decider#high`, the `bars` hash in `RustShapes::Decision` (`hinted_length`, `hinted_entropy`, `hinted_hex_entropy` join it) and a `"hinted hex"` entry in `Decision.rules` for `Entropy::HINTED_HEX`, `Ext::Entropy.shannon` (`ext/lain/src/entropy.rs`), `docs/devs/rust-bindings.md` rule 4 and `ext/lain/CLAUDE.md` (read both first).
**Shared-file wiring:** `ext/lain/src/lib.rs`: none expected (the new method registers in `decide.rs`'s own `define`); if `cargo clippy` shows the magnus init must change, hand back the 1-line diff instead of editing it.
**Reachable from:** `Sensitivity::Literals#hinted` (`literals.rb:68`), built by `Exec::ChildEnv` consumers and the egress guard (`Sensitivity::Secrets::Egress`) for every spawn's passed variables.

**Acceptance criteria**

```gherkin
Scenario: a batch of tokens is judged in one call
  Given 40 tokens (the 17 `.hinted?` examples in entropy_spec.rb plus generated ones)
  When Decider#hinted_each(tokens) is asked once
  Then it returns 40 booleans equal to the answers the Ruby Entropy.hinted? gave before this card (frozen as a spec table)

Scenario: the Ruby predicate is gone and Literals asks the batch
  Given a passed variable named DATABASE_URL holding 3 tokens
  When Literals#to_a builds the list
  Then it makes 1 call into the decider, and the tokens kept are the same as before

Scenario: bytes that are not UTF-8 are judged
  Given a token with a high byte
  When it is judged through the batch
  Then it answers false without raising (read_bytes.rs contract)

Scenario: laws
  Given proptest properties in decide.rs
  When cargo test runs
  Then hinted is false for any token with a `/`, for any token shorter than 16, and is monotone in entropy for a fixed class mix

Scenario: the detect corpus is unchanged
  Given ext/lain/corpus/detect.ndjson and entropy.ndjson
  When cargo test and spec/conformance_corpus_spec.rb run
  Then every recorded answer matches with no row changed
```
Spec file: `spec/lain/sensitivity/entropy_spec.rb` (the table, rewritten to call the decider), `spec/lain/sensitivity/literals_spec.rb`, `spec/lain/rust/regions_spec.rb` (its `instance_methods(false)` list at `binding_coverage_spec.rb:74` gains `:hinted_each?`; update that list in this card)

**Interface**

```ruby
# Ext::Regions::Decider
# @param tokens [Array<String>] any encoding, judged over bytes
# @return [Array<Boolean>] one answer per token, in order; the hinted bar of Entropy::HINTED_*
def hinted_each?(tokens)
end
```

**Stop and report if:**
- the batch path is slower than the per-token Ruby for the common case of 0 to 3 tokens: rule 4 of `rust-bindings.md` is about crossing cost, so measure with `bin/hot-path-bench` and report before landing.
- `cargo mutants` (`bundle exec rake rust:mutants`, run with `nice -n 19`, serial) shows counts different from `ext/lain/mutants-baseline.txt`: update the baseline in this commit only if every new mutant is killed or documented unviable; otherwise report.
- `cargo test` is green and `bundle exec rake compile` is not (the `ffi` module is `#[cfg(not(test))]`, see `ext/lain/CLAUDE.md`): always run clippy and compile before believing green.

### T110: Add AddressClass, one classifier with a row table          [risk: low]

**Depends on:** none
**Files:** `lib/lain/address_class.rb` (new), `spec/lain/address_class_spec.rb` (new)
**Reuse:** the `RANGES` table at `lib/lain/tools/web_fetch.rb:127-189` (copy its rows and labels; T111 deletes the original), `IPAddr`. It is `Lain::AddressClass` at `lib/lain/address_class.rb`, not `Lain::Net::AddressClass`: a `Lain::Net` namespace would shadow Ruby's `::Net` for the bare `Net::HTTP` and `Net::ProtocolError` sites in `oracle/secret_read.rb`, `gateway/upstream.rb` and `provider/error_wrapping.rb`.
**Shared-file wiring:** none
**Reachable from:** `Tools::WebFetch::NonRoutable` (`lib/lain/tools/web_fetch.rb:127`, wired by T111) and `Provider::Admission::Endpoint.local?` (`lib/lain/provider/admission/endpoint.rb:102`, wired by T112); stage 2a's egress proxy floor (T148) is the third caller.

Decision (the report suggested Rust): Ruby. `rust-bindings.md` tests 2 and 3 fail (not asymptotically better, not hot per turn), and 2 implementations of one table drift. Rust can read it later through a shared fixture if the daemon needs it.

**Acceptance criteria**

```gherkin
Scenario: every row of the old web_fetch table keeps its refusal text
  Given each cidr in the old RANGES with an address inside it
  When AddressClass.row(address) is asked
  Then the row's label equals the old label (127.0.0.1 loopback, 10.1.2.3 private, 100.64.0.1 carrier-grade NAT, 2002::1 6to4, and the rest)

Scenario: coarse classes
  Given 127.0.0.1, ::1, 0.0.0.0, ::, 10.0.0.1, 192.168.1.1, fc00::1, 169.254.0.1, fe80::1, 100.100.100.200, 168.63.129.16, 192.0.0.192, 224.0.0.1, 8.8.8.8, 2606:4700::1
  When AddressClass.of is asked for each
  Then the answers are loopback, loopback, unspecified, unspecified, private, private, private, link_local, link_local, metadata, metadata, metadata, reserved, public, public

Scenario: a v4-mapped v6 address is classified as its v4 address
  Given ::ffff:127.0.0.1 and ::ffff:10.0.0.1 and ::ffff:8.8.8.8
  When AddressClass.of is asked
  Then loopback, private, public

Scenario: a string that is not an address raises
  Given "localhost"
  When AddressClass.of is asked
  Then ArgumentError is raised (name handling stays the caller's)

Scenario: the table is frozen and every class is named
  Given AddressClass::ROWS
  When Ractor.shareable? is asked and the classes of the rows are collected
  Then true, and every class is in AddressClass::CLASSES
```
Spec file: `spec/lain/address_class_spec.rb`

**Interface** (stage 2a's proxy reuses exactly this; it must not grow a second table)

```ruby
module Lain
  module Net
    module AddressClass
      CLASSES = %i[loopback unspecified private link_local metadata reserved public].freeze
      Row = Data.define(:cidr, :label, :klass) # cidr is a String; the IPAddr is built once beside it

      # Specific rows first: the 3 non-link-local cloud metadata addresses (100.100.100.200, 168.63.129.16, 192.0.0.192),
      # 169.254.169.254 and fd00:ec2::254 as :metadata, then the rows of the old RANGES table by class
      ROWS = [...].freeze

      # @param address [IPAddr, String] a literal address, any spelling IPAddr reads; never a name
      # @return [Symbol] a member of CLASSES; :public when no row holds it
      # @raise [ArgumentError] when a String is not an address
      def self.of(address) = ...

      # @param address [IPAddr, String]
      # @return [Row, nil] the first row holding the address (a v4-mapped v6 is narrowed first); nil for :public
      def self.row(address) = ...

      # @return [Boolean] of(address) == :public
      def self.public?(address) = ...
    end
  end
end
```
Not in this class, by design: resolving a name, the host's own interface addresses and on-link prefixes read from the routing table. Those belong to the proxy (`design-detail.md` section on the address floor), because a classifier used after a second resolution reintroduces DNS rebinding.

**Stop and report if:**
- `IPAddr` in Ruby 4.0.10 reads `::ffff:0:0:0/96` ("IPv4-translated") differently from the old table's order: keep the old row order and add a spec naming the row.
- a row in the old table has no sensible coarse class: put it in `:reserved` and list it in the commit body.

### T111: Make web_fetch refuse by AddressClass          [risk: medium]

**Depends on:** T110; also after T56 (they edit the same files; order set at assembly)
**Files:** `lib/lain/tools/web_fetch.rb`, `spec/lain/tools/web_fetch_spec.rb`
**Reuse:** `AddressClass.row`, `NonRoutable.problem` (`web_fetch.rb:225`), `ADDRESS_SHAPED`, `NAMES`, `MISSING_HOST` (these name-handling parts stay in `web_fetch.rb`).
**Shared-file wiring:** none
**Reachable from:** `Tools::WebFetch#call` (`web_fetch.rb:747`), built by `CLI::Wiring`'s toolset for any chat with the tool on.

**Acceptance criteria**

```gherkin
Scenario: the refusal sentences are unchanged for every old range
  Given the host literals the web_fetch spec already tries (127.0.0.1, 169.254.169.254, 10.0.0.1, ::1, 2002::..., IPv4-mapped forms)
  When NonRoutable.problem is asked
  Then each sentence is byte for byte what it was

Scenario: the 2 non-link-local cloud metadata addresses are refused
  Given http://100.100.100.200/ and http://168.63.129.16/
  When web_fetch is called
  Then it refuses with a sentence naming the blocked range or address

Scenario: the old RANGES and SUBNETS constants are gone
  Given NonRoutable
  When its constants are listed
  Then neither RANGES nor SUBNETS exists
```
Spec file: `spec/lain/tools/web_fetch_spec.rb`

**Stop and report if:**
- a spec asserts a sentence for 169.254.169.254 that the new metadata row changes: keep the old words in the row's label, since parity comes before any rename.
- `NonRoutable::RANGES` is read by another file (`grep -rn "NonRoutable::RANGES\|SUBNETS" lib spec`): move that reader to `AddressClass::ROWS` in this card.

### T112: Make Endpoint.local? read AddressClass          [risk: medium]

**Depends on:** T110
**Files:** `lib/lain/provider/admission/endpoint.rb`, `spec/lain/provider/admission/endpoint_spec.rb`
**Reuse:** `Endpoint.local?`, `loopback_address?` (`endpoint.rb:132-136`), `LOOPBACK_NAMES`.
**Shared-file wiring:** none
**Reachable from:** `Provider::Admission` (pricing and the hosted gate), constructed in `CLI::Wiring` for every provider.

**Acceptance criteria**

```gherkin
Scenario: every spelling the spec pins is unchanged
  Given localhost, a subdomain of localhost, a trailing-dot FQDN, 127.0.0.2, ::1, ::ffff:127.0.0.1, 0.0.0.0, ::, unix: and path endpoints
  When Endpoint.local? is asked
  Then every answer is what endpoint_spec.rb pins today

Scenario: a LAN address is still hosted
  Given http://192.168.1.20:11434 and http://10.0.0.5:11434
  When Endpoint.local? is asked
  Then false (pricing safety: a bug that reads a LAN or mapped address as local makes a hosted endpoint free and ungated)

Scenario: an unparseable endpoint is not local
  Given "http://[::1"
  When Endpoint.local? is asked
  Then false
```
Spec file: `spec/lain/provider/admission/endpoint_spec.rb`. Run the existing examples unchanged first, then switch the implementation.

**Interface**

```ruby
# loopback_address?(host): AddressClass.of(host) is :loopback or :unspecified, rescuing ArgumentError to false
```

**Stop and report if:**
- any existing `endpoint_spec.rb` example changes answer: the port is wrong; fix the port, not the example.

### T113: Write hud.txt beside state.json on every publish          [risk: low]

**Depends on:** none; also after T79 (they edit the same files; order set at assembly)
**Files:** `lib/lain/status_feed.rb`, `lib/lain/status_feed/publication.rb`, `spec/lain/status_feed_spec.rb`, `spec/lain/status_feed/publication_spec.rb`
**Reuse:** `AtomicFile.write(path, bytes)` (`lib/lain/atomic_file.rb`, already used by `Publication#write`; if cluster A changes its options the 2-argument call stays valid), `StatusFeed#rendered` (`status_feed.rb:710`, the one place the `hud` string is composed), `StatusFeed::Reading#hud`.
**Shared-file wiring:** none
**Reachable from:** `StatusFeed#initialize` builds `Publication.new(path)`, and `CLI::Wiring` constructs the `StatusFeed` the chat publishes through.

**Acceptance criteria**

```gherkin
Scenario: a publish writes both files from the same string
  Given a StatusFeed whose path is <dir>/state.json
  When it publishes
  Then <dir>/hud.txt exists, its bytes equal the `hud` field of state.json, and no half-written hud.txt is ever observed (the file arrives by rename)

Scenario: a tmux format character cannot reach the status bar
  Given a task name holding `#[fg=red]` and `##`
  When it publishes
  Then hud.txt holds no `#` that is not doubled (the Reading already strips `#`; the spec pins that it still does)

Scenario: a duplicate token costs no write
  Given a publish with an unchanged token
  When it is called again
  Then neither file is written again

Scenario: an unwritable directory fails loudly for both files
  Given a read-only state directory
  When it publishes
  Then Unpublishable is raised naming the path
```
Spec file: `spec/lain/status_feed/publication_spec.rb` (the 2 files, rename, loud failure), `spec/lain/status_feed_spec.rb` (one string, 2 files)

**Interface**

```ruby
class Publication
  # @param path [String] the state file; hud.txt is written beside it
  # @yieldreturn [Hash] must hold "hud" (a String)
  def call(token) # unchanged signature; writes JSON and hud text, one write each, one source
end
```

**Stop and report if:**
- `state.json` is read by `plugin/tmux/scripts/lain-status` and `spec/plugin/tmux_plugin_spec.rb:106-186` pins that script and `Up::Hud` together: this card does not touch the script, and T114 must keep that spec green.
- a stale hud.txt after a crash is judged a problem by the main session: deleting it on exit is a follow-up, not part of this card.

### T114: Read the status bar from hud.txt instead of scraping JSON          [risk: low]

**Depends on:** T113; also after T98, T99, T116, T122 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/up.rb`, `spec/lain/cli/up_spec.rb`
**Reuse:** `Up::Hud` (`up.rb:1106`), `Hud#status_right`, `REVIEWS`/`COUNT_FIELD` (the reviews segment keeps its `sed` over the reviews file; only the state extraction goes), `Shellwords.escape`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/cockpit-surfaces.md` (shared).
**Reachable from:** `Up#initialize` builds `Hud.new(state_path:, interval:, reviews_path:)` (`up.rb:1302`) and hands it to the host's `configure`.

**Acceptance criteria**

```gherkin
Scenario: the status job cats hud.txt
  Given a Hud for state path <dir>/state.json
  When status_right is composed
  Then it reads <dir>/hud.txt with cat, contains no `sed -n` JSON extraction of the state line, and still falls back to `lain: no state yet` when the file is empty or absent

Scenario: no dollar sign in the option value
  Given the composed status_right
  When it is checked for `$`
  Then there is none (tmux 3.4 stores it escaped)

Scenario: a real tmux shows the HUD
  Given a tmux server through the spec `tmux` wrapper, a hud.txt holding `lain · idle`
  When the status-right job runs
  Then the status line shows `lain · idle`

Scenario: the reviews segment still follows the state line
  Given a reviews file and a hud.txt
  When the job runs
  Then the output is the HUD, then the reviews count; with no hud.txt it is only the sentence
```
Spec file: `spec/lain/cli/up_spec.rb` (the `Up::Hud` describes at `:2953` and `:2998`)

**Stop and report if:**
- `spec/plugin/tmux_plugin_spec.rb:144` (the shipped script and `Up::Hud` "move together or not at all") fails: the script keeps reading state.json, so state which of the two contracts the spec meant and ask before editing it.
- the herdr host has a branch that read `Hud::EXTRACT`: grep `EXTRACT` across `lib/` and `spec/` and update the reader in this card.

### T115: Make the chat exit when its terminal hangs up          [risk: high]

**Depends on:** none
**Files:** `lib/lain/cli/signals.rb`, `lib/lain/cli/conductor.rb`, `lib/lain/frontend/input_pane.rb` (only if its own HUP path differs), `spec/lain/cli/signals_spec.rb`, `spec/e2e/chat_hangup_spec.rb` (new, plus a line in `spec/support/slow_files.rb` handed back as shared wiring)
**Reuse:** `Signals::MAP` (`"HUP" => :sigterm`), `Conductor#read_idle`'s `IdleSignals` recorder and `deliver_idle`, `Daemon::Spawner::PaneListener#own_terminal` (the program takes the pane's pty as its controlling terminal), `spec/e2e/` helpers.
**Shared-file wiring:** `spec/support/slow_files.rb`: add `spec/e2e/chat_hangup_spec.rb` (by hand, per CLAUDE.md); and hand back the edits this card describes to `planning/qa/scenarios/failure-injection.md` (shared).
**Reachable from:** `CLI::Conductor.build` constructs `Signals.new` (`conductor.rb:166`) for every chat, and the warm spawner runs that chat on the pane's pty.

The trial's orphan (`tmux kill-server` leaves the chat holding its input socket, so the next `lain up` dies on "another lain chat is already listening") means the kernel's SIGHUP reaches a chat that does not leave. The code reads `HUP` as `:sigterm`, which opens a grace countdown at an idle prompt and is dropped when nothing is routed (`signals.rb:6-14`). The cause was not traced in the research; this card traces it first.

**Acceptance criteria**

```gherkin
Scenario: an idle chat on a pty exits when the master closes
  Given the real exe/lain chat against the spec-owned ollama stand-in, run with a pty as its controlling terminal at its idle you> prompt
  When the pty master is closed
  Then the process exits within 5 seconds, its input socket path is gone, and its lease and journal were closed (the session file ends with the usual closing record)

Scenario: a chat in the middle of an ask exits on hangup too
  Given the chat has a model reply in flight
  When the pty master is closed
  Then it exits within the same bound, and the cut reply is marked, as for any sigterm

Scenario: a hangup does not wait for a second signal
  Given a chat that has received 1 HUP
  When no other signal arrives
  Then the process still ends (the grace window of a human's Ctrl-C does not apply to a closed terminal)

Scenario: INT and TERM keep their grace window
  Given the signals spec's existing cases
  When they run
  Then all pass unchanged
```
Spec file: `spec/e2e/chat_hangup_spec.rb` (the first 3), `spec/lain/cli/signals_spec.rb` (the table: HUP maps to a closing input distinct from the grace-window `:sigterm`)

**Stop and report if:**
- the first scenario passes on HEAD: the chat does exit on a plain pty hangup, so the orphan is in the spawner path (the program's session leader gets no HUP because `PaneListener` holds the terminal fd, or the waiter dies first, `pane_listener.rb:197-205`). Report with the observed process tree and do not change `Signals`.
- ending at once on HUP skips the journal's closing record or leaves a lease checked out: that is the very hazard `up.rb:521` names for `respawn-pane -k`; stop and report.
- the e2e spec needs a tmux server: use the spec `tmux` wrapper in the spec PATH (CLAUDE.md trap) and a `-L` socket owned by the spec.

### T116: Install a pane-exited hook as the orphaned-chat fallback          [risk: medium]

**Depends on:** T115; also after T98, T99, T122 (they edit the same files; order set at assembly)
**Files:** `lib/lain/cli/up.rb`, `lib/lain/cli/up/tmux_host.rb`, `spec/lain/cli/up_spec.rb`, `spec/e2e/chat_hangup_spec.rb`
**Reuse:** `Up::Panes#arm` and `enforce` (`up.rb:487-503`: the per-session `set-hook -t` pattern for `window-layout-changed`), `Panes#chat_ended?`, `InputSocket` (`cli/input_socket.rb`, owns the "already listening" refusal), the spec `tmux` wrapper.
**Shared-file wiring:** none
**Reachable from:** `Up::Panes#record` is called by `TmuxHost` when the cockpit is built (`cli/up/tmux_host.rb`), and `enforce` arms each hook.

Facts from `oss-deep.md` pick 4 that bound this card: `pane-exited` fires when a pane's command exits but not for `kill-server` or a SIGKILLed server, and a hook is global to the tmux server unless set per session with `set-hook -t`. So the hook covers a closed pane or window, not a killed server; T115 covers the killed server.

**Acceptance criteria**

```gherkin
Scenario: the hook is armed per session and cleared on teardown
  Given a cockpit built through TmuxHost on a spec tmux server
  When the session's hooks are listed
  Then pane-exited is set with -t the session, and a second session on the server has none

Scenario: closing the chat pane from tmux ends a chat that ignored the hangup
  Given a chat started under `trap "" HUP` on the chat pane
  When the pane is killed with kill-pane
  Then the hook sends the chat a TERM through the pidfile the chat keeps beside its input socket, and the socket path is gone within 5 seconds

Scenario: the hook command takes only a pane id
  Given the armed hook text
  When it is read
  Then its only interpolation is #{pane_id}, no pane title or path

Scenario: a tmux too old for the hook loses the nicety, not the cockpit
  Given set-hook returning an error
  When the cockpit is built
  Then it still starts and a warning names the hook
```
Spec file: `spec/lain/cli/up_spec.rb` (hook text, arming, best-effort), `spec/e2e/chat_hangup_spec.rb` (the kill-pane case)

**Stop and report if:**
- the chat has no pidfile or other way for a hook to name it: adding a pidfile is a new on-disk record, so report the proposed path and format before writing one (the pane's own pid `#{pane_pid}` is the spawner's client, not the chat).
- under the herdr host the same fallback has no hook: say so; do not add a herdr branch in this card.
- measured, `pane-exited` does not fire for the way the spawner's pane ends: drop the card and report, since T115 is the ruled fix and this is the fallback.

### T117: Add the once word and a scope field to the approval grammar and the verdict          [risk: high]

**Depends on:** none
**Files:** `lib/lain/approval/reply.rb`, `lib/lain/approval/verdict.rb`, `spec/lain/approval/reply_spec.rb`, `spec/lain/approval/verdict_spec.rb`
**Reuse:** `Reply::PATTERNS`, `GRAMMAR` (an approval's strict tail), `Reply.render`, `Verdict::Base` (raises on `network`/`secrets` for a non-approval; `scope` does the same), `Epic::Submission` and `Epic::GateReply` (call `Reply.parse(text)` with no flags, `epic/submission.rb:139,176`).
**Shared-file wiring:** none
**Reachable from:** `Frontend::ApprovalPolicy.read` (`approval_policy.rb:264`), `Frontend::Neovim::ApprovalView#read` (`approval_view.rb:399`), `CLI::Command::Deny`, `Epic::Submission` and the remote agenda all call `Reply.parse`; the production prompt loop is built by `CLI::Wiring`.

**Acceptance criteria**

```gherkin
Scenario: y once reads as an approval with scope once
  Given the lines "y once", "yes once", "approve once, because it is the build", "y once."
  When Reply.parse(line, scope: true) reads each
  Then each is an Approve with scope :once, and the note is "because it is the build" for the third

Scenario: a plain y has the project scope
  Given "y" and "yes, ship it"
  When Reply.parse(line, scope: true) reads them
  Then scope is :project

Scenario: once is not a word where the asker does not offer it
  Given "y once" at an epic gate (scope: false)
  When Reply.parse reads it
  Then the result is Unrecognised, as `network` is today at a gate

Scenario: once never attaches to a deny or a hold
  Given "n once" and "hold once"
  When Reply.parse(line, scope: true) reads them
  Then they are a Deny with note "once" and a Hold with note "once" (a stray word is a note, never a scope)

Scenario: render and parse round-trip
  Given an Approve with scope :once and a note
  When Reply.render writes it and Reply.parse reads the text back
  Then the 2 verdicts are equal

Scenario: scope on a non-approval raises
  Given Verdict::Deny.new(scope: :once)
  When it is built
  Then ArgumentError names that only an approval can choose a scope
```
Spec file: `spec/lain/approval/reply_spec.rb` (grammar table with every spelling), `spec/lain/approval/verdict_spec.rb`

**Interface**

```ruby
module Verdict
  Base = Data.define(:note, :network, :secrets, :scope) do
    def initialize(note: nil, network: false, secrets: false, scope: :project) # :project or :once; raises on a non-approval choosing :once
    def once? = scope == :once
  end
end
module Reply
  # @param scope [Boolean] whether the asker offers `once`; false leaves `y once` Unrecognised
  def self.parse(line, network: false, secrets: false, scope: false)
end
```
With `scope: false` the line "y once" is Unrecognised (the strict approval tail refuses a trailing word without a comma), exactly as "y network" is today.

**Stop and report if:**
- `Verdict::Base` is built with positional fields anywhere (`grep -rn "Base.new\|Verdict::Approve.new(" lib spec`): list the sites; the phone wire (`remote/wire.rb:126-130`, `Fields#from_wire`) must build `Approve.new(note:)` unchanged.
- adding the field changes a `Verdict` digest or journal shape that a spec pins (`Telemetry` specs): the journal field is T118's job; keep this card's output out of records.
- `Ractor.shareable?` on a verdict stops holding.

### T118: Make y once skip the exact-call memory and journal the scope          [risk: high]

**Depends on:** T72, T117; also after T67, T73 (they edit the same files; order set at assembly)
**Files:** `lib/lain/approval/parked/queue.rb`, `lib/lain/approval/remembered_allow.rb`, `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`
**Reuse:** `Queue#human_allow?` (`queue.rb:1049`), `Pending#decide` (records `@network` from the verdict, `queue.rb:379`), `Pending#to_journal` (`queue.rb:648-661`), `RememberedAllow` (`remembered_allow.rb:50`).
**Shared-file wiring:** none
**Reachable from:** `Approval::Parked::Queue` is built in `CLI::Wiring` (the asking rung) and answers every surface; `Escalation` reads `RememberedAllow` before it asks again.

**Acceptance criteria**

```gherkin
Scenario: a plain y is remembered for the exact call, as today
  Given a parked bash call a human answered y
  When the same call parks again in the same chat
  Then RememberedAllow allows it with no new park

Scenario: y once is not replayed
  Given the same call answered y once
  When it parks again
  Then it parks again and a human is asked

Scenario: a machine's approval never carries once
  Given an auto judge allow
  When the pending is decided
  Then its scope is :project and nothing is journaled for it

Scenario: the journal says once only when it was once
  Given an approval_decision for a y once and one for a y
  When each is to_journal'd
  Then the first has "scope" => "once" and the second has no scope key (old records read as before)

Scenario: network and secrets answers are unchanged
  Given an answer `network` and one `secrets`
  When decided
  Then they are not replayed, as today, and journal as today
```
Spec file: `spec/lain/approval/parked/queue_spec.rb`, `spec/lain/approval/remembered_allow_spec.rb`

**Stop and report if:**
- cluster C's record-fields cards (T70 to T99) also edit `Pending#to_journal`: land the later one by rebase and keep both fields.
- the danger-list rule ("a danger-list call is always once") has no list in code at HEAD (`design-detail.md` section 3 is stage 2a): do not invent one; leave a single seam, `Pending#once_only?` returning false, only if T118's spec needs it, and say so for cluster E.

### T119: Offer once at the prompt and read it through the one parser          [risk: medium]

**Depends on:** T117; also after T76 (they edit the same files; order set at assembly)
**Files:** `lib/lain/frontend/approval_policy.rb`, `lib/lain/frontend/input_pane/prompt_fit.rb` (only if the longer tail overflows), `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/frontend/input_pane/prompt_fit_spec.rb`
**Reuse:** `ApprovalPolicy.read` and `.offered` (`approval_policy.rb:264-275`), the `ANSWERS`, `NETWORK_ANSWERS`, `SECRETS_ANSWERS` tails and `REFUSED*` sentences (`:40-65`), `Pending#tool_call?`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/shell-term-approval.md`, `planning/qa/scenarios/secret-boundary.md` (shared).
**Reachable from:** `CLI::Wiring` builds `Frontend::ApprovalPolicy` as the prompt loop for the tty, `/approve` and the watch surface.

**Acceptance criteria**

```gherkin
Scenario: a tool-call park offers once and says so
  Given a bash call park with no network offered
  When the prompt tail is composed
  Then it ends `[y/once/N] ` and the line `y once` is read as an approval with scope once

Scenario: a park that offers network or secrets shows the longer tail and still fits
  Given a call that reads secrets
  When the tail is composed
  Then it is `[y/once/N/network/secrets] ` and PromptFit keeps it whole on an 80-column line

Scenario: a question and an epic gate do not offer once
  Given a question prompt
  When `y once` is typed
  Then the reply decides nothing and the refusal names the words the prompt takes

Scenario: the refusal sentences name once where it is offered
  Given the REFUSED* sentences
  When a prompt that offers once reads an unreadable line
  Then the sentence says "y, once, n" and, where offered, network and secrets
```
Spec file: `spec/lain/frontend/approval_policy_spec.rb`, `spec/lain/frontend/input_pane/prompt_fit_spec.rb`

**Interface**

```ruby
# ApprovalPolicy.offered(pending) -> { network:, secrets:, scope: }  (scope true for a tool-call pending)
# ApprovalPolicy.read(line, network: false, secrets: false, scope: false)
```

**Stop and report if:**
- the `approval_policy_spec` pins the pair `REFUSED_NETWORK`/`REFUSED_SECRETS` words with `Epic::GateReply.again` ("the 2 refuse in the same words", `approval_policy.rb:60`): keep them equal or change both in the same commit.
- `PromptFit` cuts the tail at 80 columns: the tail is what it keeps whole (`prompt_fit.rb:7-9`); if the longer tail does not fit, shorten the sentence, never the tail.

### T120: Reword the model-facing answer text and guard every quoted answer word          [risk: medium]

**Depends on:** T117, T119
**Files:** `lib/lain/exec/sandboxed.rb`, `spec/lain/exec/sandboxed_spec.rb`, `spec/lain/approval/answer_words_spec.rb` (new)
**Reuse:** the constants at `exec/sandboxed.rb:45,70-86` (`REFUSED_CONTAINED`, `UNCONTAINABLE`, `CONTAINED`, `CONTAINED_PORTED`, `UNCONFINED`), `Approval::Reply.parse`, `Frontend::ApprovalPolicy::ANSWERS`, `NETWORK_ANSWERS`, `SECRETS_ANSWERS`, `REFUSED*`, `CLI::Command::Approve` usage text (`cli/command/approve.rb:25`, `/approve -- answer each pending tool approval y/N`).
**Shared-file wiring:** none
**Reachable from:** `Exec::Sandboxed#call` returns these strings to the model for every refused or contained bash call, built by `CLI::Wiring`.

**Acceptance criteria**

```gherkin
Scenario: the sentences name only words the prompt takes
  Given each model-facing and prompt string that tells someone to answer a word
  When the spec extracts every quoted answer word (a table of the constant and its words, plus a scan of the constants' text for the words y, once, n, hold, network, secrets after "answer")
  Then Reply.parse(word, network: true, secrets: true, scope: true) recognises every one of them

Scenario: the contained refusal tells the model the real words
  Given REFUSED_CONTAINED
  When it is read
  Then it says the human can answer `network` to run it unconfined (still a real word in stage 1), and never says an answer that Reply does not parse

Scenario: a word that does not parse fails the spec
  Given a constant edited to say `answer allow`
  When the spec runs
  Then it fails naming the constant and the word

Scenario: the strings the phone and nvim show are in the table
  Given the table
  When it is read
  Then it names ApprovalPolicy's tails and refusals, Command::Approve usage, and has a reserved entry the nvim footer (T121) adds
```
Spec file: `spec/lain/approval/answer_words_spec.rb`, `spec/lain/exec/sandboxed_spec.rb`

**Stop and report if:**
- a model-facing sentence in a prompt template (`lib/lain/prompt/templates/*.erb`, `docs/` for the model) also names an answer word: grep `answer network\|answer secrets\|network answer` across `lib/` and add it to the table in this card.
- the reworded text changes a prompt-cache-keyed template (system prompt bytes): these strings are tool results, not the system prompt, so a diff in `prompt/templates` means the wrong file.

### T121: Slim the nvim approval view to one parse and a static footer          [risk: medium]

**Depends on:** T117, T119, T120; also after T67, T73 (they edit the same files; order set at assembly)
**Files:** `lib/lain/frontend/neovim/approval_view.rb`, `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/approval/answer_words_spec.rb` (T120's file: add the footer constant to its table), `spec/lain/cli/repl/approval_surfaces_spec.rb`
**Reuse:** `ApprovalView#decide` (the stamp check, the 4 refusal sentences), `Frontend::ApprovalPolicy.read` and `.offered` (T119), the observer (`sweep`, `prime`, the ring, the mutex: keep), `Rendering`, `Fold`.
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/shell-term-approval.md`, `planning/qa/scenarios/cockpit-surfaces.md`, `docs/users/cockpit.md`, `docs/users/commands.md` (shared).
**Reachable from:** `Frontend::Neovim` builds `ApprovalView` in `CLI::Wiring` for a cockpit (`lain up` and the nvim chat), and `lain_command "approval"` from the editor reaches `decide`.

Removed (about 170 lines, `rulings-surfaces.md` section 2): `NETWORK_HINT`, `SECRETS_HINT`, `UNCONFINED_HINT`, `SECRET_CALL`, `UNCONFINED_CALL`, `OTHER_CALL`, `hint_for`, `unconfined_hint`, `unconfined_choice`, `widest`; the second parse in `read` (`:397-410`); the editor-side mode switch (`bind_mode_switch`, `NoModeSwitch`, `ModeSet`, `adopt_mode`, `level_names`, `Unwired`, the `mode?` branch of `decide`). The footer becomes one static line naming `y`, `y once`, `n [note]`, `hold [note]` and `:LainAnswer`. Editor-side mode setting is dropped (the `/approval` command at the chat prompt still sets it); `:LainMode` in `runtime/30_commands.lua:68` goes in T122.

**Acceptance criteria**

```gherkin
Scenario: the view reads an answer through the one parser
  Given a parked call and the line `y once` delivered by lain_command
  When ApprovalView#decide runs
  Then the verdict equals ApprovalPolicy.read(line, **offered) and the call is decided with scope once

Scenario: network and secrets still answer where offered (they go at stage 2a)
  Given a park that offers network
  When `network` is delivered
  Then it is read as the network approval, through the same single parse

Scenario: the footer is one static line
  Given any approval buffer
  When it is rendered
  Then its last line is the same text for every park and names `:LainAnswer`, and no hint text depends on containment

Scenario: a mode word is not an answer
  Given the line `mode auto` delivered as an approval answer
  When decide runs
  Then it is refused as an unreadable reply, not applied

Scenario: the numbers
  Given the file
  When wc -l runs
  Then approval_view.rb is at most 480 lines and approval_view_spec.rb has lost the hint, mode, network and secrets-hint examples (about 500 lines)
```
Spec file: `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/cli/repl/approval_surfaces_spec.rb`. Scenario edits: `shell-term-approval.md` (the `:LainApprove network` sentences at lines 917 and 919 become `:LainAnswer network`), `cockpit-surfaces.md` (the `:LainApprove`/`:LainDeny` references at 15, 224, 677, 826, 848).

**Stop and report if:**
- `spec/lain/frontend/neovim/refusal_width_discipline_spec.rb` (1,034 lines) or `refusal_delivery_discipline_spec.rb` fail on the changed sentences: those specs bound each refusal to the 80-column budget; shorten the sentence.
- the mode switch is used by a caller other than `lain_command "approval" "mode ..."` (`grep -rn "bind_mode_switch\|ModeSet" lib spec`): list it before deleting.
- the comment-census rules: no comment may cite a ticket id; `bin/comment-census --check-tickets` over the touched files.

### T122: Replace the 3 nvim answer commands with :LainAnswer          [risk: medium]

**Depends on:** T117; also after T67, T98, T99 (they edit the same files; order set at assembly)
**Files:** `lib/lain/frontend/neovim/runtime/62_approval.lua`, `lib/lain/frontend/neovim/runtime/30_commands.lua`, `plugin/nvim/doc/lain.txt`, `spec/lain/frontend/neovim/runtime/62_approval_spec.rb`, `spec/lain/frontend/neovim/annotate_spec.rb`, `spec/lain/frontend/neovim/runtime/65_review_spec.rb`, `spec/lain/seams/cockpit_answer_surfaces_spec.rb`, `spec/lain/cli/up_spec.rb`, `spec/plugin/nvim_plugin_spec.rb`, `spec/support/e2e/cockpit.rb`, `spec/e2e/cockpit_approval_spec.rb`, `lib/lain/frontend/neovim/runtime/48_annotate.lua` and `65_review.lua` (comment text only), `lib/lain/cli/up.rb` (comment at `:1038` only)
**Reuse:** `submit_approval` (`62_approval.lua:219`), the `BufEnter` keymap loop over `lain_approval.VERDICTS`, `define` (the spec scans for `define` calls with a string-literal first argument, `62_approval.lua` comment above the commands, so write `define("LainAnswer", ...)` literally).
**Shared-file wiring:** hand back the edits this card describes to `planning/qa/scenarios/cockpit-surfaces.md`, `planning/qa/scenarios/shell-terms.md`, `planning/qa/scenarios/rails-blog.md`, `planning/qa/scenarios/greenfield-epic.md`, `docs/users/cockpit.md`, `docs/users/commands.md` (shared).
**Reachable from:** the runtime loads `62_approval.lua` when the nvim attaches (`Frontend::Neovim::Runtime` in the cockpit wiring); the `y` and `n` keys fire on the buffer `lain://approval`.

**Acceptance criteria**

```gherkin
Scenario: one command answers with the same words the terminal takes
  Given the cursor on a call in lain://approval
  When `:LainAnswer y once` runs
  Then the lain_command carries the line `y once` and the call is approved once (journal scope once, surface nvim)

Scenario: the y and n keys are sugar for the same command
  Given the cursor on a call
  When `y` and `n` are pressed
  Then they run `:LainAnswer y` and `:LainAnswer n`, and a note is typed with `:LainAnswer n too broad`

Scenario: the old commands and the mode command are gone
  Given the runtime
  When the user commands are listed
  Then LainApprove, LainDeny, LainHold and LainMode do not exist, LainAnswer does, and the plugin's doc file names only LainAnswer

Scenario: off the buffer the refusal names the one command
  Given the cursor in another buffer
  When `:LainAnswer y` runs
  Then the rail shows `:LainAnswer needs the cursor on a call in lain://approval` within the 80-column budget, with no hit-enter prompt

Scenario: the cockpit e2e journey answers through the new command
  Given spec/e2e/cockpit_approval_spec.rb
  When it approves and denies through Cockpit#approve and #deny
  Then both are driven by :LainAnswer and the journals are as before
```
Spec file: `spec/lain/frontend/neovim/runtime/62_approval_spec.rb` (762 lines, about 120 go), `spec/lain/seams/cockpit_answer_surfaces_spec.rb`, `spec/plugin/nvim_plugin_spec.rb`, `spec/e2e/cockpit_approval_spec.rb`. QA scenarios: the `:LainApprove`/`:LainDeny` mentions in (15, 224, 677, 826, 848), `shell-terms.md:18`, `rails-blog.md:463`, `greenfield-epic.md:231`.

**Interface**

```lua
-- :LainAnswer {words}  (nargs = "+"): the words are the line a terminal prompt takes; the line is sent as given
-- keys: y -> :LainAnswer y, n -> :LainAnswer n
```

**Stop and report if:**
- `spec/refusal_width_discipline_spec.rb` bounds the new refusal sentence at 80 columns and `:LainAnswer needs the cursor on a call in lain://approval` measures over: shorten it (the old sentence measured 84 before, see the comment at `62_approval.lua:228`).
- `LainMode` is used by `docs/users` or a keymap the user relies on: it was the editor-side mode switch and this card drops it per the report's recommendation; report if the user's dotfiles bind it (cannot be checked from the repo).
- the doc sweep in `nvim_plugin_spec.rb` finds `LainAnswer` undocumented in `plugin/nvim/doc/lain.txt`: add the help entry in this card.

### T123: Show the old and new text of an edit in the approval buffer          [risk: low]

**Depends on:** T121; also after T118 (they edit the same files; order set at assembly)
**Files:** `lib/lain/frontend/neovim/approval_view.rb`, `lib/lain/approval/parked/queue.rb` (`Pending#call_face`, `queue.rb:443-445`), `spec/lain/frontend/neovim/approval_view_spec.rb`, `spec/lain/approval/parked/queue_spec.rb`
**Reuse:** `Fold` and `Rendering` (long calls fold under their summary), `Pending#call_face`, the `edit_file` and `write_file` tool inputs (`old_string`/`new_string`, `content`).
**Shared-file wiring:** none
**Reachable from:** the same `ApprovalView` as T121, for a parked `edit_file` or `write_file` call.

Cuttable: the ruling asks for "read-only request and diff", and the report marks this card as droppable (about 45 lines Ruby, 1 spec). If the main session cuts it, nothing else waits on it.

**Acceptance criteria**

```gherkin
Scenario: an edit_file park shows a unified diff under its summary
  Given a parked edit_file with old_string "a" and new_string "b" in a file
  When the buffer renders
  Then below the call summary a folded block shows `-a` and `+b` lines, closed by default when longer than 10 lines

Scenario: a write_file park shows the new text
  Given a parked write_file
  When the buffer renders
  Then the block shows the content as added lines, masked as every other displayed text is

Scenario: a bash call has no diff block
  Given a parked bash call
  When it renders
  Then the buffer is as before
```
Spec file: `spec/lain/frontend/neovim/approval_view_spec.rb`

**Stop and report if:**
- showing the new text bypasses the secret display mask (`Sensitivity::Display`): route it through the same mask as the call summary, or do not ship the card.

### T124: Read judge model, thinking level and output cap from the user's config          [risk: medium]

**Depends on:** none; also after T94, T98 (they edit the same files; order set at assembly)
**Files:** `lib/lain/config/builder.rb`, `lib/lain/config.rb`, `spec/lain/config/builder_spec.rb`, `spec/lain/config_spec.rb`
**Reuse:** `Builder#approval` and `timeout_from`/`memo_from` (`builder.rb:162-172`), `Builder::USER_VERBS` and `refuse_project_only` (`builder.rb:54,282`), `Config.user` (`config.rb:246`), `Config#judge_timeout` and the `judge_memo` plumbing (`config.rb:327-375`), `Builder#think` for the level-name validation (`named?`).
**Shared-file wiring:** hand back the edits this card describes to `docs/users/configuration.md`, `planning/qa/scenarios/config-middleware.md` (shared).
**Reachable from:** `Config.user(paths)` is read by `CLI::Wiring` when it builds the judge source (T125 reads the fields this card adds).

Surprise to settle first: `approval` is a project-only verb at HEAD (`USER_VERBS = middleware keys theme attention github remote roles`, and `Config.user` evaluates the user file with only those). So "on the approval verb, user file only" needs the user file to accept an `approval` call that carries the three judge keys and nothing else. Design chosen: add `:approval` to the verbs the user file accepts, where a user-file `approval` takes `judge_model:`, `judge_think:`, `judge_max_tokens:` and refuses every other key and any `allow`/`deny` block ("rules belong in a project's .lain/config.rb"), and a project-file `approval` refuses the three keys ("judge_model belongs in the user's config.rb"), because a project must not choose the model that judges its own calls (`docs/users/configuration.md:16`).

**Acceptance criteria**

```gherkin
Scenario: the user file sets the three keys
  Given a user config.rb `approval judge_model: "qwen3:4b", judge_think: "low", judge_max_tokens: 8192`
  When Config.user reads it
  Then the Config carries judge_model "qwen3:4b", judge_think "low" and judge_max_tokens 8192

Scenario: a project file may not
  Given a project config.rb `approval judge_model: "x"`
  When Config.load reads it
  Then it is refused with a message naming the line and saying judge_model belongs in the user's config.rb

Scenario: a user file may not carry rules
  Given a user config.rb `approval { allow "bash", command: "ls" }`
  When Config.user reads it
  Then it is refused, saying rules belong in a project's config

Scenario: bad values are refused with their line
  Given judge_max_tokens 0, judge_think "", judge_model 5
  When read
  Then each raises Config::Refusal naming the key and the line

Scenario: absent keys leave the defaults
  Given no user file
  When the Config is built
  Then judge_model is nil (follow the chat), judge_think nil (auto), judge_max_tokens nil (Judge::MAX_TOKENS)
```
Spec file: `spec/lain/config/builder_spec.rb`, `spec/lain/config_spec.rb`

**Interface**

```ruby
# Config gains readers: judge_model [String, nil], judge_think [String, nil], judge_max_tokens [Integer, nil]
# Builder#approval(timeout:, judge_timeout:, silence:, judge_memo:, judge_model:, judge_think:, judge_max_tokens:, &block)
```

**Stop and report if:**
- evaluating `approval` in the user file runs the project-only `Answers.from` rules path and a user file with only the judge keys still builds a (empty) `Answers` that the project merge then reads as an override: keep the user result in separate fields, never in `built.approval`.
- the main session prefers a separate `judge` verb to a split `approval`: the ruling says the approval verb; follow it unless told, and report that this is the awkward part.
- `docs/users/configuration.md` table row for `approval` (line 89, "project") must read "project, and user (the judge keys)".

### T125: Pass the judge's configured model, level and cap to the Judge          [risk: medium]

**Depends on:** T124
**Files:** `lib/lain/cli/wiring/judge_source.rb`, `spec/lain/cli/wiring/judge_source_spec.rb`, the one caller of `JudgeSource.for` (grep `JudgeSource.for` under `lib/lain/cli/`)
**Reuse:** `JudgeSource.for(backend, config:)` (`judge_source.rb:11`), `thinking_off(tier)` (a named level wins over the auto choice), `Backend::Tier`, `Approval::Judge.new(model:, extra:, max_tokens:, timeout:)` (already takes all three, `judge.rb:257-258`), `Provider::Ollama::Encoding::THINK_KEY`.
**Shared-file wiring:** none
**Reachable from:** `CLI::Wiring` builds the judge source for the `auto` approval rung at the first judged call.

**Acceptance criteria**

```gherkin
Scenario: a configured model replaces the chat's
  Given a config with judge_model "qwen3:4b"
  When the judge asks its first question
  Then the request names qwen3:4b, not the chat's model

Scenario: a configured level wins over the auto choice
  Given judge_think "low" and a model that lists false as a level
  When the judge asks
  Then the request carries think "low"

Scenario: an unsupported level is refused at launch
  Given judge_think "extreme" and a model whose levels do not list it
  When the judge source is built
  Then the launch refuses, as `think` does, naming the levels the model lists

Scenario: the cap reaches the request
  Given judge_max_tokens 8192
  When the judge asks
  Then the request's max_tokens is 8192 and the default is 4096 when unset

Scenario: nothing configured behaves as before
  Given no judge keys
  When the judge asks
  Then model follows the chat, thinking is off by the same rule, max tokens 4096
```
Spec file: `spec/lain/cli/wiring/judge_source_spec.rb`. At least 1 scenario goes through `JudgeSource.for` with a real `Config` built from a user config string, no double for the config.

**Stop and report if:**
- the launch-time refusal for an unsupported level needs the model's `/api/show` before the first judged call (the judge is built lazily, `judge_source.rb:5-6`): do the check at the first call and raise as a fault that parks to a human, and report that "refused at launch" is not achievable without an eager request.
- `model:` as a fixed string breaks `Tier`'s cost and slot accounting (the tier is built `model: :follow`): build a second `Tier` for the fixed model rather than bending the follow rule.

### Q2: Replay attempt 4 and pass over stage 1          [risk: medium]

**Depends on:** every stage 1 card (`cards-1.md`); the checks below lean on T101 to T104, T115, T116, T118 to T122, T125
**Files:** none; findings go to `planning/qa-findings-sandbox-first-1.md` (new, written by the main session)
**Reuse:** `bin/approval-replay` or `lain bench approval-replay` over the attempt 4 journals (`tmp/trials/nyotes-attempt4-notes.md` names them), `/manual-qa`
**Shared-file wiring:** none
**Reachable from:** the real `exe/lain` and the replay bench

**Acceptance criteria**

```gherkin
Scenario: attempt 4's parks clear
  Given the attempt 4 journals
  When the replay runs on HEAD
  Then the cargo parks run under the workspace tier and the config-mask park is gone, and the count of each is recorded

Scenario: once means once
  Given a parked call answered `y once` in the input pane, and the same call again
  Then the second call parks again; answered `y`, a third identical call runs unparked

Scenario: one nvim answer command
  Given a parked call shown in the nvim session tab
  When the user runs `:LainAnswer y once`
  Then the chat runs the call and the journal records surface nvim and scope once

Scenario: no orphaned chat
  Given a `lain up` cockpit
  When the user closes the chat's terminal pane
  Then no lain chat process for that session survives 5 s later

Scenario: the judge uses the configured model
  Given `approval judge_model: "qwen3:4b"` in the user config
  When a call reaches the judge
  Then the judge record names qwen3:4b
```
Spec file: none; the check is the replay output plus the user's pass, recorded in the findings file

**Stop and report if:**
- The replay cannot load attempt 4's journals on HEAD (ruling 13 allows discarding them; then record that and use the stage 1 specs instead).
- A finding is a regression in a landed card: it becomes an F-card at the end of the stage 1 plan.
