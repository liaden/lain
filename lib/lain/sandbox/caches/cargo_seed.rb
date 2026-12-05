# frozen_string_literal: true

require "digest"
require "fileutils"

module Lain
  module Sandbox
    class Caches
      # What cargo needs to build the crates `Cargo.lock` names without a network: each crate as it was packed and its
      # index entry, of crates.io alone. The unpacked sources stay behind, since nothing says they are what was
      # packed. A private registry's index holds its auth rules, and a git dependency's clone holds its remote.
      #
      # An index entry is copied unchecked. A hostile one can name other dependencies, other features and another
      # checksum, which cargo then does not verify against a crate it finds in its cache. The private cache is the
      # project's own, so no other project builds from it.
      class CargoSeed
        SOURCE = "registry+https://github.com/rust-lang/crates.io-index"
        REGISTRY = /\Aindex\.crates\.io-\h+\z/
        LOCK = "Cargo.lock"
        LARGEST = 4 << 20
        MOST = 10_000
        LONGEST = 64
        # A directory in a crate's place copies nothing.
        FILE = Tree::FILES
        # The lock is the model's to write, so what is not a name and a version is no path.
        NAME = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/
        VERSION = /\A\d+\.\d+\.\d+[0-9A-Za-z.+-]*\z/

        # @return [String, nil] why a lock that is there seeds nothing, once {#stamp} was asked
        attr_reader :note

        # @param root [String] the checkout
        # @param home [String] the host's cargo home
        def initialize(root:, home:)
          @lock = Source.new(root, LOCK, LARGEST)
          @home = Toolchains.landed(home) || home
        end

        # @return [Array<String>]
        def left = [].freeze

        # @return [String, nil] what changes when the lock does; nil where there is none to seed from
        def stamp = packages && Digest::SHA256.hexdigest(@lock.text)

        # @param dest [String] empty
        # @return [void]
        def fill(dest)
          Tree.open(@home) do |home|
            home.under("registry") { |registry| indexes(registry).each { seed(registry, dest, _1) } }
          end
        end

        private

        def packages
          return @packages if defined?(@packages)

          @packages, @note = @lock.read { listed(Ext::Toml.parse(_1)) }
          @packages
        end

        def listed(table)
          rows = table.fetch("package", [])
          rows if rows.is_a?(Array) && rows.size <= MOST && rows.all? { _1.is_a?(Hash) && named?(_1) }
        end

        def named?(row) = row.values_at("name", "version").all? { _1.is_a?(String) && _1.size <= LONGEST }

        def indexes(registry) = registry.under("cache", &:names).to_a.grep(REGISTRY)

        def seed(registry, dest, index)
          one(registry, dest, ["index", index], "config.json")
          crates.each { |row| crate(registry, dest, index, row) }
        end

        def crates
          packages.to_a.select do |row|
            row["source"] == SOURCE && NAME.match?(row["name"]) && VERSION.match?(row["version"])
          end
        end

        # Cargo checks a crate it downloads and none it finds in its cache.
        def crate(registry, dest, index, row)
          name, version, checksum = row.values_at("name", "version", "checksum")
          path = one(registry, dest, ["cache", index], "#{name}-#{version}.crate")
          FileUtils.rm_f(path) unless File.exist?(path) && Digest::SHA256.file(path).hexdigest == checksum
          *above, entry = entry_of(name.downcase)
          one(registry, dest, ["index", index, ".cache", *above], entry)
        end

        # 2 versions of 1 crate share an index entry.
        def one(registry, dest, above, name)
          path = File.join(dest, *above, name)
          copy(registry, above, name, path) unless File.exist?(path)
          path
        end

        def copy(registry, above, name, path)
          registry.under(*above) do |dir|
            FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
            dir.copy(name, path, FILE)
          end
        end

        def entry_of(name)
          case name.size
          when 1, 2 then [name.size.to_s, name]
          when 3 then ["3", name[0], name]
          else [name[0, 2], name[2, 2], name]
          end
        end
      end
    end
  end
end
