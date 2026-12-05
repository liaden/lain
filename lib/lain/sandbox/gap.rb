# frozen_string_literal: true

module Lain
  module Sandbox
    # What this box lacks that the sandbox cannot do without. Only bwrap with user namespaces and a private network
    # are needed: Landlock and seccomp are extra layers the probe journals as degraded, and a box without them still
    # holds a call.
    module Gap
      SYSCTL = "sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 (what CI sets on Ubuntu 24.04)"
      PROFILE = "an AppArmor profile for bwrap that grants userns, which keeps the restriction on everything else"
      FIXES = [SYSCTL, PROFILE].freeze
      NO_USERNS_LEAD = "needs bwrap with user namespaces: run lain doctor"
      NO_NET_LEAD = "needs bwrap with a private network: run lain doctor"
      NET_FIXES = ["bundle exec rake compile, which rebuilds a lain-fence that predates the private network flag",
                   "check that bwrap can unshare a network here: bwrap --unshare-net --ro-bind / / true"].freeze

      Missing = Data.define(:reason, :lead, :fixes) do
        # @return [String] what bash answers a call with while the sandbox cannot be built
        def refusal = "#{lead}. Missing: #{reason}. Fix it with either of: #{fixes.join("; or ")}"

        # @param command [String, Shell::Term] masked here, because the human's row is shown on surfaces nobody
        #   vetted for a secret the model put in a command
        # @param secrets [#to_a] what the session and the call's worker know is secret, whether or not a detector
        #   would see it
        # @return [String] the one sentence a human is asked before this call runs bare, with the whole command and
        #   no quoting of its own: the approval row quotes it once and adds the question
        def unsandboxed(command, secrets: [])
          "This bash call, #{Utf8.legible(masked(command, secrets))}, runs unsandboxed on the host because of #{reason}"
        end

        # @param command [String, Shell::Term]
        # @param secrets [#to_a]
        # @return [String] over the whole masked command, which correlates the journal's records of this ask
        def digest(command, secrets: [])
          ::Digest::SHA256.hexdigest([reason, masked(command, secrets)].join("\0"))
        end

        private

        def masked(command, secrets) = Sensitivity::TextMask.text(Gap.shell(command), secrets:)
      end

      # Quoted per word, so one word holding spaces and the same words split read differently, and a pipe or an `&&`
      # between stages is told from a word. Single quotes, not backslashes, because the approval row quotes the whole
      # sentence again and would double each backslash.
      #
      # @param command [String, Shell::Term]
      # @return [String]
      def self.shell(command)
        return command.to_s unless command.respond_to?(:pipelines)

        command.pipelines.map { |line| line.stages.map { stage(_1) }.join(" | ") }.join(" && ")
      end

      REDIRECTS = { stdout: ">/dev/null", stderr: "2>/dev/null" }.freeze

      PLAIN = %r{\A[\w@%+=:,./-]+\z}

      def self.stage(stage) = [*stage.argv.map { quoted(_1) }, *REDIRECTS.values_at(*stage.discards)].join(" ")
      def self.quoted(word) = PLAIN.match?(word) ? word : "'#{word.gsub("'") { "'\\''" }}'"
      private_class_method :stage, :quoted

      # @param probe [Confine::Probe]
      # @return [Missing, nil] nil when bwrap builds a user namespace and a private network
      def self.of(probe)
        unless probe.supports?(:bwrap)
          return Missing.new(reason: "no user namespaces", lead: NO_USERNS_LEAD,
                             fixes: FIXES)
        end
        return if probe.supports?(:private_net)

        missing("no private network", NO_NET_LEAD, NET_FIXES)
      end

      def self.missing(reason, lead, fixes) = Missing.new(reason:, lead:, fixes:)
      private_class_method :missing
    end
  end
end
