# frozen_string_literal: true

# A spec run inside a herdr pane inherits HERDR_*, and a resolver or a child reading them would
# report to the developer's real herdr; one run by a herdr cockpit's chat would inherit the hold
# wrapper's names, and a /clear spec would restart that chat. A spec that needs either injects its own.
RSpec.configure do |config|
  config.around do |example|
    saved = ENV.to_h.select { |name, _| name.start_with?("HERDR_") || Lain::Exec::ChildEnv::COCKPIT.include?(name) }
    saved.each_key { |name| ENV.delete(name) }
    example.run
  ensure
    saved.each { |name, value| ENV[name] = value }
  end
end
