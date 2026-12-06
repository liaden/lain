# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # The process's one GitHub account, so every gh it runs asks for the token once, and what a sandboxed gh is run
      # by: the runner the forge sites use, over that account.
      class GhSite
        PDEATHSIG = Lain::Forge::Gh::Runner::PDEATHSIG
        HOST = Lain::Sandbox::GhShim::Server::HOST
        NOT_GITHUB_COM = "gh is not lent to the sandbox: the account's token is lent for %<host>s only, " \
                         "and GH_HOST is %<named>s"

        # @param root [String] the project's, where gh runs
        # @param paths [Lain::Paths]
        # @param notes [#puts] where the exported-token warning goes
        # @param runner [#call] `(account:, cwd:, binary:, guard:)` builds the runner
        # @param env [#[]] where the PATH gh is found on, and the host it is pointed at, are read from
        # @param locate [#call] `(name, path:, root:)` answers the real path of a program outside the root
        def initialize(root:, paths:, notes:, runner: Lain::Forge::Gh::Runner.method(:new), env: ENV,
                       locate: Lain::Forge::Gh::Runner.method(:locate))
          @runner = runner
          @env = env
          @locate = locate
          @root = root
          @paths = paths
          @notes = notes
        end

        # @return [Lain::Forge::Gh::Account, Lain::Forge::Gh::Account::None] asked for its token on first use
        def account = @account ||= Lain::Forge::Gh::Account.configured(root: @root, paths: @paths, notes: @notes)

        # A sandbox has no gh, rather than one that acts as whatever the host is logged in as, when no `github
        # account:` is configured, when no gh lies outside the checkout, or when the host is not github.com.
        #
        # @return [Hash{Symbol => Hash}] the `sandbox_gh:` the toolset build takes
        def sandbox_gh
          name = Lain::Config.github(root: @root, paths: @paths).account
          gh = name && elsewhere(Lain::Forge::Gh::Runner::BINARY)
          return { sandbox_gh: {} } unless gh && github_com?

          setpriv = elsewhere(Lain::Forge::Gh::Runner::SETPRIV)
          guard = setpriv ? [setpriv, *PDEATHSIG] : []
          { sandbox_gh: { gh_runner: @runner.call(account:, cwd: @root, binary: gh, guard:), gh_account: name } }
        end

        private

        def elsewhere(program) = @locate.call(program, path: @env.fetch("PATH", ""), root: @root)

        def github_com?
          named = @env["GH_HOST"].to_s
          return true if named.empty? || named == HOST

          @notes.puts(format(NOT_GITHUB_COM, host: HOST, named:))
          false
        end
      end
    end
  end
end
