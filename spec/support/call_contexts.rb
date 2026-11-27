# frozen_string_literal: true

module CallContexts
  def a_call(**fields) = Lain::CallContext::NONE.with(**fields)

  def a_child_call(requester:, task: nil, spawn: "spawn-digest", **)
    a_call(origin: Lain::CallContext::Origin.child(requester:, task:, spawn:), **)
  end
end

RSpec.configure { |config| config.include CallContexts }
