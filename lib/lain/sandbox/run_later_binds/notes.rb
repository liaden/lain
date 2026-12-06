# frozen_string_literal: true

module Lain
  module Sandbox
    class RunLaterBinds
      # What the human is told when a call touched, or could not put back, a file that runs later as them.
      module Notes
        REFUSED_NOTE = "a write to %<path>s was refused: it is a %<kind>s that runs later as the human"
        PARENT_NOTE = "a change to %<path>s was refused: it is the directory of a file that runs later as the human"
        PLANTED_NOTE = "%<path>s is named by %<source>s, so git %<action>s it, and this command made it; lain did " \
                       "not " \
                       "remove it, so delete it yourself before running git in this checkout"
        ASIDE_NOTE = "%<path>s is a redirect git would follow, and this command made it, so it was moved aside " \
                     "to %<to>s"
        CHANGED_NOTE = "%<path>s is a %<kind>s that runs later as the human, and it changed while this command ran, " \
                       "which lain cannot tell from the human's own edit, so look at it before running git here"
        CREATED_NOTE = "%<path>s is a %<kind>s that runs later as the human, and this command created it"
        REMOVED_NOTE = "%<path>s is a %<kind>s that runs later as the human, and this command created it, so it was " \
                       "removed"
        LEFT_NOTE = "%<path>s is a link above a file that runs later as the human; it changed from %<was>s to " \
                    "%<now>s " \
                    "%<cause>s, and lain cannot tell that from your own edit, so it was put back as %<was>s; if you " \
                    "meant it, change it again"
        DROPPED_NOTE = "the record of links above run-later files held %<count>d entries that are not among the " \
                       "links " \
                       "this call checked, and they were ignored"
        DROPPED_SUBJECT = "link census"
        RESTORED_NOTE = "%<path>s is a link above a file that runs later as the human; a command changed it, so it " \
                        "was " \
                        "put back as it was"
        UNRESTORED_NOTE = "%<path>s in %<root>s is a link above a file that runs later as the human; it changed from " \
                          "%<was>s to %<now>s and it was not put back, so look at it before running git here"
        MOVED_NOTE = "the checkout at %<root>s is not the one this call ran in, so nothing was put back or removed " \
                     "there, and its links were not taken as yours; the call's links were%<links>s; look at the " \
                     "links " \
                     "above files that run later in the checkout at that path and in the one that was moved"

        private

        # A trail that cannot be read while something was left means what the call changed cannot be told either.
        # What a killed call left is put back whatever it leads to when the checkout is the one it ran in; otherwise a
        # link is put back only where a call was seen leaving it.
        def alone_notes(scan, left, planted)
          return [] if left.empty?

          seen = left.include?(Census::KILLED_IN_PLACE) ? nil : planted
          told = left_notes(@links.restore(scan.trail, planted: seen), left)
          unread = left.include?(Census::UNREADABLE) || !@links.readable?
          unread ? told + [[DROPPED_SUBJECT, Census::UNREADABLE_NOTE]] : told
        end

        def cause_of(left)
          return Census::UNPUT if left.intersect?([Census::TIMED_OUT, Census::UNRESTORED])

          left.include?(Census::KILLED_IN_PLACE) ? Census::KILLED_SAME : Census::KILLED
        end

        def left_notes(put, left)
          cause = cause_of(left)
          put.map do |path, got|
            [relative(path), link_text(got.ok ? LEFT_NOTE : UNRESTORED_NOTE, relative(path), got, cause)]
          end
        end

        def link_text(text, subject, got, cause = nil)
          format(text, path: Utf8.escaped(subject), cause:, root: Utf8.escaped(@root), was: link_word(got.was),
                       now: link_word(got.now))
        end

        def link_word(target) = target ? "a link to #{Utf8.escaped(target)}" : "no link"

        def moved_text(links)
          format(MOVED_NOTE, root: Utf8.escaped(@root), links: links.empty? ? " none" : " #{links.join(", ")}")
        end
      end
    end
  end
end
