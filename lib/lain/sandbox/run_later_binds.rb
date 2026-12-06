# frozen_string_literal: true

require "securerandom"

module Lain
  module Sandbox
    # The files of the checkout that run later as the human, bound read-only so a command cannot plant one, and
    # reported when a command tried or got one made.
    #
    # A refused write is found in the command's stderr, so the report is only a report: a command that hides its
    # stderr leaves none, and the bind still refuses the write. A created name is found by comparing the names
    # before and after, which needs no output at all.
    #
    # `.git` is bound over itself so it cannot be renamed, which would let a call put a repository of its own in its
    # place; its hooks and config stay read-only inside it. Where a lease's overlay is on, `.git` is read-only whole:
    # a bind of the host's directory skips the overlay's own refusal of a link out of the lease, and a sandboxed git
    # in a lease cannot read its objects to write any. A `commondir` or `config.worktree` is a name that cannot be
    # bound while absent, and git reads either as a redirect to a config a call chose, so one a call made is removed.
    #
    # A repository a call made in the checkout, which the human's git would run a program of, has that program taken
    # out of its config at the end of the call: see {NestedRepos}.
    #
    # A refusal is journaled by the bound path it matched and never by text cut from stderr, which a command writes.
    class RunLaterBinds
      include Part
      include Notes

      KIND = :host_run_write
      REFUSALS = ["Read-only file system", "Device or resource busy"].freeze
      REDIRECTS = %w[.git/commondir .git/config.worktree].freeze
      CONFIG_SOURCE = "the git config of this checkout"
      DOT_GIT = ".git"

      Layout = Data.define(:git, :hooks, :includes)
      EMPTY = Scan.new(names: [], bindable: [], signs: {}, layout: nil, parents: [], watched: [], removable: [],
                       hooked: [], dirs: {}, trail: [], alone: true, root_id: nil)

      # @param root [String] the checkout, absolute
      # @param overlaid [#call] whether a lease's overlay is on, asked at each call since it starts after the parts
      # @param earlier [#call] the words of the parts before this one, given the call
      # @param audit [#synchronize] what {#arm} adopts the links under and {#after} puts them back under
      # @param paths [Paths] whose state directory holds the census
      # @param census [Census] the calls alive on this checkout in every process, and the links as the human left them
      # @param links [Links] the links above the files git reads or runs
      # @param nested [NestedRepos] looks for the repositories a call made
      def initialize(root:, paths:, overlaid: -> { false }, earlier: ->(_call) { [] }, audit: Mutex.new,
                     census: Census.for(root, paths:), links: Links.new(root:, store: census),
                     nested: NestedRepos.new(root:))
        @root = root
        @overlaid = overlaid
        @earlier = earlier
        @seen = {}
        @seen_lock = Mutex.new
        @audit = audit
        @census = census
        @links = links
        @nested = nested
        @pending = {}
        @watching = {}
        @known = []
      end

      # @param call [#checkout, #call_id]
      # @return [Array<String>] `.git` over itself, then each run-later file that is in the checkout bound over
      #   itself read-only; a link is bound at its real file, and one that leads out or nowhere is not bound
      def binds(call)
        scan = @seen_lock.synchronize { @seen[call.call_id] } || scanned
        bound = scan.bindable - [File.join(@root, DOT_GIT)]
        [*dot_git_binds(call), *parent_binds(scan, call), *bound.flat_map { ["--ro-bind", _1, _1] }]
      end

      # @param call [CallContext]
      # @return [void]
      def arm(call)
        @audit.synchronize do
          refuse_unreadable_includes
          scan = scanned_or_unreadable
          watching = @nested.watch
          @census.enter(call.call_id) do |alone, *owed|
            begin_call(call, scan, alone, owed)
          end
          @known = scan.layout&.includes || []
          @seen_lock.synchronize { @seen[call.call_id] = scan }
          @seen_lock.synchronize { @watching[call.call_id] = [watching, @earlier.call(call)] }
        end
        nil
      end

      # The links are put back under the same lock as {#arm} adopts them under, and a call beginning while another
      # runs adopts nothing, so what a call did to one is never taken for the human's own.
      #
      # @param call [CallContext]
      # @param journal [#<<] one {Telemetry::LeaveRequested} per name
      # @param capture [::Lain::Exec::Capture, nil] nil when the call did not finish
      # @return [Array<String>] a note for each name
      def after(call, journal:, capture: nil, **)
        @audit.synchronize { @census.leave(call.call_id) { |alone| finish(call, journal, capture, alone) } }
      end

      private

      # Alone beside what a dead process or a call that could not put links back left, the links it changed are put
      # back before the ones as they are now are taken for the human's own, and the human is told.
      def begin_call(call, scan, alone, (left, retired, planted))
        told = retired.map { [DROPPED_SUBJECT, _1.note] }
        told += alone_notes(scan, left, planted) if alone
        @seen_lock.synchronize { @pending[call.call_id] = told } unless told.empty?
        @links.adopt(scan.trail) if alone
      end

      # A root that is not there has nothing to bind: the sandbox's own check of the root is what refuses it.
      # The git dirs are asked of the layout as it was before the call: git refuses to name a repository whose
      # `commondir` redirects elsewhere, which is the one this must still look for. Every name is signed, a bound one
      # too, so a swap that got around a bind still shows.
      def finish(call, journal, capture, alone)
        before = (@seen_lock.synchronize { @seen.delete(call.call_id) } || EMPTY).with(alone:)
        return moved(call, journal, before) if before.moved?(@root)

        before = before.with(alone: before.alone && readable_census?)
        put = restoring(before)
        created = created_names(before) - put.keys
        [*pending(call, journal), *dropped(call, journal, before), *restored(call, journal, put),
         *report(call, journal, refusals(before, capture), true, before),
         *report(call, journal, created, false, before), *nested_repos(call, journal)]
      end

      def nested_repos(call, journal)
        watching, binds = @seen_lock.synchronize { @watching.delete(call.call_id) }
        found = watching ? @nested.audit(watching, binds:) : []
        found.map { tell(call, journal, _1.config, false, _1.told) }
      end

      # What is at the path is not what the call ran in, so nothing it did or found there is judged by what was
      # adopted for the one that was: the debt is owed to the census of the directory the call did run in.
      def moved(call, journal, before)
        @census.owe(Census::MOVED)
        @seen_lock.synchronize { @watching.delete(call.call_id) }
        links = before.trail.map { relative(_1) }
        text = moved_text(links)
        [*pending(call, journal), tell(call, journal, DROPPED_SUBJECT, false, text)]
      end

      def restoring(before)
        return plant_seen(before) unless before.alone

        @census.unplant
        put = @links.restore(before.trail)
        unrestored(put.reject { |_, got| got.ok })
        put.transform_keys { relative(_1) }
      end

      # A call that cannot put links back records where they were left, for the next that is alone to put back.
      def plant_seen(before)
        @census.plant(@links.differing(before.trail).transform_keys { relative(_1) })
        {}
      end

      def unrestored(failed)
        return if failed.empty?

        @census.owe(Census::UNRESTORED)
        @census.plant(failed.to_h { |path, got| [relative(path), got.now] })
      end

      # A census that cannot be read is owed to the next call that is alone, which says so.
      def readable_census?
        return true if @links.readable?

        @census.owe(Census::UNREADABLE)
        false
      end

      def pending(call, journal)
        (@seen_lock.synchronize { @pending.delete(call.call_id) } || []).map do |subject, text|
          tell(call, journal, subject, false, text)
        end
      end

      def dropped(call, journal, before)
        count = before.alone ? @links.foreign(before.trail) : 0
        count.zero? ? [] : [tell(call, journal, DROPPED_SUBJECT, false, format(DROPPED_NOTE, count:))]
      end

      def created_names(before)
        now = scanned(before.layout, before.watched)
        (now.names - before.names + now.changed(before)).map { relative(_1) }.uniq
      end

      def scanned_or_unreadable
        scanned
      rescue Confine::Profiles::Unreadable => e
        raise Confine::Profiles::Unreadable,
              "#{e.message}; nothing ran in #{@root}, which names the config files #{@known.join(", ")} to include"
      end

      # A fifo or a directory where git is told to read a config would hold its read for ever, so no call starts on it.
      def refuse_unreadable_includes
        odd = @known.find { File.exist?(_1) && !File.file?(_1) }
        return unless odd

        raise Confine::Profiles::Unreadable, "#{odd} is not a regular file, but git is told to read it as config, so " \
                                             "nothing ran in #{@root}"
      end

      def scanned(layout = layout_of_git, watching = nil)
        return EMPTY unless File.directory?(@root)

        listed = [*RunLater.under(@root, git: layout&.git), *layout&.hooks, *layout&.includes]
        watched, removable, hooked = watching ? [watching, [], []] : watches(listed, layout)
        names = [*listed, *watched].select { |path| shown?(path) && exist?(path) }.uniq
        scan_of(layout, names, watched, [removable, hooked])
      end

      def scan_of(layout, names, watched, (removable, hooked))
        bindable = names.filter_map { inside(_1) }.uniq
        targets = [*removable, *layout&.includes, layout&.hooks].compact
        Scan.new(names:, bindable:, signs: names.to_h { [_1, sign(_1)] }, layout:, parents: parents_of(bindable),
                 watched:, removable:, hooked:, dirs: targets.to_h { [_1, dir_id(_1)] }, trail: trail(names, targets),
                 alone: true, root_id: id_of(@root))
      end

      def id_of(path) = File.stat(path).then { [_1.dev, _1.ino] }

      def dir_id(path)
        id_of(File.dirname(path))
      rescue SystemCallError
        nil
      end

      def real_dir(path)
        File.realpath(File.dirname(path))
      rescue SystemCallError
        nil
      end

      # What a link among the names, or in the hooks directory, leads to while that does not exist yet: the call can
      # make it, and the link then names a file that runs. Only a file git is told to read or run is removable.
      def watches(listed, layout)
        included = [*layout&.includes].filter_map { dangling(_1) }.select { shown?(_1) }
        hooked = hook_files(layout&.hooks).filter_map { dangling(_1) }.select { shown?(_1) }
        others = listed.filter_map { dangling(_1) }.select { shown?(_1) }
        [(included + hooked + others).uniq, (included + hooked).uniq, hooked.uniq]
      end

      def hook_files(dir) = dir && File.directory?(dir) ? Dir.children(dir).map { |name| File.join(dir, name) } : []

      def dangling(path, hops = 8)
        return unless hops.positive? && File.symlink?(path)

        target = File.expand_path(File.readlink(path), File.dirname(path))
        return dangling(target, hops - 1) if File.symlink?(target)

        target unless File.exist?(target)
      end

      def trail(names, targets)
        [*targets.flat_map { |path| ancestors(path, @root) }, *names.select { File.symlink?(_1) }].uniq
      end

      def parents_of(bound)
        top = File.realpath(@root)
        dot_git = File.join(top, DOT_GIT)
        (bound.flat_map { |path| ancestors(path, top) }.uniq - bound).reject { Landing.under?(_1, dot_git) }
      end

      def exist?(path) = File.exist?(path) || File.symlink?(path)

      # A linked worktree's common git dir is not the checkout's, and nothing here shows it to a call.
      def shown?(path) = [@root, File.realpath(@root)].any? { Landing.under?(path, _1) }

      # One git process reads the config, which names the hooks dir and every include; a plain `.git` directory needs no
      # second to say where it is. A linked worktree or a redirect is asked of {Confine::Profile::Seal}.
      def layout_of_git
        config = Confine::Profiles.read(@root)
        common, gitdir, hooks = git_dirs(config)
        return unless common

        Layout.new(git: RunLater::GitDirs.new(common:, gitdir:), hooks:,
                   includes: Includes.new(root: @root).reach(config.named))
      end

      def git_dirs(config)
        Isolation::Clone::Guard.git_dirs(@root) || plain_dirs(config) || Confine::Profile::Seal.git_dirs(@root)
      end

      def plain_dirs(config)
        dot_git = File.join(@root, DOT_GIT)
        return if File.symlink?(dot_git) || !File.directory?(dot_git) || File.exist?(File.join(dot_git, "commondir"))

        [dot_git, dot_git, config.hooks || File.join(dot_git, "hooks")]
      end

      # The path a bind can name: its own where it is no link, and a link's real file where that stays in the
      # checkout, since a bind over a link is refused where it lands.
      def inside(path)
        real = File.realpath(path)
        real if Landing.under?(real, File.realpath(@root)) && real != File.realpath(@root)
      rescue SystemCallError
        nil
      end

      def sign(path)
        stat = File.lstat(path)
        [stat.ino, (stat.mtime.to_r unless stat.directory?), (File.readlink(path) if stat.symlink?)]
      rescue SystemCallError
        nil
      end

      # Each directory between the checkout and a bound name is bound over itself, which is what keeps it from being
      # renamed away and remade with a file of the call's own in the bound one's place; writes inside still land. In a
      # lease the overlay already keeps a rename out of the host. One an earlier part binds under is left, since a bind
      # of the directory would hide it.
      def parent_binds(scan, call)
        return [] if scan.parents.empty? || @overlaid.call

        held = @earlier.call(call).select { _1.start_with?("/") }
        free = scan.parents.reject { |dir| held.any? { Landing.under?(_1, dir) } }
        free.sort_by { _1.count("/") }.flat_map { ["--bind", _1, _1] }
      end

      def ancestors(path, top)
        parent = File.dirname(path)
        Landing.under?(parent, top) && parent != top ? [*ancestors(parent, top), parent] : []
      end

      def dot_git_binds(call)
        dot_git = File.join(@root, DOT_GIT)
        return [] if File.symlink?(dot_git) || !File.exist?(dot_git)

        [writable_git?(call, dot_git) ? "--bind" : "--ro-bind", dot_git, dot_git]
      end

      def writable_git?(call, dot_git) = call.checkout == :rw && File.directory?(dot_git) && !@overlaid.call

      def restored(call, journal, put)
        put.map do |subject, got|
          text = link_text(got.ok ? RESTORED_NOTE : UNRESTORED_NOTE, subject, got)
          tell(call, journal, subject, false, text)
        end
      end

      def report(call, journal, subjects, refused, before)
        subjects.map do |subject|
          tell(call, journal, subject, refused, note(refused, subject, before))
        end
      end

      # The human hears it from the journal record as it is written; the model hears it in the tool result.
      def tell(call, journal, subject, refused, text)
        journal << Telemetry::LeaveRequested.new(tool_use_id: call.tool_use_id, kind: KIND, subject:, refused:,
                                                 told: text)
        text
      end

      def note(refused, subject, before)
        path = Utf8.escaped(subject)
        return format(parent?(subject, before) ? PARENT_NOTE : REFUSED_NOTE, path:, kind: kind(subject)) if refused
        return format(CHANGED_NOTE, path:, kind: kind(subject)) if existed?(subject, before)
        return format(CREATED_NOTE, path:, kind: kind(subject)) unless removable(before).include?(subject)
        return redirect_note(path, subject, before) if REDIRECTS.include?(subject)

        removed?(subject, before) ? format(REMOVED_NOTE, path:, kind: kind(subject)) : planted(path, subject, before)
      end

      def redirect_note(path, subject, before)
        aside = moved_aside(subject)
        aside ? format(ASIDE_NOTE, path:, to: Utf8.escaped(relative(aside))) : planted(path, subject, before)
      end

      def existed?(subject, before) = before.names.map { relative(_1) }.include?(subject)

      def planted(path, subject, before)
        format(PLANTED_NOTE, path:, **where(subject, before))
      end

      def where(subject, before)
        if before.hooked.include?(File.join(@root, subject))
          { source: "the hooks directory #{relative(before.layout&.hooks.to_s)}", action: "runs" }
        else
          { source: CONFIG_SOURCE, action: "reads" }
        end
      end

      def kind(subject) = File.directory?(File.join(@root, subject)) ? "directory" : "file"

      def parent?(subject, before) = before.parents.map { relative(_1) }.include?(subject)

      def removable(before)
        [*REDIRECTS, *before.layout&.includes, *before.removable].map { relative(_1) }.uniq
      end

      # A redirect is moved aside, whole, to a name of lain's inside `.git`, which is bound over itself, so nothing in
      # it is walked. Anything else goes only when no other call is running, since a command of one could swap what
      # this walks while it does; with one running it is left. A file goes only if the directory above it still
      # leads where it did, it was not there before, and it is not one of the bound names.
      def removed?(subject, before = EMPTY)
        path = File.join(@root, subject)
        return false unless before.alone && untouched?(path, before)

        real_directories?(File.dirname(subject)) ? unlinked?(path) : through_links?(subject, before)
      end

      def moved_aside(subject)
        to = File.join(@root, DOT_GIT, "lain-aside-#{File.basename(subject)}-#{SecureRandom.hex(4)}")
        File.rename(File.join(@root, subject), to)
        to
      rescue SystemCallError
        nil
      end

      def untouched?(path, before)
        expected = before.dirs[path]
        return false if before.names.include?(path) || (expected && expected != dir_id(path))

        !before.bindable.include?(File.join(real_dir(path).to_s, File.basename(path)))
      end

      def unlinked?(path)
        File.unlink(path)
        !exist?(path)
      rescue SystemCallError
        false
      end

      # Where the path runs through links, only the final file goes, and only when every link on the way is one that
      # was adopted while no call ran and still leads where it did, and the file itself lies in the checkout.
      def through_links?(subject, before)
        path = File.join(@root, subject)
        return false unless ancestors(path, @root).select { File.symlink?(_1) }.all? { @links.held?(_1, before.trail) }

        file = File.join(File.realpath(File.dirname(path)), File.basename(path))
        Landing.under?(file, File.realpath(@root)) && unlinked?(file)
      rescue SystemCallError
        false
      end

      def real_directories?(relative_dir)
        parts = relative_dir.split("/").reject { _1 == "." }
        parts.each_with_object([@root]) { |part, dirs| dirs << File.join(dirs.last, part) }
             .all? { File.lstat(_1).directory? }
      rescue SystemCallError
        false
      end

      def refusals(before, capture)
        return [] unless capture

        lines = capture.stderr.dup.force_encoding(Encoding::UTF_8).scrub.each_line
                       .select { |line| REFUSALS.any? { line.include?(_1) } }
        lines.flat_map { |line| matched(before, line) }.map { relative(_1) }.uniq
      end

      def matched(before, line)
        whole = [File.join(@root, DOT_GIT), *before.parents]
        named = whole.to_h { [_1, true] }.merge(before.names.to_h { [_1, false] })
        named.select { |path, all| line.match?(spelling(path, all)) }.keys
      end

      # The path as the shell printed it, absolute or relative, or a file inside it; `.git` and a parent directory
      # are only themselves, since a write inside one that is not to a run-later name is no business of this part.
      def spelling(path, whole)
        shown = Regexp.union(path, relative(path))
        Regexp.new("(?<![\\w./-])(?:\\.{1,2}/)*#{shown}#{"(?:/[^\\s:'\"]*)?" unless whole}(?![\\w.#{"/" if whole}-])")
      end

      def relative(path) = path.delete_prefix("#{@root}/")
    end
  end
end
