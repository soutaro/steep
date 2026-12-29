module Steep
  class Typing
    class UnknownNodeError < StandardError
      attr_reader :op
      attr_reader :node

      def initialize(op, node:)
        @op = op
        @node = node
        super "Unknown node for #{op}: #{node.inspect}"
      end
    end

    class CursorContext
      include NodeHelper

      attr_reader :index

      attr_reader :data

      def initialize(index)
        @index = index
      end

      def set(range, context = nil)
        if range.is_a?(CursorContext)
          range, context = range.data
          range or return
          context or return
        end

        context or raise
        return unless index

        if current_range = self.range
          if range.begin <= index && index <= range.end
            if current_range.begin <= range.begin && range.end <= current_range.end
              @data = [range, context]
            end
          end
        else
          @data = [range, context]
        end
      end

      def set_node_context(node, context)
        location =
          if node.is_a?(AST::Ruby::StatementsNode)
            node.location.region
          else
            node.location.expression
          end

        set(location.start_pos..location.end_pos, context)
      end

      def set_body_context(node, context)
        case node
        when AST::Ruby::ForNode
          set(body_range(node.statements), context)
        else
          set(body_range(node.body), context)
        end
      end

      def range
        range, _ = data
        range
      end

      def context
        _, context = data
        context
      end
    end

    attr_reader :source
    attr_reader :errors
    attr_reader :typing
    attr_reader :parent
    attr_reader :parent_last_update
    attr_reader :last_update
    attr_reader :should_update
    attr_reader :contexts
    attr_reader :root_context
    attr_reader :method_calls
    attr_reader :source_index
    attr_reader :cursor_context

    def initialize(source:, root_context:, parent: nil, parent_last_update: parent&.last_update, source_index: nil, cursor:)
      @source = source

      @parent = parent
      @parent_last_update = parent_last_update
      @last_update = parent&.last_update || 0
      @should_update = false

      @errors = []
      (@typing = {}).compare_by_identity
      @root_context = root_context
      (@method_calls = {}).compare_by_identity

      @cursor_context = CursorContext.new(cursor)
      if root_context
        cursor_context.set(0..source.buffer.content&.size || 0, root_context)
      end

      @source_index = source_index || Index::SourceIndex.new(source: source)
    end

    def add_error(error)
      errors << error
    end

    def add_typing(node, type, _context)
      typing[node] = type
      @last_update += 1

      type
    end

    def add_call(node, call)
      method_calls[node] = call

      call
    end

    def has_type?(node)
      typing.key?(node)
    end

    def type_of(node:)
      type = typing[node]

      if type
        type
      else
        if parent
          parent.type_of(node: node)
        else
          raise UnknownNodeError.new(:type, node: node)
        end
      end
    end

    def call_of(node:)
      call = method_calls[node]

      if call
        call
      else
        if parent
          parent.call_of(node: node)
        else
          raise UnknownNodeError.new(:call, node: node)
        end
      end
    end

    def dump(io)
      # steep:ignore:start
      io.puts "Typing: "
      nodes.each_value do |node|
        io.puts "  #{Typing.summary(node)} => #{type_of(node: node).inspect}"
      end

      io.puts "Errors: "
      errors.each do |error|
        io.puts "  #{Typing.summary(error.node)} => #{error.inspect}"
      end
      # steep:ignore:end
    end

    def self.summary(node)
      location = node.location.expression
      src = location.source.split(/\n/).first
      line = location.start_line
      col = location.start_column

      "#{line}:#{col}:#{src}"
    end

    def new_child()
      child = self.class.new(
        source: source,
        parent: self,
        root_context: root_context,
        source_index: source_index.new_child,
        cursor: cursor_context.index
      )
      @should_update = true

      if block_given?
        yield child
      else
        child
      end
    end

    def each_typing(&block)
      typing.each(&block)
    end

    def save!
      raise "Unexpected save!" unless parent
      raise "Parent modified since #new_child: parent.last_update=#{parent.last_update}, parent_last_update=#{parent_last_update}" unless parent.last_update == parent_last_update

      each_typing do |node, type|
        parent.add_typing(node, type, nil)
      end

      parent.method_calls.merge!(method_calls)

      errors.each do |error|
        parent.add_error error
      end

      parent.cursor_context.set(cursor_context)

      parent.source_index.merge!(source_index)
    end
  end
end
