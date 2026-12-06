# frozen_string_literal: true

require "json"

module Lain
  module Sandbox
    # The hosts of the public registries a project's lockfiles name, which the proxy admits without asking. A
    # lockfile picks among known registries and can add none, since a model can write and commit it: only the
    # fixed hosts below are ever granted, and only when a lockfile as git holds it at HEAD names the registry
    # they belong to. Any other host a lockfile names, a private registry included, goes to first contact like
    # any host. HEAD is read so a working-tree edit this chat made grants nothing, and as a blob, so no filter,
    # textconv or include of the repository's config runs.
    module LockfileHosts
      NAMES = %w[Cargo.lock Gemfile.lock package-lock.json yarn.lock].freeze
      CRATES = %w[index.crates.io static.crates.io].freeze
      RUBYGEMS = %w[rubygems.org index.rubygems.org].freeze
      NPM = %w[registry.npmjs.org].freeze
      YARN = %w[registry.yarnpkg.com].freeze
      # What a URL's whole host means; a port, userinfo, trailing dot or look-alike is a different string.
      REGISTRIES = {
        "index.crates.io" => CRATES, "static.crates.io" => CRATES, "rubygems.org" => RUBYGEMS,
        "index.rubygems.org" => RUBYGEMS, "registry.npmjs.org" => NPM, "registry.yarnpkg.com" => YARN
      }.freeze
      # A Cargo.lock names the crates.io index by this git URL or a sparse one; the git URL's host is a forge.
      CRATES_INDEX_GIT = "https://github.com/rust-lang/crates.io-index"
      LARGEST = 4 * 1024 * 1024
      MAX_NESTING = 64
      TIMEOUT = 10
      URL = %r{\Ahttps://(?<authority>[^/\s?#]*)}i
      CARGO_SOURCE = /^source = "(?:registry|sparse)\+(?<url>[^"]*)"/
      REMOTE = /^\s+remote: (?<url>\S+)/
      RESOLVED = /^\s+resolved "(?<url>[^"]*)"/
      MODES = %w[100644 100755].freeze
      private_constant :NAMES, :CRATES, :RUBYGEMS, :NPM, :YARN, :REGISTRIES, :CRATES_INDEX_GIT, :LARGEST,
                       :MAX_NESTING, :TIMEOUT, :URL, :CARGO_SOURCE, :REMOTE, :RESOLVED, :MODES

      # A caller reads this once at launch and keeps the answer, since a commit made in the chat would change it.
      #
      # @param root [String] a project root
      # @param checkout [#run] the repository the lockfiles are read from
      # @param always_ask [Array<String>] hosts the config asks about whatever a lockfile says, so none is named here
      # @return [Hash{String => String}] host => the lockfile that names it, the first to name it keeping it
      def self.under(root, checkout: Isolation::WalkedCheckout.of(root), always_ask: [])
        texts = lockfiles(checkout)
        asked = always_ask.map { SeenHosts.normalize(_1) }
        NAMES.each_with_object({}) do |name, granted|
          urls(name, texts[name]).flat_map { registry(_1) }.each { |host| granted[host] ||= name }
        end.except(*asked)
      end

      def self.registry(url)
        return CRATES if url.downcase.chomp("/") == CRATES_INDEX_GIT

        REGISTRIES.fetch(URL.match(url)&.[](:authority)&.downcase, [])
      end

      def self.urls(name, text)
        return [] if text.nil?

        case name
        when "Cargo.lock" then text.scan(CARGO_SOURCE).flatten
        when "Gemfile.lock" then gem_remotes(text)
        when "yarn.lock" then text.scan(RESOLVED).flatten
        else resolved(text)
        end
      end

      # Only the GEM sections: a GIT section's remote is a repository.
      def self.gem_remotes(text)
        section = nil
        text.each_line.flat_map do |line|
          section = line.strip unless line.start_with?(" ", "\n")
          section == "GEM" ? line.scan(REMOTE).flatten : []
        end
      end

      def self.resolved(text)
        found = []
        collect(JSON.parse(text, max_nesting: MAX_NESTING), found)
        found
      rescue JSON::ParserError
        []
      end

      def self.collect(node, found)
        case node
        when Hash then node.each do |key, value|
          key == "resolved" && value.is_a?(String) ? found << value : collect(value, found)
        end
        when Array then node.each { collect(_1, found) }
        end
      end

      # name => text, for each lockfile HEAD holds as a plain file. The blobs read are the ones ls-tree listed, so
      # HEAD is resolved once; a link's blob is its target's name and a gitlink is no blob, so neither is read.
      #
      # @param checkout [#run]
      # @return [Hash{String => String}]
      def self.lockfiles(checkout)
        listed = checkout.run("ls-tree", "-l", "HEAD", "--", *NAMES, timeout: TIMEOUT)
        return {} unless Shell::Out.ok?(listed)

        files = plain(listed.stdout)
        return {} if files.empty?

        batch = checkout.run("cat-file", "--batch", input: "#{files.map { _1[1] }.join("\n")}\n",
                                                    timeout: TIMEOUT)
        Shell::Out.ok?(batch) ? contents(batch.stdout.b, files) : {}
      rescue Shell::Out::Timeout, SystemCallError
        {}
      end

      # @return [Array<Array(String, String, Integer)>] name, object id and size of each plain file
      def self.plain(listing)
        listing.each_line.filter_map do |line|
          info, name = line.chomp.split("\t", 2)
          mode, _type, sha, size = info.split
          [name, sha, size.to_i] if NAMES.include?(name) && MODES.include?(mode) && size.to_i <= LARGEST
        end
      end

      # A header that is not the blob listed ends the reading there, since what follows is no longer placed.
      def self.contents(output, files)
        position = 0
        files.each_with_object({}) do |(name, _sha, size), texts|
          header_end = position && output.index("\n", position)
          listed = header_end && output.byteslice(position...header_end).split.values_at(1, 2) == ["blob", size.to_s]
          texts[name] = output.byteslice(header_end + 1, size).force_encoding(Encoding::UTF_8).scrub if listed
          position = listed ? header_end + size + 2 : nil
        end
      end
      private_class_method :registry, :urls, :gem_remotes, :resolved, :collect, :plain, :contents
    end
  end
end
