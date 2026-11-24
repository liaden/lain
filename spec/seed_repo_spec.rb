# frozen_string_literal: true

RSpec.describe SeedRepo do
  # A forked child that leaves through `exit` runs the at_exit hooks it inherited.
  it "keeps the templates it built when a forked child exits normally" do
    built = described_class.at({ "README" => "forked-exit #{Process.pid}\n" })
    derived = described_class.send(:new_template, built)
    exit_normally_in_a_fork

    expect([built, derived].select { |dir| File.directory?(dir) }).to eq([built, derived])
  end

  # SystemExit would be swallowed as an example failure in the child, so end the child's run instead.
  def exit_normally_in_a_fork
    Process.wait(fork do
      $stdout.reopen(File::NULL)
      $stderr.reopen(File::NULL)
      RSpec.world.wants_to_quit = true
      exit 0
    end)
  end
end
