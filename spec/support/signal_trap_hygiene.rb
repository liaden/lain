# frozen_string_literal: true

# A handler an example leaves on these signals outlives it in the worker, and every later fork
# inherits it: a leaked CONT handler once ended a spawner the pane spec resumed with CONT.
# Reline traps CONT and WINCH while it reads, and restores them only if its read returns.
module SignalTrapHygiene
  GUARDED = %w[CONT WINCH TSTP].freeze

  module_function

  # @return [Hash{String => Object}] each guarded signal's handler
  def handlers = GUARDED.to_h { |name| [name, handler(name)] }

  # Ruby can only read a handler by replacing it, so it is put straight back.
  def handler(name)
    previous = Signal.trap(name, "SYSTEM_DEFAULT")
    Signal.trap(name, previous.nil? ? "SYSTEM_DEFAULT" : previous)
    previous
  end

  # @return [Array<String>] the signals whose handler is no longer the one before
  def changed(before, after) = GUARDED.reject { |name| before[name] == after[name] }

  # @return [String, nil] what an example left behind, nil when it left nothing
  def leak(before, after)
    leaked = changed(before, after)
    leaked.map { |name| "#{name} trapped by #{described(after[name])}" }.join(", ") unless leaked.empty?
  end

  def described(handler) = handler.respond_to?(:source_location) ? handler.source_location&.join(":") : handler.inspect
end

RSpec.configure do |config|
  config.around do |example|
    before = SignalTrapHygiene.handlers
    example.run
    leak = SignalTrapHygiene.leak(before, SignalTrapHygiene.handlers)
    raise "#{example.full_description} left #{leak}; restore it before the example ends" if leak
  end
end
