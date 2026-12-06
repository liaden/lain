# frozen_string_literal: true

module Lain
  module Sandbox
    class Packages
      # The packages a project's lockfiles pin now that the {Approved} set does not hold: each new name, and each new
      # version of a name, which is where a transitive package shows up with no one having asked for it. HEAD is read
      # once, when the part starts, as a blob, so no filter, textconv or include of the repository's config runs; it is
      # never read as a baseline again. A lockfile now that is a link, too large or not parseable cannot be compared,
      # so it is one `:unread` change that parks, never a fall back to HEAD: reading it as absent would let everything
      # new in it through. One absent at start and now is no change.
      class Changes
        # @!attribute [r] flaw
        #   @return [Symbol, nil] why the change cannot be looked up: `:private`, `:mismatch` or `:malformed`
        # @!attribute [r] source
        #   @return [String, nil] where the lockfile says it came from, userinfo stripped; keys a judgement and is
        #     never shown or journaled
        # @!attribute [r] raw
        #   @return [String, nil] the name as the lockfile gives it, where `name` may be a placeholder
        # @!attribute [r] pin
        #   @return [Lockfile::Pin, nil] what {Approved} holds if this is approved; none for an unreadable lockfile
        Change = Data.define(:ecosystem, :name, :version, :previous, :flaw, :source, :raw, :pin) do
          def initialize(flaw: nil, source: nil, raw: nil, pin: nil, **rest) = super
        end

        # Raised when git could not say whether there is a HEAD, so that nothing is settled on a guess.
        class Failed < StandardError; end

        LARGEST = 4 * 1024 * 1024
        TIMEOUT = 10
        MAX_MEMBERS = 500
        GLOB = /[*?\[{]/
        private_constant :GLOB

        # What one reading of the lockfiles found.
        #
        # @!attribute [r] changes
        #   @return [Array<Change>] what the lockfiles pin that the approved set does not hold
        Reading = Data.define(:changes)

        # @!attribute [r] pins
        #   @return [Array<Array(String, String, String)>] file, name and version of each pin the work holds that the
        #     base does not
        # @!attribute [r] unread
        #   @return [Array<String>] each lockfile the work holds that cannot be read, and that differs from its base
        Landing = Data.define(:pins, :unread) do
          # @param block [Packages::Block]
          # @return [Boolean] whether the landing carries what the block stands for
          def holds?(block)
            block.pin_version ? pins.include?([block.file, block.raw, block.pin_version]) : unread.include?(block.file)
          end
        end

        # @param root [String] a project root
        # @param checkout [#run] the repository HEAD is read from, when there is no approved set
        # @param approved [Approved, nil] what may be held; none means HEAD's pins now
        # @return [Array<Change>]
        # @raise [Failed] when git failed or timed out and HEAD was needed
        def self.under(root, checkout: Isolation::WalkedCheckout.of(root), approved: nil)
          read(root, approved: approved || Approved.new.tap { _1.start(head(root, checkout:)) }).changes
        end

        # What a landing carries over the commit it lands on, as that commit holds it and not as the chat's HEAD did
        # when the part started, since a chat's own commits move HEAD.
        #
        # @param base [Hash{String => String, nil}] each lockfile's text at the landing's base
        # @param work [Hash{String => String, nil}] each lockfile's text at the commit landed
        # @return [Landing]
        def self.landing(base:, work:)
          found = Lockfile::ECOSYSTEMS.each_key.map { |file| carried(file, base[file], work[file]) }
          Landing.new(pins: found.flat_map(&:first), unread: found.flat_map(&:last))
        end

        # Reads no git: HEAD is the part's start, and {Approved} holds it.
        #
        # @param root [String]
        # @param approved [Approved]
        # @return [Reading]
        def self.read(root, approved:)
          parts = Lockfile::ECOSYSTEMS.map { |file, ecosystem| compared(root, file, ecosystem, approved.pins(file)) }
          Reading.new(parts.flatten(1))
        end

        # @param root [String]
        # @param checkout [#run]
        # @return [Hash{String => Hash}] each lockfile's pins at HEAD, or on disk for a root with no HEAD (no
        #   repository, or no commit yet), trusted on first use as HEAD's are; nothing for a copy that cannot be read
        # @raise [Failed] when git failed or timed out
        def self.head(root, checkout: Isolation::WalkedCheckout.of(root))
          held = head?(checkout) ? LockfileHosts.lockfiles(checkout) : on_disk(root)
          Lockfile::ECOSYSTEMS.keys.to_h { |file| [file, readable(file, held[file])] }
        end

        def self.on_disk(root)
          Lockfile::ECOSYSTEMS.keys.to_h do |file|
            [file, current(root, file)]
          rescue Lockfile::Unreadable
            [file, nil]
          end
        end

        # Only a clean "no" is no HEAD: a repository with no commit, or a root that is no repository.
        def self.head?(checkout)
          done = checkout.run("rev-parse", "--verify", "--quiet", "HEAD^{commit}", timeout: TIMEOUT)
          return true if Shell::Out.ok?(done)
          return false if done.exitstatus == 1 || done.stderr.to_s.match?(/not a git repository/i)

          raise Failed, "git exited #{done.exitstatus.inspect}"
        rescue Shell::Out::Timeout
          raise Failed, "git timed out"
        end

        # @return [Array(Array, Array)] the pins the work adds to the base's, or the file itself when it is unreadable
        def self.carried(file, before, now)
          known = readable(file, before)
          added = Lockfile.parse(file, now).flat_map do |name, pins|
            pins.reject { |pin| known.fetch(name, []).any? { _1.to_h == pin.to_h } }.map { [file, name, _1.version] }
          end
          [added, []]
        rescue Lockfile::Unreadable
          [[], (before == now ? [] : [file])]
        end

        # @return [Array<Change>]
        def self.compared(root, file, ecosystem, before)
          now = parsed(file, current(root, file))
          added(ecosystem, before, now, root)
        rescue Lockfile::Unreadable => e
          [unread(ecosystem, file, e.digest)]
        end

        def self.parsed(file, text)
          Lockfile.parse(file, text)
        rescue Lockfile::Unreadable => e
          raise Lockfile::Unreadable.new(e.message, digest: digest(text))
        end

        # The bytes it holds are part of what it is, so a yes for one unreadable content covers no other.
        def self.unread(ecosystem, file, digest)
          Change.new(ecosystem:, name: file, version: "unreadable", previous: nil, flaw: :unread,
                     source: "#{file} #{digest}")
        end

        def self.digest(text) = Canonical.digest(text.to_s)[-16..]

        # What HEAD held, where HEAD's own copy cannot be read, is nothing: everything now is then judged.
        def self.readable(file, text)
          Lockfile.parse(file, text)
        rescue Lockfile::Unreadable
          {}
        end

        # What tells a call that touched no lockfile from one that did, for the price of a stat each. A link is
        # stamped with its target, since the bytes read are the target's.
        #
        # @param root [String]
        # @return [Array<Array, nil>] each lockfile's times, inode and size, nil for one that is absent
        def self.stamp(root)
          Lockfile::ECOSYSTEMS.keys.map do |file|
            path = File.join(root, file)
            [stat_of(File.lstat(path)), (stat_of(File.stat(path)) if File.symlink?(path))]
          rescue SystemCallError
            nil
          end
        end

        def self.stat_of(stat)
          [(stat.mtime.to_i * 1_000_000_000) + stat.mtime.nsec, (stat.ctime.to_i * 1_000_000_000) + stat.ctime.nsec,
           stat.ino, stat.size]
        end

        # A pin is fresh unless HEAD pins the same version from the same source: a move between sources at one
        # version is a change, and is judged by where it now comes from.
        def self.added(ecosystem, before, now, root)
          own = nil
          now.flat_map do |name, pins|
            known = before.fetch(name, [])
            fresh = pins.reject do |pin|
              known.any? { _1.to_h == pin.to_h } || (pin.flaw == :local && (own ||= own_crates(root)).include?(name))
            end
            fresh.map { |pin| change(ecosystem, name, pin, known) }
          end
        end

        # What reaches a prompt, a park, a note or a journal line is a name or version a registry could hold, or a
        # placeholder that keeps two unreadable ones apart; the reason a package was flagged is kept either way.
        def self.change(ecosystem, name, pin, known)
          readable = Names.name?(ecosystem, name) && Names.version?(pin.version)
          Change.new(ecosystem:, name: shown(Names.name?(ecosystem, name), "name", name),
                     version: shown(Names.version?(pin.version), "version", pin.version), previous: previous(known),
                     source: pin.source, raw: name, pin:,
                     flaw: (pin.flaw == :local ? :private : pin.flaw) || (:malformed unless readable))
        end

        def self.shown(readable, kind, text)
          readable ? text : "<unreadable #{kind} #{Canonical.digest(text.to_s)[-16..]}>"
        end

        # The crates the project itself holds: the root manifest's package and the members its workspace names. A
        # sourceless crate in Cargo.lock is one of those, or a path crate from elsewhere, which stays private. No other
        # Cargo.toml vouches for a name, since a vendored or fixture copy is not the project's code.
        def self.own_crates(root)
          real = File.realpath(root)
          top = manifest(real, ".")
          members = listed(real, top, "members") - listed(real, top, "exclude")
          tables = [top, *members.first(MAX_MEMBERS).map { manifest(real, _1) }]
          tables.filter_map { package_name(_1) }
        rescue SystemCallError
          []
        end

        # The directories a workspace key names, so an exclusion is matched against what a member glob expands to.
        def self.listed(real, top, key)
          Array(top&.dig("workspace", key)).flat_map { directories(real, _1) }.map { _1.delete_prefix("./").chomp("/") }
        end

        # An absolute pattern names nothing, and a glob is expanded only inside the root; a path out of it is refused
        # by {manifest}'s real-path check.
        def self.directories(real, pattern)
          return [] unless pattern.is_a?(String) && !pattern.start_with?("/")

          if GLOB.match?(pattern)
            Dir.glob(pattern, base: real).select { |dir| File.directory?(File.join(real, dir)) }
          else
            [pattern]
          end
        end

        # The parsed Cargo.toml of a directory, only when its real path is inside the root.
        def self.manifest(real, dir)
          path = File.realpath(File.join(real, dir, "Cargo.toml"))
          if path.start_with?("#{real}/") && File.file?(path) && File.size(path) <= LARGEST
            Ext::Toml.parse(File.read(path))
          end
        rescue SystemCallError, Ext::Toml::Invalid
          nil
        end

        def self.package_name(table)
          package = table&.fetch("package", nil)
          package["name"] if package.is_a?(Hash) && package["name"].is_a?(String)
        end

        # What a prompt may carry of the old pins is only what is a version.
        def self.previous(known)
          known.map(&:version).select { Names.version?(_1) }.join(", ").then { _1 unless _1.empty? }
        end

        def self.current(root, file)
          path = File.join(root, file)
          stat = File.lstat(path)
          unless stat.file? && stat.size <= LARGEST
            raise Lockfile::Unreadable.new("a link, or too large",
                                           digest: held(path))
          end

          File.read(path, encoding: Encoding::BINARY).force_encoding(Encoding::UTF_8).scrub
        rescue Errno::ENOENT
          nil
        rescue SystemCallError => e
          raise Lockfile::Unreadable.new(e.message, digest: "unreachable")
        end

        # The first bytes a link's target or an oversize file holds, and its size, so another content is another digest.
        def self.held(path)
          digest(File.binread(path, LARGEST + 1).to_s + File.size(path).to_s)
        rescue SystemCallError
          "unreachable"
        end
        private_class_method :carried, :head?, :on_disk, :parsed, :compared, :unread, :digest, :stat_of, :held,
                             :readable, :added, :change, :shown, :own_crates, :listed, :directories, :manifest,
                             :package_name, :previous, :current
      end
    end
  end
end
