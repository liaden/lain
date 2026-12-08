# frozen_string_literal: true

require "json"

module Lain
  module Sandbox
    class Packages
      # The packages a lockfile pins, read as text and never run. A package a public registry does not serve, which is
      # a git or path source, a custom remote or an npm tarball from elsewhere, is still named, flagged `:private`:
      # dropping it would let the one source nobody can look up go unasked. An npm package is named for what its
      # resolved URL installs, and flagged `:mismatch` when the lockfile's path or name field says another.
      module Lockfile
        # @!attribute [r] flaw
        #   @return [Symbol, nil] `:private`, `:mismatch`, or `:local` for a crate with no source; nil when the
        #     public registry serves it
        # @!attribute [r] source
        #   @return [String, nil] where the lockfile says it came from, so a move at the same version is seen
        Pin = Data.define(:version, :flaw, :source)

        # Raised for a lockfile that is present but cannot be read, which is not the same as one that pins nothing.
        class Unreadable < StandardError
          # @return [String, nil] a digest of the bytes that could not be read, when they could be got at
          attr_reader :digest

          def initialize(message = nil, digest: nil)
            super(message)
            @digest = digest
          end
        end

        ECOSYSTEMS = { "Gemfile.lock" => :bundler, "Cargo.lock" => :cargo, "package-lock.json" => :npm }.freeze
        MAX_NESTING = 64
        GEM_SPEC = /\A {4}(?<name>[^\s(]+) \((?<version>[^)]+)\)\z/
        RUBYGEMS = %r{\Ahttps://rubygems\.org\z}
        GEM_PLACE = /\A  (?:revision|ref|branch|tag|glob): /
        GEM_PLACE_KEY = /\A(?:revision|ref|branch|tag|glob)=/
        CRATE_SOURCE = %r{\A(?:registry\+https://github\.com/rust-lang/crates\.io-index|sparse\+https://index\.crates\.io/)\z}
        NPM_TARBALL = %r{\Ahttps://registry\.npmjs\.org/(?<name>(?:@[^/]+/)?[^/@][^/]*)/-/[^/]+\z}
        GEM_REMOTE = /^\s+remote: (?<url>\S+)/
        private_constant :MAX_NESTING, :GEM_REMOTE, :GEM_SPEC, :GEM_PLACE, :GEM_PLACE_KEY, :RUBYGEMS, :CRATE_SOURCE,
                         :NPM_TARBALL

        # @param path [String] a lockfile's path, at the root or below it
        # @return [Symbol, nil] the ecosystem its file name belongs to; none for a file that is no lockfile
        def self.ecosystem_of(path) = ECOSYSTEMS[File.basename(path)]

        # @param file [String] a path whose file name is a key of {ECOSYSTEMS}
        # @param text [String, nil]
        # @return [Hash{String => Array<Pin>}] package name => every version the lockfile pins; empty for no text
        # @raise [Unreadable] for text that is no lockfile of its kind
        def self.parse(file, text)
          return {} if text.nil?

          case File.basename(file)
          when "Gemfile.lock" then gems(text)
          when "Cargo.lock" then crates(text)
          else npm(text)
          end
        end

        # Only the GEM sections: a GIT or PATH section's remote is a repository. The URLs are as written, userinfo
        # included, since a caller deciding what a host is must see what a look-alike would be.
        #
        # @param text [String] a Gemfile.lock
        # @return [Array<String>]
        def self.gem_remotes(text)
          section = nil
          text.each_line.flat_map do |line|
            section = line.strip unless line.start_with?(" ", "\n")
            section == "GEM" ? line.scan(GEM_REMOTE).flatten : []
          end
        end

        # Registry gems are those of a GEM section whose every remote is rubygems.org; any other section holds gems
        # from elsewhere.
        def self.gems(text)
          found = {}
          section = nil
          remotes = []
          text.each_line(chomp: true) do |line|
            unless line.start_with?(" ") || line.empty?
              section = line
              remotes = []
            end
            remotes << gem_place(line) if line.start_with?("  remote:") || GEM_PLACE.match?(line)
            gem_pin(found, GEM_SPEC.match(line), section, remotes)
          end
          found.transform_values(&:uniq)
        end

        def self.gem_pin(found, spec, section, remotes)
          return unless spec

          pin(found, spec[:name], spec[:version].split("-", 2).first, gem_flaw(section, remotes),
              [section, *remotes].join(" "))
        end

        # A remote, and for a git gem the revision, ref, branch and tag, are all the place its bytes come from.
        def self.gem_place(line)
          key, value = line.strip.split(": ", 2)
          key == "remote" ? unsigned(value.to_s).chomp("/") : "#{key}=#{value}"
        end

        def self.gem_flaw(section, remotes)
          places = remotes.grep_v(GEM_PLACE_KEY)
          (:private unless section == "GEM" && places.any? && places.all? { RUBYGEMS.match?(_1) })
        end

        # A token in a URL's userinfo must reach no compared pin and nothing logged.
        def self.unsigned(url) = url.sub(%r{\A([a-z][a-z0-9+.-]*://)[^/@]*@}i, '\\1')

        def self.crate(found, fields, source)
          pin(found, fields["name"], fields["version"], crate_flaw(source), crate_place(source))
        end

        def self.crate_place(source) = (unsigned(source) if source)

        def self.crates(text)
          Array(Ext::Toml.parse(text)["package"]).grep(Hash).each_with_object({}) do |fields, found|
            source = fields["source"] if fields["source"].is_a?(String)
            crate(found, fields, source) if fields.values_at("name", "version").all?(String)
          end
        rescue Ext::Toml::Invalid => e
          raise Unreadable, e.message
        end

        # A crate with no source is a path crate, which the lockfile does not place: whether it is the project's own is
        # for the caller, which can see the tree.
        def self.crate_flaw(source)
          return :local if source.nil?

          :private unless CRATE_SOURCE.match?(source)
        end

        def self.npm(text)
          packages = JSON.parse(text, max_nesting: MAX_NESTING)["packages"]
          raise Unreadable, "no packages table, as an npm v1 lockfile has" unless packages.is_a?(Hash)

          packages.each_with_object({}) do |(path, entry), found|
            installed(path, entry, found) if !path.empty? && entry.is_a?(Hash) && entry["version"] && !entry["link"]
          end
        rescue JSON::ParserError, TypeError
          raise Unreadable, "not JSON"
        end

        def self.installed(path, entry, found)
          resolved = entry["resolved"]
          named = path.split("node_modules/").last
          url = NPM_TARBALL.match(resolved.to_s)&.[](:name)
          source = npm_source(resolved, entry["integrity"], url)
          return pin(found, named, entry["version"], :private, source) unless url

          agrees = url == named && [nil, url].include?(entry["name"])
          pin(found, url, entry["version"], (:mismatch unless agrees), source)
        end

        # A tarball the registry does not serve is placed by its checksum too, since one URL can serve other bytes.
        def self.npm_source(resolved, integrity, registry)
          return unless resolved.is_a?(String)

          [unsigned(resolved), (integrity.to_s unless registry || integrity.nil?)].compact.join(" ")
        end

        def self.pin(found, name, version, flaw, source) = (found[name] ||= []) << Pin.new(version:, flaw:, source:)
        private_class_method :gems, :gem_pin, :gem_flaw, :crates, :crate_flaw, :crate, :crate_place, :gem_place,
                             :unsigned, :npm, :installed, :npm_source, :pin
      end
    end
  end
end
