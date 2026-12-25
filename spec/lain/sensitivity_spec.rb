# frozen_string_literal: true

require "fileutils"
require "ripper"
require "tmpdir"

# Support kept out of the RSpec block (Lint/ConstantDefinitionInBlock). The
# denied-rule table below is built at class-definition time, where `let` does
# not exist, so the home has to be a constant.
module SensitivitySpecSupport
  # A home that is a STRING and nothing else. Every example in this file runs
  # against it without any directory of that name existing, which is half of
  # what "no filesystem access" means; the other half is the stubbed-raise
  # group at the bottom.
  HOME = "/home/tester"
  # Deliberately NOT under HOME, so every relative path in this file resolves
  # somewhere a home-anchored rule cannot reach and the two axes stay separable.
  CWD = "/srv/project"
  # A project checkout that IS under home, for the examples about `..` climbing
  # back out of one.
  NESTED_CWD = "#{HOME}/projects/lain".freeze

  REFUSAL = "the classifier must not touch the filesystem"

  # Every door out of a lexical classifier into the filesystem or the process
  # environment, as `receiver => [[method, *args], ...]`. The args are there so
  # the canary can CALL each one: proving two stubs bit says nothing about the
  # other eleven.
  #
  # `Dir.home` earns its place twice over -- it is the other getpwnam call, and
  # it is exactly what somebody closing the named-tilde hole would reach for.
  FORBIDDEN = {
    "File" => [%i[exist? /tmp], %i[file? /tmp], %i[directory? /tmp], %i[stat /tmp], %i[lstat /tmp],
               %i[readable? /tmp], %i[realpath /tmp], %i[realdirpath /tmp], [:expand_path, "~"],
               [:absolute_path, "x"], %i[read /tmp], %i[readlines /tmp], %i[symlink? /tmp], %i[size /tmp]],
    "Dir" => [[:home], [:home, "someone"], [:pwd], [:glob, "*"], %i[exist? /tmp], %i[entries /tmp],
              %i[children /tmp], [:[], "*"]],
    "FileTest" => [%i[exist? /tmp], %i[file? /tmp], %i[directory? /tmp], %i[readable? /tmp]],
    "IO" => [%i[read /tmp], %i[readlines /tmp]],
    "ENV" => [[:[], "HOME"], [:fetch, "HOME", nil]]
  }.freeze

  # Pathname's instance side: an implementation holding a Pathname could reach
  # the filesystem without ever naming File.
  FORBIDDEN_PATHNAME = %i[exist? directory? symlink? children realpath expand_path].freeze

  # A constant that can reach the filesystem, the environment or a subprocess.
  # `File` is absent because the classifier legitimately calls three PURE
  # methods on it, which the example below pins by name.
  BANNED_CONSTANTS = %w[Dir ENV IO FileTest Kernel Process Open3 FileUtils Tempfile Etc Socket].freeze
  PURE_FILE_METHODS = %w[basename fnmatch?].freeze

  # Ripper, not a text scan: a trigger
  # word inside a comment or a string literal is not a call, and this file's
  # comments discuss `File.expand_path` at length.
  def self.nodes(sexp, &)
    return unless sexp.is_a?(Array)

    yield sexp
    sexp.each { |child| nodes(child, &) }
  end

  def self.constants_named_in(source)
    found = []
    nodes(Ripper.sexp(source)) { |node| found << node[1] if node[0] == :@const }
    found.uniq
  end

  # `[:call, <File>, [:@period, ...], [:@ident, "basename", ...]]`. The receiver
  # is matched EXACTLY rather than by searching its subtree: the subtree of
  # `File.dirname(path).split(...)` contains "File" too, and reported `split`.
  def self.file_methods_called_in(source)
    found = []
    nodes(Ripper.sexp(source)) do |node|
      found << node[3][1] if node[0] == :call && file_const?(node[1]) && node[3].is_a?(Array)
    end
    found.uniq
  end

  def self.file_const?(receiver)
    receiver.is_a?(Array) && receiver[0] == :var_ref && receiver[1].is_a?(Array) &&
      receiver[1][0] == :@const && receiver[1][1] == "File"
  end

  # Backticks and `%x` are both `xstring_literal` in Ripper's tree; there is no
  # `@backtick` token to look for, which is what the canary caught.
  def self.backticks_in?(source)
    found = false
    nodes(Ripper.sexp(source)) { |node| found ||= node[0] == :xstring_literal }
    found
  end
end

RSpec.describe Lain::Sensitivity do
  let(:home) { SensitivitySpecSupport::HOME }
  let(:cwd) { SensitivitySpecSupport::CWD }
  let(:sensitivity) { described_class.new(home:, cwd:) }

  def classify(path) = sensitivity.classify(path)

  # What a directory's own path tells the rules, so a name spelled through a link
  # can be told from its landing's: any mark the link has and the landing lacks.
  describe "#marks" do
    let(:sensitivity) { described_class.new(home:, cwd:, root: cwd) }

    def marks(name) = sensitivity.marks(File.join(cwd, name))

    it "marks nothing on a directory no rule reads, frozen" do
      expect(marks("plain")).to eq([]).and be_frozen
    end

    it "marks a directory holding a name a rule matches anywhere in a path, once per name" do
      expect(marks("a/.ssh/b")).to eq(marks("a/.ssh")).and eq(marks(".ssh/b/.ssh"))
      expect([marks("a/.ssh"), marks("a/.aws"), marks("a/.git")].uniq.size).to eq(3)
    end

    it "marks a directory whose name a name rule reads, and not one excepted by its extension alone" do
      expect(marks("auth.md")).not_to be_empty
      expect(marks("nest/private.md")).to eq(marks("auth.md"))
    end

    it "marks a directory on or below a path a rule anchors, and an ancestor of one apart from it" do
      expect(marks(".lain/services")).not_to be_empty
      expect(marks(".lain/deep")).to eq(marks(".lain/services"))
      expect(marks("x")).to be_empty
    end

    it "hands out only frozen marks" do
      expect([marks("a/.ssh/auth.md"), marks(".lain/x")].flatten).to all(be_frozen)
    end

    it "lifts only where an exemption reads the path, and lifts nothing a gating rule reads" do
      exempting = described_class.new(home:, cwd:, root: cwd,
                                      rules: Lain::Sensitivity::Rules.from({ "exempt" => ["/vault/a/server.key"] }))

      expect(exempting.lifts(File.join(cwd, "vault", "a"))).not_to be_empty
      expect(exempting.lifts(File.join(cwd, "vault", "l"))).to be_empty
      expect(exempting.lifts(File.join(cwd, "a", ".ssh"))).to be_empty
    end

    it "hands out no mark that names a path or a directory, the system's own included" do
      handed = [marks("a/.ssh/auth.md"), marks(".lain/x"), marks("."), sensitivity.marks("/etc"),
                sensitivity.marks("/"), sensitivity.marks(home)].flatten

      expect(handed).not_to be_empty
      expect(handed.grep(String)).to be_empty
    end
  end

  describe "denied paths" do
    it "denies a private key and leaves the public half ordinary" do
      expect(classify("#{home}/.ssh/id_ed25519")).to be_denied
      expect(classify("#{home}/.ssh/id_ed25519.pub")).to be_ordinary
    end

    it "denies a private key by the name it has, not only the algorithm we thought of" do
      expect(classify("#{home}/.ssh/id_rsa")).to be_denied
      expect(classify("#{home}/.ssh/id_dsa")).to be_denied
    end

    # `.ssh/config` names hosts, users and identity files, so it is asked about
    # -- but asked about is the gated tier, and nothing here makes it a denial.
    it "leaves the rest of ~/.ssh undenied, so the rule is id_* and not the directory" do
      expect(classify("#{home}/.ssh/known_hosts")).to be_ordinary
      expect(classify("#{home}/.ssh/config")).to be_gated
    end

    # One example per denied rule. Dropping any single entry from the table must
    # turn exactly one of these red -- a single representative example survives
    # deleting eleven of the twelve.
    {
      "#{SensitivitySpecSupport::HOME}/.ssh/id_ed25519" => "an ssh private key",
      "#{SensitivitySpecSupport::HOME}/.gnupg/pubring.kbx" => "anything under ~/.gnupg",
      "#{SensitivitySpecSupport::HOME}/.gnupg/private-keys-v1.d/AB.key" => "a nested ~/.gnupg file",
      "#{SensitivitySpecSupport::HOME}/.aws/credentials" => "aws credentials",
      "#{SensitivitySpecSupport::HOME}/.config/gh/hosts.yml" => "the gh token store",
      "#{SensitivitySpecSupport::HOME}/.config/lain/provider.env" => "lain's provider key file",
      "#{SensitivitySpecSupport::HOME}/.config/lain/provider.env.tmp" => "lain's provider key file while it is saved",
      "#{SensitivitySpecSupport::HOME}/.netrc" => "a netrc",
      "#{SensitivitySpecSupport::HOME}/vault.kdbx" => "a keepass database anywhere",
      "#{SensitivitySpecSupport::HOME}/.password-store/work/aws.gpg" => "anything under ~/.password-store",
      "#{SensitivitySpecSupport::HOME}/.config/google-chrome/Default/Cookies" => "a browser cookie jar",
      "#{SensitivitySpecSupport::HOME}/.config/google-chrome/Default/Login Data" => "a browser password store",
      "#{SensitivitySpecSupport::HOME}/.mozilla/firefox/abc.default/key4.db" => "a firefox key database",
      "#{SensitivitySpecSupport::HOME}/.docker/config.json" => "a docker registry auth",
      "#{SensitivitySpecSupport::HOME}/.kube/config" => "a kubeconfig"
    }.each do |path, what|
      it "denies #{what}" do
        expect(classify(path)).to be_denied
      end
    end

    it "reports a protected reason rather than a credential-shaped one" do
      verdict = classify("#{home}/.ssh/id_ed25519")

      expect(verdict.reason).to eq(:protected)
      expect(verdict).not_to be_credential
      expect(verdict.explanation).to include("protected")
    end

    # Anchoring these to home is what keeps a source file called `Cookies` in a
    # checkout from being permanently unreadable: a denial is not liftable.
    it "anchors the browser names under home, so a project file of the same name is ordinary" do
      expect(classify("app/models/Cookies")).to be_ordinary
      expect(classify("db/key4.db")).to be_ordinary
    end

    it "denies a home-relative path written with a tilde, without expanding it" do
      expect(classify("~/.ssh/id_ed25519")).to be_denied
      expect(classify("~/.aws/credentials")).to be_denied
    end

    # The home prefix is a whole path SEGMENT, not a string prefix: `/home/tester`
    # must not swallow `/home/tester2`. Nothing else in this file pins the `/` in
    # `descends?`, and dropping it makes these three denied -- an unliftable
    # denial reaching into a NEIGHBOUR's tree, which is the same over-reach the
    # anchoring above exists to prevent.
    it "does not let one home swallow a neighbour whose name merely starts the same" do
      expect(classify("/home/tester2/Cookies")).to be_ordinary
      expect(classify("/home/tester2/.config/google-chrome/Default/Login Data")).to be_ordinary
      expect(classify("/home/tester-old/key4.db")).to be_ordinary
    end

    it "applies that boundary to the gated half too, which shares the same test" do
      expect(classify("/home/tester2/Downloads/report.pdf")).to be_ordinary
      expect(classify("/home/tester2/.kube/config")).to be_ordinary
    end
  end

  # A home-anchored table only ever saw ONE home, so an absolute path into
  # anybody else's -- `/root/.ssh/id_rsa`, `/home/other/.netrc` -- walked
  # straight through. The unambiguous names now match anywhere.
  describe "the unambiguous secrets match anywhere, not only under our home" do
    {
      "/root/.ssh/id_rsa" => "another user's ssh key by absolute path",
      "/home/other/.ssh/id_ed25519" => "a second human's ssh key",
      "/mnt/backup/home/tester/.ssh/id_rsa" => "an ssh key inside a mounted backup",
      "/root/.gnupg/pubring.kbx" => "another user's gnupg store",
      "/home/other/.netrc" => "another user's netrc",
      "/root/.aws/credentials" => "another user's aws credentials",
      "/home/other/.password-store/x.gpg" => "another user's password store",
      "/mnt/usb/vault.kdbx" => "a keepass database on removable media"
    }.each do |path, what|
      it "denies #{what}" do
        expect(classify(path)).to be_denied
      end
    end

    it "keeps the .pub exception everywhere the rule now reaches" do
      expect(classify("/root/.ssh/id_rsa.pub")).to be_ordinary
      expect(classify("/home/other/.ssh/id_ed25519.pub")).to be_ordinary
    end

    it "keeps the rule narrow: .ssh alone is not the secret, id_* is" do
      expect(classify("/root/.ssh/known_hosts")).to be_ordinary
      expect(classify("/root/.ssh/authorized_keys")).to be_ordinary
      expect(classify("#{home}/.ssh")).to have_attributes(level: :gated, reason: :credential)
    end

    # A whole-subtree rule has to cover the subtree's ROOT, or a listing shows
    # the directory itself while withholding everything in it. Moving from a
    # home-anchored prefix to an ancestor-segment test lost this.
    it "denies the protected directory itself, not only what is under it" do
      expect(classify("#{home}/.gnupg")).to be_denied
      expect(classify("#{home}/.gnupg/")).to be_denied
      expect(classify("#{home}/.password-store")).to be_denied
      expect(classify("/root/.gnupg")).to be_denied
    end

    it "still requires a whole segment, so a neighbouring name is not the subtree" do
      expect(classify("#{home}/.gnupg-backup/x")).to be_ordinary
      expect(classify("#{home}/.password-store-old")).not_to be_denied
    end

    # The ruling drew this line explicitly: the argument for anchoring was about
    # AMBIGUOUS names, and it survives for them.
    it "leaves the ambiguous names anchored to our home, exactly as before" do
      expect(classify("/root/.config/google-chrome/Default/Cookies")).to be_ordinary
      expect(classify("/root/Downloads/report.pdf")).to be_ordinary
      expect(classify("/root/.kube/config")).to be_ordinary
      expect(classify("/root/.docker/config.json")).to be_ordinary
      expect(classify("/srv/project/.config/lain/provider.env")).to be_ordinary
    end
  end

  describe "a tilde is honoured lexically, whoever it names" do
    it "denies another user's key written with a named tilde" do
      expect(classify("~someone/.ssh/id_rsa")).to be_denied
      expect(classify("~someone/.gnupg/secring.gpg")).to be_denied
    end

    # A named tilde is rewritten to the INJECTED home -- a pure string
    # substitution, never getpwnam -- so the home-anchored half sees it too.
    it "gates another user's personal directory, through the same rewrite" do
      expect(classify("~someone/Downloads/x.pdf")).to be_gated
      expect(classify("~someone/.config/gh/hosts.yml")).to be_denied
    end

    it "treats a bare tilde as the home directory itself" do
      expect(classify("~")).to be_ordinary
      expect(classify("~/.netrc")).to be_denied
    end

    it "leaves a tilde that is not the first segment alone" do
      expect(classify("/tmp/~someone/.ssh/id_rsa")).to be_denied
      expect(classify("/tmp/~backup/notes.md")).to be_ordinary
    end
  end

  # Scenario: A system secret is refused for every agent and every mode
  describe "the account and sudo files, anchored at the filesystem root" do
    %w[/etc/shadow /etc/gshadow /etc/shadow- /etc/gshadow- /etc/sudoers /etc/sudoers.d/90-x
       /etc/../etc/shadow].each do |path|
      it "denies #{path} as a system file" do
        expect(classify(path)).to have_attributes(level: :denied, reason: :system)
      end
    end

    it "explains the refusal as a system account or privilege file" do
      expect(classify("/etc/shadow").explanation).to eq("a system account or privilege file")
    end

    # Scenario: A project file with the same tail is not refused
    it "leaves a project file with the same tail alone" do
      expect(classify("etc/shadow")).not_to be_denied
      expect(classify("#{cwd}/etc/sudoers.d/90-x")).not_to be_denied
    end

    it "requires a whole segment, so a neighbouring name is not the file" do
      expect(classify("/etc/shadowsocks/config.json")).to be_ordinary
    end

    it "is never a verdict the secret oracle may approve" do
      expect(classify("/etc/sudoers")).not_to be_oracle_approvable
    end

    it "names a rule by its absolute path" do
      rule = Lain::Sensitivity::Rule.absolute("/etc/shadow", level: :denied, reason: :system)

      expect(rule.label).to eq("/etc/shadow")
    end
  end

  describe "a rule's anchor" do
    let(:stray) do
      Lain::Sensitivity::Rule.new(level: :denied, reason: :system, under: "etc", inside: nil, name: nil, except: nil,
                                  anchor: :elsewhere)
    end

    it "refuses to match on an anchor it does not know, rather than guessing one" do
      anchors = Lain::Sensitivity::Anchors.new(home:, root: cwd)

      expect { stray.matches?("/etc/x", anchors) }.to raise_error(ArgumentError, /elsewhere/)
    end

    it "refuses to label an anchor it does not know" do
      expect { stray.label }.to raise_error(ArgumentError, /elsewhere/)
    end

    # A root of `/` is the one anchor that already ends in the separator.
    it "reads a project root of / as holding every absolute path" do
      rules = Lain::Sensitivity::Rules.from({ "denied" => ["/"] })
      everything = described_class.new(home:, cwd: "/", root: "/", rules:)

      expect(everything.classify("/srv/notes.md")).to have_attributes(level: :denied, reason: :configured)
    end
  end

  describe "gated, credential-shaped" do
    %w[
      .env .env.local .env.production .envrc server.pem bundle.p12 .npmrc .pypirc .gitconfig
      terraform.tfstate prod.tfvars
    ].each do |name|
      it "gates #{name} for its credential shape" do
        verdict = classify("project/config/#{name}")

        expect(verdict).to be_gated
        expect(verdict.reason).to eq(:credential)
        expect(verdict).to be_credential
        expect(verdict.explanation).to include("credential")
      end
    end

    # `.gitconfig` was already gated for its credential shape while `.git/config`
    # -- which routinely carries a token in a remote URL -- was ordinary. An
    # asymmetry in the table, not a position anybody took.
    it "gates a repository's own .git/config, as it already gated .gitconfig" do
      expect(classify(".git/config")).to be_gated
      expect(classify("vendor/dep/.git/config").reason).to eq(:credential)
      expect(classify("#{home}/work/repo/.git/modules/x/config")).to be_gated
    end

    it "leaves an ordinary config outside a .git directory alone" do
      expect(classify("config")).to be_ordinary
      expect(classify("app/config")).to be_ordinary
      expect(classify(".git/HEAD")).to be_ordinary
    end

    it "gates a dotenv variant wherever it sits, root or nested" do
      expect(classify(".env")).to be_gated
      expect(classify("services/api/.env.local")).to be_gated
    end

    it "does not gate a name that merely starts the same way" do
      expect(classify("lib/environment.rb")).to be_ordinary
      expect(classify("doc/envrc.md")).to be_ordinary
    end
  end

  # The credential files an automatic reader released verbatim, because this
  # tier was sized for a world where a human is still asked. Widening costs a
  # prompt on `read_file` and a withheld listing row for each, which is this
  # half's stated bargain.
  describe "gated, the named credential files" do
    {
      "config/master.key" => "a Rails master key",
      "certs/server.key" => "any private key file",
      "#{SensitivitySpecSupport::HOME}/.pgpass" => "a postgres password file",
      "#{SensitivitySpecSupport::HOME}/.bash_history" => "a shell history",
      "#{SensitivitySpecSupport::HOME}/.zsh_history" => "another shell's history",
      "#{SensitivitySpecSupport::HOME}/.ssh/config" => "an ssh client config",
      "#{SensitivitySpecSupport::HOME}/.config/rclone/rclone.conf" => "an rclone remote config",
      "#{SensitivitySpecSupport::HOME}/.local/share/keyrings/login.keyring" => "a login keyring",
      "#{SensitivitySpecSupport::HOME}/.local/share/keyrings/user.keystore" => "anything under a keyrings directory"
    }.each do |path, what|
      it "gates #{what} for its credential shape" do
        expect(classify(path)).to have_attributes(level: :gated, reason: :credential)
      end
    end

    it "gates a bare private key anywhere, not only inside .ssh" do
      %w[id_rsa deploy/id_ed25519 backup/id_ecdsa id_rsa.old].each do |path|
        expect(classify(path)).to have_attributes(level: :gated, reason: :credential)
      end
    end

    it "leaves the public half ordinary, and keeps a key inside .ssh denied" do
      expect(classify("deploy/id_ed25519.pub")).to be_ordinary
      expect(classify("id_rsa.pub")).to be_ordinary
      expect(classify("#{home}/.ssh/id_rsa")).to be_denied
    end

    it "gates a DSA key outside .ssh too, the algorithm the first list forgot" do
      expect(classify("backup/id_dsa")).to have_attributes(level: :gated, reason: :credential)
      expect(classify("backup/id_dsa.pub")).to be_ordinary
    end

    it "offers, for every built-in gated entry, a sample the entry itself matches" do
      anchors = Lain::Sensitivity::Anchors.new(home:, root: cwd)

      unmatched = described_class::GATED.reject do |rule|
        rule.samples(anchors).all? { |path| rule.matches?(path, anchors) }
      end

      expect(unmatched).to be_empty
    end
  end

  # Credential stores an automatic reader could still reach by name, each with
  # the path its tool really writes.
  describe "gated, the credential stores the first table missed" do
    {
      "#{SensitivitySpecSupport::HOME}/.ssh/deploy" => "a key in ~/.ssh under a name that is not id_*",
      "#{SensitivitySpecSupport::HOME}/.ssh/keys/github" => "a key nested beneath ~/.ssh",
      "#{SensitivitySpecSupport::HOME}/.kube/config.bak" => "a kubeconfig backup",
      "#{SensitivitySpecSupport::HOME}/.kube/config-staging" => "a second kubeconfig"
    }.each do |path, what|
      it "gates #{what} for its credential shape" do
        expect(classify(path)).to have_attributes(level: :gated, reason: :credential)
      end
    end

    it "leaves the public keys and known hosts in ~/.ssh ordinary" do
      expect(classify("#{home}/.ssh/deploy.pub")).to be_ordinary
      expect(classify("#{home}/.ssh/known_hosts")).to be_ordinary
    end

    it "keeps the kubeconfig itself denied, and the rest of ~/.kube ordinary" do
      expect(classify("#{home}/.kube/config")).to be_denied
      expect(classify("#{home}/.kube/cache/discovery.json")).to be_ordinary
    end

    it "gates a kube config backup on the path read_file asks about" do
      policy = Lain::Sensitivity::Policy.new(sensitivity:)
      read = Lain::Effect::ToolCall.new(tool_use_id: "tu_1", name: "read_file",
                                        input: { "path" => "#{home}/.kube/config.bak" })

      expect(policy.gates?(read, cwd:)).to be(true)
    end
  end

  # A live credential read, MEASURED rather than reasoned about: a canary key
  # set on the session was read straight back out of a child's own
  # `/proc/self/environ`. `Exec::ChildEnv` now withholds an inherited
  # secret-shaped name, but a key lent on purpose still lands there, as does
  # every secret of another same-user process. And `/proc/PID/cmdline` is mode 444 and
  # owned by the reader, so a same-user process invoked with `--api-key=...`
  # hands its argv to anything that opens it -- verified on this box.
  #
  # GATED and not DENIED on the tier's own stated criterion: someone debugging
  # their own process may legitimately read an environ, and being wrong here
  # costs one prompt. Nothing here claims all of `/proc` is off limits.
  describe "gated, the process filesystem" do
    where(:name) { [["environ"], ["cmdline"]] }
    with_them do
      it "gates the file, which carries the session's own credentials" do
        verdict = classify("/proc/self/#{name}")

        expect(verdict).to be_gated
        expect(verdict.reason).to eq(:credential)
        expect(verdict).to be_credential
      end

      it "gates the file of another process too, not only self's" do
        expect(classify("/proc/1/#{name}")).to be_gated
        expect(classify("/proc/12345/#{name}")).to be_gated
      end
    end

    # The rule is {Rule.within}, so it matches a `proc` SEGMENT anywhere rather
    # than an absolute prefix -- `./proc/environ` in a checkout is gated too.
    # Over-broad, failing closed, and costing one prompt, which is this tier's
    # whole bargain; contorting the pattern to dodge it would buy nothing.
    it "also gates a proc/environ that is not the real one, and that is the trade" do
      expect(classify("vendor/proc/environ")).to be_gated
    end

    # Deliberately UNCHANGED. `/proc/self/maps` leaks address-space layout, not
    # credentials, and no tier here moves on an argument nobody measured.
    it "leaves the rest of /proc ordinary, including maps" do
      expect(classify("/proc/self/maps")).to be_ordinary
      expect(classify("/proc/self/status")).to be_ordinary
      expect(classify("/proc/cpuinfo")).to be_ordinary
    end

    # The neighbouring name test, on `environment.rb`'s precedent: a whole
    # basename, never a prefix.
    it "does not gate a name that merely starts the same way" do
      expect(classify("/proc/self/environment")).to be_ordinary
      expect(classify("lib/cmdline_parser.rb")).to be_ordinary
    end
  end

  describe "gated, out of scope" do
    where(:dir) { [["Downloads"], ["Documents"], ["Desktop"], ["Pictures"]] }
    with_them do
      it "gates the folder for a reason that is not credential shape" do
        verdict = classify("#{home}/#{dir}/report.pdf")

        expect(verdict).to be_gated
        expect(verdict.reason).to eq(:out_of_scope)
        expect(verdict).not_to be_credential
      end
    end

    it "gates the directory itself, not only what is under it" do
      expect(classify("#{home}/Downloads")).to be_gated
    end

    it "leaves a project directory of the same name ordinary, because the rule is anchored at home" do
      expect(classify("site/Documents/index.md")).to be_ordinary
    end
  end

  describe "gated, lain's own configuration and records" do
    let(:state) { "#{home}/.local/state/lain" }
    let(:records) do
      ["#{home}/.config/lain/config.rb", "#{state}/sessions", "#{state}/sessions/0a1b2c3d4e5f/20261121T1-1.ndjson",
       "#{state}/queue/log.ndjson", "#{state}/queue/pending/x.json", "#{state}/trust/0a1b2c3d4e5f",
       "#{state}/grants/0a1b2c3d4e5f/grants.ndjson", "#{state}/grants/0a1b2c3d4e5f/grants.lock",
       "#{state}/improvements.ndjson"]
    end

    it "gates the user config and each private state container" do
      records.each do |path|
        expect(classify(path)).to have_attributes(level: :gated, reason: :lain_records), path
        expect(classify(path).explanation).to eq("lain's own configuration or records")
      end
    end

    it "leaves the rest of the state and config homes readable, a container's look-alike name included" do
      %W[#{state}/answers/0a1b2c3d4e5f/answer.md #{state}/epics/0a1b2c3d4e5f/epic.md
         #{state}/worktrees/0a1b2c3d4e5f/child/lib/a.rb #{state}/sessions-old/x #{home}/.config/lain/notes.md]
        .each { |path| expect(classify(path)).to be_ordinary, path }
    end

    it "is never approvable by an oracle" do
      expect(classify("#{state}/sessions")).not_to be_oracle_approvable
    end

    # The only exempt list is a project's, so lifting either would let a
    # checkout open the user's config or another session's records.
    it "keeps the user config and a record gated when a project exemption names them" do
      rules = Lain::Sensitivity::Rules.from({ "exempt" => %w[~/.config/lain/config.rb
                                                             ~/.local/state/lain/sessions/x.ndjson] })
      exempting = described_class.new(home:, cwd:, rules:)

      expect(exempting.classify("#{home}/.config/lain/config.rb")).to have_attributes(reason: :lain_records)
      expect(exempting.classify("#{state}/sessions/x.ndjson")).to have_attributes(reason: :lain_records)
    end

    it "still refuses an exemption of the project's own .lain config" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["/.lain/config.rb"] }) }
        .to raise_error(Lain::Config::Refusal, /exempt/)
    end

    context "with a state and config home reached through a symlink" do
      def paths_at(state, conf)
        Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => state, "XDG_CONFIG_HOME" => conf })
      end

      let(:resolved) do
        Lain::Sensitivity::Records.of(paths_at("/srv/state-link", "/srv/conf-link"),
                                      states: %w[/srv/state-real/lain/sessions],
                                      files: %w[/srv/conf-real/lain/config.rb])
      end
      let(:sensitivity) { described_class.new(home:, cwd:, records: resolved) }

      it "gates both spellings, as written and as resolved" do
        %w[/srv/state-link/lain/sessions/x /srv/state-real/lain/sessions/x /srv/conf-link/lain/config.rb
           /srv/conf-real/lain/config.rb].each do |path|
          expect(classify(path)).to have_attributes(reason: :lain_records), path
        end
      end
    end

    context "with a non-default XDG state and config home" do
      let(:paths) do
        Lain::Paths.new(env: { "HOME" => home, "XDG_STATE_HOME" => "/srv/state", "XDG_CONFIG_HOME" => "/srv/conf" })
      end
      let(:sensitivity) { described_class.new(home:, cwd:, records: Lain::Sensitivity::Records.of(paths)) }

      it "gates them where they really are" do
        %w[/srv/state/lain/sessions /srv/state/lain/queue /srv/conf/lain/config.rb].each do |path|
          expect(classify(path)).to have_attributes(level: :gated, reason: :lain_records), path
        end
      end

      it "no longer gates the default spellings, which hold nothing of lain's" do
        expect(classify("#{state}/sessions/x.ndjson")).to be_ordinary
      end
    end
  end

  describe "lain's own records through the policy, beside a read root", :seam do
    around do |example|
      Dir.mktmpdir do |dir|
        @base = File.realpath(dir)
        example.run
      end
    end

    let(:root) { "#{@base}/proj" }
    let(:home) { "#{@base}/home" }
    let(:state) { "#{home}/.local/state/lain" }
    let(:spill) { "#{state}/answers/0a1b2c3d4e5f" }
    let(:policy) do
      Lain::Sensitivity::Policy.new(sensitivity: described_class.new(home:, cwd: root, root:), home:, root:,
                                    read_roots: [spill])
    end

    def gates?(path, name: "read_file", input: {})
      call = Lain::Effect::ToolCall.new(tool_use_id: "t", name:, input: { "path" => path, **input })
      policy.gates?(call, cwd: root)
    end

    before do
      FileUtils.mkdir_p([root, spill, "#{state}/sessions/0a1b2c3d4e5f"])
      File.write("#{spill}/answer.md", "x")
      File.write("#{state}/sessions/0a1b2c3d4e5f/s.ndjson", "{}")
    end

    it "reads inside the read root, and a read root wins only for its own subtree" do
      expect(gates?("#{spill}/answer.md")).to be(false)
      expect(gates?("#{state}/sessions/0a1b2c3d4e5f/s.ndjson")).to be(true)
    end

    it "gates a read and a write of a trust mark for lain's records, never for its location alone" do
      mark = "#{state}/trust/0a1b2c3d4e5f"

      expect(gates?(mark)).to be(true)
      expect(gates?(mark, name: "write_file", input: { "content" => "x" })).to be(true)
      expect(policy.classify(mark).reason).to eq(:lain_records)
    end
  end

  describe "gated by a name or a directory that names a secret" do
    ["password.txt", "Password.TXT", "secrets/prod", ".secrets/x", "my-secrets/x", "credentials/x", "private/x",
     "auth/x", "api_key.txt", "secrets.toml", "passwords.txt", "secrets.yml", "secrets.yaml", "credentials.json",
     ".git-credentials", ".vault-token", "vault-pass.txt", "pass.txt", "passcode.txt", "api_keys.txt", "api_keys.json",
     "apikeys.txt", "mysecrets.txt", "api_keys/prod", "dbPassword.txt", "dbToken.txt", "vaultPass.yml"].each do |path|
      it "gates #{path}" do
        expect(classify(path)).to have_attributes(level: :gated, reason: :named)
      end
    end

    it "gates a suffix word that follows a digit" do
      expect(classify("#{home}/.config/1Password/1password.sqlite")).to have_attributes(level: :gated, reason: :named)
    end

    # A name outranks a credential store's own entry, so a survey masks the
    # store whole too.
    it "answers for the name of a credential store an older entry also lists" do
      ["config/credentials.yml.enc", "#{home}/.gem/credentials", "#{home}/.vault-token", "project/.vault-token",
       "#{home}/.cargo/credentials.toml", "#{home}/.config/gcloud/application_default_credentials.json",
       "#{home}/.terraform.d/credentials.tfrc.json", "#{home}/.azure/msal_token_cache.json"].each do |path|
        expect(classify(path)).to have_attributes(level: :gated, reason: :named), path
      end
    end

    it "never lifts a denial whose path also names a secret" do
      expect(["#{home}/.aws/credentials", "#{home}/.password-store/site.gpg", "#{home}/.ssh/id_rsa"]
        .map { |path| classify(path) }).to all(have_attributes(level: :denied, reason: :protected))
    end

    # Its own reason, because a survey masks a name-gated file whole while a
    # credential-shaped one keeps its region-level masking.
    it "says why apart from a credential shape" do
      expect(classify("password.txt").explanation).to eq("a name or directory naming a secret")
      expect(classify(".env").reason).to eq(:credential)
    end

    ["AUTHORS", "README", "lib/session.rb", "lib/auth/token.rb", "token.ts", "tokenizer.json", "compass.yml",
     "spec/fixtures/sessions/a.ndjson", "passport.txt", "mytoken.txt", "getPassword.php", "JsonToken.cs",
     "AuthToken.hpp", "useAuth.vue", "getPassword.kts", "PasswordField.dart", "useAuth.svelte", "TokenStore.scala",
     "authToken.hh", "AuthToken.hxx", "dbToken.m", "dbToken.mm", "apiKeys.pyi",
     "app/views/passwords/new.html.erb"].each do |path|
      it "leaves #{path} ordinary" do
        expect(classify(path)).to be_ordinary
      end
    end

    it "reads api and key as a word only when they sit side by side" do
      expect(classify("api-docs/key.txt")).to be_ordinary
      expect(classify("docs/api-key.json")).to be_gated
      expect(classify("docs/APIKey.json")).to be_gated
    end

    it "leaves a markdown doc ordinary whatever its name or directory says" do
      %w[secrets.md planning/qa/scenarios/secret-boundary.md docs/private/notes.md].each do |path|
        expect(classify(path)).to be_ordinary, path
      end
      expect([classify("secrets.toml"), classify("password.txt")]).to all(be_gated)
    end

    it "gates a data file under a secret-named directory whatever its own name" do
      expect(classify("config/secrets/database.yml")).to be_gated
      expect(classify("config/secrets/loader.rb")).to be_ordinary
    end

    context "with a project rooted under a directory that names a secret" do
      let(:root) { "/home/u/private/app" }
      let(:rooted) { described_class.new(home:, cwd: root, root:) }

      it "does not count an ancestor of the root" do
        expect(%w[README Gemfile.lock config/database.yml].map { |path| rooted.classify(path) }).to all(be_ordinary)
      end

      it "still counts a directory below the root" do
        expect(rooted.classify("private/notes.txt")).to be_gated
      end
    end

    it "leaves a root that names a secret ordinary, however the path reaches it" do
      root = "/srv/private"
      at_root = described_class.new(home:, cwd: root, root:)
      below = described_class.new(home:, cwd: "#{root}/app", root:)

      expect([at_root.classify("."), at_root.classify("app/.."), below.classify(".."), below.classify(root)])
        .to all(be_ordinary)
    end

    it "counts from the cwd when there is no root" do
      under = described_class.new(home:, cwd: "/srv/secrets/app")

      expect(under.classify("notes.txt")).to be_ordinary
      expect(under.classify("secrets/notes.txt")).to be_gated
    end

    # Paid on every classify of every path a tool names, so the ordinary data
    # path through the rule must cost nothing to ask.
    it "asks the name rule about a data path without allocating" do
      rule = described_class::GATED.grep(described_class::NameRule).first
      anchors = Lain::Sensitivity::Anchors.new(home:, root: cwd)
      path = "#{cwd}/spec/fixtures/vcr_cassettes/e2e/plain_chat_journey.yml"
      rule.matches?(path, anchors)
      probe = -> { GC.stat(:total_allocated_objects) }
      empty = -probe.call + probe.call
      before = probe.call
      rule.matches?(path, anchors)

      expect(probe.call - before - empty).to eq(0)
    end

    context "when the call runs in a checkout outside the root" do
      let(:root) { "/home/u/app" }
      let(:checkout) { "/home/u/.local/state/lain/worktrees/abc/w1" }
      let(:rooted) { described_class.new(home:, cwd: root, root:) }

      it "reads directory names below the call's cwd as well" do
        expect(rooted.classify("#{checkout}/secrets/prod.yml")).to be_ordinary
        expect(rooted.classify("#{checkout}/secrets/prod.yml", within: checkout))
          .to have_attributes(level: :gated, reason: :named)
        expect(rooted.classify("#{checkout}/README", within: checkout)).to be_ordinary
      end

      it "never counts an ancestor of the call's cwd, nor a cwd that holds the root" do
        private_checkout = "/srv/private/w1"

        expect(rooted.classify("#{private_checkout}/README", within: private_checkout)).to be_ordinary
        expect(rooted.classify(private_checkout, within: private_checkout)).to be_ordinary
        expect(rooted.classify("#{root}/README", within: "/home")).to be_ordinary
        expect(described_class.new(home:, cwd: "/home/u/private/app", root: "/home/u/private/app")
          .classify("/home/u/private/app/README", within: "/")).to be_ordinary
      end

      it "leaves an exemption standing in the checkout" do
        rules = Lain::Sensitivity::Rules.from({ "exempt" => ["prod.yml"] })
        exempting = described_class.new(home:, cwd: root, root:, rules:)

        expect(exempting.classify("#{checkout}/secrets/prod.yml", within: checkout)).to be_exempt
      end
    end

    it "reads only the name of a file outside the root" do
      expect(classify("/etc/app/token.json")).to be_gated
      expect(classify("/etc/secrets/app.conf")).to be_ordinary
    end
  end

  describe "credential file variants, recognised by name" do
    def levels(names) = names.to_h { |name| [name, classify("#{home}/#{name}").level] }

    it "keeps a variant of the netrc name denied" do
      expect(levels(%w[_netrc netrc .netrc.bak .netrc.old])).to eq(
        "_netrc" => :denied, "netrc" => :denied, ".netrc.bak" => :denied, ".netrc.old" => :denied
      )
    end

    it "keeps a variant of the pgpass name gated" do
      expect(levels(%w[.pgpass.bak pgpass .pgpass2]).values).to all(eq(:gated))
    end

    it "gates the named credential stores" do
      names = %w[.authinfo .msmtprc .fetchmailrc .htpasswd .vault_pass .vault-password passwords.txt]

      expect(levels(names).values).to all(eq(:gated))
    end

    it "gates the cloud-tool credential files and their backups" do
      expect(levels(%w[.s3cfg .boto .dockercfg .s3cfg.bak .boto.old]).values).to all(eq(:gated))
    end

    it "leaves the AWS SDK's boto names ordinary while .boto stays gated" do
      expect(levels(%w[boto boto3 .boto3 site-packages/boto3]).values).to all(eq(:ordinary))
      expect(levels(%w[.boto .boto.bak]).values).to all(eq(:gated))
    end

    it "keeps numbered and doubled backups denied or gated" do
      expect(levels(%w[.netrc.1 .netrc.~1~ .netrc.bak~]).values).to all(eq(:denied))
      expect(levels(%w[.pgpass.1 .pgpass.~2~ .pgpass.old~]).values).to all(eq(:gated))
    end

    it "refuses an exemption that would lift the backup spellings of several stores" do
      ["*~", "[!.]*rc"].each do |pattern|
        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /lifts/)
      end
    end

    it "leaves ordinary names ordinary" do
      names = %w[Gemfile.lock notes.txt env gitconfig npmrc netrc_helper.rb pgpass.md]

      expect(levels(names).values).to all(eq(:ordinary))
    end
  end

  describe Lain::Sensitivity::Name do
    it "lists a basename, then its unsuffixed form, then its dotted form" do
      expect(described_class.stems("_netrc.bak")).to eq(%w[_netrc.bak _netrc .netrc])
    end

    it "strips one backup suffix or trailing digits" do
      expect(described_class.stems(".pgpass2")).to eq(%w[.pgpass2 .pgpass])
      expect(described_class.stems(".netrc.~1~")).to eq(%w[.netrc.~1~ .netrc])
      expect(described_class.stems("x~")).to eq(%w[x~ x .x])
    end

    it "lists a plain dotfile once" do
      expect(described_class.stems(".netrc")).to eq([".netrc"])
    end
  end

  describe "ordinary paths" do
    it "classes a source file under a project root as ordinary" do
      verdict = classify("lib/lain/session.rb")

      expect(verdict).to be_ordinary
      expect(verdict.reason).to eq(:none)
      expect(verdict).not_to be_credential
    end

    it "classes an absolute source path as ordinary" do
      expect(classify("/srv/lain/lib/lain/session.rb")).to be_ordinary
    end
  end

  describe "lockfiles of package checksums" do
    lockfiles = %w[Gemfile.lock Cargo.lock package-lock.json yarn.lock pnpm-lock.yaml poetry.lock Pipfile.lock
                   composer.lock go.sum uv.lock flake.lock Package.resolved mix.lock pubspec.lock deno.lock
                   go.work.sum .terraform.lock.hcl]

    lockfiles.each do |name|
      it "classes #{name} as ordinary, for its checksums" do
        verdict = classify("vendor/app/#{name}")

        expect([verdict.level, verdict.reason]).to eq(%i[ordinary checksums])
        expect(sensitivity.checksums?("vendor/app/#{name}")).to be(true)
      end
    end

    it "names only those files, not a spelling near one" do
      %w[Cargo.lock.bak my-Cargo.lock go.sum.txt flake.lock.bak notes.txt].each do |path|
        expect(classify(path).reason).to eq(:none), path
        expect(sensitivity.checksums?(path)).to be(false), path
      end
    end

    it "lets a directory that names a secret still gate one" do
      expect(classify("secrets/Cargo.lock")).to be_gated
      expect(sensitivity.checksums?("secrets/Cargo.lock")).to be(false)
    end

    it "lets a secret-named directory in a checkout outside the base still gate one" do
      path = "/srv/other/secrets/Cargo.lock"

      expect(sensitivity.classify(path, within: "/srv/other")).to have_attributes(level: :gated, reason: :named)
      expect(sensitivity.checksums?(path, within: "/srv/other")).to be(false)
    end

    it "lets a project's own gated rule still gate one" do
      gated = described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from({ "gated" => ["go.sum"] }))

      expect(gated.classify("go.sum")).to be_gated
      expect(gated.checksums?("go.sum")).to be(false)
    end

    it "lets the secret oracle approve one, as any ordinary file" do
      expect(Lain::Sensitivity::Verdict.new(level: :ordinary, reason: :checksums)).to be_oracle_approvable
    end
  end

  describe "the name a classify reads once" do
    let(:seen) { [] }

    let(:recorder) do
      log = seen
      Class.new(SimpleDelegator) do
        define_method(:matches?) do |*args|
          log << args
          __getobj__.matches?(*args)
        end
      end
    end
    let(:recording) do
      copy = sensitivity.dup
      copy.instance_variable_set(:@rules, sensitivity.instance_variable_get(:@rules).map { recorder.new(_1) })
      copy
    end

    def classify(path) = recording.classify(path)

    it "hands every rule the same basename and segments objects" do
      classify("/srv/project/lib/lain/session.rb")

      parts = seen.map { |_path, _anchors, base, segments| [base, segments] }
      expect(parts.size).to be > 50
      expect(parts.flatten).to all(be_truthy)
      expect(parts.map { |base, _| base.object_id }.uniq.size).to eq(1)
      expect(parts.map { |_, segments| segments.object_id }.uniq.size).to eq(1)
    end

    it "gives them the path's basename and segments" do
      classify("/srv/project/lib/lain/session.rb")

      _path, _anchors, base, segments = seen.first
      expect(base).to eq("session.rb")
      expect(segments).to eq(["", "srv", "project", "lib", "lain", "session.rb"])
    end
  end

  describe "config may widen and may never narrow" do
    let(:rules) do
      Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"], "exempt" => ["~/.netrc"] })
    end
    let(:sensitivity) { described_class.new(home:, cwd:, rules:) }

    it "denies a pattern the config added" do
      verdict = classify("x.secret")

      expect(verdict).to be_denied
      expect(verdict.reason).to eq(:configured)
    end

    it "still denies a built-in denied path the config tried to exempt" do
      verdict = classify("#{home}/.netrc")

      expect(verdict).to be_denied
      expect(verdict.reason).to eq(:protected)
    end

    it "lets an exemption lift a GATED path, which is the whole use for the key" do
      rules = Lain::Sensitivity::Rules.from({ "exempt" => [".gitconfig"] })

      expect(described_class.new(home:, cwd:, rules:).classify("project/.gitconfig")).to be_ordinary
    end

    it "gates a pattern the config added at the gated strength" do
      rules = Lain::Sensitivity::Rules.from({ "gated" => ["*.sealed"] })
      verdict = described_class.new(home:, cwd:, rules:).classify("keys/team.sealed")

      expect(verdict).to be_gated
      expect(verdict.reason).to eq(:configured)
    end

    it "behaves identically to no config when the table is absent" do
      expect(described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from(nil)).classify(".env")).to be_gated
    end
  end

  # A home-anchored exemption names a PLACE. At that exact path it lifts
  # whatever is there; beneath it, it may lift a personal directory's gate but
  # never a credential's, so `exempt = ["~/src"]` cannot ungate every `.env` and
  # key in every project under it.
  describe "a home-anchored exemption, at its path and beneath it" do
    def with(*exempt) = described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from({ "exempt" => exempt }))

    it "keeps a credential-shaped name beneath an exempted directory gated" do
      src = with("~/src")

      expect(src.classify("#{home}/src/app/config/master.key")).to have_attributes(level: :gated, reason: :credential)
      expect(src.classify("#{home}/src/id_rsa")).to be_gated
      expect(src.classify("#{home}/src/app/.env")).to be_gated
      expect(src.classify("#{home}/src/app/README.md")).to be_ordinary
    end

    it "opens a personal directory without opening the credentials inside it" do
      downloads = with("~/Downloads")

      expect(downloads.classify("#{home}/Downloads")).to have_attributes(level: :ordinary, reason: :exempt)
      expect(downloads.classify("#{home}/Downloads/x.pdf")).to have_attributes(level: :ordinary, reason: :exempt)
      expect(downloads.classify("#{home}/Downloads/.env")).to be_gated
      expect(downloads.classify("#{home}/Downloads/x.key")).to be_gated
    end

    it "still lifts the one file it names exactly" do
      named = with("~/.gitconfig", "~/src/app/.env")

      expect(named.classify("#{home}/.gitconfig")).to have_attributes(level: :ordinary, reason: :exempt)
      expect(named.classify("#{home}/src/app/.env")).to have_attributes(level: :ordinary, reason: :exempt)
      expect(named.classify("#{home}/src/other/.env")).to be_gated
    end
  end

  describe "the project's own Ruby under .lain" do
    let(:root) { "/srv/project" }
    let(:guarded) { described_class.new(home:, cwd: root, root:) }

    it "gates every .rb file beneath the project's .lain but its config, absolute or relative" do
      %w[.lain/services.rb .lain/summarizers.rb .lain/deep/x.rb].each do |path|
        expect(guarded.classify(path)).to have_attributes(level: :gated, reason: :protected), path
        expect(guarded.classify("#{root}/#{path}")).to have_attributes(level: :gated, reason: :protected), path
      end
    end

    it "leaves the project's own config.rb ordinary to read, absolute or relative" do
      [".lain/config.rb", "#{root}/.lain/config.rb"].each do |path|
        expect(guarded.classify(path)).to be_ordinary, path
      end
    end

    it "still gates a config.rb nested deeper under .lain" do
      expect(guarded.classify(".lain/deep/config.rb")).to have_attributes(level: :gated, reason: :protected)
    end

    it "leaves other files and other directories' .lain alone" do
      expect(guarded.classify(".lain/config.toml")).to be_ordinary
      expect(guarded.classify("lib/config.rb")).to be_ordinary
      expect(guarded.classify("/srv/other/.lain/config.rb")).to be_ordinary
    end

    it "is not lifted by an exemption the config already accepted" do
      rules = Lain::Sensitivity::Rules.from({ "exempt" => [".gitconfig"] })

      expect(described_class.new(home:, cwd: root, root:, rules:).classify(".lain/services.rb")).to be_gated
    end

    it "refuses a config exempting it, naming the pattern" do
      ["/.lain/config.rb", "/.lain/services.rb", "*.rb", "config.rb"].each do |pattern|
        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }, path: "/p/.lain/config.toml") }
          .to raise_error(Lain::Config::Refusal, /config\.toml: .*exempt.*#{Regexp.escape(pattern.inspect)}/), pattern
      end
    end

    it "still accepts an exemption of some other project file" do
      rules = Lain::Sensitivity::Rules.from({ "exempt" => ["/fixtures/.env", "/lib/config.rb"] })
      sensitivity = described_class.new(home:, cwd: root, root:, rules:)

      expect(sensitivity.classify("fixtures/.env")).to be_ordinary
      expect(sensitivity.classify("lib/config.rb")).to be_ordinary
      expect(guarded.classify("other/.env")).to be_gated
    end

    it "needs no root to build, since a checkout-less classifier has no project Ruby to guard" do
      expect(classify(".lain/config.rb")).to be_ordinary
    end
  end

  describe "the project's own Ruby through the policy, as the board builds it", :seam do
    around do |example|
      Dir.mktmpdir do |dir|
        @base = File.realpath(dir)
        example.run
      end
    end

    let(:root) { "#{@base}/proj" }
    let(:home) { "#{@base}/home" }
    let(:policy) do
      Lain::Sensitivity::Policy.new(sensitivity: described_class.new(home:, cwd: root, root:), home:, root:)
    end

    def gates?(name, input) = policy.gates?(Lain::Effect::ToolCall.new(tool_use_id: "t", name:, input:), cwd: root)

    before do
      FileUtils.mkdir_p(["#{root}/.lain", "#{root}/lib", home])
      File.write("#{root}/.lain/config.rb", "x")
      File.symlink("#{root}/.lain/config.rb", "#{root}/lib/innocent.txt")
    end

    it "parks a write to .lain/config.rb and a read of its sibling Ruby, and lets a read of the config through" do
      expect(gates?("write_file", { "path" => ".lain/config.rb", "content" => "x" })).to be(true)
      expect(gates?("edit_file", { "path" => ".lain/config.rb", "old_string" => "x", "new_string" => "y" })).to be(true)
      expect(gates?("read_file", { "path" => ".lain/services.rb" })).to be(true)
      expect(gates?("read_file", { "path" => ".lain/config.rb" })).to be(false)
    end

    it "lets every read tool through for the config, and masks nothing of its listing" do
      expect([gates?("grep", { "pattern" => "x", "path" => ".lain/config.rb" }),
              gates?("glob", { "pattern" => "config.rb", "path" => ".lain" }),
              gates?("list_files", { "path" => ".lain" })]).to eq([false] * 3)
      expect(policy.mask_paths(["#{root}/.lain/config.rb"], cwd: root)).to be_empty
    end

    it "parks a write through a symlink that lands on it" do
      expect(gates?("write_file", { "path" => "lib/innocent.txt", "content" => "x" })).to be(true)
    end

    it "leaves an ordinary project file alone" do
      expect(gates?("write_file", { "path" => "lib/a.rb", "content" => "x" })).to be(false)
    end
  end

  # A leading `/` anchors a pattern at the project root, which a committed
  # config can name wherever the checkout lives. A trailing `/` is a directory
  # and everything beneath it, and only the keys that add may say that.
  describe "a project-anchored pattern" do
    let(:root) { "/srv/project" }

    def rooted(table, cwd: root) = described_class.new(home:, cwd:, root:, rules: Lain::Sensitivity::Rules.from(table))

    it "denies an anchored directory, everything beneath it, and nothing of the same name elsewhere" do
      vault = rooted({ "denied" => ["/vault/"] })

      expect(vault.classify("#{root}/vault")).to have_attributes(level: :denied, reason: :configured)
      expect(vault.classify("vault/a.txt")).to have_attributes(level: :denied, reason: :configured)
      expect(vault.classify("#{root}/vault/deep/b.txt")).to be_denied
      expect(vault.classify("#{root}/lib/vault/a.txt")).to be_ordinary
      expect(vault.classify("/srv/other/vault/a.txt")).to be_ordinary
      expect(vault.classify("#{root}/vaults/a.txt")).to be_ordinary
    end

    it "resolves a relative word from a cwd below the root against the root's anchor" do
      vault = rooted({ "denied" => ["/vault/"] }, cwd: "#{root}/lib")

      expect(vault.classify("../vault/a.txt")).to be_denied
      expect(vault.classify("vault/a.txt")).to be_ordinary
    end

    it "gates an anchored directory at the gated strength" do
      ops = rooted({ "gated" => ["/ops/"] })

      expect(ops.classify("ops/deploy.sh")).to have_attributes(level: :gated, reason: :configured)
    end

    # A key that restricts must fail closed on the spelling a person is most
    # likely to write, and a file has nothing beneath it to over-reach into.
    it "covers what lies beneath an anchored denied or gated path, with or without the trailing separator" do
      denied = rooted({ "denied" => ["/vault"] })
      gated = rooted({ "gated" => ["/ops"] })

      expect(denied.classify("vault")).to be_denied
      expect(denied.classify("vault/a.txt")).to have_attributes(level: :denied, reason: :configured)
      expect(denied.classify("vaults/a.txt")).to be_ordinary
      expect(gated.classify("ops/deploy.sh")).to have_attributes(level: :gated, reason: :configured)
    end

    it "lifts the one file an anchored exemption names, and no other file of that name" do
      fixture = rooted({ "exempt" => ["/fixtures/.env"] })

      expect(fixture.classify("fixtures/.env")).to have_attributes(level: :ordinary, reason: :exempt)
      expect(fixture.classify(".env")).to be_gated
      expect(fixture.classify("fixtures/deep/.env")).to be_gated
      expect(fixture.classify("/srv/other/fixtures/.env")).to be_gated
    end

    it "never lifts a built-in denial, however it is anchored" do
      verdict = rooted({ "exempt" => ["/.netrc"] }).classify(".netrc")

      expect(verdict).to have_attributes(level: :denied, reason: :protected)
    end

    it "refuses an anchored directory as an exemption, naming the pattern" do
      ["/fixtures/", "/"].each do |pattern|
        named = %r{\A/p/\.lain/config\.toml: .*exempt.*#{Regexp.escape(pattern.inspect)}}

        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }, path: "/p/.lain/config.toml") }
          .to raise_error(Lain::Config::Refusal, named)
      end
    end

    # The table cannot look at the disk, so the loader that can says which
    # anchored paths are directories; a trailing separator needs no disk.
    it "refuses an anchored exemption the loader finds is a directory, naming the pattern and the file" do
      rules = Lain::Sensitivity::Rules.from({ "exempt" => ["/fixtures", "/fixtures/.env"] })
      directories = ->(anchored) { anchored == "fixtures" }

      expect { rules.exempting_files!(directories, path: "/p/.lain/config.toml") }
        .to raise_error(Lain::Config::Refusal, %r{\A/p/\.lain/config\.toml: .*exempt.*"/fixtures"})
      expect(rules.exempting_files!(->(_anchored) { false })).to equal(rules)
    end

    it "refuses an anchored pattern holding a glob or an unclean segment, which can never match" do
      ["/vault/*", "/*.env", "//vault", "/a/../b", "/./x", "/a//b"].each do |pattern|
        expect { Lain::Sensitivity::Rules.from({ "denied" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /can never match/)
      end
    end

    it "refuses to build a classifier over anchored patterns when it was given no root to anchor them on" do
      rules = Lain::Sensitivity::Rules.from({ "denied" => ["/vault/"] })

      expect { described_class.new(home:, cwd:, rules:) }.to raise_error(ArgumentError, /root/)
      expect { described_class.new(home:, cwd:, rules:, root: "relative") }.to raise_error(ArgumentError, /root/)
    end

    it "needs no root for a table that anchors nothing there" do
      expect(described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from({ "denied" => ["*.secret"] }))
               .classify("a.secret")).to be_denied
    end

    it "compiles every shape of pattern to a rule its own sample matches, so the exemption probe means something" do
      anchors = Lain::Sensitivity::Anchors.new(home:, root:)
      table = { "denied" => ["/vault/", "/vault", "~/.secrets", "*.secret"], "exempt" => ["/fixtures/.env", "/.env"] }
      compiled = Lain::Sensitivity::Rules.from(table).then { |rules| [*rules.denied, *rules.exempt] }

      expect(compiled.reject { |rule| rule.samples(anchors).all? { |path| rule.matches?(path, anchors) } }).to be_empty
    end

    it "stays deeply frozen with a root" do
      expect(rooted({ "denied" => [+"/vault/"], "exempt" => [+"/fixtures/.env"] })).to be_deeply_frozen
    end
  end

  # Precedence is expressed as ONE ordered list rather than a check, so the
  # order is the whole rule and every step of it needs its own example. Reordering
  # any adjacent pair must turn exactly one of these red.
  describe "precedence, step by step" do
    def with(table) = described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from(table))

    it "does not let a config exemption lift a config denial" do
      expect(with({ "denied" => ["*.secret"], "exempt" => ["*.secret"] }).classify("x.secret")).to be_denied
    end

    it "does not let a config denial preempt the built-in denied reason" do
      verdict = with({ "denied" => ["~/.netrc"] }).classify("#{home}/.netrc")

      expect(verdict.reason).to eq(:protected)
    end

    it "does not let a config gate preempt the built-in gated reason" do
      verdict = with({ "gated" => [".env"] }).classify("project/.env")

      expect(verdict.reason).to eq(:credential)
    end

    it "does not let a config gate resurrect what an exemption lifted" do
      lifted = with({ "gated" => [".gitconfig"], "exempt" => [".gitconfig"] })

      expect(lifted.classify("project/.gitconfig")).to be_ordinary
    end

    # The one mechanism that makes "why is my file ordinary?" answerable. Without
    # this the reason could collapse to :none and nothing would notice.
    it "says an exemption is what made it ordinary, not that it was never gated" do
      verdict = with({ "exempt" => [".gitconfig"] }).classify("project/.gitconfig")

      expect(verdict.reason).to eq(:exempt)
      expect(verdict.explanation).to include("config")
      expect(classify("project/README.md").reason).to eq(:none)
    end
  end

  # `exempt` is the one key that can subtract, so it is the one key where a
  # wildcard is not a widening. `exempt = ["*"]` silently turned the whole gated
  # half off.
  describe "an exemption may not turn the gated half off wholesale" do
    ["*", "**", "~", "~/"].each do |pattern|
      it "refuses #{pattern.inspect} as an exemption" do
        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /matches everything/)
      end
    end

    it "still accepts the same pattern where it can only widen" do
      expect { Lain::Sensitivity::Rules.from({ "gated" => ["*"], "denied" => ["**"] }) }.not_to raise_error
    end

    it "still accepts a specific exemption, which is the key's whole purpose" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => [".gitconfig", "~/.gitconfig"] }) }.not_to raise_error
    end

    # `.*` is not in the unbounded list and turned off every dot-named
    # credential anyway. The line is drawn by what a pattern LIFTS: each
    # compiled exemption is probed against one sample per built-in gated entry,
    # and more than one lifted is a class rather than a file.
    it "refuses an exemption that lifts more than one built-in gated entry, naming them" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => [".*"] }, path: "/p/.lain/config.toml") }
        .to raise_error(Lain::Config::Refusal,
                        %r{\A/p/\.lain/config\.toml: .*exempt.*lifts.*"\.env".*"\.envrc".*"\.gitconfig"})
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*.key*"] }) }
        .to raise_error(Lain::Config::Refusal, /\*\.key.*\*\.keyring/)
    end

    it "accepts an exemption that lifts exactly one entry, however it is spelled" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*.pem", "~/Downloads", ".envrc"] }) }
        .not_to raise_error
    end

    # The probe's placeholder basename is a name no config would write, so an
    # exemption that happens to share it is not charged with lifting every
    # directory entry the placeholder stands in for.
    # A sample is only worth probing when it is a file somebody could really
    # exempt, judged by the entry that carries it rather than by a denial.
    it "probes every built-in gated entry with a sample that entry, and no denial, judges" do
      probe = Lain::Sensitivity::Rules::PROBE
      shadowed = described_class::GATED.select do |gated|
        gated.samples(probe).any? { |path| described_class::DENIED.any? { |denied| denied.matches?(path, probe) } }
      end

      expect(shadowed.map(&:label)).to be_empty
    end

    # One sample per key type the id_* rows already name, so a glob over any
    # of them is counted against the keys kept under other names in ~/.ssh.
    where(:type) { [["rsa"], ["dsa"], ["ecdsa"], ["ed25519"]] }
    with_them do
      it "counts it as lifting the ~/.ssh entry, so the cap refuses it" do
        expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*_#{type}"] }) }
          .to raise_error(Lain::Config::Refusal, %r{lifts 2 .*"id_#{type}\*".*"~/\.ssh"})
      end
    end

    it "counts *.bak against the kube backups entry and the backup spelling of each variant store" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*.bak"] }) }
        .to raise_error(Lain::Config::Refusal, %r{lifts 10 .*"\.pgpass".*"~/\.kube/config\*"})
    end

    it "lifts exactly one entry with the obvious exemption for each credential store the first table missed" do
      probe = Lain::Sensitivity::Rules::PROBE
      %w[.vault-token ~/.cargo/credentials.toml application_default_credentials.json
         ~/.terraform.d/credentials.tfrc.json ~/.kube/config.bak ~/.ssh/github_ed25519
         ~/.azure/msal_token_cache.json].each do |pattern|
        exemption = Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }).exempt.first

        expect(described_class::GATED.count { |gated| exemption.lifts?(gated, probe) }).to eq(1), pattern
      end
    end

    it "counts a basename glob that lifts a name-gated file and another entry, and refuses it" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*.txt"] }) }
        .to raise_error(Lain::Config::Refusal, /lifts 2 .*"passwords\.txt"/)
    end

    it "counts an exemption of one name-gated file against the name rule alone, and lifts it" do
      probe = Lain::Sensitivity::Rules::PROBE
      exemption = Lain::Sensitivity::Rules.from({ "exempt" => ["password.txt"] }).exempt.first
      lifting = described_class::GATED.select { |gated| exemption.lifts?(gated, probe) }

      expect(lifting.map(&:class)).to eq([described_class::NameRule])
      expect(described_class.new(home:, cwd:, rules: Lain::Sensitivity::Rules.from({ "exempt" => ["password.txt"] }))
        .classify("password.txt")).to have_attributes(level: :ordinary, reason: :exempt)
    end

    it "counts an exemption of a file under a secret-named directory against the name rule" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => ["*.yml"] }) }
        .to raise_error(Lain::Config::Refusal, /lifts 2 .*"secrets\.y\*ml"/)
    end

    it "counts every exemption that lifts a name-gated data file against the name rule" do
      probe = Lain::Sensitivity::Rules::PROBE
      name_rule = described_class::GATED.grep(described_class::NameRule)
      %w[*.csv *s.csv notes.txt secrets.toml *.ini my*.txt db*.txt *_keys.json].each do |pattern|
        exemption = Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }).exempt.first

        expect(described_class::GATED.select { |gated| exemption.lifts?(gated, probe) }).to eq(name_rule), pattern
      end
    end

    it "refuses an extension glob that lifts the name rule and a credential entry" do
      { "*.toml" => %r{lifts 2 .*"\.cargo/credentials\.toml"}, "*.tfvars" => /lifts 2 .*"\*\.tfvars"/ }
        .each do |pattern, message|
          expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }) }
            .to raise_error(Lain::Config::Refusal, message)
        end
    end

    it "does not refuse an ordinary name for colliding with the probe's own placeholder" do
      expect { Lain::Sensitivity::Rules.from({ "exempt" => %w[sample file x] }) }.not_to raise_error
    end

    # A `.` or `..` segment never survives into a compiled home-anchored path,
    # so the entry reads as an exemption and lifts nothing.
    it "refuses a home-anchored pattern with a dot segment, which can never match" do
      ["~/.", "~/..", "~/../..", "~/./", "~/src/../.env"].each do |pattern|
        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /can never match/)
      end
    end

    # A home-anchored pattern is a literal subtree, never a glob, so `~/**`
    # compiled to a directory literally named `**` and lifted nothing while
    # reading as though it lifted everything.
    it "refuses a home-anchored pattern holding a glob, which can never match" do
      ["~/**", "~/*.env", "~/.config/?"].each do |pattern|
        expect { Lain::Sensitivity::Rules.from({ "exempt" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /can never match/)
        expect { Lain::Sensitivity::Rules.from({ "denied" => [pattern] }) }
          .to raise_error(Lain::Config::Refusal, /can never match/)
      end
    end
  end

  describe Lain::Sensitivity::Rules do
    it "refuses a table that is not a table" do
      expect { described_class.from("yes") }.to raise_error(Lain::Config::Refusal, /must be a table/)
    end

    # One refusal class across every config table, so a reader that degrades a
    # bad file names one class rather than seven.
    it "refuses a string entry as a config refusal, naming the file and the table" do
      expect { described_class.from("strict", path: "/p/.lain/config.toml") }
        .to raise_error(Lain::Config::Refusal,
                        %r{\A/p/\.lain/config\.toml: `sensitivity` must be a table})
    end

    it "refuses a key it does not have, rather than dropping it silently" do
      expect { described_class.from({ "deneid" => ["x"] }) }
        .to raise_error(Lain::Config::Refusal, /deneid/)
    end

    it "refuses a strength given as one value instead of a list" do
      expect { described_class.from({ "denied" => "*.secret" }) }
        .to raise_error(Lain::Config::Refusal, /denied/)
    end

    it "refuses a pattern that is not a string" do
      expect { described_class.from({ "denied" => [42] }) }
        .to raise_error(Lain::Config::Refusal, /string/)
    end

    it "refuses a blank pattern, which would match nothing and read as an entry" do
      expect { described_class.from({ "gated" => ["  "] }) }
        .to raise_error(Lain::Config::Refusal, /blank/)
    end

    # A path-shaped pattern that is not home-anchored has no defined meaning
    # here, and silently never matching is the failure Config::Answers exists to
    # refuse. Loud now, widenable later.
    it "refuses a path-shaped pattern that is not anchored" do
      expect { described_class.from({ "denied" => ["config/secrets/prod.key"] }) }
        .to raise_error(Lain::Config::Refusal, /home-anchored.*project-anchored/)
    end

    %w[gated exempt].product(%w[\[abc \[]).each do |key, pattern|
      it "refuses an unclosed bracket in #{key}: #{pattern.inspect}, naming the key, pattern and line" do
        shown = Regexp.escape(pattern.inspect)
        expect { described_class.from({ key => [pattern] }, path: "/p/.lain/config.rb:3") }
          .to raise_error(Lain::Config::Refusal, /config\.rb:3.*#{key} an unclosed \[: #{shown}/)
      end
    end

    it "accepts a closed bracket and an escaped one" do
      rules = described_class.from({ "gated" => ["[ab]c", "a\\[b"] })
      sensitivity = Lain::Sensitivity.new(home:, cwd:, rules:)

      expect(["ac", "bc", "a[b"].map { |name| sensitivity.classify("keys/#{name}") }).to all(be_gated)
      expect(%w[cc ab].map { |name| sensitivity.classify("keys/#{name}") }).to all(be_ordinary)
    end

    it "names the config file in a refusal when it was given one" do
      expect { described_class.from({ "denied" => "x" }, path: "/etc/lain.toml") }
        .to raise_error(Lain::Config::Refusal, %r{\A/etc/lain\.toml: })
    end

    it "reads an absent table as an empty one" do
      expect(described_class.from(nil)).to eq(described_class.empty)
    end
  end

  describe "the classifier makes no filesystem calls at all" do
    # Mechanical rather than argued: every door out of a lexical classifier into
    # the filesystem or the environment raises for the whole group.
    before do
      SensitivitySpecSupport::FORBIDDEN.each_key do |name|
        receiver = Object.const_get(name)
        SensitivitySpecSupport::FORBIDDEN.fetch(name).map(&:first).uniq.each do |call|
          allow(receiver).to receive(call).and_raise("#{SensitivitySpecSupport::REFUSAL} (#{name}.#{call})")
        end
      end
      # rubocop:disable RSpec/AnyInstance -- there is no injected Pathname to
      # double; the claim under test is that no Pathname ANYWHERE inside the
      # subject reaches the filesystem, which is what any_instance states.
      SensitivitySpecSupport::FORBIDDEN_PATHNAME.each do |call|
        allow_any_instance_of(Pathname).to receive(call)
                                       .and_raise("#{SensitivitySpecSupport::REFUSAL} (Pathname##{call})")
      end
      # rubocop:enable RSpec/AnyInstance
    end

    it "still denies a path under a home that does not exist" do
      absent = described_class.new(home: "/nonexistent/home/tester", cwd: "/nonexistent/work")

      expect(absent.classify("/nonexistent/home/tester/.ssh/id_ed25519")).to be_denied
    end

    it "still denies a system file by its absolute path" do
      expect(classify("/etc/shadow")).to be_denied
    end

    it "still gates and still passes ordinary paths" do
      expect(classify(".env")).to be_gated
      expect(classify("lib/lain/session.rb")).to be_ordinary
    end

    it "still rewrites a named tilde without asking the system who that is" do
      expect(classify("~someone/.ssh/id_rsa")).to be_denied
    end

    # The canary, one assertion per stub. The earlier version proved two of
    # thirteen bit, which is exactly the shape of a green test that is not
    # testing its subject.
    SensitivitySpecSupport::FORBIDDEN.each do |name, calls|
      calls.each do |call, *args|
        it "has a stub that bites on #{name}.#{call}" do
          expect { Object.const_get(name).public_send(call, *args) }
            .to raise_error(/#{SensitivitySpecSupport::REFUSAL}/o)
        end
      end
    end

    SensitivitySpecSupport::FORBIDDEN_PATHNAME.each do |call|
      it "has a stub that bites on Pathname##{call}" do
        expect { Pathname.new("/tmp").public_send(call) }
          .to raise_error(/#{SensitivitySpecSupport::REFUSAL}/o)
      end
    end
  end

  # The stubs above prove the subject does not USE these doors on the paths the
  # examples happen to try. This proves it does not NAME them at all, on any
  # path, which is the claim the class comment actually makes. Ripper rather
  # than a text scan: this file's comments
  # discuss `File.expand_path` and `Dir.home` at length, and neither is a call.
  describe "the source names no door to the filesystem" do
    let(:source) { File.read(File.expand_path("../../lib/lain/sensitivity.rb", __dir__)) }

    it "names no constant that could reach the filesystem, the environment or a subprocess" do
      named = SensitivitySpecSupport.constants_named_in(source)

      expect(named).not_to include(*SensitivitySpecSupport::BANNED_CONSTANTS)
    end

    it "calls only pure methods on File" do
      called = SensitivitySpecSupport.file_methods_called_in(source)

      expect(called).to match_array(SensitivitySpecSupport::PURE_FILE_METHODS)
    end

    it "spawns nothing" do
      expect(SensitivitySpecSupport.backticks_in?(source)).to be(false)
    end

    # The canary for the three above: the scanner must be able to SEE a door,
    # or all three pass on any file at all.
    it "has a scanner that finds what it is looking for" do
      planted = 'Dir.home; File.expand_path("~"); `id`'

      expect(SensitivitySpecSupport.constants_named_in(planted)).to include("Dir")
      expect(SensitivitySpecSupport.file_methods_called_in(planted)).to include("expand_path")
      expect(SensitivitySpecSupport.backticks_in?(planted)).to be(true)
    end
  end

  describe "classification is lexical, not resolved" do
    around do |example|
      Dir.mktmpdir("lain-sensitivity") do |dir|
        @dir = dir
        example.run
      end
    end

    it "reads the name it was given, so a symlink to a denied path is ordinary" do
      target = File.join(@dir, ".ssh", "id_ed25519")
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, "not a key")
      link = File.join(@dir, "notes.md")
      File.symlink(target, link)

      # The fixture cannot rot into a tautology: the link really does resolve to
      # a path this classifier denies.
      resolver = described_class.new(home: @dir, cwd: @dir)
      expect(resolver.classify(File.realpath(link))).to be_denied

      expect(resolver.classify(link)).to be_ordinary
    end
  end

  # `Pathname#cleanpath` raises ArgumentError on a NUL byte, and
  # `File.fnmatch?` raises Encoding::CompatibilityError -- not an ArgumentError
  # -- on a string in an encoding it cannot compare. The gate calls this
  # synchronously, so neither may escape.
  describe "a path it cannot read lexically" do
    it "gates a path holding a NUL byte instead of raising" do
      expect { classify("a\0b") }.not_to raise_error
      expect(classify("a\0b")).to be_gated
    end

    it "gates a path in an encoding it cannot match instead of raising" do
      wrong_encoding = +"\xFF\xFE/x"

      expect(classify(wrong_encoding.force_encoding("UTF-16LE"))).to be_gated
    end

    it "gates a path whose bytes are not valid in its own encoding" do
      invalid_bytes = +"caf\xE9.txt"

      expect(classify(invalid_bytes.force_encoding("UTF-8"))).to be_gated
    end

    # The guard and the rescue behind it are two mechanisms for one input class,
    # so "delete the guard" survives mutation -- a known equivalent mutant, kept
    # because the gate calls this where an escaping exception is a fault rather
    # than a verdict. This pins the relationship instead of leaving it to be
    # rediscovered: `readable?` must refuse EXACTLY what `cleanpath` rejects.
    it "guards exactly the input class the rescue behind it exists to catch" do
      [+"a\0b", (+"\xFF\xFE/x").force_encoding("UTF-16LE")].each do |bad|
        raised = begin
          Pathname.new(bad).cleanpath.to_s
          nil
        rescue ArgumentError, EncodingError => e
          e
        end

        expect(described_class.readable?(bad)).to be(false)
        expect(raised).not_to be_nil
      end
    end

    it "lets an ordinary path through that guard" do
      expect(described_class.readable?("#{home}/.env")).to be(true)
    end

    # Gated and not ordinary is the whole point: gated reaches a human and is
    # liftable, ordinary is a silent pass.
    it "fails CLOSED, and says why in its own reason" do
      verdict = classify("a\0b")

      expect(verdict).not_to be_ordinary
      expect(verdict.reason).to eq(:malformed)
      expect(verdict).not_to be_credential
    end
  end

  # A pattern that survives compilation and then raises inside
  # `File.fnmatch?` breaks every LATER call, not its own -- a config a project
  # committed once would crash the gate for good.
  describe "a config pattern it cannot read lexically" do
    it "refuses a pattern holding a NUL byte, at compile time" do
      expect { Lain::Sensitivity::Rules.from({ "denied" => ["a\0b"] }) }
        .to raise_error(Lain::Config::Refusal, /denied must be matchable text/)
    end

    it "refuses a pattern in an encoding it could never match against" do
      pattern = (+"\xFF\xFE").force_encoding("UTF-16LE")

      expect { Lain::Sensitivity::Rules.from({ "gated" => [pattern] }) }
        .to raise_error(Lain::Config::Refusal, /gated must be matchable text/)
    end

    # The regression itself: one poisoned pattern used to take out every path
    # classified after it, including the ones the config never mentioned.
    it "so an ordinary path still classifies when a config tried to smuggle one in" do
      expect { Lain::Sensitivity::Rules.from({ "denied" => ["*.secret", "a\0b"] }) }
        .to raise_error(Lain::Config::Refusal, /denied must be matchable text/)
    end
  end

  # `HOME=/` is Docker's default when the uid has no /etc/passwd entry, and
  # `ENV["HOME"].to_s` is "" when it is unset. Either one silently disabled every
  # home-anchored rule in the table.
  describe "the home it is given" do
    it "refuses an empty home, which is what HOME unset looks like" do
      expect { described_class.new(home: "", cwd:) }.to raise_error(ArgumentError, /home/)
    end

    it "refuses the filesystem root, which is Docker's default HOME" do
      expect { described_class.new(home: "/", cwd:) }.to raise_error(ArgumentError, %r{"/"})
    end

    it "refuses a home that only looks like one after expansion" do
      expect { described_class.new(home: "~", cwd:) }.to raise_error(ArgumentError, /home/)
      expect { described_class.new(home: "home/tester", cwd:) }.to raise_error(ArgumentError, /home/)
    end

    it "refuses a home that is not a path at all" do
      expect { described_class.new(home: nil, cwd:) }.to raise_error(ArgumentError, /home/)
      expect { described_class.new(home: 42, cwd:) }.to raise_error(ArgumentError, /home/)
    end

    it "names the offending value, so the message is diagnostic" do
      expect { described_class.new(home: "/", cwd:) }.to raise_error(ArgumentError, %r{got "/"})
    end

    it "accepts a Pathname, because a caller holding one should not have to convert" do
      expect(described_class.new(home: Pathname.new(home), cwd:).classify("#{home}/.netrc")).to be_denied
    end
  end

  # Bash argv gets classified here, where a relative path is the norm. Making
  # each caller normalize first would be three copies of one rule.
  describe "a relative path is resolved against the injected cwd" do
    it "climbs out of a project back into home, lexically" do
      nested = described_class.new(home:, cwd: SensitivitySpecSupport::NESTED_CWD)

      expect(nested.classify("../../.ssh/id_rsa")).to be_denied
      expect(nested.classify("../../Downloads/x.pdf")).to be_gated
    end

    it "leaves a relative path under a cwd outside home ordinary" do
      expect(classify("../sibling/notes.md")).to be_ordinary
    end

    it "requires a cwd rather than reaching for Dir.pwd" do
      expect { described_class.new(home:) }.to raise_error(ArgumentError, /cwd/)
    end

    it "refuses a cwd that is not absolute" do
      expect { described_class.new(home:, cwd: "relative/here") }.to raise_error(ArgumentError, /cwd/)
      expect { described_class.new(home:, cwd: "") }.to raise_error(ArgumentError, /cwd/)
    end

    # The asymmetry is deliberate: a process may legitimately sit at /, but a
    # HOME of / is a misconfiguration that disables the table.
    it "accepts / as a cwd, which home may not be" do
      expect(described_class.new(home:, cwd: "/").classify("etc/hosts")).to be_ordinary
    end
  end

  # `path.to_s` turned every wrong type into "" and answered :ordinary.
  describe "a subject that is not a path at all" do
    it "raises on nil rather than answering ordinary" do
      expect { classify(nil) }.to raise_error(ArgumentError, /nil/)
    end

    it "raises on an object that is not path-shaped" do
      expect { classify(42) }.to raise_error(ArgumentError, /42/)
      expect { classify({ "path" => ".env" }) }.to raise_error(ArgumentError)
    end

    # The line between the two postures: a wrong TYPE is a caller's bug and is
    # loud; malformed path BYTES are hostile data and fail closed.
    it "accepts a Pathname, which is path-shaped" do
      expect(classify(Pathname.new("#{home}/.netrc"))).to be_denied
    end
  end

  describe "#exposes?" do
    let(:home) { SensitivitySpecSupport::HOME }
    let(:classifier) { described_class.new(home:, cwd: SensitivitySpecSupport::CWD) }

    it "is true for every directory that holds or lies inside what a denied or gated rule names" do
      held = ["#{home}/.ssh", "#{home}/.ssh/keys", "#{home}/.gnupg", "#{home}/.config/gh", "#{home}/.config", home,
              File.dirname(home), "/", "/etc"]

      expect(held.reject { classifier.exposes?(_1) }).to eq([])
    end

    it "is false for a directory no rule reaches" do
      free = ["#{home}/dev/other-project", "/dev/dri", "/srv/other", "#{home}/.config/nvim"]

      expect(free.select { classifier.exposes?(_1) }).to eq([])
    end

    it "changes its answer for a new denied rule with nothing else edited" do
      denied = described_class::Rules.from({ "denied" => ["~/.vault/keys"] })
      strict = described_class.new(home:, cwd: SensitivitySpecSupport::CWD, rules: denied)

      expect([classifier.exposes?("#{home}/.vault"), strict.exposes?("#{home}/.vault")]).to eq([false, true])
    end

    it "judges a path where a `..` leaves it, not by the names it passed" do
      expect(classifier.exposes?("#{home}/.ssh/../dev/other-project")).to be(false)
    end

    it "is false inside a directory whose rule names only some of its files" do
      expect(classifier.exposes?("#{home}/.kube/contexts")).to be(false)
    end

    it "is false above a path only an exemption names, since an exemption lifts and hides nothing" do
      exempt = described_class::Rules.from({ "exempt" => ["~/.config/foo/server.key"] })
      lifted = described_class.new(home:, cwd: SensitivitySpecSupport::CWD, rules: exempt)

      expect(lifted.exposes?("#{home}/.config/foo")).to be(false)
    end

    it "does not mistake a sibling that shares a prefix for the directory" do
      expect(classifier.exposes?("#{home}/.ssh-backup-notes")).to be(false)
    end

    it "refuses a path it cannot read, rather than allowing it" do
      expect(classifier.exposes?("/tmp/\xFF".b)).to be(true)
    end
  end

  describe "a related directory" do
    def related(*entries) = Lain::Sensitivity::Rules.from({ "related" => entries })

    def refusal(entry)
      related(entry)
      nil
    rescue Lain::Config::Refusal => e
      e.message
    end

    it "answers related for a path under a home-anchored entry, expanded against the injected home" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft"))

      expect(sensitivity.related?("#{home}/dev/pitchcraft/notes.md")).to be(true)
      expect(sensitivity.related?("~/dev/pitchcraft/docs/plan.md")).to be(true)
    end

    it "answers related for a path under an absolute entry" do
      sensitivity = described_class.new(home:, cwd:, rules: related("/srv/shared/"))

      expect(sensitivity.related?("/srv/shared/notes.md")).to be(true)
    end

    it "answers unrelated outside every entry, including a sibling that shares the prefix" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft"))

      expect(sensitivity.related?("#{home}/dev/other/notes.md")).to be(false)
      expect(sensitivity.related?("#{home}/dev/pitchcraft-old/notes.md")).to be(false)
      expect(sensitivity.related?("#{home}/dev/pitchcraft/../other/notes.md")).to be(false)
      expect(described_class.new(home:, cwd:).related?("#{home}/dev/pitchcraft/notes.md")).to be(false)
    end

    it "answers unrelated for a path it cannot read lexically" do
      sensitivity = described_class.new(home:, cwd:, rules: related("/srv/shared"))

      expect(sensitivity.related?("/srv/shared/a\0b")).to be(false)
      expect(sensitivity.related?("/srv/shared/\xFF")).to be(false)
    end

    it "answers unrelated for the directory itself, which is no file to read" do
      sensitivity = described_class.new(home:, cwd:, rules: related("/srv/shared"))

      expect(sensitivity.related?("/srv/shared")).to be(false)
    end

    it "answers in-tree for the directory itself and below it, not for a sibling sharing the prefix" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft"))

      expect(sensitivity.in_related_tree?("#{home}/dev/pitchcraft")).to be(true)
      expect(sensitivity.in_related_tree?("#{home}/dev/pitchcraft/notes.md")).to be(true)
      expect(sensitivity.in_related_tree?("#{home}/dev/pitchcraft-old")).to be(false)
      expect(sensitivity.in_related_tree?("#{home}/dev/pitchcraft/../other")).to be(false)
      expect(sensitivity.in_related_tree?("/srv/shared/a\0b")).to be(false)
    end

    it "lists each related directory absolute, expanded against the injected home, without its trailing separator" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft/", "/srv/shared"))

      expect(sensitivity.related_directories).to eq(["#{home}/dev/pitchcraft", "/srv/shared"])
      expect(described_class.new(home:, cwd:).related_directories).to eq([])
    end

    it "accepts one trailing separator on either anchor" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft/", "/srv/shared/"))

      expect(sensitivity.related?("#{home}/dev/pitchcraft/notes.md")).to be(true)
      expect(sensitivity.related?("/srv/shared/notes.md")).to be(true)
    end

    # A directory is named literally, so a character that is a glob elsewhere
    # in this table is only a character here.
    it "accepts a directory whose name holds a glob character, and matches it literally" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/odd*name", "/srv/a?b", "/srv/[x]"))

      expect(sensitivity.related?("#{home}/dev/odd*name/notes.md")).to be(true)
      expect(sensitivity.related?("#{home}/dev/oddXname/notes.md")).to be(false)
      expect(sensitivity.related?("/srv/[x]/notes.md")).to be(true)
    end

    it "refuses an unclean directory path in words about directories, naming it" do
      ["~/dev/../other", "/srv/./shared", "/srv//shared", "~//"].each do |entry|
        expect(refusal(entry)).to match(/related .*directory.*#{Regexp.escape(entry.inspect)}/), entry
        expect(refusal(entry)).not_to match(/glob|pattern/), entry
      end
    end

    it "leaves the built-in verdicts in force under a related directory" do
      sensitivity = described_class.new(home:, cwd:, rules: related("~/dev/pitchcraft"))

      expect(sensitivity.classify("#{home}/dev/pitchcraft/.env")).to be_gated
      expect(sensitivity.classify("#{home}/dev/pitchcraft/.ssh/id_ed25519")).to be_denied
    end

    it "refuses an entry that is not a string, and one that is not readable text" do
      expect { related(1) }.to raise_error(Lain::Config::Refusal, /related must be a string/)
      expect { related("/srv/a\0b") }.to raise_error(Lain::Config::Refusal, /related must be readable text/)
    end

    it "refuses an entry that is neither home-anchored nor absolute, naming it" do
      expect { related("dev/pitchcraft") }.to raise_error(Lain::Config::Refusal, %r{related.*"dev/pitchcraft"})
    end

    it "refuses an entry the loader finds is not a directory, naming it and the file" do
      rules = related("~/dev/pitchcraft", "~/dev/pitchcraft/notes.md")
      files = ->(expanded) { expanded == "#{home}/dev/pitchcraft/notes.md" }

      expect { rules.relating_directories!(files, home:, path: "/p/.lain/config.rb") }
        .to raise_error(Lain::Config::Refusal,
                        %r{\A/p/\.lain/config\.rb: .*related takes directories.*"~/dev/pitchcraft/notes\.md"})
      expect(related("~/dev/pitchcraft").relating_directories!(files, home:)).to be_a(Lain::Sensitivity::Rules)
    end

    # As an exemption naming a missing path is accepted.
    it "accepts an entry naming nothing on disk" do
      rules = related("~/dev/not-yet")

      expect(rules.relating_directories!(->(_expanded) { false }, home:)).to be_a(Lain::Sensitivity::Rules)
    end

    it "refuses the filesystem root and the home directory spelled as such, naming the entry" do
      ["/", "~/", "~/dev/.."].each do |entry|
        expect { related(entry) }
          .to raise_error(Lain::Config::Refusal, /related.*#{Regexp.escape(entry.inspect)}/), entry
      end
      expect { related("/") }.to raise_error(Lain::Config::Refusal, /must name a specific tree/)
      expect { related("~/") }.to raise_error(Lain::Config::Refusal, /must name a specific tree/)
      expect { related("~") }.to raise_error(Lain::Config::Refusal, /related must name a specific tree.*: "~"\z/)
    end

    it "refuses the home directory spelled absolutely, once the loader names home" do
      rules = related("#{home}/")

      expect { rules.relating_directories!(->(_expanded) { false }, home:, path: "/p/.lain/config.rb") }
        .to raise_error(Lain::Config::Refusal, %r{\A/p/\.lain/config\.rb: .*related must name a specific tree})
      expect(related("~/dev").relating_directories!(->(_expanded) { false }, home:)).to be_a(Lain::Sensitivity::Rules)
    end

    it "refuses an ancestor of the home directory, which relates home and more" do
      ["/home", "/home/"].each do |entry|
        expect { related(entry).relating_directories!(->(_expanded) { false }, home:, path: "/p/.lain/config.rb") }
          .to raise_error(Lain::Config::Refusal, %r{related must name a specific tree.*: "/home"})
      end
      expect(related("/home/test").relating_directories!(->(_expanded) { false }, home:)).to be_a(Lain::Sensitivity::Rules)
    end

    it "keeps the table and the classifier deeply frozen" do
      rules = related(+"~/dev/pitchcraft", +"/srv/shared")

      expect(rules).to be_deeply_frozen
      expect(described_class.new(home:, cwd:, rules:)).to be_deeply_frozen
    end
  end

  describe "classifying many paths" do
    let(:paths) do
      %w[/srv/project/a.rb /home/tester/.ssh/id_rsa /srv/project/.env /etc/shadow /srv/project/Cargo.lock
         /home/tester/.aws/credentials /srv/project/lib/x.rb /proc/1/environ]
    end

    it "builds no carrier and answers what it answered before" do
      before = paths.map { classify(_1) }
      allow(Lain::Sensitivity::Verdict).to receive(:new).and_call_original

      after = Array.new(125) { paths.map { classify(_1) } }.flatten(1)

      expect(Lain::Sensitivity::Verdict).not_to have_received(:new)
      expect(after).to eq(before * 125)
    end
  end

  describe "shape" do
    # `be_frozen` on the instance is SHALLOW and passed while `@home` held a
    # mutable String out of `Pathname#to_s`. `Ractor.shareable?` is the
    # mechanical statement CLAUDE.md's deep-freeze rule actually makes.
    it "is deeply frozen, which is Ractor.shareable? and not be_frozen" do
      expect(sensitivity).to be_deeply_frozen
      expect(classify("#{home}/.ssh/id_ed25519")).to be_deeply_frozen
    end

    # `+"..."` and the `~/` prefix are both deliberate. This file is
    # frozen_string_literal, so a plain literal would arrive already frozen and
    # the example would pass without the subject freezing anything -- and `~/`
    # is the branch that runs `delete_prefix`, which returns a fresh MUTABLE
    # String. A real config arrives from a TOML parse, mutable, either way.
    it "is deeply frozen with a config table too, where the patterns came from outside" do
      rules = Lain::Sensitivity::Rules.from({ "denied" => [+"*.secret"], "gated" => [+"*.private"],
                                              "exempt" => [+"~/.gitconfig"] })

      expect(rules).to be_deeply_frozen
      expect(described_class.new(home:, cwd:, rules:)).to be_deeply_frozen
    end

    it "is deeply frozen when built with no config at all" do
      expect(Lain::Sensitivity::Rules.from(nil)).to be_deeply_frozen
    end

    # The other half of freezing a copy: the caller keeps their String, and
    # mutating it afterwards must not move this boundary.
    it "does not retain the caller's strings" do
      mutable_home = +"/home/tester"
      built = described_class.new(home: mutable_home, cwd:)
      mutable_home << "/moved"

      expect(built.classify("/home/tester/.kube/config")).to be_denied
    end

    it "normalizes a path lexically, so . and .. segments do not dodge a rule" do
      expect(classify("#{home}/Downloads/../.ssh/id_ed25519")).to be_denied
      expect(classify("./lib//lain/session.rb")).to be_ordinary
    end

    it "answers the two convenience questions the handlers ask" do
      expect(sensitivity.denied?("#{home}/.netrc")).to be(true)
      expect(sensitivity.gated?(".env")).to be(true)
      expect(sensitivity.denied?(".env")).to be(false)
      expect(sensitivity.gated?("README.md")).to be(false)
    end

    it "refuses a verdict outside the closed sets, rather than answering in silence" do
      expect { Lain::Sensitivity::Verdict.new(level: :maybe, reason: :none) }
        .to raise_error(ArgumentError, /maybe/)
      expect { Lain::Sensitivity::Verdict.new(level: :gated, reason: :vibes) }
        .to raise_error(ArgumentError, /vibes/)
    end
  end

  describe "a verdict that may hold a secret" do
    def secret?(level, reason) = Lain::Sensitivity::Verdict.new(level:, reason:).secret?

    it "is a path asked about by what it is, an unreadable one and a reason of the future included" do
      reasons = %i[named credential configured protected malformed system tainted account_database lain_records]

      expect(reasons.map { secret?(:gated, _1) }).to all(be(true))
    end

    it "is never an ordinary path, or one gated only by where it is or what runs it later" do
      expect([secret?(:ordinary, :none), secret?(:ordinary, :exempt), secret?(:ordinary, :checksums),
              secret?(:gated, :out_of_scope), secret?(:gated, :outside_project), secret?(:gated, :runs_later)])
        .to all(be(false))
    end

    it "is every reason but the ones that say where a path is, so a new reason is asked about by default" do
      quiet = Lain::Sensitivity::Verdict::REASONS.reject { secret?(:gated, _1) }

      expect(quiet).to contain_exactly(:none, :exempt, :checksums, :out_of_scope, :outside_project, :runs_later)
    end
  end

  describe "a verdict the secret oracle may approve" do
    def approvable?(level, reason) = Lain::Sensitivity::Verdict.new(level:, reason:).oracle_approvable?

    it "is an ordinary file, or a path gated only by where it is" do
      expect([approvable?(:ordinary, :none), approvable?(:gated, :out_of_scope),
              approvable?(:gated, :outside_project)]).to all(be(true))
    end

    it "is a file the operator exempted, whose name gate was lifted on purpose" do
      expect(approvable?(:ordinary, :exempt)).to be(true)
    end

    it "is never a path gated by name, by shape, by config, by protection, or as unreadable" do
      reasons = %i[named credential configured protected malformed system runs_later]

      expect(reasons.map { approvable?(:gated, _1) }).to all(be(false))
    end
  end
end

# "The stricter of 2 verdicts" is one function, so every ranker that folds a
# path's readings answers the same verdict whichever reading it met first.
RSpec.describe Lain::Sensitivity::Verdict, "ordered by strictness" do
  emitted = [%i[denied account_database], %i[denied protected], %i[denied system], %i[denied configured],
             %i[gated named], %i[gated credential], %i[gated configured], %i[gated protected],
             %i[gated lain_records], %i[gated malformed], %i[gated runs_later], %i[gated out_of_scope],
             %i[gated outside_project],
             %i[ordinary exempt], %i[ordinary none], %i[ordinary checksums]]
            .map { |level, reason| described_class.new(level:, reason:) }

  it "ranks the verdicts the classifier emits, stricter first, with no 2 tied" do
    expect(emitted.sort.reverse).to eq(emitted)
  end

  it "gives every ranked reason within a level its own rank" do
    expect(described_class::REASON_RANK.values).to all(satisfy { |reasons| reasons.uniq == reasons })
  end

  def verdict(level, reason) = described_class.new(level:, reason:)

  it "joins a credential name and a secret-naming one to the name, which masks the file whole" do
    expect(verdict(:gated, :credential) | verdict(:gated, :named)).to eq(verdict(:gated, :named))
  end

  it "joins an exemption and an ordinary match to the exemption" do
    expect(verdict(:ordinary, :none) | verdict(:ordinary, :exempt)).to eq(verdict(:ordinary, :exempt))
  end

  it "joins a location verdict and an unreadable one to the unreadable one" do
    expect(verdict(:gated, :malformed) | verdict(:gated, :outside_project)).to eq(verdict(:gated, :malformed))
  end

  it "joins inside a non-main Ractor, so the rank tables are shareable" do
    joined = Ractor.new(emitted[5], emitted[4]) { |a, b| (a | b).reason }

    expect(joined.value).to eq(:named)
  end

  context "when every pair and triple is read" do
    pairs = emitted.product(emitted)

    it "is idempotent" do
      expect(emitted.find { |a| (a | a.dup) != a }).to be_nil
    end

    it "is commutative" do
      expect(pairs.find { |a, b| (a | b) != (b | a) }).to be_nil
    end

    it "is associative" do
      triples = pairs.product(emitted).map(&:flatten)
      expect(triples.find { |a, b, c| ((a | b) | c) != (a | (b | c)) }).to be_nil
    end

    it "sits at least as strict as both operands" do
      expect(pairs.find { |a, b| !((a | b) >= a && (a | b) >= b) }).to be_nil
    end
  end

  include_examples "a meet semilattice under ancestry",
                   population: -> { emitted },
                   meet: ->(a, b) { a | b },
                   ancestor_of: ->(joined, operand) { joined >= operand }
end
