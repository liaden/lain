# frozen_string_literal: true

module Lain
  module Sandbox
    class Pinning
      Beneath = Data.define(:loose, :steps, :dir, :host)

      # What every mount in one directory is beneath: each name a command can rename, the nearest first, the host's
      # directories on the way, and the host's directory that shows there.
      class Beneath
        NOTHING = new(loose: [].freeze, steps: [].freeze, dir: nil, host: nil)

        # @return [Boolean]
        def safe? = loose.empty?

        # @param dest [String] in the directory
        # @return [String, nil] the host's path it is at; nil where the directory holds nothing of the host's
        def entry(dest)
          return dest if host == dir

          host && File.join(host, File.basename(dest))
        end
      end
    end
  end
end
