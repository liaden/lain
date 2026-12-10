# frozen_string_literal: true

module Lain
  module Sandbox
    # What the one profile adds beyond the checkout: the grants the project holds for the call's requester (a device,
    # a writable path or a sibling project, bound at the path it names; a `host` grant is the proxy's and binds
    # nothing), and the related directories the chat reads, bound read-only before the grants so a write grant inside
    # one stays writable. A grant or a related directory whose bind would show a secret, lain's own directories, or
    # the checkout or the home or a parent of either is journaled and left out, whoever wrote it. A secret file
    # inside a related directory is masked as the ladder masks it ({Confine::MaskList} lists them, {Confine::Decoys}
    # says what each reads as): a directory as an empty read-only tmpfs and a file as the decoy a masked file reads as,
    # an empty file or a Rails key's stand-in, so the box prints of a related tree what the ladder lets through.
    #
    # The grants are read from the store as each bind is made, never from the {CallContext}, which was minted when the
    # round began: a revoke since then has to bite, and a grant kept while the call was parked has to bind.
    #
    # Every path is judged as each name it has: as written, where it lands, and wherever a mount shows the same
    # files, since a bind mount of the home is the home under another spelling.
    class Granted
      include Part

      # Each rule that refuses a grant, in the order they are asked. What the secret rules name is
      # {Sensitivity#exposes?}'s, so there is no second list of them. The rest are structural: lain's directories are
      # no secret and belong to {Lain::Paths}, and a bind of the checkout, the home or a parent of either gives back
      # what the sandbox hides.
      REFUSED = {
        unreadable: "the subject is not a path that can be read",
        relative: "the subject is not an absolute path",
        device: "a device grant must name a device path",
        credential: "the %<subject>s would show a path the secret rules name",
        own: "the %<subject>s would show lain's own state, config or runtime directory, or a directory of the " \
             "system's sockets or kernel",
        above: "the %<subject>s would be the checkout, the home or a parent of either, and give back what the box hides"
      }.freeze
      RELATED = "related:%<directory>s"
      OPTIONS = { "device" => "--dev-bind-try", "write" => "--bind-try", "read" => "--ro-bind-try" }.freeze
      DEVICE = "device"
      TILDE = "~"
      NUL = "\0"
      # Where a session bus and the agents' sockets are (/run, and /tmp for tmux), and what the kernel shows of
      # itself, which no grant may reach.
      SYSTEM = %w[/run /tmp /sys /proc].freeze

      # @param root [String] the checkout, absolute
      # @param home [String] the user's home, which the sandbox hides
      # @param journal [#<<] where a refused grant is said, once
      # @param paths [Paths] whose state and config directories are lain's own, and whose runtime directory's parent
      #   holds the session bus and the agents' sockets
      # @param sensitivity [#call] answers the chat's own {Sensitivity}, asked at each call: its board is built later
      # @param mounts [Mountinfo, Mountinfo::Identity]
      # @param devices [Array<String>] the paths a device grant may name, or lie under
      # @param sources [CallContext::Sources] where each requester's grants are read from; none holds none
      def initialize(root:, home:, journal:, paths:, sensitivity:, mounts: Mountinfo.read, devices: Decision::DEVICES,
                     sources: CallContext::Sources::NULL)
        @root = real(root)
        @home = real(home)
        @homes = [@root, @home].flat_map { [_1, *mounts.shown(_1)] }
        @own = [*SYSTEM, paths.state_home, paths.config_home, File.dirname(paths.runtime_dir)].map { real(_1) }
        @sensitivity = sensitivity
        @mounts = mounts
        @devices = devices
        @sources = sources
        @journal = journal
        @listing = Confine::MaskList.new(root:, policy: sensitivity, journal:)
        @decoys = Confine::Decoys.new
        @decoy_files = DecoyFiles.new(dir: paths.container("decoys", key: "masks"))
        @told = Set.new
        @lock = Mutex.new
      end

      # @param call [#origin] whose requester's grants are bound, each as `kind:subject`
      # @return [Array<String>] each related directory of the chat read-only with its secret files emptied, then the
      #   grants
      def binds(call)
        chat = @sensitivity.call
        [*related(chat), *@sources.grants_for(call.origin).flat_map { bind(_1, chat) }]
      end

      private

      # One in the checkout is left to the writable bind that is there, which a read-only bind over it would take
      # away. A directory not there is journaled by the listing, as one it could not list is.
      def related(chat)
        landings = chat.related_directories.flat_map { related_landing(_1, chat) }.uniq
        return [] if landings.empty?

        listed = @listing.lent(landings)
        [*listed.roots.flat_map { [OPTIONS.fetch("read"), _1, _1] }, *masked(listed.masks.map(&:path))]
      end

      # One that lands in the checkout is left alone, since the writable bind there must stay whole.
      def masked(paths)
        outside = paths.reject { holds?(@root, _1) }
        @decoys.entries(outside).flat_map do |path, bytes|
          bytes ? ["--ro-bind", @decoy_files.path_for(bytes), path] : ["--tmpfs", path, "--remount-ro", path]
        end
      end

      def related_landing(directory, chat)
        landing = real(directory)
        return [] if holds?(@root, landing)

        rule = exposure([directory, landing, *@mounts.shown(landing)].uniq, chat)
        if rule
          refuse(format(RELATED, directory:), rule, capability: :sandbox_related,
                                                    subject: "related directory")
        else
          [landing]
        end
      end

      def bind(grant, chat)
        subject = parsed(grant)
        option = subject && OPTIONS[subject.kind.to_s]
        return [] unless option

        path = expand(subject.name)
        rule = refusal(subject.kind.to_s, path, chat)
        rule ? refuse(grant.scrub, rule) : [option, *[real(path)] * 2]
      end

      # A grant that names no kind is no bind, as one of a kind no option binds.
      def parsed(grant)
        Grants::Subject.parse(grant)
      rescue ArgumentError
        nil
      end

      def expand(subject)
        subject.start_with?(TILDE) ? File.join(@home, subject.delete_prefix(TILDE)) : subject
      end

      def refusal(kind, path, chat)
        return :unreadable if path.include?(NUL) || !path.valid_encoding?
        return :relative unless path.start_with?(File::SEPARATOR)

        landing = real(path)
        kind == DEVICE && !device?(landing) ? :device : exposure([path, landing, *@mounts.shown(landing)].uniq, chat)
      end

      def exposure(seen, chat)
        return :credential if seen.any? { chat.exposes?(_1) }
        return :above if seen.any? { |name| @homes.any? { holds?(name, _1) } }

        :own if seen.any? { |name| @own.any? { holds?(name, _1) || holds?(_1, name) } }
      end

      def device?(path)
        @devices.any? { Landing.under?(path, _1) || (_1 == Decision::BARE_PREFIX && path.start_with?(_1)) }
      end

      def holds?(above, path) = Landing.under?(path.b, above.b) || @mounts.holds?(above, path)

      def refuse(grant, rule, capability: :sandbox_grant, subject: "bind")
        say(grant, rule, capability, subject) if @lock.synchronize { @told.add?(grant) }
        []
      end

      def say(grant, rule, capability, subject)
        @journal << Telemetry::CapabilityDegraded.new(capability:, requirer: grant,
                                                      provider: "#{rule}: #{format(REFUSED.fetch(rule), subject:)}")
      end

      # The path where it lands, and where it is not there yet, its deepest directory that is there landed and the
      # rest cleaned, so a `..` after a missing name cannot climb out of what the name suggests.
      def real(path)
        File.realpath(path)
      rescue SystemCallError
        clean = File.expand_path(path)
        File.join(real(File.dirname(clean)), File.basename(clean))
      end
    end
  end
end
