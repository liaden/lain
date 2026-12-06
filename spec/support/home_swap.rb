# frozen_string_literal: true

# A probe sets HOME to a directory it made before any lain object is built. The toolchain stays where it is, named
# by MISE_DATA_DIR, since the home it would be found under is the fake.
module HomeSwap
  def with_home(home)
    saved = ENV.to_h.slice("HOME", "MISE_DATA_DIR")
    ENV["MISE_DATA_DIR"] = ENV.fetch("MISE_DATA_DIR") { File.join(Dir.home, ".local", "share", "mise") }
    ENV["HOME"] = home
    raise "HOME is #{Dir.home}, not the spec's" unless Dir.home == home

    yield
  ensure
    %w[HOME MISE_DATA_DIR].each { |name| saved.key?(name) ? ENV[name] = saved[name] : ENV.delete(name) }
  end
end
