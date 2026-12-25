# frozen_string_literal: true

# An empty capture or a blank secret would pass a plain not_to include, so both fail here. The failure shows the
# text around a hit with the secret replaced, so a red run does not print what it was guarding.
RSpec::Matchers.define :withhold do |*secrets|
  match do |actual|
    @problem = problem_with(actual, secrets)
    @problem.nil?
  end

  failure_message { @problem }

  def problem_with(actual, secrets)
    return "the output was empty, so nothing was shown to withhold from" if empty?(actual)
    return "a secret is blank, which every output contains" if secrets.any? { _1.to_s.strip.empty? }

    held = secrets.select { held_by?(actual, _1) }
    "the output holds a secret: #{around(actual, held)}" unless held.empty?
  end

  def empty?(actual) = actual.nil? || (actual.respond_to?(:empty?) ? actual.empty? : false)

  def held_by?(actual, secret) = actual.respond_to?(:include?) && actual.include?(secret)

  def around(actual, held)
    return "an element equal to a secret in a #{actual.class}" unless actual.is_a?(String)

    context(held.inject(actual) { |text, secret| text.gsub(secret, "<REDACTED>") })
  end

  # Every secret is replaced before the window is cut, so a neighbour of the first hit cannot show.
  def context(text)
    at = text.index("<REDACTED>")
    text[[at - 24, 0].max, 24 + 10 + 24]
  end
end
