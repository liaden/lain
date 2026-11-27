# frozen_string_literal: true

# A value updated through `with` behaves like a record: the updated key reads back, updating
# nothing changes nothing, and updates on different keys do not depend on their order.
#
# Include with a Hash:
#
#   value    [#call -> Data]   the value under test
#   updates  [Hash]            at least 2 keys, each mapped to a replacement the value does not hold
RSpec.shared_examples "a lawful update" do |config|
  updates = config.fetch(:updates)
  build = config.fetch(:value)

  it "reads back each updated member" do
    value = instance_exec(&build)

    expect(updates.map { |key, replacement| value.with(key => replacement).public_send(key) }).to eq(updates.values)
  end

  it "returns an equal value for an empty update" do
    value = instance_exec(&build)

    expect(value.with).to eq(value)
  end

  it "commutes updates on different keys" do
    value = instance_exec(&build)
    (first, second) = updates.to_a.first(2)

    expect(value.with(first.first => first.last).with(second.first => second.last))
      .to eq(value.with(second.first => second.last).with(first.first => first.last))
  end
end
