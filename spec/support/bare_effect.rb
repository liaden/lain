# frozen_string_literal: true

# `lib/` has no effect that names no tool, so specs build one to pin that the dispatch path still holds
# for it.
BareEffect = Data.define { include Lain::Effect::Kind }
