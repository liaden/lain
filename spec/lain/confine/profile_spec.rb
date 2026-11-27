# frozen_string_literal: true

require "tmpdir"
require "yaml"

RSpec.describe Lain::Confine::Profile do
  describe "#network and #tier_line" do
    let(:reader) { described_class.reader(root: "/p", home: "/h") }

    it "writes an unread directory's reason legibly, whatever bytes it holds, so the line stays UTF-8" do
      line = described_class.new(name: :reader, trace: false, unread: { "/r" => "failed: a\xFFb".b }).tier_line

      expect([line.encoding, line.valid_encoding?]).to eq([Encoding::UTF_8, true])
      expect(line).to eq("[ran: reader; no network; no /dev/dri; home masked; not read: /r (failed: a\uFFFDb)]")
    end

    it "reports no network for a confined profile with no ports" do
      expect([reader.network, reader.tier_line]).to eq([false, "[ran: reader; no network; no /dev/dri; home masked]"])
    end

    it "reports the granted ports as strings" do
      granted = reader.with(connect_ports: [443, 80])

      expect([granted.network, granted.tier_line])
        .to eq([%w[443 80], "[ran: reader; network only on ports 443, 80; no /dev/dri; home masked]"])
    end

    it "reports network when the kernel does not enforce ports" do
      expect([reader.network(net_enforced: false), reader.tier_line(net_enforced: false)])
        .to eq([true, "[ran: reader; with network; no /dev/dri; home masked]"])
    end

    it "keeps a private network, which a namespace holds whatever the kernel enforces" do
      private_net = reader.with(private_net: true)

      expect([private_net.network(net_enforced: false), private_net.tier_line(net_enforced: false)])
        .to eq([false, "[ran: reader; no network; no /dev/dri; home masked]"])
    end

    it "reports an unconfined profile as networked and unconfined, enforced or not" do
      expect([described_class::TRACED.network(net_enforced: false), described_class::TRACED.tier_line])
        .to eq([true, "[ran: unconfined, with network]"])
    end

    it "names what a private mount holds" do
      mounted = reader.with(homes: [Lain::Confine::Profile::PrivateHome.new(path: "/h/.cargo", reads: %w[bin])])

      expect(mounted.tier_line).to eq("[ran: reader; no network; no /dev/dri; home masked, private ~/.cargo]")
    end
  end

  describe ".reader" do
    subject(:profile) do
      described_class.reader(root: "/p", home: "/h", masks: ["/p/.env"], exec_files: ["/h/.local/bin/grep"])
    end

    it "runs only system programs, rustup's toolchains and the files it was granted" do
      expect([profile.name, profile.exec_dirs,
              profile.exec_files]).to eq([:reader, %w[/usr /h/.rustup/toolchains], ["/h/.local/bin/grep"]])
    end

    it "reads the project, the system and the home toolchains a version probe needs" do
      expect(profile.read_dirs).to eq(
        %w[/p /usr /etc /proc /dev/null /dev/urandom /tmp
           /h/.rustup /h/.cargo/bin /h/.config/git /h/.gitconfig /h/.local/share/mise/installs]
      )
    end

    it "reads a related directory after the project and its git dir, the project first" do
      Dir.mktmpdir("lain-profile-related") do |dir|
        base = File.realpath(dir)
        common = File.join(base, "main", ".git")
        admin = File.join(common, "worktrees", "p")
        root, related = %w[p s].map { File.join(base, _1).tap { |d| FileUtils.mkdir_p(d) } }
        FileUtils.mkdir_p(admin)
        File.write(File.join(admin, "commondir"), "../..\n")
        File.write(File.join(root, ".git"), "gitdir: #{admin}\n")
        File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")

        read = described_class.reader(root:, home: "/h", related: [related]).read_dirs

        expect(read.first(4)).to eq([root, common, related, "/usr"])
      end
    end

    it "writes nowhere but /dev/null and its own private /tmp, and masks what it was handed" do
      expect([profile.write_dirs, profile.masks]).to eq([%w[/dev/null /tmp], ["/p/.env"]])
    end

    it "is masked unless a builder says it is not" do
      expect([profile.unmasked?, profile.with(unmasked: true).unmasked?, described_class::NONE.unmasked?])
        .to eq([false, true, false])
    end

    it "refuses a relative path, which the fence would resolve against whatever cwd it runs in" do
      expect { described_class.reader(root: "p", home: "/h") }.to raise_error(ArgumentError, /"p"/)
    end

    it "grants no network" do
      expect([profile.connect_ports, profile.unix_dirs]).to eq([[], []])
    end

    it "carries the connect ports and unix dirs it was built with" do
      granted = described_class.new(name: :reader, trace: false, connect_ports: [443, 80], unix_dirs: ["/run/x"])
      expect([granted.connect_ports, granted.unix_dirs]).to eq([[443, 80], ["/run/x"]])
    end

    it "refuses a port outside 1 to 65535 or one that is not an integer" do
      [0, 70_000, "443"].each do |port|
        expect { described_class.new(name: :reader, trace: false, connect_ports: [port]) }
          .to raise_error(ArgumentError, /port/)
      end
    end

    it "refuses a relative unix dir" do
      expect { described_class.new(name: :reader, trace: false, unix_dirs: ["run/x"]) }
        .to raise_error(ArgumentError, %r{"run/x"})
    end

    it "is traced and sizes its /tmp" do
      expect([profile.trace, profile.tmpfs_bytes]).to eq([true, described_class::TMPFS_BYTES])
    end

    it "drops the trace when told to" do
      expect(described_class.reader(root: "/p", home: "/h", trace: false).trace).to be(false)
    end

    it "is confined" do
      expect(profile).to be_confined
    end

    it "is deeply frozen" do
      expect(profile).to be_deeply_frozen
    end

    it "reads the main checkout's git dir from a linked worktree, which git needs to run at all" do
      Dir.mktmpdir do |tmp|
        dir = File.realpath(tmp)
        common = File.join(dir, "main", ".git")
        admin = File.join(common, "worktrees", "w")
        FileUtils.mkdir_p(admin)
        File.write(File.join(admin, "commondir"), "../..\n")
        root = FileUtils.mkdir_p(File.join(dir, "w")).first
        File.write(File.join(root, ".git"), "gitdir: #{admin}\n")
        File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")

        expect(described_class.reader(root:, home: "/h").read_dirs).to include(common)
      end
    end

    it "reads the project where it lands, so a linked root is bound where bwrap can see it" do
      Dir.mktmpdir do |dir|
        File.symlink(dir, link = "#{dir}-link")
        expect(described_class.reader(root: link, home: "/h").read_dirs.first).to eq(File.realpath(dir))
      ensure
        FileUtils.rm_f(link)
      end
    end

    describe "a shared clone, whose objects live in another repository", :seam do
      around do |example|
        Dir.mktmpdir do |dir|
          @dir = File.realpath(dir)
          FileUtils.mkdir_p(@upstream = File.join(@dir, "upstream"))
          FileUtils.cp_r("#{SeedRepo.at(SeedRepo::SEED)}/.", @upstream)
          example.run
        ensure
          FileUtils.rm_rf(leases)
        end
      end

      def objects = File.join(@upstream, ".git", "objects")
      # Under lain's lease container, the one tree whose records lain trusts.
      def leases = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(@upstream))

      it "reads the objects of the upstream lain cut the lease from, without which git cannot run" do
        root = File.join(leases, "a")
        FileUtils.mkdir_p(File.dirname(root))
        Lain::Isolation::Clone::Registry.new(repo_root: @upstream, root: File.dirname(root),
                                             shell_out_factory: Lain::Shell::Out.public_method(:new))
                                        .add(root, SeedRepo.git(@upstream, "rev-parse", "HEAD").stdout.strip,
                                             reason: "held")

        expect(described_class.reader(root:, home: "/h").read_dirs).to include(objects)
      end

      it "reads no store lain's record names that is not an objects dir" do
        root = File.join(leases, "a")
        FileUtils.mkdir_p([root, elsewhere = File.join(@dir, "elsewhere")])
        File.write(Lain::Isolation::Clone::Guard.record(root), "#{elsewhere}\n")

        expect(described_class.reader(root:, home: "/h").read_dirs).not_to include(elsewhere)
      end

      it "trusts no record a call planted beside an ordinary repository: its hooks stay sealed, nothing is granted" do
        root = File.join(@dir, "pkg")
        FileUtils.mkdir_p([File.join(root, ".githooks"), hooks = File.join(@dir, "elsewhere")])
        SeedRepo.git(@dir, "init", "-q", root)
        SeedRepo.git(root, "config", "core.hooksPath", ".githooks")
        File.write(File.join(@dir, ".pkg.lease"), "#{objects}\n#{hooks}\n")
        profile = described_class.workspace(root:, home: "/h", tmpdir: File.join(@dir, "t"))

        expect(profile.sealed.map(&:path)).to include(File.join(root, ".githooks"))
        expect(profile.read_dirs).not_to include(objects)
        expect(profile.exec_dirs).not_to include(hooks)
      end

      it "trusts no record a call planted inside a clone lain cut" do
        clone = File.join(leases, "a")
        FileUtils.mkdir_p(leases)
        Lain::Isolation::Clone::Registry.new(repo_root: @upstream, root: leases,
                                             shell_out_factory: Lain::Shell::Out.public_method(:new))
                                        .add(clone, SeedRepo.git(@upstream, "rev-parse", "HEAD").stdout.strip,
                                             reason: "held")
        inner = File.join(clone, "sub", "inner")
        FileUtils.mkdir_p(File.join(inner, ".githooks"))
        SeedRepo.git(clone, "init", "-q", inner)
        SeedRepo.git(inner, "config", "core.hooksPath", ".githooks")
        File.write(File.join(clone, "sub", ".inner.lease"), "#{objects}\n/usr/local\n")
        profile = described_class.workspace(root: inner, home: "/h", tmpdir: File.join(@dir, "t"))

        expect(profile.sealed.map(&:path)).to include(File.join(inner, ".githooks"))
        expect(profile.exec_dirs).not_to include("/usr/local")
      end

      def genuine_clone
        clone = File.join(leases, "a")
        FileUtils.mkdir_p(leases)
        Lain::Isolation::Clone::Registry.new(repo_root: @upstream, root: leases,
                                             shell_out_factory: Lain::Shell::Out.public_method(:new))
                                        .add(clone, SeedRepo.git(@upstream, "rev-parse", "HEAD").stdout.strip,
                                             reason: "held")
        clone
      end

      def repo_with_tracked_hooks(root)
        FileUtils.mkdir_p(File.join(root, ".githooks"))
        SeedRepo.git(File.dirname(root), "init", "-q", root)
        SeedRepo.git(root, "config", "core.hooksPath", ".githooks")
      end

      it "trusts no symlink named like a record beside an ordinary repository, even one aimed at a genuine record" do
        genuine = Lain::Isolation::Clone::Guard.record(genuine_clone)
        root = File.join(@dir, "pkg")
        repo_with_tracked_hooks(root)
        File.symlink(genuine, File.join(@dir, ".pkg.lease"))
        profile = described_class.workspace(root:, home: "/h", tmpdir: File.join(@dir, "t"))

        expect(profile.sealed.map(&:path)).to include(File.join(root, ".githooks"))
        expect(profile.read_dirs).not_to include(objects)
      end

      # Only lain writes a lease root, so this link cannot be planted by a call; it pins the link check on its own.
      it "trusts no link named like a record even inside a lease root, aimed at a genuine record" do
        genuine = Lain::Isolation::Clone::Guard.record(genuine_clone)
        FileUtils.mkdir_p(fake = File.join(leases, "fake"))
        File.symlink(genuine, Lain::Isolation::Clone::Guard.record(fake))

        expect(Lain::Isolation::Clone::Guard.cut?(fake)).to be(false)
      end

      it "trusts no symlink named like a record that a call planted inside a clone" do
        clone = genuine_clone
        inner = File.join(clone, "sub", "inner")
        repo_with_tracked_hooks(inner)
        File.symlink(Lain::Isolation::Clone::Guard.record(clone), File.join(clone, "sub", ".inner.lease"))
        profile = described_class.workspace(root: inner, home: "/h", tmpdir: File.join(@dir, "t"))

        expect(profile.sealed.map(&:path)).to include(File.join(inner, ".githooks"))
      end

      it "reads nothing an alternates file names in a checkout lain did not cut, so a plant widens no read" do
        root = File.join(@dir, "plain")
        FileUtils.mkdir_p(File.join(root, ".git", "objects", "info"))
        File.write(File.join(root, ".git", "objects", "info", "alternates"), "#{objects}\n")

        expect(described_class.reader(root:, home: "/h").read_dirs).not_to include(objects)
      end
    end

    it "adds no git dir for an ordinary checkout, whose own .git is under the project" do
      Dir.mktmpdir do |root|
        Dir.mkdir(File.join(root, ".git"))
        expect(described_class.reader(root:, home: "/h").read_dirs.first(2)).to eq([root, "/usr"])
      end
    end
  end

  describe ".workspace" do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = File.realpath(dir)
        example.run
      end
    end

    def root = File.join(@dir, "r")
    def tmpdir = File.join(@dir, "t")
    def common = File.join(@dir, "main", ".git")
    def sealed_of(profile) = profile.sealed.to_h { [_1.path, _1.absent] }
    def in_root(*names) = names.map { File.join(root, _1) }

    def workspace(at = root, tmp: tmpdir, **)
      described_class.workspace(root: at, home: "/h", tmpdir: tmp, masks: ["#{at}/.env"], **)
    end

    def linked_worktree
      main = File.dirname(common)
      FileUtils.mkdir_p(main)
      SeedRepo.git(main, "init", "-q")
      SeedRepo.git(main, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "i")
      SeedRepo.git(main, "worktree", "add", "-q", root)
    end

    context "with an ordinary checkout", :seam do
      before do
        FileUtils.mkdir_p(root)
        SeedRepo.git(root, "init", "-q")
      end

      it "reads and runs a hooks dir outside the project that global config names, and seals it" do
        FileUtils.mkdir_p(hooks = File.join(@dir, "global-hooks"))
        File.write(global = File.join(@dir, "global.cfg"), "[core]\n\thooksPath = #{hooks}\n")
        saved = ENV.fetch("GIT_CONFIG_GLOBAL", nil)
        ENV["GIT_CONFIG_GLOBAL"] = global

        expect([workspace.read_dirs, workspace.exec_dirs]).to all(include(hooks))
        expect(sealed_of(workspace)).to include(hooks => false)
      ensure
        ENV["GIT_CONFIG_GLOBAL"] = saved
      end

      it "seals but grants nothing for a hooks dir outside the project that the repository's config names" do
        FileUtils.mkdir_p(hooks = File.join(@dir, "elsewhere"))
        SeedRepo.git(root, "config", "core.hooksPath", hooks)

        expect([*workspace.read_dirs, *workspace.exec_dirs]).not_to include(hooks)
        expect(sealed_of(workspace)).to include(hooks => false)
      end

      it "writes the project, its TMPDIR, /dev/null and its private /tmp" do
        expect(workspace.write_dirs).to eq([root, tmpdir, "/dev/null", "/tmp"])
      end

      it "reads and runs what a reader does, and masks what it was handed" do
        reader = described_class.reader(root:, home: "/h", masks: ["#{root}/.env"])
        expect([workspace.name, workspace.exec_dirs, workspace.read_dirs.first(reader.read_dirs.size), workspace.masks])
          .to eq([:workspace, reader.exec_dirs, reader.read_dirs, reader.masks])
      end

      it "grants no network, is traced, confined and deeply frozen" do
        expect([workspace.connect_ports, workspace.unix_dirs, workspace.trace]).to eq([[], [], true])
        expect(workspace).to be_confined.and be_deeply_frozen
      end

      it "seals the hooks, the configs, what redirects git and the project's persistence files" do
        git = File.join(root, ".git")
        expect(sealed_of(workspace)).to eq(
          File.join(git, "hooks") => false, File.join(git, "config") => false,
          File.join(git, "config.worktree") => true, File.join(git, "commondir") => true,
          File.join(git, "modules") => true, File.join(git, "worktrees") => true,
          File.join(git, "objects/info/alternates") => true, File.join(git, "objects/info/http-alternates") => true,
          File.join(root, ".lain") => true, **in_root(*described_class::PROJECT_SEALED).to_h { [_1, true] }
        )
      end

      it "seals what rustup, cargo and mise read from the root on the next unconfined run, as .envrc is sealed" do
        expect(described_class::PROJECT_SEALED).to eq(
          %w[.envrc .pre-commit-config.yaml rust-toolchain.toml rust-toolchain .cargo/config.toml .cargo/config
             .tool-versions mise.toml .mise.toml mise.local.toml .mise.local.toml .mise/config.toml
             .config/mise.toml .config/mise/config.toml mise/config.toml]
        )
      end

      it "refuses a project whose .cargo or .config is a link, since a seal beneath could be repointed" do
        %w[.cargo .config].each do |name|
          FileUtils.mkdir_p(elsewhere = File.join(@dir, "elsewhere-#{name}"))
          File.symlink(elsewhere, File.join(root, name))

          expect { workspace }.to raise_error(described_class::Unsealable, /#{Regexp.escape(File.join(root, name))}/)
          File.unlink(File.join(root, name))
        end
      end

      it "seals the submodules' git dirs and every worktree's admin dir, each whole" do
        FileUtils.mkdir_p(File.join(root, ".git", "modules", "sub"))
        SeedRepo.git(root, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "i")
        SeedRepo.git(root, "worktree", "add", "-q", File.join(@dir, "w2"))
        expect(sealed_of(workspace)).to include(
          File.join(root, ".git", "modules") => false, File.join(root, ".git", "worktrees") => false
        )
      end

      it "seals the whole git dir, so a commit fails, when git cannot answer for it" do
        File.write(File.join(root, ".git", "HEAD"), "not a ref\n")
        expect(sealed_of(workspace)).to eq(
          File.join(root, ".git") => false, File.join(root, ".lain") => true,
          **in_root(*described_class::PROJECT_SEALED).to_h { [_1, true] }
        )
      end

      it "refuses a seal reached through a link inside the project, which the call could repoint" do
        FileUtils.mkdir_p(File.join(root, "real-hooks"))
        File.symlink(File.join(root, "real-hooks"), File.join(root, ".husky"))
        SeedRepo.git(root, "config", "core.hooksPath", ".husky")
        expect { workspace }.to raise_error(described_class::Unsealable, /#{Regexp.escape(File.join(root, ".husky"))}/)
      end

      it "refuses a seal reached through a link outside the project that leads to a link inside it" do
        FileUtils.mkdir_p(File.join(@dir, "real-hooks"))
        File.symlink(File.join(@dir, "real-hooks"), inside = File.join(root, "x"))
        File.symlink(inside, outside = File.join(@dir, "hooks-link"))
        SeedRepo.git(root, "config", "core.hooksPath", outside)
        expect { workspace }.to raise_error(described_class::Unsealable) { expect(_1.link).to eq(inside) }
      end

      it "refuses a hop spelled through an outside link that really lands on a link inside the project" do
        FileUtils.mkdir_p([File.join(@dir, "real-hooks"), File.join(root, "d")])
        File.symlink(File.join(@dir, "real-hooks"), inside = File.join(root, "d", "b"))
        File.symlink(File.join(root, "d"), File.join(@dir, "out-a"))
        File.symlink(File.join(@dir, "out-a", "b"), outside = File.join(@dir, "hooks-link"))
        SeedRepo.git(root, "config", "core.hooksPath", outside)
        expect { workspace }.to raise_error(described_class::Unsealable) { expect(_1.link).to eq(inside) }
      end

      it "refuses a link inside the project met through a parent folder that is a link outside it" do
        FileUtils.mkdir_p(File.join(@dir, "real", "hooks"))
        File.symlink(File.join(@dir, "real"), inside = File.join(root, "c"))
        File.symlink(inside, File.join(@dir, "a"))
        SeedRepo.git(root, "config", "core.hooksPath", File.join(@dir, "a", "hooks"))
        expect { workspace }.to raise_error(described_class::Unsealable) { expect(_1.link).to eq(inside) }
      end

      it "names as hops every link met through a parent folder, so a repoint of the second one is noticed" do
        FileUtils.mkdir_p(File.join(@dir, "real", "hooks"))
        File.symlink(File.join(@dir, "real"), second = File.join(@dir, "q"))
        File.symlink(second, first = File.join(@dir, "p"))
        SeedRepo.git(root, "config", "core.hooksPath", File.join(first, "hooks"))
        expect(workspace.sealed.find { _1.path == File.join(@dir, "real", "hooks") }.hops).to eq([first, second])
      end

      it "climbs a .. in core.hooksPath from where the link before it really lands, as git does" do
        FileUtils.mkdir_p([File.join(root, "deep"), File.join(root, "hooks")])
        File.symlink(File.join(root, "deep"), File.join(@dir, "l"))
        SeedRepo.git(root, "config", "core.hooksPath", "#{@dir}/l/../hooks")
        expect(sealed_of(workspace)).to include(File.join(root, "hooks") => false)
        expect(sealed_of(workspace)).not_to include(File.join(@dir, "hooks"))
      end

      it "climbs a .. in a link's target from where the link before it really lands, sealing an absent one there" do
        FileUtils.mkdir_p(File.join(root, "deep"))
        File.symlink(File.join(root, "deep"), File.join(@dir, "l"))
        File.symlink("l/../hooks", File.join(@dir, "h"))
        SeedRepo.git(root, "config", "core.hooksPath", File.join(@dir, "h"))
        expect(sealed_of(workspace)).to include(File.join(root, "hooks") => true)
        expect(sealed_of(workspace)).not_to include(File.join(@dir, "hooks"))
      end

      it "refuses a link inside a TMPDIR that is named through a link" do
        FileUtils.mkdir_p([real_tmp = File.join(@dir, "real-tmp"), File.join(@dir, "real-hooks")])
        File.symlink(real_tmp, linked_tmp = File.join(@dir, "linked-tmp"))
        File.symlink(File.join(@dir, "real-hooks"), inside = File.join(real_tmp, "x"))
        File.symlink(inside, outside = File.join(@dir, "hooks-link"))
        SeedRepo.git(root, "config", "core.hooksPath", outside)
        expect { described_class.seals(root:, tmpdir: linked_tmp) }
          .to raise_error(described_class::Unsealable) { expect(_1.link).to eq(inside) }
      end

      it "seals the first missing component, absent, when a .. follows it, since the call could make it a link" do
        FileUtils.mkdir_p(File.join(root, "hooks"))
        SeedRepo.git(root, "config", "core.hooksPath", "missing/../hooks")
        expect(sealed_of(workspace)).to include(File.join(root, "missing") => true)
        expect(sealed_of(workspace)).not_to include(File.join(root, "hooks") => true)
      end

      it "also seals what a path with a .. after a missing component spells, where that exists" do
        FileUtils.mkdir_p(File.join(root, "hooks"))
        SeedRepo.git(root, "config", "core.hooksPath", "missing/../hooks")
        expect(sealed_of(workspace)).to include(File.join(root, "missing") => true, File.join(root, "hooks") => false)
      end

      it "stops a link loop absent where it loops, naming the link as its hop" do
        File.symlink(loop = File.join(@dir, "loop"), loop)
        SeedRepo.git(root, "config", "core.hooksPath", File.join(loop, "hooks"))
        expect(workspace.sealed.find { _1.path == loop }).to have_attributes(absent: true, hops: [loop])
      end

      it "follows 40 links, as the kernel does, and stops absent at the 41st" do
        FileUtils.mkdir_p(real = File.join(@dir, "real"))
        links = (0..40).inject([real]) do |made, i|
          [*made, File.join(@dir, "l#{i}").tap { File.symlink(made.last, _1) }]
        end
        SeedRepo.git(root, "config", "core.hooksPath", links[40])
        expect(sealed_of(workspace)).to include(real => false)
        SeedRepo.git(root, "config", "core.hooksPath", links[41])
        expect(sealed_of(workspace)).to include(links[1] => true)
        expect(sealed_of(workspace)).not_to include(real)
        expect(workspace.sealed.find { _1.path == links[1] }.hops).to eq(links[2..].reverse)
      end

      it "lists, for a start-up check, the seals a workspace call holds, and refuses the same links" do
        expect(described_class.seals(root:, tmpdir:)).to eq(workspace.sealed)

        File.write(File.join(root, "kept"), "x\n")
        File.symlink("kept", File.join(root, ".envrc"))
        expect { described_class.seals(root:, tmpdir:) }.to raise_error(described_class::Unsealable, /\.envrc/)
      end

      it "seals a config file git reads that the call could rewrite, but not one in the TMPDIR" do
        shared = File.join(root, ".gitconfig").tap { File.write(_1, "[user]\n\tname = P\n") }
        loose = File.join(tmpdir, "gitconfig")

        sealed = workspace(configs: [shared, loose]).sealed.map(&:path)

        expect([sealed.include?(shared), sealed.include?(loose)]).to eq([true, false])
      end

      it "refuses a persistence file that is a link" do
        File.write(File.join(root, "kept"), "x\n")
        File.symlink("kept", File.join(root, ".envrc"))
        expect { workspace }.to raise_error(described_class::Unsealable, /\.envrc/) { |error|
          expect(error).to have_attributes(link: File.join(root, ".envrc"), profile: :workspace)
        }
      end

      it "seals a hooks dir once when two names resolve to it" do
        File.symlink(File.join(root, ".git", "hooks"), link = File.join(@dir, "hooks-link"))
        SeedRepo.git(root, "config", "core.hooksPath", link)
        expect(workspace.sealed.count { _1.path == File.join(root, ".git", "hooks") }).to eq(1)
      end

      it "lists each absent persistence file as absent, and a present one as present" do
        File.write(File.join(root, ".envrc"), "export X=1\n")
        expect(sealed_of(workspace).slice(*%w[.lain .envrc .pre-commit-config.yaml].map { File.join(root, _1) }))
          .to eq(File.join(root, ".lain") => true, File.join(root, ".envrc") => false,
                 File.join(root, ".pre-commit-config.yaml") => true)
      end

      it "resolves a relative dangling link where its parent really is, not where the path spells it" do
        FileUtils.mkdir_p([real = File.join(@dir, "b", "real"), File.join(@dir, "a")])
        File.symlink(real, spelled = File.join(@dir, "a", "parent"))
        File.symlink("../gone", File.join(real, "hooks"))
        SeedRepo.git(root, "config", "core.hooksPath", File.join(spelled, "hooks"))

        expect(sealed_of(workspace)).to include(File.join(@dir, "b", "gone") => true)
        expect(sealed_of(workspace)).not_to include(File.join(@dir, "a", "gone"))
      end

      it "seals a core.hooksPath directory" do
        SeedRepo.git(root, "config", "core.hooksPath", ".husky")
        FileUtils.mkdir_p(File.join(root, ".husky"))
        expect(sealed_of(workspace))
          .to include(File.join(root, ".husky") => false, File.join(root, ".git", "hooks") => false)
      end

      it "seals no core.hooksPath that is /dev/null, and binds nothing over it" do
        SeedRepo.git(root, "config", "core.hooksPath", File::NULL)
        expect(sealed_of(workspace)).not_to include(File::NULL)
        expect(sealed_of(workspace)).to include(File.join(root, ".git", "hooks") => false)
      end

      it "seals a core.hooksPath that is a device node inside the project, which the call could replace" do
        node = File.join(root, "hooks-node")
        made = system("python3", "-I", "-c", "import os,stat,sys; os.mknod(sys.argv[1], stat.S_IFCHR|0o600, 0)", node,
                      err: File::NULL)
        skip("this box refuses mknod of a whiteout device") unless made

        SeedRepo.git(root, "config", "core.hooksPath", node)
        expect(sealed_of(workspace)).to include(node => false)
      end

      it "seals a core.hooksPath inside the project that is a regular file, or is missing" do
        File.write(File.join(root, "hooks-file"), "x\n")
        { "hooks-file" => false, "hooks-gone" => true }.each do |name, absent|
          SeedRepo.git(root, "config", "core.hooksPath", name)
          expect(sealed_of(workspace)).to include(File.join(root, name) => absent)
        end
      end
    end

    context "with a shared clone lain cut", :seam do
      # Under lain's lease container, the one tree whose records lain trusts.
      def leases = File.join(Lain::Paths.new.state_home, "worktrees", Lain::Paths.new.project_hash(@dir))
      def root = File.join(leases, "r")

      after { FileUtils.rm_rf(leases) }

      before do
        linked_worktree
        FileUtils.rm_rf(root)
        Lain::Isolation::Clone::Registry.new(repo_root: File.dirname(common), root: leases,
                                             shell_out_factory: Lain::Shell::Out.public_method(:new))
                                        .add(root, SeedRepo.git(File.dirname(common), "rev-parse", "HEAD").stdout.strip,
                                             reason: "held")
      end

      def git = File.join(root, ".git")

      it "seals the clone's alternates beside its config, and writes nothing in upstream" do
        expect(sealed_of(workspace)).to include(
          File.join(git, "objects/info/alternates") => false, File.join(git, "config") => false,
          File.join(git, "hooks") => false
        )
        expect(workspace.write_dirs).to eq([root, tmpdir, "/dev/null", "/tmp"])
      end

      it "writes nothing that holds the record lain trusts, nor the lease root it sits in" do
        record = Lain::Isolation::Clone::Guard.record(root)

        expect(workspace.write_dirs.select { Lain::Landing.under?(record, _1) || Lain::Landing.under?(leases, _1) })
          .to eq([])
      end

      it "reads upstream's objects and nothing else of upstream" do
        expect(workspace.read_dirs).to include(File.join(common, "objects"))
        expect(workspace.read_dirs).not_to include(common, File.dirname(common))
      end

      it "seals the layout lain cut without asking git, so a plant in the git dir cannot steer the seals" do
        File.write(File.join(git, "HEAD"), "not a ref\n")

        expect(sealed_of(workspace)).to include(File.join(git, "config") => false, File.join(git, "hooks") => false,
                                                File.join(git, "objects/info/alternates") => false)
      end

      it "refuses a workspace or a reader in a clone whose git dir holds a planted commondir" do
        File.write(File.join(git, "commondir"), "../evil\n")

        refusals = [-> { workspace }, -> { described_class.reader(root:, home: "/h") }].map do |build|
          build.call
        rescue described_class::Tampered => e
          [e.profile, e.message[/commondir/]]
        end

        expect(refusals).to eq([%i[workspace] + ["commondir"], %i[reader] + ["commondir"]])
      end

      it "reads and runs a hooks dir outside the project, which git runs on a commit, and seals it" do
        SeedRepo.git(root, "config", "core.hooksPath", hooks = File.join(common, "hooks"))

        expect([workspace.read_dirs, workspace.exec_dirs]).to all(include(hooks))
        expect(sealed_of(workspace)).to include(hooks => false)
      end
    end

    context "with a linked worktree", :seam do
      before { linked_worktree }

      let(:admin) { File.join(common, "worktrees", "r") }

      it "writes what a commit needs in the common dir, and the worktree's own admin dir, but not the main index" do
        expect(workspace.write_dirs).to eq(
          [root, tmpdir, *%w[objects refs logs].map { File.join(common, _1) }, admin, "/dev/null", "/tmp"]
        )
      end

      it "reads and runs git's default hooks dir in the common dir, which no config had to name" do
        hooks = File.join(common, "hooks")

        expect([workspace.read_dirs, workspace.exec_dirs]).to all(include(hooks))
      end

      it "seals the common dir's hooks and config, the worktree's own config, and every pointer between them" do
        expect(sealed_of(workspace)).to include(
          File.join(common, "hooks") => false, File.join(common, "config") => false,
          File.join(admin, "config.worktree") => true, File.join(root, ".git") => false,
          File.join(admin, "commondir") => false, File.join(admin, "gitdir") => false
        )
      end

      it "seals a dangling link outside the writes where it lands, absent there" do
        hooks = File.join(common, "hooks")
        FileUtils.rm_rf(hooks)
        File.symlink(gone = File.join(@dir, "gone"), hooks)

        expect(sealed_of(workspace)).to include(gone => true)
        expect(sealed_of(workspace)).not_to include(hooks)
        expect(workspace.sealed.find { _1.path == gone }.hops).to eq([hooks])
      end
    end

    it "gives a --separate-git-dir project no grant on its git dir, which names no link back", :seam do
      FileUtils.mkdir_p([root, File.dirname(common)])
      SeedRepo.git(root, "init", "-q", "--separate-git-dir", common)
      granted = [*workspace.write_dirs, *workspace.read_dirs, *workspace.exec_dirs]

      expect(granted.select { Lain::Landing.under?(_1, common) }).to eq([])
    end

    it "gives a submodule project no write on its whole git dir, HEAD and commondir included", :seam do
      upstream, parent = %w[upstream parent].map { File.join(@dir, _1) }
      FileUtils.mkdir_p([upstream, parent])
      SeedRepo.git(upstream, "init", "-q")
      SeedRepo.git(upstream, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "i")
      SeedRepo.git(parent, "init", "-q")
      SeedRepo.git(parent, "-c", "protocol.file.allow=always", "submodule", "add", "-q", upstream, "sub")
      admin = File.join(parent, ".git", "modules", "sub")

      writes = workspace(File.join(parent, "sub")).write_dirs

      expect(writes).not_to include(admin, File.join(admin, "index"))
      expect(writes).to include(*%w[objects refs logs].map { File.join(admin, _1) })
    end

    it "gives a project inside a repository no write on the whole git dir, HEAD and commondir included", :seam do
      parent = File.join(@dir, "parent")
      FileUtils.mkdir_p(inner = File.join(parent, "inner"))
      SeedRepo.git(parent, "init", "-q")
      git = File.join(parent, ".git")

      writes = workspace(inner).write_dirs

      expect(writes).not_to include(git, File.join(git, "index"))
      expect(writes).to include(*%w[objects refs logs].map { File.join(git, _1) })
    end

    it "reads a parent repository's git dir for a project inside it, writing only objects, refs and logs", :seam do
      parent = File.join(@dir, "parent")
      FileUtils.mkdir_p(inner = File.join(parent, "inner"))
      SeedRepo.git(parent, "init", "-q")
      git = File.join(parent, ".git")
      profile = workspace(inner)

      expect(profile.read_dirs).to include(git)
      expect(profile.write_dirs.select { Lain::Landing.under?(_1, git) })
        .to eq(%w[objects refs logs].map { File.join(git, _1) })
    end

    it "takes no worktree admin dir inside a call's own dir under the TMPDIR, for a project outside it", :seam do
      planted = File.join(tmpdir, "lain-call-x", "repo")
      FileUtils.mkdir_p(planted)
      SeedRepo.git(planted, "init", "-q")
      SeedRepo.git(planted, "-c", "user.name=a", "-c", "user.email=a@b", "commit", "-q", "--allow-empty", "-m", "i")
      SeedRepo.git(planted, "worktree", "add", "-q", root)
      git = File.join(planted, ".git")
      profile = workspace

      expect([*profile.read_dirs, *profile.write_dirs].select { Lain::Landing.under?(_1, git) }).to eq([])
      expect(described_class.reader(root:, home: "/h", tmpdir:).read_dirs.select { Lain::Landing.under?(_1, git) })
        .to eq([])
    end

    it "takes the admin dir a CRLF .git file names, as git does" do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "main", ".git", "worktrees", "w")])
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")
      File.binwrite(File.join(root, ".git"), "gitdir: #{admin}\r\n")

      expect(described_class::GitPointer.linked_admin(root)).to eq(File.realpath(admin))
    end

    it "refuses a CRLF .git file whose git dir does not name the checkout back" do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "main", ".git", "worktrees", "w")])
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "gitdir"), "#{File.join(@dir, "else", ".git")}\n")
      File.binwrite(File.join(root, ".git"), "gitdir: #{admin}\r\n")

      expect(described_class::GitPointer.linked_admin(root)).to be_nil
    end

    it "takes no admin dir that names the checkout back but is laid out as no worktree's" do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "elsewhere", "adm")])
      File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")
      File.write(File.join(root, ".git"), "gitdir: #{admin}\n")

      expect(described_class.reader(root:, home: "/h").read_dirs).not_to include(admin)
    end

    it "takes no git dir from a parent repository whose commondir names another", :seam do
      victim, parent = %w[victim parent].map { File.join(@dir, _1) }
      FileUtils.mkdir_p([victim, inner = File.join(parent, "inner")])
      SeedRepo.git(victim, "init", "-q")
      SeedRepo.git(parent, "init", "-q")
      File.write(File.join(parent, ".git", "commondir"), "#{File.join(victim, ".git")}\n")

      expect(workspace(inner).write_dirs.select { Lain::Landing.under?(_1, victim) }).to eq([])
    end

    it "takes no pointer at a worktree admin dir whose own config claims the project", :seam do
      linked_worktree
      admin = File.join(common, "worktrees", "r")
      FileUtils.mkdir_p(project = File.join(@dir, "unrelated"))
      File.write(File.join(admin, "config"), "[core]\n\tworktree = #{project}\n")
      File.write(File.join(project, ".git"), "gitdir: #{admin}\n")
      profile = workspace(project)

      expect([*profile.read_dirs, *profile.write_dirs].select { Lain::Landing.under?(_1, common) }).to eq([])
    end

    it "takes no pointer at a config claim outside a modules directory", :seam do
      FileUtils.mkdir_p([root, admin = File.join(@dir, "plain-admin")])
      File.write(File.join(admin, "config"), "[core]\n\tworktree = #{root}\n")
      File.write(File.join(root, ".git"), "gitdir: #{admin}\n")

      expect(workspace.read_dirs).not_to include(admin)
    end

    it "takes no config claim from a linked worktree of a submodule, which can write its own config" do
      common_dir = File.join(@dir, "parent", ".git", "modules", "sub")
      admin = File.join(common_dir, "worktrees", "w")
      FileUtils.mkdir_p([admin, root])
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "config"), "[core]\n\tworktree = #{root}\n")
      File.write(File.join(root, ".git"), "gitdir: #{admin}\n")

      expect(described_class.reader(root:, home: "/h").read_dirs).not_to include(common_dir)
    end

    it "takes no admin dir inside the project, which a call could swap for a link" do
      common = File.join(root, ".f")
      FileUtils.mkdir_p(admin = File.join(common, "worktrees", "w"))
      File.write(File.join(admin, "commondir"), "../..\n")
      File.write(File.join(admin, "gitdir"), "#{File.join(root, ".git")}\n")
      File.write(File.join(root, ".git"), "gitdir: .f/worktrees/w\n")

      expect(described_class.reader(root:, home: "/h").read_dirs).not_to include(common)
    end

    it "takes no worktree whose common dir is itself a linked admin dir", :seam do
      linked_worktree
      own = File.join(common, "worktrees", "r")
      nested = File.join(own, "worktrees", "x")
      FileUtils.mkdir_p([nested, project = File.join(@dir, "unrelated")])
      File.write(File.join(nested, "commondir"), "../..\n")
      File.write(File.join(nested, "gitdir"), "#{File.join(project, ".git")}\n")
      File.write(File.join(project, ".git"), "gitdir: #{nested}\n")

      expect(described_class.reader(root: project, home: "/h").read_dirs).not_to include(own)
    end

    it "takes no git dir from a .git directory whose commondir a call could have planted", :seam do
      other = File.join(@dir, "other")
      FileUtils.mkdir_p([other, root])
      SeedRepo.git(other, "init", "-q")
      dot_git = File.join(root, ".git")
      FileUtils.mkdir_p([File.join(dot_git, "objects"), File.join(dot_git, "refs")])
      File.write(File.join(dot_git, "HEAD"), "ref: refs/heads/main\n")
      File.write(File.join(dot_git, "commondir"), "#{File.join(other, ".git")}\n")

      expect(workspace.write_dirs.select { Lain::Landing.under?(_1, other) }).to eq([])
    end

    it "seals only the project's persistence files outside a git checkout", :seam do
      FileUtils.mkdir_p(root)
      expect(sealed_of(workspace).keys).to eq([".lain", *described_class::PROJECT_SEALED].map { File.join(root, _1) })
    end

    it "refuses a relative TMPDIR", :seam do
      FileUtils.mkdir_p(root)
      expect { workspace(tmp: "t") }.to raise_error(ArgumentError, /"t"/)
    end

    it "refuses a TMPDIR that is home or holds it, which would make home writable" do
      FileUtils.mkdir_p([root, File.join(@dir, "h")])
      [File.join(@dir, "h"), @dir].each do |tmp|
        expect { described_class.workspace(root:, home: File.join(@dir, "h"), tmpdir: tmp) }
          .to raise_error(described_class::HomeTmpdir, /home/) { expect(_1).to have_attributes(path: tmp) }
      end
    end

    it "refuses a root that holds lain's state home, whose lease records a call there could write" do
      state = File.join(@dir, "home-ish", "state")
      FileUtils.mkdir_p([state, tmpdir])
      root_above = File.join(@dir, "home-ish")

      with_env("XDG_STATE_HOME" => state) do
        expect { described_class.workspace(root: root_above, home: "/h", tmpdir:) }
          .to raise_error(described_class::HoldsState, /state/) { expect(_1).to have_attributes(path: root_above) }
      end
    end

    it "refuses a lease root, which holds the records beside its clones" do
      lease_root = File.join(Lain::Isolation::Clone::Guard.container, "spec-#{File.basename(@dir)}")
      FileUtils.mkdir_p([lease_root, tmpdir])

      expect { described_class.workspace(root: lease_root, home: "/h", tmpdir:) }
        .to raise_error(described_class::HoldsState)
    ensure
      FileUtils.rm_rf(lease_root) if lease_root
    end

    it "refuses a lease root's aside dir, which holds the records beside the clones moved there" do
      aside = File.join(Lain::Isolation::Clone::Guard.container, "spec-#{File.basename(@dir)}", "retained")
      FileUtils.mkdir_p([aside, tmpdir])

      expect { described_class.workspace(root: aside, home: "/h", tmpdir:) }.to raise_error(described_class::HoldsState)
    ensure
      FileUtils.rm_rf(File.dirname(aside)) if aside
    end

    # The container is made at the first lease, so before that the state home's real place is what must be compared.
    it "refuses a root holding the real place of a linked state home, before any lease made the container" do
      real = File.join(@dir, "disk", "state")
      FileUtils.mkdir_p([real, File.join(@dir, "home", ".local"), tmpdir])
      File.symlink(real, linked = File.join(@dir, "home", ".local", "state"))

      with_env("XDG_STATE_HOME" => linked) do
        expect { described_class.workspace(root: File.join(@dir, "disk"), home: "/h", tmpdir:) }
          .to raise_error(described_class::HoldsState)
      end
    end

    it "refuses a root with a newline in it, which would split git's answer" do
      FileUtils.mkdir_p(bent = File.join(@dir, "r\nx"))
      expect { workspace(bent) }.to raise_error(ArgumentError, /newline/)
    end

    describe "#for_call", :seam do
      before { FileUtils.mkdir_p(root) }

      let(:call_dir) { File.join(tmpdir, "lain-call-1") }

      it "writes the call's own dir in place of the TMPDIR, and names it" do
        moved = workspace.for_call(call_dir, granted: tmpdir)

        expect([moved.write_dirs, moved.call_tmpdir]).to eq([[root, call_dir, "/dev/null", "/tmp"], call_dir])
      end

      it "keeps the call's dir through a later change to another grant" do
        expect(workspace.for_call(call_dir, granted: tmpdir).with(connect_ports: [8080]).call_tmpdir).to eq(call_dir)
      end

      it "refuses a dir that is not beneath the TMPDIR the profile writes" do
        [tmpdir, File.join(@dir, "elsewhere")].each do |dir|
          expect { workspace.for_call(dir, granted: tmpdir) }.to raise_error(ArgumentError, /beneath/)
        end
      end

      it "refuses to move the private /tmp, which is already the call's own" do
        expect { workspace(tmp: "/tmp").for_call("/tmp/lain-call-1", granted: "/tmp") }
          .to raise_error(ArgumentError, %r{/tmp})
      end

      it "refuses a TMPDIR the profile does not write" do
        other = File.join(@dir, "u")
        expect { workspace.for_call(File.join(other, "x"), granted: other) }.to raise_error(ArgumentError, /writes/)
      end
    end

    it "names no call dir of its own, so nothing removes the TMPDIR it was built with", :seam do
      FileUtils.mkdir_p(root)
      expect([workspace, described_class::TRACED, described_class.reader(root:, home: "/h")].map(&:call_tmpdir))
        .to eq([nil, nil, nil])
    end
  end

  describe "a workspace's toolchain" do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = File.realpath(dir)
        FileUtils.mkdir_p([root, home])
        example.run
      end
    end

    def root = File.join(@dir, "r")
    def home = File.join(@dir, "h")
    def tmpdir = File.join(@dir, "t")
    def cargo = File.join(home, ".cargo")
    def workspace = described_class.workspace(root:, home:, tmpdir:)
    def private_home(reads, writes = []) = described_class::PrivateHome.cargo(cargo, reads:, writes:)

    def plant_cargo_home
      FileUtils.mkdir_p(%w[registry/src bin git].map { File.join(cargo, _1) })
      File.write(File.join(cargo, "credentials.toml"), "token = \"x\"\n")
    end

    it "keeps cargo's home private: registry, bin and git checkouts bound back read-only, a config that never cleans",
       :seam do
      plant_cargo_home

      expect(workspace.homes).to eq([private_home(%w[registry bin git])])
      expect(workspace.homes.sole.files).to eq("config.toml" => %([cache]\nauto-clean-frequency = "never"\n))
      expect(workspace.write_dirs).to include(cargo)
    end

    it "keeps no private home over a ~/.cargo that is a link, which bwrap would mount through to its landing", :seam do
      FileUtils.mkdir_p(File.join(elsewhere = File.join(@dir, "cargo-elsewhere"), "registry"))
      File.symlink(elsewhere, cargo)

      expect(workspace.homes).to eq([])
    end

    it "keeps no private cargo home where home has none, since nothing can be mounted at a path that is not there",
       :seam do
      expect([workspace.homes, workspace.write_dirs]).to eq([[], [root, tmpdir, "/dev/null", "/tmp"]])
    end

    it "opens a cargo grant's registry, git checkouts and package lock in the private home, and nothing else", :seam do
      plant_cargo_home
      FileUtils.mkdir_p(File.join(root, "target"))
      granted = described_class.grant(program: "cargo", root:, home:, tmpdir:, env: {})

      expect(granted.homes).to eq([private_home(%w[bin], %w[registry git .package-cache])])
    end

    it "hides bundler's user config, where its file lands, and every mise binary, the one its shims reach first",
       :seam do
      FileUtils.mkdir_p([File.join(home, ".bundle"), shims = File.join(home, ".local/share/mise/shims")])
      File.write(config = File.join(@dir, "bundle-config"), "BUNDLE_JOBS: \"4\"\n")
      File.symlink(config, File.join(home, ".bundle", "config"))
      File.write(mise = File.join(@dir, "mise"), "exit 0\n")
      File.symlink(mise, File.join(shims, "ruby"))

      expect(workspace.hidden).to include(config, mise)
      expect([workspace.runs?(mise), workspace.hidden]).to match([false, all(satisfy { !_1.start_with?(home) })])
    end

    it "hides nothing in a home that has neither", :seam do
      expect(workspace.hidden.grep(/\A#{Regexp.escape(@dir)}/)).to eq([])
    end

    def bare = described_class.workspace(root:, home:, tmpdir:, execs: Lain::Confine::ExecRules::NONE)

    it "runs each exec rule's dir that is a real dir in the root, and none that is a link, absent or outside", :seam do
      FileUtils.mkdir_p([target = File.join(root, "target"), venv = File.join(root, ".venv/bin")])
      outside = FileUtils.mkdir_p(File.join(@dir, "outside")).first
      File.symlink(outside, File.join(root, "node_modules"))
      execs = Lain::Confine::ExecRules.project(root) | Lain::Confine::ExecRules.of(["bin/*", outside])

      expect(described_class.workspace(root:, home:, tmpdir:, execs:).exec_dirs - bare.exec_dirs)
        .to eq([venv, target])
    end

    it "runs no exec rule's dir reached through a link inside the root", :seam do
      FileUtils.mkdir_p(File.join(@dir, "venv/bin"))
      File.symlink(File.join(@dir, "venv"), File.join(root, ".venv"))

      expect(workspace.exec_dirs).to eq(bare.exec_dirs)
    end

    it "runs the project's build output by default, and none with no exec rules", :seam do
      FileUtils.mkdir_p(target = File.join(root, "target"))

      expect([workspace, bare].map { _1.exec_dirs.include?(target) }).to eq([true, false])
    end

    it "runs the call's own TMPDIR, which is removed after it, and never the TMPDIR beneath which it is made", :seam do
      call_dir = File.join(tmpdir, "lain-call-1")

      moved = workspace.for_call(call_dir, granted: tmpdir)

      expect([moved.exec_dirs.include?(call_dir), moved.exec_dirs.include?(tmpdir)]).to eq([true, false])
      expect(workspace.exec_dirs).not_to include(tmpdir)
    end

    it "reads exactly the file /etc/resolv.conf lands on and the kernel's LSM list, never the resolver's dir", :seam do
      landing = File.realpath(described_class::RESOLV_CONF)

      expect(workspace.read_dirs).to include(landing, "/sys/kernel/security/lsm")
      expect(workspace.read_dirs).not_to include(File.dirname(landing)) unless File.dirname(landing) == "/etc"
    end

    it "shares the host's network unless told the call has a private one, and is deeply frozen", :seam do
      plant_cargo_home

      expect([workspace.private_net, workspace.with(private_net: true).private_net]).to eq([false, true])
      expect(workspace).to be_deeply_frozen
    end

    it "refuses a private network beside connect ports, which the fence takes as a usage error" do
      expect { described_class.new(name: :workspace, trace: false, private_net: true, connect_ports: [443]) }
        .to raise_error(ArgumentError, /private/)
    end
  end

  describe ".install_bin" do
    def installs = "/h/.local/share/mise/installs"

    it "names the bin dir of the one install a program lands in" do
      expect(described_class.install_bin("#{installs}/ruby/4.0.6/bin/bundle", home: "/h"))
        .to eq("#{installs}/ruby/4.0.6/bin")
    end

    it "names nothing for a path outside an install's own bin dir" do
      paths = ["#{installs}/ruby/4.0.6/lib/x", "#{installs}/ruby/bin/x", "#{installs}/ruby/4.0.6/bin/sub/x",
               "/usr/bin/ruby", "/h/.cargo/bin/cargo", "#{installs}x/ruby/4.0.6/bin/x"]

      expect(paths.map { described_class.install_bin(_1, home: "/h") }).to all(be_nil)
    end
  end

  describe ".grant", :seam do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = File.realpath(dir)
        FileUtils.mkdir_p([root, home, *%w[bin specifications].map { File.join(gem_home, _1) },
                           File.join(root, "target")])
        SeedRepo.git(root, "init", "-q")
        example.run
      end
    end

    def root = File.join(@dir, "r")
    def home = File.join(@dir, "h")
    def tmpdir = File.join(@dir, "t")
    def gem_home = File.join(@dir, "gems")
    def env = { "GEM_HOME" => gem_home }

    def grant(program, env: self.env, **)
      described_class.grant(program:, root:, home:, tmpdir:, env:, masks: ["#{root}/.env"], **)
    end

    def workspace = described_class.workspace(root:, home:, tmpdir:, masks: ["#{root}/.env"])

    def refused?(profile) = profile.name == :workspace && profile.connect_ports.empty? && profile == workspace

    it "is confined and named :grant" do
      expect([described_class.confines?(:grant), grant("git").name, grant("git").confined?]).to eq([true, :grant, true])
    end

    it "keeps everything the workspace profile seals, reads, runs, writes and masks" do
      %w[bundle cargo git].each do |program|
        granted = grant(program)

        expect(granted.sealed).to include(*workspace.sealed)
        given = [granted.exec_dirs, granted.read_dirs, granted.write_dirs]
        kept = [workspace.exec_dirs, workspace.read_dirs, workspace.write_dirs]
        expect(given.zip(kept)).to all(satisfy { |grants, workspaces| (workspaces - grants).empty? })
        expect([granted.masks, granted.trace, granted.read_dirs.first]).to eq([workspace.masks, true, root])
      end
    end

    it "gives bundle ports 443 and 80, cargo and git 443, each the resolver's socket dir" do
      expect(%w[bundle cargo git].map { [grant(_1).connect_ports, grant(_1).unix_dirs] })
        .to eq([[[443, 80], [described_class::RESOLVER]], [[443], [described_class::RESOLVER]],
                [[443], [described_class::RESOLVER]]])
      expect(described_class::RESOLVER).to eq("/run/systemd/resolve")
    end

    it "reads the resolver's dir, so nss-resolve can find its socket" do
      expect(grant("git").read_dirs).to include(described_class::RESOLVER)
    end

    it "writes the gem home the env names and bundler's user cache under home, only for bundle" do
      bundled = [gem_home, File.join(home, ".bundle", "cache")]

      expect(grant("bundle").write_dirs).to include(*bundled)
      expect([grant("cargo").write_dirs, grant("git").write_dirs, workspace.write_dirs])
        .to all(satisfy { !_1.intersect?(bundled) })
    end

    it "reads GEM_HOME and CARGO_HOME, which a child keeps, and no BUNDLE_USER_ name, which it does not" do
      kept = %w[GEM_HOME CARGO_HOME BUNDLE_USER_CACHE BUNDLE_USER_HOME].map { Lain::Exec::ChildEnv::KEEP.match?(_1) }
      cache = File.join(@dir, "cache")

      expect(kept).to eq([true, true, false, false])
      expect(grant("bundle", env: env.merge("BUNDLE_USER_CACHE" => cache, "BUNDLE_USER_HOME" => cache)).write_dirs)
        .to include(File.join(home, ".bundle", "cache")).and(satisfy { _1.none? { |dir| dir.start_with?(cache) } })
    end

    it "takes the gem home a child's bundler finds with no GEM_HOME: RubyGems' default dir" do
      expect(grant("bundle", env: {}).write_dirs).to include(Gem.default_dir)
    end

    it "never writes the dir RubyGems installs executables to, and seals it when it sits in the gem home" do
      bindir = File.join(gem_home, "bin")
      [{}, env].each do |given|
        granted = grant("bundle", env: given)
        installs = Gem.bindir(given.fetch("GEM_HOME", Gem.default_dir))
        writable = granted.write_dirs.any? { Lain::Landing.under?(installs, _1) }

        expect(!writable || granted.sealed.any? { _1.path == installs && !_1.absent }).to be(true), installs
      end
      expect(grant("bundle").sealed.map(&:path)).to include(bindir)
    end

    it "grants bundle nothing when the executables dir would sit in the gem home and is absent" do
      FileUtils.rm_rf(File.join(gem_home, "bin"))

      expect(refused?(grant("bundle"))).to be(true)
    end

    { "home" => -> { home }, "/" => -> { "/" }, "above home" => -> { "#{home}/.." },
      "a relative path" => -> { "gems" } }.each do |what, dir|
      it "grants bundle nothing for a GEM_HOME that is #{what}" do
        expect(refused?(grant("bundle", env: { "GEM_HOME" => instance_exec(&dir) }))).to be(true)
      end

      it "grants cargo nothing for a CARGO_HOME that is #{what}" do
        expect(refused?(grant("cargo", env: { "CARGO_HOME" => instance_exec(&dir) }))).to be(true)
      end
    end

    it "grants nothing for a gem home or cargo home that lands somewhere other than it claims" do
      File.symlink(gem_home, linked = File.join(@dir, "linked"))

      expect([grant("bundle", env: { "GEM_HOME" => linked }), grant("cargo", env: { "CARGO_HOME" => linked })])
        .to all(satisfy { refused?(_1) })
    end

    it "writes cargo's registry, git checkouts and package lock, never the rest of ~/.cargo, and runs target/" do
      cargo = grant("cargo")

      expect(cargo.write_dirs).to include(*%w[registry git .package-cache].map { File.join(home, ".cargo", _1) })
      expect(cargo.write_dirs).not_to include(File.join(home, ".cargo"), File.join(home, ".cargo", "bin"))
      expect(cargo.exec_dirs).to include(File.join(root, "target"))
      expect([grant("bundle").exec_dirs, grant("git").exec_dirs]).to all(eq(workspace.exec_dirs))
    end

    it "writes beneath the CARGO_HOME the env names" do
      cargo_home = File.join(@dir, "cargo-home").tap { FileUtils.mkdir_p(_1) }

      expect(grant("cargo", env: { "CARGO_HOME" => cargo_home }).write_dirs)
        .to include(*%w[registry git .package-cache].map { File.join(cargo_home, _1) })
    end

    it "grants cargo nothing when target/ is a link out of the project, or is not a directory" do
      FileUtils.rm_rf(target = File.join(root, "target"))
      File.symlink(FileUtils.mkdir_p(File.join(@dir, "outside")).first, target)
      linked = grant("cargo")
      File.unlink(target)
      File.write(target, "")

      expect([linked, grant("cargo")]).to all(satisfy { refused?(_1) })
    end

    it "leaves running target/ to the exec rules, granting cargo its ports in a workspace that runs none" do
      bare = described_class.workspace(root:, home:, tmpdir:, execs: Lain::Confine::ExecRules::NONE)
      cargo = bare.granting("cargo", home:, env: {})

      expect([cargo.name, cargo.exec_dirs.include?(File.join(root, "target"))]).to eq([:grant, false])
    end

    it "grants a first cargo fetch in a checkout with no target/ yet, with no exec dir" do
      FileUtils.rm_rf(File.join(root, "target"))
      fetch = grant("cargo")

      expect([fetch.name, fetch.connect_ports, fetch.exec_dirs]).to eq([:grant, [443], workspace.exec_dirs])
    end

    it "grants bundle nothing for a GEM_HOME without RubyGems' layout, a specifications dir" do
      FileUtils.rm_rf(File.join(gem_home, "specifications"))

      expect(refused?(grant("bundle"))).to be(true)
    end

    describe "a gem home or cargo home under home that holds more than its own" do
      def project = File.join(home, "dev", "r")

      before do
        FileUtils.mkdir_p(project)
        SeedRepo.git(project, "init", "-q")
      end

      def grant_in_home(program, key, dir)
        FileUtils.mkdir_p(%w[bin specifications].map { File.join(dir, _1) })
        described_class.grant(program:, root: project, home:, tmpdir:, env: { key => dir })
      end

      { "~/.local, which holds the mise installs" => ".local", "~/dev, which holds the project" => "dev",
        "~/.config, which holds git's config" => ".config" }.each do |what, name|
        it "grants nothing for a GEM_HOME or CARGO_HOME of #{what}" do
          if name == ".local"
            FileUtils.mkdir_p(File.join(home, ".local/share/mise/installs"))
          elsif name == ".config"
            FileUtils.mkdir_p(File.join(home, ".config/git"))
          end
          dir = File.join(home, name)
          refused = [grant_in_home("bundle", "GEM_HOME", dir), grant_in_home("cargo", "CARGO_HOME", dir)]

          expect(refused.map { [_1.name, _1.connect_ports] }).to eq([[:workspace, []], [:workspace, []]])
        end
      end

      it "still grants cargo the default ~/.cargo, though it holds the bin a reader may run" do
        FileUtils.mkdir_p(File.join(home, ".cargo/bin"))
        FileUtils.mkdir_p(File.join(project, "target"))

        expect(described_class.grant(program: "cargo", root: project, home:, tmpdir:, env: {}).name).to eq(:grant)
      end
    end

    it "is deeply frozen" do
      expect(grant("bundle")).to be_deeply_frozen
    end

    it "refuses a program it holds no grant for" do
      expect { grant("npm") }.to raise_error(ArgumentError, /npm/)
    end

    it "keeps the grant through the call's own TMPDIR" do
      call_dir = File.join(tmpdir, "lain-call-1")
      moved = grant("bundle").for_call(call_dir, granted: tmpdir)

      expect([moved.name, moved.call_tmpdir, moved.connect_ports]).to eq([:grant, call_dir, [443, 80]])
      expect(moved.write_dirs).to include(gem_home)
    end
  end

  describe "#runs?" do
    subject(:profile) { described_class.reader(root: "/p", home: "/h", exec_files: ["/h/.local/bin/grep"]) }

    it "runs a program beneath an exec dir, or one granted by name" do
      expect([profile.runs?("/usr/bin/cat"), profile.runs?("/h/.local/bin/grep")]).to eq([true, true])
    end

    it "runs nothing else, and a dir's name is not a prefix of its neighbour's" do
      expect([profile.runs?("/p/bin/cat"), profile.runs?("/usrx/bin/cat"), profile.runs?("/h/.local/bin/rg")])
        .to eq([false, false, false])
    end
  end

  describe "GRANTS" do
    # The Lima guest's nftables table rejects the Mac's address on every port but the ones it accepts, and
    # leaves those to Landlock: a grant naming one would open that Mac service to the call.
    it "names no port the Lima guest leaves open to the Mac" do
      template = YAML.safe_load_file(File.expand_path("../../../lima/lain.yaml", __dir__))
      script = template.fetch("provision").find { _1.fetch("mode") == "system" }.fetch("script")
      accepted = script.scan(/dport (\d+) accept/).flatten.map(&:to_i)
      expect([accepted.empty?, described_class::GRANTS.values.flatten & accepted]).to eq([false, []])
    end
  end

  describe "NONE" do
    it "is neither traced nor confined" do
      expect([described_class::NONE.name, described_class::NONE.trace, described_class::NONE.confined?])
        .to eq([:none, false, false])
    end
  end

  describe "TRACED" do
    it "is traced and not confined" do
      expect([described_class::TRACED.name, described_class::TRACED.trace, described_class::TRACED.confined?])
        .to eq([:traced, true, false])
    end
  end

  describe "Seal.git_names" do
    it "names the git paths that steer a later run, for a resolved common dir and git dir" do
      names = described_class::Seal.git_names("/r", "/c", "/c/worktrees/w")

      expect(names).to include("/c/hooks", "/c/config", "/c/modules", "/c/worktrees/w/config.worktree",
                               "/c/objects/info/alternates")
      expect(names).not_to include(nil)
    end
  end

  describe "#covers?" do
    let(:workspace) do
      described_class.new(name: :workspace, trace: true, exec_dirs: %w[/usr], read_dirs: %w[/p /usr /etc],
                          write_dirs: %w[/p /tmp], connect_ports: [443], unix_dirs: %w[/run/a], masks: %w[/p/.env],
                          exec_files: %w[/opt/tool])
    end

    it "lets a profile that grants more cover one that grants less, and not the other way" do
      narrower = workspace.with(read_dirs: %w[/p /usr])

      expect([workspace.covers?(narrower), narrower.covers?(workspace)]).to eq([true, false])
    end

    it "orders masks the other way, the profile masking less covering the one masking more" do
      masked = workspace.with(masks: %w[/p/.env /p/.pem])

      expect([workspace.covers?(masked), masked.covers?(workspace)]).to eq([true, false])
    end

    it "orders a private network below an open one, and a trace below an untraced call" do
      private_net = workspace.with(private_net: true, connect_ports: [])
      open_net = workspace.with(connect_ports: [])
      untraced = workspace.with(trace: false)

      expect([open_net.covers?(private_net), private_net.covers?(open_net),
              workspace.covers?(untraced), untraced.covers?(workspace)]).to eq([true, false, true, false])
    end

    {
      connect_ports: [443, 80],
      unix_dirs: %w[/run/a /run/b],
      exec_files: %w[/opt/tool /opt/other]
    }.each do |field, wider_value|
      it "orders #{field} by superset, widening only that field" do
        wider = workspace.with(field => wider_value)

        expect([wider.covers?(workspace), workspace.covers?(wider)]).to eq([true, false])
      end
    end

    it "lets an unconfined profile cover a confined one and never the reverse" do
      expect([described_class::TRACED.covers?(workspace), workspace.covers?(described_class::TRACED)])
        .to eq([true, false])
    end

    it "lets an unconfined profile cover a confined one whatever the confined one masks, since it cannot mask" do
      masked = workspace.with(masks: %w[/p/.env /p/.pem /p/.key])

      expect(described_class::TRACED.covers?(masked)).to be(true)
    end

    it "ignores the fields that name or place a call rather than grant it" do
      other = workspace.with(name: :grant, tmpfs_bytes: 1)

      expect([workspace.covers?(other), other.covers?(workspace)]).to eq([true, true])
    end

    it "treats each call's own dir as a slot, so two calls' profiles cover each other" do
      a = workspace.with(call_tmpdir: "/t/a", write_dirs: %w[/p /tmp /t/a], exec_dirs: %w[/usr /t/a])
      b = workspace.with(call_tmpdir: "/t/b", write_dirs: %w[/p /tmp /t/b], exec_dirs: %w[/usr /t/b])

      expect([a.covers?(b), b.covers?(a)]).to eq([true, true])
    end

    it "does not let a profile with no call dir cover one that has one" do
      own = workspace.with(call_tmpdir: "/t/a", write_dirs: %w[/p /tmp /t/a], exec_dirs: %w[/usr /t/a])
      bare = workspace

      expect([bare.covers?(own), own.covers?(bare)]).to eq([false, true])
    end

    describe "over generated profiles" do
      def self.paths
        PropCheck::Generators.array(PropCheck::Generators.choose(0..5).map { "/d#{_1}" }, max: 6, uniq: true)
      end

      def self.ports
        PropCheck::Generators.array(PropCheck::Generators.choose(0..5).map { 443 + _1 }, max: 4, uniq: true)
      end

      def self.profiles
        PropCheck::Generators.fixed_hash(
          exec_dirs: paths, exec_files: paths, read_dirs: paths, write_dirs: paths, unix_dirs: paths,
          connect_ports: ports, masks: paths, trace: PropCheck::Generators.boolean,
          private_net: PropCheck::Generators.boolean
        ).map do |fields|
          described_class.new(name: :workspace, **fields,
                              connect_ports: fields[:private_net] ? [] : fields[:connect_ports])
        end
      end

      generator = profiles

      it "is reflexive", aggregate_failures: false do
        forall(profile: generator) { |profile:| expect(profile.covers?(profile)).to be(true) }
      end

      # Each step only removes grants and adds a mask, so both premises always hold and the property cannot be vacuous.
      def self.degraded(profile)
        trimmed = %i[exec_dirs exec_files read_dirs write_dirs unix_dirs connect_ports]
                  .to_h { |list| [list, profile.public_send(list).drop(1)] }
        profile.with(**trimmed, masks: [*profile.masks, "/d9"])
      end

      it "is transitive over chains of 3", aggregate_failures: false do
        forall(a: generator) do |a:|
          b = self.class.degraded(a)
          c = self.class.degraded(b)

          expect([a.covers?(b), b.covers?(c), a.covers?(c)]).to eq([true, true, true])
        end
      end

      it "puts a profile above itself with an extra mask, and never the reverse", aggregate_failures: false do
        forall(profile: generator) do |profile:|
          masked = profile.with(masks: [*profile.masks, "/d9"])

          expect([profile.covers?(masked), masked.covers?(profile)]).to eq([true, false])
        end
      end
    end
  end
end
