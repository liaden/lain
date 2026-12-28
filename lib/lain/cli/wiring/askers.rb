# frozen_string_literal: true

module Lain
  module CLI
    class Wiring
      # Who may ask the human, and where an arrival goes. One object because
      # the two are one fact: an asker that announces to a queue nobody
      # registered can be answered by nobody, and a registration without the
      # announcement is an agent parked in silence.
      class Askers
        # An asker and the thing that stops it being routable. Both, because
        # retention in the {Tools::AskHuman::Directory} runs from `register` to
        # `deregister` and NOTHING else releases it: whoever owns an asker's
        # lifetime has to hold the registration -- which the run's own asker
        # never needs, and a child's lease does.
        Enrolled = Data.define(:asker, :registration)

        attr_reader :questions, :directory

        # @param observer [#call] the chronicle's -- Q and A are exactly the
        #   events a Timeline walk can never find, so a missing observer is
        #   silent record loss; required for that reason, not defaulted.
        # @param human [Sandbox::Human] who answers this run. When nobody can be asked,
        #   the announcement half of this object has nothing to reach: the
        #   arrival would go onto a queue with no drain and the ask would park
        #   forever. So the asker itself refuses -- see
        #   {Lain::Tools::AskHuman::Unattended} -- and this is the one place
        #   that decides, because it is the one place that builds an asker.
        #   Required, so a headless caller cannot forget to say so.
        # @param journal [#<<] where a wait's end names its question consumed;
        #   the chronicle's record journal, so the live inbox views fold it.
        # @param epic_slug [#call, String, nil] the mounted epic's slug, or a thunk
        #   reading it: the mount is resolved after the asker is built.
        def initialize(observer:, human:, journal: Lain::Channel::Null.instance, epic_slug: nil)
          @observer = observer
          @epic_slug = epic_slug
          @journal = journal
          @human = human
          @questions = Async::Queue.new
          @directory = Lain::Tools::AskHuman::Directory.new
        end

        # One agent's asker: announced to the human on every ask, and
        # registered so an answer NAMING one of its sets routes back to it.
        # Both locals are read inside the notify thunk at CALL time, so the
        # tool, the names it opens, and the announcement it fans out cannot
        # come apart.
        #
        # CONSTRUCTION ORDER: `registration` is declared before the thunk that
        # reads it because the two cannot be built in one order -- the
        # registration needs the asker, and the asker's announcement needs the
        # registration. A name first mentioned INSIDE the block parses as a
        # method call and raises there instead, which is why the nil is written
        # out.
        #
        # @param parent [Ext::Timeline, #call] the live parent-Timeline handle ({AskHuman}'s
        #   own `parent:`) -- a Timeline or a thunk reading one, since the toolset is
        #   built before the Agent; the shared Store and the asker's identity both
        #   ride on it
        # @param agent [String, nil] what a human is told is asking, when this
        #   asker has a name worth reading (the main chat's, a child's role).
        #   Per-asker, never per-seam. Absent, the correlation stands in. It is
        #   handed to the ASKER as well as
        #   to the announcement, so it rides the Q event
        #   ({Tools::AskHuman::ASKED_BY}) and the surfaces that never see an
        #   arrival name the asker the same way this one does.
        # @param spawn [String, nil] the digest of the :spawn that started the asking child, named in
        #   the wait its question journals; nil for the main chat's own asker
        def enrol(parent, agent: nil, spawn: nil)
          registration = nil
          asker = asker_over(parent, agent:, spawn:) { |question| announce(question, asker:, registration:, agent:) }
          registration = @directory.register(asker)
          Enrolled.new(asker:, registration:)
        end

        private

        # Which asker this run may enrol. Registration happens either way: the
        # directory is what a `/inbox` answer routes through, and an unattended
        # run holding a half-built one would differ from an attended one in a
        # second place for no reason.
        def asker_over(parent, agent:, spawn:, &notify)
          return Lain::Tools::AskHuman::Unattended.new(parent:, observer: @observer, agent:) unless @human.can_be_asked?

          Lain::Tools::AskHuman.new(parent:, observer: @observer, agent:, notify:, journal: @journal,
                                    epic_slug: @epic_slug, spawn:)
        end

        # ONE arrival, and what rides the queue is the inbox item
        # itself, not the question's bytes -- the digest an answer must cite,
        # and the asker that asked it -- and both are read HERE, at the instant
        # the Q event was written, because that is the only instant they are
        # true. Read at drain time instead, "who asked" is whoever asked most
        # recently and the digest is not recoverable at all.
        #
        # The name is opened on the registration BEFORE the arrival goes out,
        # and that ordering is the whole of the routing: {Directory} answers
        # only names some registration has heard of, so a question announced to
        # a human who could answer it faster than it was registered would be
        # refused as unknown.
        def announce(question, asker:, registration:, agent:)
          item = HumanReplies::InboxItem.asked(question, asker.last_question, agent:)
          registration.asked(item.digest)
          @questions.enqueue(item)
        end
      end
    end
  end
end
