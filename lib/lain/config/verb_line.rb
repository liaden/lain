# frozen_string_literal: true

require "prism"

module Lain
  class Config
    # One config verb line, as a model or a note would write it, checked
    # against the file it would land in without running it: Prism parses the
    # line and only literal values survive, so a backtick, a method call or
    # an interpolation is refused before any reader sees it.
    module VerbLine
      # @!attribute block
      #   @return [Array<Call>, nil] the calls inside the verb's block, nil when it has none
      Call = Data.define(:verb, :args, :kwargs, :block)
      # @!attribute refusal
      #   @return [Builder::Refusal, nil] nil when the line would build
      Checked = Data.define(:call, :refusal)

      TARGETS = { user: Builder::USER_VERBS, project: Builder::VERBS }.freeze

      # `github` resolves its roots against the working directory and
      # `middleware` takes code, so neither has a dry one-line form.
      FILE_ONLY = {
        github: "github cannot be changed by one line, because its roots resolve against the working " \
                "directory; edit the config file",
        middleware: "middleware cannot be changed by one line, because it takes code in a block; " \
                    "edit the config file"
      }.freeze

      # NUL, EOT and SUB end or truncate a file for some readers; a tab is ordinary.
      CONTROL = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/

      NOT_LITERAL = "is not a literal verb call: %s"

      # A line this long is not a config change, and a deep enough literal
      # overflows the stack while it is walked.
      MAX_BYTES = 2048

      # @param line [String] one verb call, such as `approval judge_timeout: 60`
      # @param target [Symbol] :user or :project, the file the line would land in
      # @param skills [Array<String>] the skill names a `budget` row may name
      # @return [Checked]
      def self.check(line, target:, skills: [])
        verbs = TARGETS.fetch(target)
        call = parsed(line)
        Checked.new(call:, refusal: file_only(call) || Builder.check(call, verbs:, skills:))
      rescue Refusal => e
        Checked.new(call: nil, refusal: e)
      end

      def self.file_only(call)
        detail = FILE_ONLY[call.verb]
        Refusal.new(detail, key: call.verb.to_s) if detail
      end

      def self.parsed(line)
        raise Refusal, "is longer than #{MAX_BYTES} bytes" if line.bytesize > MAX_BYTES

        refuse("holds a control character") if line.match?(CONTROL)

        result = Prism.parse(line)
        refuse(result.errors.map(&:message).join("; ")) if result.failure?
        refuse_hidden(result, line)

        statements = result.value.statements.body
        refuse("holds #{statements.size} statements") unless statements.one?
        Ractor.make_shareable(call(statements.first, block: true))
      end

      # Each of these lets an appended line swallow or reinterpret the lines after it.
      def self.refuse_hidden(result, line)
        refuse("holds text after __END__") if result.data_loc
        refuse("holds a comment") if result.comments.any?
        refuse("holds a line break") if line.match?(/[\r\n]/)
      end

      def self.call(node, block:)
        refuse(node.slice) unless plain_call?(node)

        args, kwargs = arguments(node.arguments&.arguments || [])
        Call.new(verb: node.name, args:, kwargs:, block: block ? rows(node.block) : rowless(node.block))
      end

      def self.plain_call?(node) = node.is_a?(Prism::CallNode) && node.receiver.nil?

      def self.rows(block)
        return if block.nil?

        refuse(block.slice) unless block.is_a?(Prism::BlockNode) && block.parameters.nil?
        return [] if block.body.nil?

        refuse(block.body.slice) unless block.body.is_a?(Prism::StatementsNode)

        block.body.body.map { |row| call(row, block: false) }
      end

      def self.rowless(block)
        refuse(block.slice) if block
      end

      def self.arguments(nodes)
        *positional, last = nodes
        return [nodes.map { |node| value(node) }, {}] unless last.is_a?(Prism::KeywordHashNode)

        [positional.map { |node| value(node) }, keywords(last)]
      end

      def self.keywords(node)
        node.elements.to_h do |assoc|
          refuse(assoc.slice) unless assoc.is_a?(Prism::AssocNode) && assoc.key.is_a?(Prism::SymbolNode)

          [value(assoc.key), value(assoc.value)]
        end
      end

      def self.value(node)
        case node
        when Prism::StringNode then -node.unescaped
        when Prism::SymbolNode then node.unescaped.to_sym
        when Prism::IntegerNode, Prism::FloatNode then node.value
        when Prism::TrueNode then true
        when Prism::FalseNode then false
        when Prism::NilNode then nil
        when Prism::ArrayNode then node.elements.map { |element| value(element) }
        when Prism::HashNode then pairs(node)
        else refuse(node.slice)
        end
      end

      def self.pairs(node)
        node.elements.to_h do |assoc|
          refuse(assoc.slice) unless assoc.is_a?(Prism::AssocNode)

          [value(assoc.key), value(assoc.value)]
        end
      end

      def self.refuse(detail) = raise(Refusal, format(NOT_LITERAL, detail))

      private_class_method :file_only, :parsed, :refuse_hidden, :call, :plain_call?, :rows, :rowless, :arguments,
                           :keywords, :value, :pairs, :refuse
    end
  end
end
