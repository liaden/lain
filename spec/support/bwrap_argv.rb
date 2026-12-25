# frozen_string_literal: true

# Reads a bwrap argv through the reader production's pinning check uses, so a spec and the lib cannot disagree on a
# flag's width, and a flag neither can place fails loudly rather than shifting every mount after it.
module BwrapArgv
  # Words only asks whether a bind's source exists to mark it lost; a spec reading an argv has no use for that.
  Present = Data.define do
    def exist?(_path) = true
  end.new

  # @param argv [Array<String>] an argv holding bwrap, or the words of a part, which hold none
  # @return [Array<Lain::Sandbox::Pinning::Mount>] every mount, in argv order
  # @raise [Lain::Sandbox::Pinning::Unreadable] on a flag Words cannot place
  def self.decode(argv)
    words = Lain::Sandbox::Pinning::Words
    whole = argv.any? { File.basename(_1) == words::BWRAP }
    (whole ? words.new(argv, facts: Present) : words.bare(argv, facts: Present)).all
  end

  # @param argv [Array<String>] as for {decode}
  # @param flags [Array<String>] the mount flags to keep; a flag of the same kind counts too (--bind-try for --bind,
  #   --dev and --proc for --tmpfs), since a decoded mount does not remember which flag made it
  # @return [Array<String>] the destination of each mount a flag of those kinds made, in argv order
  def self.targets(argv, *flags)
    kinds = flags.map { Lain::Sandbox::Pinning::Words::PUTS.fetch(_1).last }
    decode(argv).select { kinds.include?(_1.kind) }.map(&:dest)
  end

  # @return [Array<Object>] the kind a flag mounts, then its host source where it has one, then its destination
  def self.shape(flag, operands)
    kind = Lain::Sandbox::Pinning::Words::PUTS.fetch(flag).last
    hosted = Lain::Sandbox::Pinning::Words::HOSTED.include?(kind)
    [kind, (operands.first if hosted), operands.last]
  end

  def self.line(mount) = [mount.kind, mount.source, mount.dest].compact.join(" ")
end

# Matches an argv holding the flag with those operands, a mount of its kind at the destination; negated, it is
# exact-flag too, so --bind-try does not rule out --dev-bind-try.
RSpec::Matchers.define :include_bwrap_mount do |flag, *operands|
  match do |argv|
    @kind, @source, @dest = BwrapArgv.shape(flag, operands)
    @mounts = BwrapArgv.decode(argv)
    @mounts.any? { [_1.kind, _1.source, _1.dest] == [@kind, @source, @dest] } && flag_passed?(argv, flag, operands)
  end

  # A decoded mount keeps its kind and not its flag, so --bind-try would otherwise answer for --dev-bind-try.
  def flag_passed?(argv, flag, operands) = argv.each_cons(operands.size + 1).include?([flag, *operands])

  failure_message do
    here = @mounts.select { _1.dest == @dest }
    "expected a mount #{[@kind, @source, @dest].compact.join(" ")}, but the mounts at #{@dest} are: " \
      "#{here.empty? ? "none" : here.map { BwrapArgv.line(_1) }.join(", ")}"
  end

  failure_message_when_negated do
    "expected no mount #{[@kind, @source, @dest].compact.join(" ")}, but argv has one"
  end
end
