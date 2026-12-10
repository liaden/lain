# frozen_string_literal: true

module Lain
  module CLI
    # Holds a run on the approval ladder where the sandbox cannot wrap it: a
    # container backend, whose commands never run under bwrap, and a native
    # macOS host, which has no bwrap at all. Whatever the default or a
    # recording says, those runs cannot take the sandbox arm.
    module BoundaryPin
      CONTAINER = "docker"
      REFUSAL = "--exec #{CONTAINER} with --boundary sandbox: the sandbox does not wrap a container backend; " \
                "use --boundary ladder".freeze
      MAC_REFUSAL = "--boundary sandbox: a Mac without the Lima guest has no bwrap; use --boundary ladder"
      private_constant :CONTAINER, :REFUSAL, :MAC_REFUSAL

      # @param arms [Arms] the resolved arms
      # @param exec [String, nil] the `--exec` value
      # @param typed [Arms] only what the human typed, {Arms::UNSET} when nothing was
      # @param platform [String] the host's RUBY_PLATFORM; a darwin one has no bwrap
      # @return [Arms] arms, with boundary :ladder where the sandbox cannot wrap the run
      # @raise [Arms::Unknown] when the human typed boundary sandbox for a container backend or a native Mac
      def self.over(arms, exec:, typed: Arms::UNSET, platform: RUBY_PLATFORM)
        container = exec == CONTAINER
        mac = platform.include?("darwin")
        raise Arms::Unknown, REFUSAL if container && typed.boundary == :sandbox
        raise Arms::Unknown, MAC_REFUSAL if mac && typed.boundary == :sandbox
        return arms unless container || mac

        arms.with(boundary: :ladder)
      end
    end
  end
end
