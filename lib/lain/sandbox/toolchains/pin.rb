# frozen_string_literal: true

require "rbconfig"

module Lain
  module Sandbox
    class Toolchains
      # What one file's pin on one tool asks for, read as mise reads a version.
      class Pin
        # Each names no install of mise's: one the system has, or one only mise can resolve.
        UNBOUND = /\A(?:system|latest|(?:prefix|ref|path):.*|sub-.*)\z/m
        ELSEWHERE = %w[path prefix ref].freeze
        OS = "linux"
        CPUS = { "x86_64" => "x64", "aarch64" => "arm64" }.freeze

        attr_reader :tool, :path

        # @param path [String] the file
        # @param tool [String]
        # @param spec [Object] what the file holds for it
        def initialize(path, tool, spec)
          @path = path
          @tool = tool
          @spec = spec
        end

        # @return [Array<String>] the versions that name an install
        # @raise [Refused] when the spec holds no version mise would read
        def versions = of(@spec).grep_v(UNBOUND)

        private

        def of(spec)
          case spec
          when String then [spec]
          when Array then spec.flat_map { of(_1) }
          when Hash then table(spec)
          else unreadable
          end
        end

        def table(spec)
          return [] unless here?(spec["os"])
          return of(spec["version"]) if spec.key?("version")

          ELSEWHERE.any? { spec.key?(_1) } ? [] : unreadable
        end

        def here?(named)
          named.nil? || Array(named).intersect?([OS, "#{OS}/#{CPUS[RbConfig::CONFIG["host_cpu"]]}"])
        end

        def unreadable = raise(Refused, "#{path} cannot be read: what it holds for #{tool} is no version")
      end
    end
  end
end
