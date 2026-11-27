# frozen_string_literal: true

# Constant values and no filesystem, so a prompt's bytes do not move with the box.
module FixedEnvironment
  def self.call
    Lain::Prompt::Environment.new(home: "/home/user", os: "Linux 1.0", shell: "/bin/bash", root: "/work/project",
                                  cwd: "/work/project/src", related: ["/work/related"], git: true, date: "2026-01-02")
  end
end
