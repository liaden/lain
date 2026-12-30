# frozen_string_literal: true

# nvim 0.13 serves RPC at a hit-enter prompt and answers `blocking = false` there, so what says a prompt waits on a
# key is the mode, spelled with a leading "r". A reply read through this one means the same on every nvim. Read a
# mode that has settled: an echo that waits 0 ms passes through "r" on its way.
module NvimPrompt
  def self.read(mode) = mode.merge("blocking" => mode["blocking"] || mode["mode"].start_with?("r"))
end
