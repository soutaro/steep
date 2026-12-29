module Steep
  module NodeHelper
    def each_descendant_node(node, &block)
      if block
        node.each_child_node do |child|
          yield child
          each_descendant_node(child, &block)
        end
      else
        enum_for :each_descendant_node, node
      end
    end

    # Yields `break` and `next` nodes that jump from the block or the loop that has the `node` as its body
    def each_jump_node(node, &block)
      if block
        case node
        when AST::Ruby::BreakNode, AST::Ruby::NextNode
          yield node
          node.each_child_node { each_jump_node(_1, &block) }
        when AST::Ruby::BlockNode, AST::Ruby::LambdaNode
          # The parameters and the body are type checked with the context of the block
        when AST::Ruby::WhileNode, AST::Ruby::UntilNode
          # The body is type checked with the context of the loop
          each_jump_node(node.predicate, &block)
        when AST::Ruby::ForNode
          # The body is type checked with the context of the loop
          each_jump_node(node.collection, &block)
        when AST::Ruby::DefNode, AST::Ruby::ClassNode, AST::Ruby::ModuleNode, AST::Ruby::SingletonClassNode
          # No jump goes out of the definitions
        else
          node.each_child_node { each_jump_node(_1, &block) }
        end
      else
        enum_for :each_jump_node, node
      end
    end

    # Returns `true` if the evaluation of the node has no side effect and always results in the same value
    def value_node?(node)
      case node
      when AST::Ruby::SelfNode, AST::Ruby::TrueNode, AST::Ruby::FalseNode, AST::Ruby::NilNode,
        AST::Ruby::StringNode, AST::Ruby::SymbolNode, AST::Ruby::IntegerNode, AST::Ruby::FloatNode,
        AST::Ruby::SourceFileNode, AST::Ruby::SourceLineNode,
        AST::Ruby::LocalVariableReadNode, AST::Ruby::ItLocalVariableReadNode,
        AST::Ruby::ConstantReadNode
        true
      when AST::Ruby::ConstantPathNode, AST::Ruby::ArrayNode, AST::Ruby::HashNode, AST::Ruby::AssocNode,
        AST::Ruby::AssocSplatNode, AST::Ruby::ImplicitNode, AST::Ruby::InterpolatedStringNode,
        AST::Ruby::EmbeddedStatementsNode, AST::Ruby::ParenthesesNode, AST::Ruby::StatementsNode
        node.each_child_node.all? {|child| value_node?(child) }
      else
        false
      end
    end

    # Returns the literal type of the value of a literal
    def literal_type(node)
      case node
      when AST::Ruby::SymbolNode
        AST::Types::Literal.new(value: node.unescaped.to_sym)
      when AST::Ruby::StringNode
        AST::Types::Literal.new(value: node.unescaped)
      when AST::Ruby::IntegerNode
        AST::Types::Literal.new(value: node.value)
      when AST::Ruby::TrueNode
        AST::Types::Literal.new(value: true)
      when AST::Ruby::FalseNode
        AST::Types::Literal.new(value: false)
      end
    end

    # Returns the name of the local variable that the node reads
    def local_variable_name(node)
      case node
      when AST::Ruby::LocalVariableReadNode
        node.name
      when AST::Ruby::ItLocalVariableReadNode
        :it
      end
    end

    # Returns the nodes of the arguments that are given to a method, `super`, or `yield`
    #
    # The last one is `BlockArgumentNode` if the call has a block argument.
    #
    def call_arguments(node)
      arguments = [] #: Array[AST::Ruby::Node]
      arguments.concat(node.arguments.arguments) if !node.is_a?(AST::Ruby::ForwardingSuperNode) && node.arguments

      unless node.is_a?(AST::Ruby::YieldNode)
        block = node.block
        arguments << block if block.is_a?(AST::Ruby::BlockArgumentNode)
      end

      arguments
    end

    # Returns the block that is given to a call, `{ ... }` or `do ... end`
    def literal_block(node)
      block = node.block
      block if block.is_a?(AST::Ruby::BlockNode)
    end

    def private_send?(node)
      case node
      when AST::Ruby::CallNode
        receiver = node.receiver
        receiver.nil? || receiver.is_a?(AST::Ruby::SelfNode)
      else
        # `super`
        true
      end
    end

    # Returns the location of the method name in a call
    #
    # It is `[1]` of `foo[1]`, and the whole call if it has no name like `foo.()`.
    #
    def method_name_location(node)
      location =
        case node
        when AST::Ruby::CallNode
          node.location.message
        when AST::Ruby::SuperNode, AST::Ruby::ForwardingSuperNode
          node.location.keyword
        end

      location || node.location.expression
    end

    # Returns the nodes that the values are assigned to
    #
    # `ImplicitRestNode`, which is the trailing `,` of `a, = foo`, is not included.
    #
    def multiple_targets(node)
      rest = node.rest
      rest = nil if rest.is_a?(AST::Ruby::ImplicitRestNode)

      [*node.lefts, rest, *node.rights].compact
    end

    def each_rescue_clause(node)
      if block_given?
        # @type var clause: AST::Ruby::RescueNode?
        clause = node.rescue_clause
        while clause
          yield clause
          clause = clause.subsequent
        end
      else
        enum_for :each_rescue_clause, node
      end
    end

    # Returns `true` if the body has nothing to evaluate
    def empty_body?(node)
      node.is_a?(AST::Ruby::StatementsNode) && node.body.empty?
    end

    # Returns the last statements in the body
    def last_statements(body)
      case body
      when AST::Ruby::BeginNode
        clause = body.ensure_clause || body.else_clause || each_rescue_clause(body).to_a.last || body
        clause.statements
      else
        body
      end
    end

    # Returns the range of the body of definitions, blocks, and lambdas, from the end of the header to the beginning of `end`
    def body_range(body)
      case body
      when AST::Ruby::BeginNode
        body.statements.location.region.start_pos..last_statements(body).location.region.end_pos
      else
        region = body.location.region
        region.start_pos..region.end_pos
      end
    end

    # Returns the statements that have the annotations for the `node`
    def annotated_statements(node)
      case node
      when AST::Ruby::StatementsNode
        node
      when AST::Ruby::BeginNode, AST::Ruby::ProgramNode, AST::Ruby::ElseNode, AST::Ruby::EnsureNode, AST::Ruby::RescueNode,
        AST::Ruby::WhenNode, AST::Ruby::InNode, AST::Ruby::ForNode, AST::Ruby::WhileNode, AST::Ruby::UntilNode
        node.statements
      when AST::Ruby::DefNode, AST::Ruby::ClassNode, AST::Ruby::ModuleNode, AST::Ruby::SingletonClassNode,
        AST::Ruby::BlockNode, AST::Ruby::LambdaNode
        annotated_statements(node.body)
      end
    end
  end
end
