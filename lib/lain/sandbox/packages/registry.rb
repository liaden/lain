# frozen_string_literal: true

require "erb"
require "json"
require "time"

module Lain
  module Sandbox
    class Packages
      # What a public registry says about a package: how often it is downloaded, when it was first published, and
      # when the version a lockfile now pins was. Every page is read through the injected `get`, so this never opens a
      # connection of its own.
      class Registry
        # The page could not be read, or did not hold what a registry's page does.
        class Unreadable < Error; end

        Facts = Data.define(:downloads, :first_published, :version_published)

        # @param get [#call] `(url) -> String`, raising {Unreadable} for a page that could not be read
        def initialize(get:)
          @get = get
        end

        # @param change [Changes::Change]
        # @return [Facts]
        # @raise [Unreadable]
        def facts(change)
          raise Unreadable, "the #{change.ecosystem} name #{change.name.inspect} is malformed" unless Names.name?(
            change.ecosystem, change.name
          )

          case change.ecosystem
          when :bundler then rubygems(change)
          when :cargo then crates(change)
          else npm(change)
          end
        rescue JSON::ParserError, KeyError, TypeError, ArgumentError, NoMethodError => e
          raise Unreadable, "the registry's page for #{change.name} was not what it should be (#{e.class})"
        end

        private

        def rubygems(change)
          rows = json("https://rubygems.org/api/v1/versions/#{escape(change.name)}.json")
          ours = rows.select { _1.fetch("number") == change.version }
          raise Unreadable, unlisted(change) if ours.empty?

          Facts.new(downloads: rows.sum { _1.fetch("downloads_count", 0) }, first_published: earliest(rows),
                    version_published: earliest(ours))
        end

        def crates(change)
          page = json("https://crates.io/api/v1/crates/#{escape(change.name)}")
          listed = page.fetch("versions").find { _1.fetch("num") == change.version }
          raise Unreadable, unlisted(change) unless listed

          crate = page.fetch("crate")
          Facts.new(downloads: crate.fetch("downloads"), first_published: time(crate.fetch("created_at")),
                    version_published: time(listed.fetch("created_at")))
        end

        def npm(change)
          stamps = json("https://registry.npmjs.org/#{escape(change.name).sub("%2F", "%2f").sub("%40",
                                                                                                "@")}").fetch("time")
          raise Unreadable, unlisted(change) unless stamps.key?(change.version)

          Facts.new(downloads: npm_downloads(change), first_published: time(stamps.fetch("created")),
                    version_published: time(stamps.fetch(change.version)))
        end

        def npm_downloads(change)
          path = change.name.split("/").map { escape(_1).sub("%40", "@") }.join("/")
          json("https://api.npmjs.org/downloads/point/last-year/#{path}")["downloads"]
        end

        def json(url) = JSON.parse(@get.call(url), max_nesting: 32)

        def escape(piece) = ERB::Util.url_encode(piece)

        def earliest(rows) = time(rows.map { _1.fetch("created_at") }.min_by { time(_1) })

        def time(text) = Time.iso8601(text).utc

        def unlisted(change) = "the registry does not list #{change.name} #{change.version}"
      end
    end
  end
end
