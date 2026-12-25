# frozen_string_literal: true

require "tmpdir"
require "fileutils"

# The `.lain/services.rb` DSL: a project declares the backing services its
# workers each need an isolated instance of. Rails-like -- the file is the
# user's own Ruby, evaluated with no sandbox -- and every declaration is a
# deeply frozen value object (the functional core; all side effects happen at
# lease time in DbIndex).
RSpec.describe Lain::Isolation::Services do
  # Writes a `.lain/services.rb` under a throwaway root and loads it.
  def load_services(source)
    in_tmpdir(prefix: "lain-services") do |root|
      FileUtils.mkdir_p(File.join(root, ".lain"))
      File.write(File.join(root, ".lain", "services.rb"), source)
      trust_project(root)
      return described_class.load(root:)
    end
  end

  describe ".load" do
    it "returns an empty, enumerable collection when no .lain/services.rb exists" do
      in_tmpdir(prefix: "lain-empty") do |root|
        services = described_class.load(root:)

        expect(services).to be_empty
        expect(services.to_a).to eq([])
      end
    end

    it "declares a Postgres service from a bare `postgres` line" do
      services = load_services("postgres\n")

      expect(services.to_a.map(&:name)).to eq([:postgres])
      expect(services.first).to be_a(Lain::Isolation::Services::Postgres)
    end

    it "declares a compose service from a `compose` line" do
      services = load_services(%(compose service: "cache", container_port: 6379, env_var: "CACHE_URL"\n))

      expect(services.to_a.map(&:name)).to eq([:compose_cache])
      expect(services.first).to be_a(Lain::Isolation::Services::Compose)
    end

    it "forwards a declared scheme into the compose service's URL" do
      services = load_services(
        %(compose service: "cache", container_port: 6379, env_var: "CACHE_URL", scheme: "cache"\n)
      )

      expect(services.first.url(32_768)).to eq("cache://localhost:32768")
    end

    it "defaults a compose service's URL scheme to tcp" do
      services = load_services(%(compose service: "cache", container_port: 6379, env_var: "CACHE_URL"\n))

      expect(services.first.url(32_768)).to eq("tcp://localhost:32768")
    end

    it "declares several services in declaration order" do
      services = load_services(%(postgres\ncompose service: "cache", container_port: 6379, env_var: "CACHE_URL"\n))

      expect(services.map(&:name)).to eq(%i[postgres compose_cache])
    end

    it "threads declared options through to the service value object" do
      services = load_services(%(postgres host: "db.internal", user: "worker", prefix: "app"\n))
      postgres = services.first

      expect(postgres.host).to eq("db.internal")
      expect(postgres.user).to eq("worker")
      expect(postgres.prefix).to eq("app")
    end

    it "is deeply frozen -- the collection and its declarations" do
      services = load_services(%(postgres\ncompose service: "cache", container_port: 6379, env_var: "CACHE_URL"\n))

      expect(services).to be_frozen
      expect(services.map(&:frozen?)).to all(be(true))
    end

    it "refuses an unknown service verb loudly, naming the known services" do
      expect { load_services("mongodb\n") }
        .to raise_error(Lain::Error, /mongodb.*postgres.*compose/m)
    end

    it "refuses a redis line as an unknown service, with no upgrade message" do
      expect { load_services("redis\n") }
        .to raise_error(Lain::Error, /unknown service :redis/)
    end

    it "refuses a duplicate service declaration loudly (a second one would silently clobber its URL)" do
      expect { load_services("postgres\npostgres\n") }
        .to raise_error(Lain::Error, /postgres/)
    end
  end

  describe Lain::Isolation::Services::Postgres do
    subject(:postgres) { described_class.new }

    it "names the per-worker database `<prefix>_<worker_key>`" do
      expect(postgres.database_name("abc123")).to eq("lain_worker_abc123")
    end

    it "builds a bare `createdb <db>` command line when no connection identity is set" do
      expect(postgres.createdb_command("abc123")).to eq(%w[createdb lain_worker_abc123])
    end

    it "drops with --if-exists so an already-gone DB on release is the goal met, not a failure" do
      expect(postgres.dropdb_command("abc123")).to eq(%w[dropdb --if-exists lain_worker_abc123])
    end

    it "builds a libpq-default DATABASE_URL that points at the per-worker db" do
      expect(postgres.url("abc123")).to eq("postgresql:///lain_worker_abc123")
    end

    it "adds -h/-p/-U flags and a full authority when a connection identity is declared" do
      pg = described_class.new(host: "db.internal", port: 5433, user: "worker")

      expect(pg.createdb_command("abc123"))
        .to eq(["createdb", "-h", "db.internal", "-p", "5433", "-U", "worker", "lain_worker_abc123"])
      expect(pg.url("abc123")).to eq("postgresql://worker@db.internal:5433/lain_worker_abc123")
    end

    it "never embeds a password in the URL (a password lives in PGPASSWORD/pgpass, never the journalable URL)" do
      pg = described_class.new(host: "db", user: "worker")

      # No `user:password@` form -- the authority carries a username at most.
      expect(pg.url("abc123")).not_to match(%r{//[^/@]*:[^/@]*@})
      expect(pg.url("abc123")).to eq("postgresql://worker@db/lain_worker_abc123")
    end
  end
end
