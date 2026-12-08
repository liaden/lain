# frozen_string_literal: true

module Lain
  module Sandbox
    class RunLaterBinds
      # `parents` are the directories above the bound names; `watched` the absent files a link among the names or the
      # hooks leads to, of which `removable` are those a call must not leave and `hooked` those a hook names; `dirs`
      # where the directory above each removable name led; `trail` the paths whose links are put back after a call;
      # `alone` whether no other call was alive when this one ended, which only the end of a call knows; `root_id` the
      # device and inode of the checkout, since a path can lead to another directory by the time the call ends.
      Scan = Data.define(:names, :bindable, :signs, :layout, :parents, :watched, :removable, :hooked, :dirs,
                         :trail, :alone, :root_id) do
        # @param before [Scan]
        # @return [Array<String>] the unbound names that look otherwise than they did
        def changed(before) = signs.reject { |name, sign| before.signs[name] == sign || !before.signs.key?(name) }.keys

        # @param root [String] the checkout's path now
        # @return [Boolean] whether it no longer leads to the directory this was made in, or leads nowhere
        def moved?(root)
          root_id ? File.stat(root).then { [_1.dev, _1.ino] } != root_id : false
        rescue SystemCallError
          true
        end
      end
      Scan::EMPTY = Scan.new(names: [], bindable: [], signs: {}, layout: nil, parents: [], watched: [], removable: [],
                             hooked: [], dirs: {}, trail: [], alone: true, root_id: nil)
    end
  end
end
