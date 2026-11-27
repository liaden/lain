# frozen_string_literal: true

module Lain
  module CLI
    module Command
      # `/share`: the session's html export as a secret gist. The bytes are the model's masked
      # view, never a re-scan, so a session that released a read in clear is refused: the gist
      # would carry what the human agreed to show the model, not the world.
      class Share
        USAGE = "/share -- publish this session's masked export as a secret gist"
        FORMAT = :html
        FALLBACK = "`lain export` writes a local copy"

        # Only the spawn raises it, so a session file that vanished is not read as a missing gh.
        class GhMissing < StandardError
        end

        # @param exports [#call] given the chat's session file as it is NOW (promotion renames it), answers
        #   the {CLI::Export} over it
        # @param shell_out_factory [#call] builds the not-yet-run {Shell::Out} the default runner spawns
        # @param runner [Forge::Gh::Runner, nil] spawns gh; defaults to one over the account and factory
        # @param journal [#record] takes the {Telemetry::SessionShared}
        # @param account [Forge::Gh::Account, Forge::Gh::Account::None] whose token gh creates the gist with
        # @param identity [Sensitivity::Secrets::Identity] the account, home and host values, sent as placeholders
        def initialize(exports:, journal:, shell_out_factory: Shell::Out.public_method(:new),
                       account: Forge::Gh::Account::None.new, identity: Sensitivity::Secrets::Identity.session,
                       runner: nil)
          @exports = exports
          @runner = runner || Forge::Gh::Runner.new(account:, cwd: Dir.pwd, shell_out_factory:)
          @journal = journal
          @identity = identity
          freeze
        end

        def name = "share"

        def usage = USAGE

        def call(args, env)
          return USAGE unless args.to_s.strip.empty?

          file = session_file(env)
          export = @exports.call(file)
          released = export.released
          return released_refusal(released) if released.positive?

          publish(export, file)
        end

        private

        def session_file(env)
          env.journal_path || raise(Lain::Error, "/share needs the session file, and this chat has none (--no-journal)")
        end

        def released_refusal(count)
          "#{regions(count)} #{count == 1 ? "was" : "were"} released to the model and sit in the transcript " \
            "in clear, so nothing was shared; `lain export` writes a local copy"
        end

        def publish(export, file)
          document = @identity.alias(export.call(format: FORMAT))
          masked = export.masked
          shell = spawn(File.basename(file, ".*"), document)
          return "gh gist create failed: #{shell.stderr.strip}" unless Shell::Out.ok?(shell)

          url = shell.stdout.strip
          return "gh answered no gist url, so nothing was recorded" if url.empty?

          @journal.record(Telemetry::SessionShared.new(url:, format: FORMAT, masked:))
          "#{notice(file)}\n#{url} (#{regions(masked)} masked)"
        rescue GhMissing
          "gh is needed to share a session; #{FALLBACK}"
        rescue Forge::Gh::Account::Refused => e
          "#{e.message}; #{FALLBACK}"
        end

        def notice(file) = "shared the model's masked view of #{File.basename(file)} as a secret gist"

        def spawn(base, document)
          argv = ["gist", "create", "--public=false", "--filename", "#{base}.#{FORMAT}", "-"]
          @runner.run(argv, role: :gist, input: document)
        rescue Forge::Gh::Runner::Missing
          raise GhMissing
        end

        def regions(count) = "#{count} #{"region".pluralize(count)}"
      end
    end
  end
end
