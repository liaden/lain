# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      # The mounts a command finds, in the order bwrap makes them: one at or above another covers it. A call has a
      # mount for every secret it masks, so each question is asked of a path's own ancestors, never of every mount.
      class Table
        Between = Struct.new(:dir, :host, :by)

        def initialize
          @live = {}
          @absent = {}
          @above = Set.new
          @writable = []
          @held = {}
          @passed = Set.new
          @elsewhere = false
          @judged = {}.compare_by_identity
        end

        # @param mounts [Array<Mount>]
        # @return [Array<Breach>]
        def breaches(mounts)
          mounts.each_with_object([]) do |mount, found|
            loosen(mount, found)
            bury(mount, found)
            add(mount)
            rejudge(mount, found) if mount.writable?
          end
        end

        private

        # What a writable directory shows can be renamed there, so it loosens what was already mounted beneath it.
        def rejudge(writable, found)
          return if alone?(writable)

          @judged.each do |mount, flagged|
            loosen(mount, found) if !flagged && (@elsewhere || writable.near?(mount.dest))
          end
        end

        # What was beneath it is covered, and it shows nowhere else.
        def alone?(writable) = !@elsewhere && !writable.absent && writable.source == writable.dest

        def add(mount)
          @judged[mount] = @judged.fetch(mount, false)
          placed(mount)
          return unless mount.mounts?

          @elsewhere ||= mount.kind == :readonly && mount.source != mount.dest
          uncover(mount) unless mount.absent
          (mount.absent ? @absent : @live)[mount.dest] = mount
          @writable << mount if mount.writable?
          forget if mount.writable? || @passed.include?(mount.dest)
        end

        # Asked before this one is there, so a mount at the same path is found above too.
        def placed(mount)
          @covering = @above.include?(mount.dest)
          @above.merge(Steps.to(mount.dest)) if @above.add?(Steps.above(mount.dest))
          @above << mount.dest
        end

        def forget
          @held.clear
          @passed.clear
        end

        def uncover(mount)
          return unless @covering

          [@live, @absent].each { |mounts| mounts.delete_if { |dest, _| mount.covers?(dest) } }
          @judged.delete_if { |other, _| mount.covers?(other.dest) && !other.equal?(mount) }
          @writable.reject! { mount.covers?(_1.dest) }
        end

        def loosen(mount, found)
          return if apart?(mount.dest)

          beneath = held(mount)
          return if beneath.safe?

          @judged[mount] = true
          found << Breach.new(mount.dest, beneath, mount.lost, nil)
        end

        # Nothing writable is above it, by where that shows or by the host's own path, and no other mount shows a
        # host's directory away from its own path.
        def apart?(dest)
          !@elsewhere && @writable.none? { _1.near?(dest) }
        end

        # What 2 mounts of 1 directory are beneath is the same until a mount changes it, unless a pin bwrap may leave
        # out is on the way: there it turns on each one's own source.
        def held(mount)
          dir = Steps.above(mount.dest)
          @held.fetch(dir) do
            steps = Steps.to(mount.dest)
            beneath = beneath(mount, steps)
            keep(dir, steps, beneath) if @absent.empty? || steps.none? { @absent.key?(_1) }
            beneath
          end
        end

        def keep(dir, steps, beneath)
          @passed.merge(steps)
          @held[dir] = beneath
        end

        def beneath(mount, steps)
          between = between(steps)
          loose = between.select { loose?(_1, mount) }
          return Beneath::NOTHING if loose.empty?

          within = between.last
          Beneath.new(loose: loose.reverse.map(&:dir), steps: way(loose, within.host), dir: within.dir,
                      host: within.host)
        end

        # From the widest writable directory that holds what is loose, down to the one the mount is in.
        def way(loose, host)
          return loose.map(&:host) unless host

          base = @writable.select { _1.holds?(loose.last.host) }.min_by { _1.source.size }.source
          [*Steps.between(base, host), *(host if host != base)]
        end

        # Each directory above the mount, with the host's directory it shows and what shows it.
        def between(steps)
          by = nil
          steps.map do |dir|
            by = @live[dir] || by
            Between.new(dir, by&.host(dir), by).tap { by = @absent[dir] || by }
          end
        end

        # The same directory can show at 2 places, and a rename at either moves it at both.
        def loose?(step, mount)
          !step.host.nil? && !pinned?(step.dir, mount) &&
            @writable.any? { _1.holds?(step.host) && shows?(_1, step) && !_1.lower_of?(mount) }
        end

        def shows?(writable, step)
          place = writable.place(step.host)
          return step.by.equal?(writable) if place == step.dir

          @passed.merge(Steps.to(place)) << place
          holder(place).equal?(writable)
        end

        # A pin bwrap may leave out still holds a bind from inside it, since neither is there without the other.
        def pinned?(dir, mount) = @live.key?(dir) || @absent[dir]&.holds?(mount.source)

        def holder(path)
          found = @live[path]
          Steps.to(path).reverse_each { |dir| found ||= @absent[dir] || @live[dir] }
          found
        end

        # Only what guards a writable directory: a read-only grant over nothing writable is meant to give way to a
        # write of the same directory.
        def bury(mount, found)
          return unless mount.writable? && !mount.absent && @above.include?(mount.dest)

          @live.each_value do |guard|
            covered = mount.covers?(guard.dest) && guard?(guard)
            found << Breach.new(guard.dest, Beneath::NOTHING, false, mount.dest) if covered
          end
        end

        def guard?(mount) = !mount.writable? && @writable.any? { _1.covers?(mount.dest) }
      end
    end
  end
end
