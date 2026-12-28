# frozen_string_literal: true

module Lain
  module Frontend
    # The chat that takes no notes: every line is held or answers a prompt.
    module UnplacedNotes
      def self.mailbox = Context::Mailbox::Null
      def self.take?(_line) = false
      def self.pending?(_timeline) = false
    end
  end
end
