# frozen_string_literal: true

# A spawn's lifecycle records as the real {Lain::Tools::Subagent::Lineage}
# writers put them, captured in emission order: the lineage events its
# observer is handed, and whatever a {Lain::Tools::Subagent::Lineage::OneShot}
# journals beside them. No record shape here is written by hand, so a reader
# specced over these meets what production writes.
class SpawnRecords
  # A built child as a one-shot sees it: the head it settled on, and the
  # questions it left parked.
  Child = Struct.new(:settled, :asked)

  # Takes every record but the kinds a spec names as refused, the way a full
  # journal refuses a write.
  class Sink
    def initialize(records, refusing)
      @records = records
      @refusing = refusing
    end

    def <<(record)
      raise IOError, "refused #{record.class}" if @refusing.any? { |kind| record.is_a?(kind) }

      @records << record
      self
    end
  end

  # @return [Array<Lain::Ext::Event, Lain::Tools::Subagent::Lineage::EndingNotRecorded>]
  attr_reader :records

  # @return [Lain::Ext::Timeline] the head every spawn is made from
  attr_reader :parent

  def initialize
    @records = []
    @parent = CoreGraph.timeline.commit(role: :user, content: [{ "type" => "text", "text" => "hi" }])
    @lineage = Lain::Tools::Subagent::Lineage.new(policy: CoreGraph.spawn_policy,
                                                  observer: ->(event) { @records << event })
  end

  # @return [Lain::Ext::Event] the :spawn
  def spawn(prompt = "work", lifecycle: nil) = @lineage.spawn(@parent, prompt:, lifecycle:)

  # A child's head that is not the parent's, for a completion to name.
  #
  # @return [Lain::Ext::Timeline]
  def child(text = "child work")
    CoreGraph.timeline(store: @parent.store).commit(role: :user, content: [{ "type" => "text", "text" => text }])
  end

  # @return [Lain::Ext::Event] the completion of a one-shot that answered
  def answered(spawn, text = "found it") = @lineage.message(@parent, spawn, child, Answer.new(text))

  # @return [Lain::Ext::Event] the completion of a one-shot that did not answer
  def ended(spawn, lifecycle:) = @lineage.ended(@parent, spawn, child, lifecycle:)

  # A note in an actor's shape: from its spawn, citing the spawn and the
  # child's head.
  #
  # @param spawn [Lain::Ext::Event] the actor's :spawn
  # @param text [String]
  # @param lifecycle [String, nil]
  # @param head [String] the child's head digest
  # @return [Lain::Ext::Event]
  def note(spawn, text, lifecycle: nil, head: child.head_digest)
    @lineage.note(@parent, from: spawn.digest, to: @lineage.correlation_of(@parent), text:,
                           causal_parents: [spawn.digest, head], lifecycle:)
  end

  # One dispatch through {Lain::Tools::Subagent::Lineage::OneShot#recording}:
  # the block plays the child, and how it exits is how the record ends. A
  # raise from the block ends the record failed and goes no further; any
  # other raise, a writer's own, is let out.
  #
  # @param prompt [String] the child's task
  # @param refusing [Array<Class>] the records the one-shot's journals refuse
  # @yieldparam recording [Lain::Tools::Subagent::Lineage::OneShot]
  # @return [self]
  def one_shot(prompt = "work", refusing: [])
    played = nil
    sink = Sink.new(@records, refusing)
    Lain::Tools::Subagent::Lineage::OneShot.new(@lineage, @parent, consumed: sink, journal: sink).recording do |shot|
      shot.spawned(prompt)
      begin
        yield shot
      rescue StandardError => e
        played = e
        raise
      end
    end
    self
  rescue StandardError => e
    raise unless e.equal?(played)

    self
  end

  Answer = Data.define(:text)
  private_constant :Answer
end
