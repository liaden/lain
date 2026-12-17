# frozen_string_literal: true

module Lain
  module Bench
    class TripwireReplay
      Place = Data.define(:cwd, :root, :home)

      # Where a session ran.
      class Place
        # @param project [Project] the project this process resolves
        # @param paths [Paths] the home it runs under
        # @return [Place] where a session that recorded no place is replayed
        def self.current(project: Project::Resolver.default_project, paths: Paths.new)
          new(cwd: project.cwd, root: project.root, home: paths.home)
        end

        # @param header [Hash, nil] a session header
        # @return [Place, nil] nil for no header, or when a place field is unrecorded
        def self.recorded(header)
          stamp = header&.fetch("provenance")
          fields = stamp&.values_at("cwd", "root", "home")
          return nil if fields.nil? || fields.any? { _1.nil? || _1 == SessionRecord::Provenance::UNRECORDED }

          new(cwd: fields[0], root: fields[1], home: fields[2])
        end
      end
    end
  end
end
