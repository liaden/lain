# frozen_string_literal: true

require "fileutils"

# A part under a real {Lain::Sandbox::Unit}: the home and checkout are directories the example made, HOME points at
# that home before any lain object is built, and every unit built through {#unit_for} is stopped after the example.
# A spec names its parts with `let(:parts)` (a `(unit:, root:, home:)` builder; none builds the standard ones), and
# anything else a unit takes, a lease's probe for one, goes through {#unit_for}.
RSpec.shared_context "with a part under a real unit" do
  let(:journal) { RecordingChannel.new }
  let(:checkout) { File.join(@home, "dev", "app") }
  let(:sensitivity) do
    lambda do
      Lain::Sensitivity::Policy.new(sensitivity: Lain::Sensitivity.new(home: @home, cwd: checkout, root: checkout),
                                    home: @home, root: checkout)
    end
  end
  let(:paths) do
    Lain::Paths.new(env: { "HOME" => @home, "XDG_RUNTIME_DIR" => File.join(@home, "run"),
                           "XDG_STATE_HOME" => File.join(@home, "state") })
  end
  let(:parts) { nil }
  let(:gate) { :userns }
  let(:unit) { unit_for }
  let(:units) { Lain::Sandbox::Units.new(chat: -> { unit }) }
  let(:exec) { Lain::Sandbox::Exec.new(inner: Lain::Exec::Local.new, units:) }

  around do |example|
    socket_tmpdir("sandbox-part") do |dir|
      @base = dir
      @home = File.join(dir, "home")
      FileUtils.mkdir_p(File.join(@home, "run"))
      with_env("HOME" => @home) do
        raise "HOME is #{Dir.home}, not #{@home}" unless Dir.home == @home

        example.run
      end
    end
  end

  before { SandboxGate.require!(gate) if gate }

  after { @built&.each(&:stop) }

  # @param overrides [Hash] any keyword of {Lain::Sandbox::Unit.for_chat} over this context's own
  # @return [Lain::Sandbox::Unit] stopped when the example ends
  def unit_for(**overrides)
    options = { root: checkout, home: @home, sensitivity:, paths:, journal:, parts: }.merge(overrides)
    Lain::Sandbox::Unit.for_chat(**options).tap { (@built ||= []) << _1 }
  end
end
