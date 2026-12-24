module Steep
  module Services
    class SignatureHelpProvider
      MethodCall = TypeInference::MethodCall

      Item = _ = Struct.new(:method_type, :comment, :active_parameter, :method_name) do
        # @implements Item

        def parameters
          if method_type.type.is_a?(RBS::Types::Function)
            arguments = [] #: Array[String]
            arguments.push(*method_type.type.required_positionals.map(&:to_s))
            arguments.push(*method_type.type.optional_positionals.map {|p| "?#{p}"})
            arguments.push("*#{method_type.type.rest_positionals}") if method_type.type.rest_positionals
            arguments.push(*method_type.type.trailing_positionals.map(&:to_s))
            arguments.push(*method_type.type.required_keywords.map {|name, param| "#{name}: #{param}" })
            arguments.push(*method_type.type.optional_keywords.map {|name, param| "?#{name}: #{param}" })
            arguments.push("**#{method_type.type.rest_keywords}") if method_type.type.rest_keywords
            arguments
          end
        end
      end

      include NodeHelper

      attr_reader :source, :path, :subtyping, :typing, :buffer

      def env
        subtyping.factory.env
      end

      def initialize(source:, subtyping:)
        @source = source
        @subtyping = subtyping
        @buffer = source.buffer
      end

      def run(line:, column:)
        nodes = source.find_nodes(line: line, column: column) or return
        pos = buffer.loc_to_pos([line, column])

        typing = type_check!(line: line, column: column)

        nodes.each.with_index do |node, index|
          next unless node.is_a?(AST::Ruby::CallNode)

          opening = node.location.opening or next
          closing = node.location.closing or next

          if opening.end_pos <= pos && pos <= closing.start_pos
            # Given position is between open/close parens of args of the call
            argument_nodes = argument_path(nodes, node)
            last_argument_nodes = last_argument_nodes_for(node, argument_nodes, position: pos)
            return signature_help_for(node, argument_nodes, last_argument_nodes, typing)
          end
        end

        nil
      end

      def type_check!(line:, column:)
        resolver = RBS::Resolver::ConstantResolver.new(builder: subtyping.factory.definition_builder)
        pos = buffer.loc_to_pos([line, column])
        TypeCheckService.type_check(source: source, subtyping: subtyping, constant_resolver: resolver, cursor: pos)
      end

      # Returns the nodes from the argument of the call to the innermost node
      #
      # Returns an empty array if the innermost node is the call or `ArgumentsNode`, that means the cursor is not on an argument.
      #
      def argument_path(nodes, call_node)
        index = nodes.index {|node| node.equal?(call_node) } or return []
        path = nodes.take(index).reverse
        path.shift if path.first.is_a?(AST::Ruby::ArgumentsNode)
        path
      end

      # Returns the path to the last argument before the position
      def last_argument_nodes_for(call_node, argument_nodes, position:)
        return if call_arguments(call_node).empty?
        return argument_nodes unless argument_nodes.empty?    # Cursor is on the last argument

        opening = call_node.location.opening or raise

        while position > opening.end_pos
          position -= 1
          line, column = buffer.pos_to_loc(position)
          nodes = source.find_nodes(line: line, column: column) or return

          path = argument_path(nodes, call_node)
          return path unless path.empty?
        end

        nil
      end

      def signature_help_for(node, argument, last_argument, typing)
        call = typing.call_of(node: node)
        context = typing.cursor_context.context or raise

        items = [] #: Array[Item]
        index = nil #: Integer?

        case call
        when MethodCall::Typed, MethodCall::Error
          type = call.receiver_type
          config = Interface::Builder::Config.new(self_type: context.self_type, variable_bounds: context.variable_context.upper_bounds)

          if shape = subtyping.builder.shape(type, config)
            shape = shape.public_shape if private_send?(node)

            if method = shape.methods[call.method_name]
              method.overloads.each.with_index do |overload, i|
                defn = overload.method_defs[0]

                active_parameter = active_parameter_for(defn&.type, argument, last_argument, node)
                method_name = overload.method_decls(call.method_name).first&.method_name
                items << Item.new(subtyping.factory.method_type_1(overload.method_type), defn&.comment, active_parameter, method_name)

                if call.is_a?(MethodCall::Typed)
                  if call.method_decls.intersect?(overload.method_decls(call.method_name).to_set)
                    index = i
                  end
                end
              end
            end
          end
        when MethodCall::Untyped, MethodCall::NoMethodError
          return
        end

        [items, index]
      end

      def active_parameter_for(method_type, argument_nodes, last_argument_nodes, node)
        return unless method_type
        return unless method_type.type.is_a?(RBS::Types::Function)

        if argument_nodes.empty?
          # Cursor is not on the argument (maybe on comma after argument)
          return 0 if last_argument_nodes.nil?  # No arguments
          argument_nodes = last_argument_nodes
          offset = 1
        else
          offset = 0
        end

        type = method_type.type
        optionals_end = type.required_positionals.size + type.optional_positionals.size
        positionals = optionals_end + (type.rest_positionals ? 1 : 0) + type.trailing_positionals.size

        case argument = argument_nodes.fetch(0)
        when AST::Ruby::SplatNode
          optionals_end + offset if type.rest_positionals
        when AST::Ruby::KeywordHashNode
          optional_keywords_end = positionals + type.required_keywords.size + type.optional_keywords.size

          case assoc = argument_nodes[1]
          when AST::Ruby::AssocNode
            argname = literal_type(assoc.key)&.value

            if index = type.required_keywords.keys.index(argname)
              positionals + index + offset
            elsif index = type.optional_keywords.keys.index(argname)
              positionals + type.required_keywords.size + index + offset
            elsif type.rest_keywords
              optional_keywords_end
            end
          when AST::Ruby::AssocSplatNode
            optional_keywords_end if type.rest_keywords
          end
        else
          index = call_arguments(node).index {|arg| arg.equal?(argument) }.to_i + offset

          if offset == 1 && !type.rest_positionals
            [index, positionals].min
          else
            [index, positionals - 1].min
          end
        end
      end
    end
  end
end
