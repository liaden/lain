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
      #
      # The lockfiles are the root's three and every one git lists below the root, bar those of a dependency tree, so
      # a monorepo's `cd web && npm install` is judged as the root's install is. Each is held by its path relative to
      # the root. Past {MAX_LOCKFILES} below the root the rest are not read, and that is one `:unread` change that
      # parks: a count that grows past the bound is never a way to be let through.
      class Changes
        # @!attribute [r] file
        #   @return [String] the lockfile's path relative to the project root
        # @!attribute [r] flaw
        #   @return [Symbol, nil] why the change cannot be looked up: `:private`, `:mismatch` or `:malformed`
        # @!attribute [r] source
        #   @return [String, nil] where the lockfile says it came from, userinfo stripped; keys a judgement and is
        #     never shown or journaled
        # @!attribute [r] raw
        #   @return [String, nil] the name as the lockfile gives it, where `name` may be a placeholder
        # @!attribute [r] pin
        #   @return [Lockfile::Pin, nil] what {Approved} holds if this is approved; none for an unreadable lockfile
        # @!attribute [r] outside
        #   @return [Array<String>, nil] for the change that stands for the lockfiles past the bound, every one that was
        #     read: any other lockfile is what it stands for
        Change = Data.define(:ecosystem, :file, :name, :version, :previous, :flaw, :source, :raw, :pin, :outside) do
          def initialize(flaw: nil, source: nil, raw: nil, pin: nil, outside: nil, **rest) = super
        end

        # Raised when git could not say whether there is a HEAD, so that nothing is settled on a guess.
        class Failed < StandardError; end

        LARGEST = 4 * 1024 * 1024
        TIMEOUT = 10
        MAX_MEMBERS = 500
        MAX_LOCKFILES = 200
        SKIPPED = %w[node_modules target .git].freeze
        BUNDLE_DIR = %w[vendor bundle].freeze
        PLAIN_MODES = %w[100644 100755].freeze
        GLOB = /[*?\[{]/
        OUTSIDE = ["", ".", ".."].freeze
        GLOBS = Lockfile::ECOSYSTEMS.keys.map { ":(glob)**/#{_1}" }.freeze
        TREES = %w[node_modules target vendor/bundle].map { ":(exclude,glob)**/#{_1}/**" }.freeze
        Lockfiles = Data.define(:paths, :past)
        private_constant :GLOB, :OUTSIDE, :GLOBS, :TREES, :Lockfiles, :PLAIN_MODES, :BUNDLE_DIR, :SKIPPED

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
        # @!attribute [r] read
        #   @return [Array<String>] each lockfile whose text was given
        # @!attribute [r] changed
        #   @return [Array<String>] each lockfile whose text the work changed from its base
        # @!attribute [r] complete
        #   @return [Boolean] whether every lockfile the work holds was read; when not, a block on one that was not
        #     cannot be said to be absent from it
        Landing = Data.define(:pins, :unread, :read, :changed, :complete) do
          def initialize(changed: [], complete: true, **rest) = super

          # @param block [Packages::Block]
          # @return [Boolean] whether the landing carries what the block stands for
          def holds?(block)
            return true unless complete || read.include?(block.file)

            return changed.any? { block.carries?(_1) } || unread.include?(block.file) if block.outside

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
        # @param base [Hash{String => String, nil}] each lockfile's text at the landing's base, by path
        # @param work [Hash{String => String, nil}] each lockfile's text at the commit landed, by path
        # @param complete [Boolean] whether the texts hold every lockfile the work has
        # @return [Landing]
        def self.landing(base:, work:, complete: true)
          files = Lockfile::ECOSYSTEMS.keys | base.keys | work.keys
          found = files.map { |file| carried(file, base[file], work[file]) }
          Landing.new(pins: found.flat_map(&:first), unread: found.flat_map(&:last), read: files, complete:,
                      changed: files.reject { base[_1] == work[_1] })
        end

        # @param paths [Array<String>] tracked paths relative to a root, as git lists them
        # @return [Array<String>] those that are lockfiles below the root, sorted, bar any that names a place outside
        #   it; what is tracked is the project's own wherever it is
        def self.lockfiles_in(paths) = paths.select { nested?(_1) }.sort

        # Every lockfile under the root that is the project's own, in a fixed order, the root's three first.
        #
        # @param root [String]
        # @param checkout [#run]
        # @return [Array<String>] relative paths: the root's names, then at most {MAX_LOCKFILES} below the root
        def self.paths(root, checkout: Isolation::WalkedCheckout.of(root)) = lockfiles(root, checkout).paths

        # Reads no git: HEAD is the part's start, and {Approved} holds it.
        #
        # @param root [String]
        # @param approved [Approved]
        # @return [Reading]
        def self.read(root, approved:)
          found = lockfiles(root, Isolation::WalkedCheckout.of(root))
          parts = found.paths.map { |file| compared(root, file, Lockfile.ecosystem_of(file), approved.pins(file)) }
          Reading.new([*parts.flatten(1), *overflow(found)])
        end

        # @param root [String]
        # @param checkout [#run]
        # @return [Hash{String => Hash}] each lockfile's pins at HEAD, or on disk for a root with no HEAD (no
        #   repository, or no commit yet), trusted on first use as HEAD's are; nothing for a copy that cannot be read
        # @raise [Failed] when git failed or timed out
        def self.head(root, checkout: Isolation::WalkedCheckout.of(root))
          held = head?(checkout) ? at_head(checkout) : on_disk(root)
          (Lockfile::ECOSYSTEMS.keys | held.keys).to_h { |file| [file, readable(file, held[file])] }
        end

        def self.on_disk(root)
          lockfiles(root, Isolation::WalkedCheckout.of(root)).paths.to_h do |file|
            [file, current(root, file)]
          rescue Lockfile::Unreadable
            [file, nil]
          end
        end

        # The lockfiles HEAD holds as plain files, whose blobs come from the one listing, so HEAD is resolved once; a
        # link's blob is its target's name and a gitlink is no blob, so neither is read. The tree is listed whole since
        # `ls-tree` takes no glob.
        def self.at_head(checkout)
          listed = checkout.run("ls-tree", "-r", "-l", "-z", "HEAD", timeout: TIMEOUT)
          files = Shell::Out.ok?(listed) ? plain(listed.stdout) : []
          return {} if files.empty?

          batch = checkout.run("cat-file", "--batch", input: "#{files.map { _1[1] }.join("\n")}\n", timeout: TIMEOUT)
          Shell::Out.ok?(batch) ? contents(batch.stdout.b, files) : {}
        rescue Shell::Out::Timeout, SystemCallError
          {}
        end

        # @return [Array<Array(String, String, Integer)>] path, object id and size of each plain lockfile
        def self.plain(listing)
          entries = listing.split("\0").filter_map do |entry|
            info, path = entry.split("\t", 2)
            mode, _type, sha, size = info.split
            [path, sha, size.to_i] if PLAIN_MODES.include?(mode) && size.to_i <= LARGEST
          end
          roots, rest = entries.partition { |path, *| Lockfile::ECOSYSTEMS.key?(path) }
          roots + rest.select { |path, *| nested?(path) }.sort.first(MAX_LOCKFILES)
        end

        # A header that is not the blob listed ends the reading there, since what follows is no longer placed.
        def self.contents(output, files)
          position = 0
          files.each_with_object({}) do |(path, _sha, size), texts|
            header_end = position && output.index("\n", position)
            listed = header_end && output.byteslice(position...header_end).split.values_at(1, 2) == ["blob", size.to_s]
            texts[path] = output.byteslice(header_end + 1, size).force_encoding(Encoding::UTF_8).scrub if listed
            position = listed ? header_end + size + 2 : nil
          end
        end

        # What is tracked, and what is untracked whether or not git ignores it, since a forced add commits an ignored
        # file; a dependency directory's untracked lockfiles are not the project's, so git is asked to leave them out
        # of the second list, and a tracked one there is still read. Asked by lockfile name, so an ignored
        # `node_modules` is never read here. A tree git cannot list is walked on disk instead, so a broken
        # index hides nothing.
        def self.lockfiles(root, checkout)
          nested = lockfiles_in(listing(root, checkout))
          Lockfiles.new(paths: [*Lockfile::ECOSYSTEMS.keys, *nested.first(MAX_LOCKFILES)],
                        past: nested.drop(MAX_LOCKFILES))
        end

        # @return [Array<String>] each path git lists
        def self.listing(root, checkout)
          tracked = checkout.run("ls-files", "-z", "--cached", "--", *GLOBS, timeout: TIMEOUT)
          made = checkout.run("ls-files", "-z", "--others", "--", *GLOBS, *TREES, timeout: TIMEOUT)
          return walked(root) unless Shell::Out.ok?(tracked) && Shell::Out.ok?(made)

          [tracked, made].flat_map { _1.stdout.split("\0") }
        rescue Shell::Out::Timeout, SystemCallError
          walked(root)
        end

        # Stops once it has one more than the bound, which is all that is needed to know it was passed.
        def self.walked(root)
          Enumerator.new { |out| descend(root, "", out) }.lazy.select { nested?(_1) }.first(MAX_LOCKFILES + 1)
        end

        def self.descend(root, dir, out)
          Dir.children(File.join(root, dir)).sort.each do |name|
            path = dir.empty? ? name : "#{dir}/#{name}"
            if File.directory?(File.join(root, path)) && !File.symlink?(File.join(root, path))
              descend(root, path, out) unless dependency_tree?(path)
            else
              out << path
            end
          end
        rescue SystemCallError
          nil
        end

        def self.nested?(path)
          parts = path.split("/", -1)
          parts.size > 1 && Lockfile.ecosystem_of(path) && !parts.intersect?(OUTSIDE)
        end

        # The directories that hold other projects' lockfiles.
        def self.dependency_tree?(path)
          parts = path.split("/", -1)
          parts.intersect?(SKIPPED) || parts.each_cons(2).any?(BUNDLE_DIR)
        end

        # What is not read is one change that parks, at the first lockfile past the bound, and stands for every
        # lockfile that was not read, so a commit that carries any of them is held.
        def self.overflow(found)
          return [] if found.past.empty?

          first = found.past.first
          count = found.paths.size - Lockfile::ECOSYSTEMS.size + found.past.size
          Change.new(ecosystem: Lockfile.ecosystem_of(first), file: first, version: "unreadable", previous: nil,
                     flaw: :unread, outside: found.paths,
                     name: "#{first} (#{count} lockfiles found, past the bound of #{MAX_LOCKFILES})",
                     source: "#{first} #{count} #{digest(found.past.join("\n"))}").then { [_1] }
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
          added(ecosystem, file, before, now, root)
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
          Change.new(ecosystem:, file:, name: file, version: "unreadable", previous: nil, flaw: :unread,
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
          paths(root).map do |file|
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
        def self.added(ecosystem, file, before, now, root)
          own = nil
          now.flat_map do |name, pins|
            known = before.fetch(name, [])
            fresh = pins.reject do |pin|
              known.any? { _1.to_h == pin.to_h } || (pin.flaw == :local && (own ||= own_crates(root)).include?(name))
            end
            fresh.map { |pin| change(ecosystem, file, name, pin, known) }
          end
        end

        # What reaches a prompt, a park, a note or a journal line is a name or version a registry could hold, or a
        # placeholder that keeps two unreadable ones apart; the reason a package was flagged is kept either way.
        def self.change(ecosystem, file, name, pin, known)
          readable = Names.name?(ecosystem, name) && Names.version?(pin.version)
          Change.new(ecosystem:, file:, name: shown(Names.name?(ecosystem, name), "name", name),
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
                             :package_name, :previous, :current, :at_head, :plain, :contents, :lockfiles, :listing,
                             :walked, :nested?, :overflow
      end
    end
  end
end
