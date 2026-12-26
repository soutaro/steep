module Steep
  module Diagnostic
    module Ruby
      class Base
        include Helper
        include NodeHelper

        attr_reader :node
        attr_reader :location

        def initialize(node:, location: node&.location&.expression)
          @node = node
          @location = location
        end

        def header_line
          error_name
        end

        def detail_lines
          nil
        end

        def diagnostic_code
          "Ruby::#{error_name}"
        end

        private

        # The name of the node in the messages, like `array` for `ArrayNode`
        def syntax_name(node)
          node.type.name.delete_suffix("_node")
        end

        # The location of the name in the node, or the node itself if it is nothing but the name
        def name_location(node)
          case node
          when AST::Ruby::ConstantPathWriteNode, AST::Ruby::ConstantPathOrWriteNode, AST::Ruby::ConstantPathAndWriteNode, AST::Ruby::ConstantPathOperatorWriteNode
            node.target.location.name
          else
            location = node.location #: untyped
            location.respond_to?(:name) ? location.name : location.expression
          end
        end

        # The location of the key of a hash or a keyword argument, that is `foo` of `foo: 1`
        def key_location(node)
          if node.is_a?(AST::Ruby::SymbolNode) && !node.location.opening
            node.location.content
          else
            node.location.expression
          end
        end

        # The location from the name of the method that is called to the end of the arguments, without the block
        def method_call_location(node)
          name = method_name_location(node)

          last =
            case node
            when AST::Ruby::CallNode
              if node.block.is_a?(AST::Ruby::BlockNode)
                node.location.closing || node.arguments&.location&.expression || name
              end
            when AST::Ruby::SuperNode
              if node.block.is_a?(AST::Ruby::BlockNode)
                node.location.rparen || node.arguments&.location&.expression || name
              end
            when AST::Ruby::ForwardingSuperNode
              name
            end

          last ||= node.location.expression

          RBS::Location.new(name.buffer, name.start_pos, last.end_pos)
        end
      end

      module ResultPrinter
        def relation_message(relation)
          case
          when relation.type?
            relation.to_s
          when relation.method?
            if relation.super_type.is_a?(Interface::MethodType) && relation.sub_type.is_a?(Interface::MethodType)
              relation.to_s
            end
          when relation.interface?
            nil
          when relation.block?
            "(Blocks are incompatible)"
          when relation.function?
            nil
          when relation.params?
            "(Params are incompatible)"
          end
        end

        def detail_lines
          lines = StringIO.new.tap do |io|
            failure_path = result.failure_path || []
            failure_path.reverse_each.map do |result|
              relation_message(result.relation)
            end.compact.each.with_index(1) do |message, index|
              io.puts "#{"  " * (index)}#{message}"
            end
          end.string.chomp

          unless lines.empty?
            lines
          end
        end
      end

      class IncompatibleAssignment < Base
        VARIABLE_ASSIGNMENT_NODES = [
          AST::Ruby::LocalVariableWriteNode, AST::Ruby::LocalVariableTargetNode,
          AST::Ruby::LocalVariableOrWriteNode, AST::Ruby::LocalVariableAndWriteNode, AST::Ruby::LocalVariableOperatorWriteNode,
          AST::Ruby::InstanceVariableWriteNode, AST::Ruby::InstanceVariableTargetNode,
          AST::Ruby::InstanceVariableOrWriteNode, AST::Ruby::InstanceVariableAndWriteNode, AST::Ruby::InstanceVariableOperatorWriteNode,
          AST::Ruby::ClassVariableWriteNode, AST::Ruby::ClassVariableTargetNode,
          AST::Ruby::ClassVariableOrWriteNode, AST::Ruby::ClassVariableAndWriteNode, AST::Ruby::ClassVariableOperatorWriteNode,
          AST::Ruby::GlobalVariableWriteNode, AST::Ruby::GlobalVariableTargetNode,
          AST::Ruby::GlobalVariableOrWriteNode, AST::Ruby::GlobalVariableAndWriteNode, AST::Ruby::GlobalVariableOperatorWriteNode
        ].freeze #: Array[Class]

        CONSTANT_ASSIGNMENT_NODES = [
          AST::Ruby::ConstantWriteNode, AST::Ruby::ConstantTargetNode,
          AST::Ruby::ConstantOrWriteNode, AST::Ruby::ConstantAndWriteNode, AST::Ruby::ConstantOperatorWriteNode,
          AST::Ruby::ConstantPathWriteNode, AST::Ruby::ConstantPathTargetNode,
          AST::Ruby::ConstantPathOrWriteNode, AST::Ruby::ConstantPathAndWriteNode, AST::Ruby::ConstantPathOperatorWriteNode
        ].freeze #: Array[Class]

        attr_reader :lhs_type
        attr_reader :rhs_type
        attr_reader :result

        include ResultPrinter

        def initialize(node:, lhs_type:, rhs_type:, result:)
          super(node: node)
          @lhs_type = lhs_type
          @rhs_type = rhs_type
          @result = result
        end

        def header_line
          node = node() or raise

          element = case node
                    when *VARIABLE_ASSIGNMENT_NODES
                      "a variable"
                    when *CONSTANT_ASSIGNMENT_NODES
                      "a constant"
                    else
                      "an expression"
                    end
          "Cannot assign a value of type `#{rhs_type}` to #{element} of type `#{lhs_type}`"
        end
      end

      class UnexpectedPositionalArgument < Base
        attr_reader :node
        attr_reader :params

        def initialize(node:, params:)
          super(node: node)
          @params = params
        end

        def header_line
          "Unexpected positional argument"
        end
      end

      class InsufficientPositionalArguments < Base
        attr_reader :node
        attr_reader :params

        def initialize(node:, params:)
          super(node: node, location: method_call_location(node))
          @params = params
        end

        def header_line
          "More positional arguments are required"
        end
      end

      class UnexpectedKeywordArgument < Base
        attr_reader :node
        attr_reader :params

        def initialize(node:, params:)
          super(node: node, location: node.is_a?(AST::Ruby::AssocNode) ? key_location(node.key) : node.location.expression)
          @params = params
        end

        def header_line
          "Unexpected keyword argument"
        end
      end

      class InsufficientKeywordArguments < Base
        attr_reader :node
        attr_reader :method_name
        attr_reader :method_type
        attr_reader :missing_keywords

        def initialize(node:, params:, missing_keywords:)
          super(node: node, location: method_call_location(node))

          @params = params
          @missing_keywords = missing_keywords
        end

        def header_line
          "More keyword arguments are required: #{missing_keywords.join(", ")}"
        end
      end

      class UnresolvedOverloading < Base
        attr_reader :node
        attr_reader :receiver_type
        attr_reader :method_name
        attr_reader :method_types

        def initialize(node:, receiver_type:, method_name:, method_types:)
          super node: node
          @receiver_type = receiver_type
          @method_name = method_name
          @method_types = method_types
        end

        def header_line
          "Cannot find compatible overloading of method `#{method_name}` of type `#{receiver_type}`"
        end

        def detail_lines
          StringIO.new.tap do |io|
            io.puts "Method types:"
            first_type, *rest_types = method_types
            defn = "  def #{method_name}"
            io.puts "#{defn}: #{first_type}"
            rest_types.each do |method_type|
              io.puts "#{" " * defn.size}| #{method_type}"
            end
          end.string.chomp
        end
      end

      class ArgumentTypeMismatch < Base
        attr_reader :node
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          super(node: node)
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "Cannot pass a value of type `#{actual}` as an argument of type `#{expected}`"
        end
      end

      class NoMethod < Base
        attr_reader :type
        attr_reader :method

        def initialize(node:, type:, method:)
          equal = node.location.equal if node.is_a?(AST::Ruby::CallNode)
          super(node: node, location: equal || method_name_location(node))
          @type = type
          @method = method
        end

        def header_line
          "Type `#{type}` does not have method `#{method}`"
        end
      end

      class UntypedReceiver < Base
        attr_reader :method_name

        def initialize(node:, method_name:)
          equal = node.location.equal if node.is_a?(AST::Ruby::CallNode)
          super(node: node, location: equal || method_name_location(node))
          @method_name = method_name
        end

        def header_line
          "Method `#{method_name}` is called on `untyped` receiver"
        end
      end

      class ReturnTypeMismatch < Base
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          super(node: node)
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "The method cannot return a value of type `#{actual}` because declared as type `#{expected}`"
        end
      end

      class SetterReturnTypeMismatch < Base
        attr_reader :expected, :actual, :result, :method_name

        include ResultPrinter

        def initialize(node:, method_name:, expected:, actual:, result:)
          super(node: node)
          @method_name = method_name
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "The setter method `#{method_name}` cannot return a value of type `#{actual}` because declared as type `#{expected}`"
        end
      end

      class UnexpectedBlockGiven < Base
        attr_reader :method_type

        def initialize(node:, method_type:)
          super(node: node, location: (node.block || node).location.expression)
          @method_type = method_type
        end

        def header_line
          "The method cannot be called with a block"
        end
      end

      class RequiredBlockMissing < Base
        attr_reader :method_type

        def initialize(node:, method_type:)
          super(node: node, location: method_name_location(node))
          @method_type = method_type
        end

        def header_line
          "The method cannot be called without a block"
        end
      end

      class BlockTypeMismatch < Base
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          super(node: node)
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "Cannot pass a value of type `#{actual}` as a block-pass-argument of type `#{expected}`"
        end
      end

      class BlockBodyTypeMismatch < Base
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          location = node.location
          super(node: node, location: RBS::Location.new(location.opening.buffer, location.opening.start_pos, location.closing.end_pos))
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "Cannot allow block body have type `#{actual}` because declared as type `#{expected}`"
        end
      end

      class BreakTypeMismatch < Base
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          super(node: node)
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "Cannot break with a value of type `#{actual}` because type `#{expected}` is assumed"
        end
      end

      class UnexpectedJump < Base
        def header_line
          "Cannot jump from here"
        end
      end

      class UnexpectedJumpValue < Base
        def header_line
          node = node() or raise
          "The value given to #{syntax_name(node)} will be ignored"
        end
      end

      class ClassModuleMismatch < Base
        attr_reader :name

        def initialize(node:, name:)
          super(node: node, location: node.constant_path.location.expression)

          @name = name
        end

        def header_line
          case node
          when AST::Ruby::ModuleNode
            "#{name} is declared as a class in RBS"
          when AST::Ruby::ClassNode
            "#{name} is declared as a module in RBS"
          else
            raise
          end
        end
      end

      class MethodArityMismatch < Base
        attr_reader :method_type

        def initialize(node:, method_type:)
          lparen = node.location.lparen
          rparen = node.location.rparen

          location =
            if lparen && rparen
              RBS::Location.new(lparen.buffer, lparen.start_pos, rparen.end_pos)
            else
              node.parameters&.location&.expression || node.location.name
            end

          super(node: node, location: location)
          @method_type = method_type
        end

        def header_line
          "Method parameters are incompatible with declaration `#{method_type}`"
        end
      end

      class MethodParameterMismatch < Base
        attr_reader :method_param
        attr_reader :method_type

        def initialize(method_param:, method_type:)
          super(node: method_param.node)
          @method_param = method_param
          @method_type = method_type
        end

        def header_line
          "The method parameter is incompatible with the declaration `#{method_type}`"
        end
      end

      class DifferentMethodParameterKind < Base
        attr_reader :method_param
        attr_reader :method_type

        def initialize(method_param:, method_type:)
          super(node: method_param.node)
          @method_param = method_param
          @method_type = method_type
        end

        def header_line
          "The method parameter has different kind from the declaration `#{method_type}`"
        end
      end

      class MethodReturnTypeAnnotationMismatch < Base
        attr_reader :method_type
        attr_reader :annotation_type
        attr_reader :result

        include ResultPrinter

        def initialize(node:, method_type:, annotation_type:, result:)
          super(node: node)
          @method_type = method_type
          @annotation_type = annotation_type
          @result = result
        end

        def header_line
          "Annotation `@type return` specifies type `#{annotation_type}` where declared as type `#{method_type}`"
        end
      end

      class MethodBodyTypeMismatch < Base
        attr_reader :expected
        attr_reader :actual
        attr_reader :result

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:)
          super(node: node, location: node.location.name)
          @expected = expected
          @actual = actual
          @result = result
        end

        def header_line
          "Cannot allow method body have type `#{actual}` because declared as type `#{expected}`"
        end
      end

      class SetterBodyTypeMismatch < Base
        attr_reader :expected, :actual, :result, :method_name

        include ResultPrinter

        def initialize(node:, expected:, actual:, result:, method_name:)
          super(node: node, location: node.location.name)
          @expected = expected
          @actual = actual
          @result = result
          @method_name = method_name
        end

        def header_line
          "Setter method `#{method_name}` cannot have type `#{actual}` because declared as type `#{expected}`"
        end
      end

      class UnexpectedYield < Base
        def header_line
          "No block given for `yield`"
        end
      end

      class UnexpectedSuper < Base
        attr_reader :method

        def initialize(node:, method:)
          super(node: node)
          @method = method
        end

        def header_line
          if method
            "No superclass method `#{method}` defined"
          else
            "`super` is not allowed from outside of method"
          end
        end
      end

      class MethodDefinitionMissing < Base
        attr_reader :module_name
        attr_reader :kind
        attr_reader :missing_method

        def initialize(node:, module_name:, kind:, missing_method:)
          super(node: node, location: node.constant_path.location.expression)
          @module_name = module_name
          @kind = kind
          @missing_method = missing_method
        end

        def header_line
          method_name = case kind
                        when :module
                          ".#{missing_method}"
                        when :instance
                          "##{missing_method}"
                        end
          "Cannot find implementation of method `#{module_name}#{method_name}`"
        end
      end

      class UnexpectedDynamicMethod < Base
        attr_reader :module_name
        attr_reader :method_name

        def initialize(node:, module_name:, method_name:)
          super(node: node, location: node.constant_path.location.expression)
          @module_name = module_name
          @method_name = method_name
        end

        def header_line
          "@dynamic annotation contains unknown method name `#{method_name}`"
        end
      end

      class UnknownConstant < Base
        attr_reader :name
        attr_reader :kind

        def initialize(node:, name:)
          super(node: node, location: name_location(node))
          @name = name
          @kind = :constant
        end

        def class!
          @kind = :class
          self
        end

        def module!
          @kind = :module
          self
        end

        def header_line
          "Cannot find the declaration of #{kind}: `#{name}`"
        end
      end

      autoload :UnknownConstantAssigned, "steep/diagnostic/deprecated/unknown_constant_assigned"
      autoload :ElseOnExhaustiveCase, "steep/diagnostic/deprecated/else_on_exhaustive_case"

      class UnknownInstanceVariable < Base
        attr_reader :name

        def initialize(node:, name:)
          super(node: node, location: name_location(node))
          @name = name
        end

        def header_line
          "Cannot find the declaration of instance variable: `#{name}`"
        end
      end

      class UnknownGlobalVariable < Base
        attr_reader :name

        def initialize(node:, name:)
          super(node: node, location: name_location(node))
          @name = name
        end

        def header_line
          "Cannot find the declaration of global variable: `#{name}`"
        end
      end

      class FallbackAny < Base
        def initialize(node:)
          super(node: node)
        end

        def header_line
          "Cannot detect the type of the expression"
        end
      end

      class UnsatisfiableConstraint < Base
        attr_reader :method_type
        attr_reader :var
        attr_reader :sub_type
        attr_reader :super_type
        attr_reader :result

        def initialize(node:, method_type:, var:, sub_type:, super_type:, result:)
          super(node: node)
          @method_type = method_type
          @var = var
          @sub_type = sub_type
          @super_type = super_type
          @result = result
        end

        include ResultPrinter

        def header_line
          "Unsatisfiable constraint `#{sub_type} <: #{var} <: #{super_type}` is generated through #{method_type}"
        end
      end

      class IncompatibleAnnotation < Base
        attr_reader :var_name
        attr_reader :result
        attr_reader :relation

        def initialize(node:, var_name:, result:, relation:)
          super(node: node, location: node.location.expression)
          @var_name = var_name
          @result = result
          @relation = relation
        end

        include ResultPrinter

        def header_line
          "Type annotation about `#{var_name}` is incompatible since #{relation} doesn't hold"
        end
      end

      class UnreachableBranch < Base
        def header_line
          "The branch is unreachable"
        end
      end

      class UnreachableValueBranch < Base
        attr_reader :type

        def initialize(node:, type:, location: node.location.expression)
          super(node: node, location: location)
          @type = type
        end

        def header_line
          "The branch may evaluate to a value of `#{type}` but unreachable"
        end
      end

      class ProcTypeExpected < Base
        attr_reader :type

        def initialize(node:, type:)
          super(node: node)
          @type = type
        end

        def header_line
          "Proc type is expected but `#{type.to_s}` is specified"
        end
      end

      class MultipleAssignmentConversionError < Base
        attr_reader :original_type, :returned_type

        def initialize(node:, original_type:, returned_type:)
          super(node: node)

          @node = node
          @original_type = original_type
          @returned_type = returned_type
        end

        def header_line
          "Cannot convert `#{original_type}` to Array or tuple (`#to_ary` returns `#{returned_type}`)"
        end
      end

      class UnsupportedSyntax < Base
        attr_reader :message

        def initialize(node:, message: nil)
          super(node: node)
          @message = message
        end

        def header_line
          if message
            message
          else
            node = node() or raise
            "Syntax `#{syntax_name(node)}` is not supported in Steep"
          end
        end
      end

      class UnexpectedError < Base
        attr_reader :error

        def initialize(node:, error:)
          super(node: node)
          @error = error
        end

        def header_line
          "UnexpectedError: #{error.message}(#{error.class})"
        end

        def detail_lines
          if trace = error.backtrace
            io = StringIO.new

            total = trace.size
            if total > 30
              trace = trace.take(15)
            end

            trace.each.with_index do |line, index|
              io.puts "#{index+1}. #{line}"
            end

            if trace.size != total
              io.puts "  (#{total - trace.size} more backtrace)"
            end

            io.string
          end
        end
      end

      class SyntaxError < Base
        attr_reader :message

        def initialize(message: ,location:)
          super(node: nil, location: location)
          @message = message
        end

        def header_line
          "SyntaxError: #{message}"
        end
      end

      class AnnotationSyntaxError < Base
        attr_reader :message

        def initialize(message: ,location:)
          super(node: nil, location: location)
          @message = message
        end

        def header_line
          "Type annotation has a syntax error: #{message}"
        end
      end

      class FalseAssertion < Base
        attr_reader :node, :assertion_type, :node_type

        def initialize(node:, assertion_type:, node_type:)
          super(node: node)
          @assertion_type = assertion_type
          @node_type = node_type
        end

        def header_line
          "Assertion cannot hold: no relationship between inferred type (`#{node_type.to_s}`) and asserted type (`#{assertion_type.to_s}`)"
        end
      end

      class UnexpectedTypeArgument < Base
        attr_reader :type_arg, :method_type

        def initialize(type_arg:, method_type:, location:)
          super(node: nil, location: location)
          @type_arg = type_arg
          @method_type = method_type
        end

        def header_line
          "Unexpected type arg is given to method type `#{method_type.to_s}`"
        end
      end

      class InsufficientTypeArgument < Base
        attr_reader :type_args, :method_type

        def initialize(node:, type_args:, method_type:)
          super(node: node)
          @type_args = type_args
          @method_type = method_type
        end

        def header_line
          "Requires #{method_type.type_params.size} types, but #{type_args.size} given: `#{method_type.to_s}`"
        end
      end

      class TypeArgumentMismatchError < Base
        attr_reader :type_argument, :type_parameter, :result

        def initialize(type_arg:, type_param:, result:, location:)
          super(node: nil, location: location)
          @type_argument = type_arg
          @type_parameter = type_param
          @result = result
        end

        include ResultPrinter

        def header_line
          "Cannot pass a type `#{type_argument}` as a type parameter `#{type_parameter.to_s}`"
        end
      end

      class IncompatibleArgumentForwarding < Base
        attr_reader :method_name, :params_pair, :block_pair, :result

        def initialize(method_name:, node:, params_pair: nil, block_pair: nil, result:)
          super(node: node)
          @method_name = method_name
          @result = result
          @params_pair = params_pair
          @block_pair = block_pair
        end

        include ResultPrinter2

        def header_line
          case
          when params_pair
            "Cannot forward arguments to `#{method_name}`:"
          when block_pair
            "Cannot forward block to `#{method_name}`:"
          else
            raise
          end
        end
      end

      class ProcHintIgnored < Base
        attr_reader :hint_type, :block_node

        def initialize(hint_type:, node:)
          @hint_type = hint_type
          super(node: node)
        end

        def header_line
          "The type hint given to the block is ignored: `#{hint_type}`"
        end
      end

      class RBSError < Base
        attr_reader :error

        def initialize(error:, node:, location:)
          @error = error
          super(node: node, location: location)
        end

        def header_line
          error.header_line
        end
      end

      class LibraryRBSError < Base
        attr_reader :error

        def initialize(error:, location:)
          @error = error
          super(node: nil, location: location)
        end

        def header_line
          "Type checking failed due to error in library RBS file"
        end

        def detail_lines
          lines = [] #: Array[String]
          lines << error.header_line
          if error.location
            lines << "(#{error.location.buffer.name.to_s}:#{error.location.start_line}:#{error.location.start_column})"
          end

          if detail = error.detail_lines
            lines << "" << detail
          end

          lines.join("\n")
        end
      end

      class InvalidIgnoreComment < Base
        attr_reader :comment

        def initialize(comment:)
          @comment = comment
          super(node: nil, location: comment.location)
        end

        def header_line
          "Invalid ignore comment"
        end
      end

      class RedundantIgnoreComment < Base
        def initialize(location:)
          super(node: nil, location: location)
        end

        def header_line
          "Redundant ignore comment"
        end
      end

      class UnannotatedEmptyCollection < Base
        def header_line
          node = node() or raise
          name = node.is_a?(AST::Ruby::KeywordHashNode) ? "kwargs" : syntax_name(node)
          "Empty #{name} doesn't have type annotation"
        end
      end

      class UnknownRecordKey < Base
        attr_reader :key

        def initialize(key:, node:)
          super(node: node, location: key_location(node))
          @key = key
        end

        def header_line
          "Unknown key `#{key.inspect}` is given to a record type"
        end
      end

      class UndeclaredMethodDefinition < Base
        attr_reader :method_name, :type_name

        def initialize(method_name:, type_name:, node:)
          @method_name = method_name
          @type_name = type_name
          super(node: node, location: node.location.name)
        end

        def header_line
          node = node() #: AST::Ruby::DefNode
          name = node.receiver ? "#{type_name}.#{method_name}" : "#{type_name}##{method_name}"
          "Method `#{name}` is not declared in RBS"
        end
      end

      class MethodDefinitionInUndeclaredModule < Base
        attr_reader :method_name

        def initialize(method_name:, node:)
          @method_name = method_name
          super(node: node, location: node.location.name)
        end

        def header_line
          "Method `#{method_name}` is defined in undeclared module"
        end
      end

      class DeprecatedReference < Base
        attr_reader :message

        def initialize(node:, location:, message:)
          super(node: node, location: location)
          @message = message
        end

        def header_line
          header =
            case node
            when AST::Ruby::CallNode, AST::Ruby::SuperNode, AST::Ruby::ForwardingSuperNode
              "The method is deprecated"
            when AST::Ruby::ConstantReadNode, AST::Ruby::ConstantPathNode, AST::Ruby::ConstantWriteNode, AST::Ruby::ConstantPathWriteNode,
              AST::Ruby::ConstantTargetNode, AST::Ruby::ConstantPathTargetNode
              "The constant is deprecated"
            when AST::Ruby::GlobalVariableReadNode, AST::Ruby::GlobalVariableWriteNode, AST::Ruby::GlobalVariableTargetNode
              "The global variable is deprecated"
            else
              raise "Unexpected node: #{node}"
            end

          if message
            header = +header
            header.concat(": ", message)
          end

          header
        end
      end

      ALL = ObjectSpace.each_object(Class).with_object([]) do |klass, array|
        if klass < Base
          array << klass
        end
      end

      def self.all_error
        @all_error ||= ALL.each.with_object({}) do |klass, hash| #$ Hash[singleton(Base), LSPFormatter::severity]
          hash[klass] = LSPFormatter::ERROR
        end.freeze
      end

      def self.default
        @default ||= _ = all_error.merge(
          {
            AnnotationSyntaxError => :error,
            ArgumentTypeMismatch => :error,
            BlockBodyTypeMismatch => :warning,
            BlockTypeMismatch => :warning,
            BreakTypeMismatch => :hint,
            DeprecatedReference => :warning,
            DifferentMethodParameterKind => :hint,
            FallbackAny => :hint,
            FalseAssertion => :hint,
            IncompatibleAnnotation => :hint,
            IncompatibleArgumentForwarding => :warning,
            IncompatibleAssignment => :hint,
            InsufficientKeywordArguments => :error,
            InsufficientPositionalArguments => :error,
            InsufficientTypeArgument => :hint,
            InvalidIgnoreComment => :warning,
            RedundantIgnoreComment => :warning,
            MethodArityMismatch => :error,
            MethodBodyTypeMismatch => :error,
            MethodDefinitionInUndeclaredModule => :information,
            MethodDefinitionMissing => nil,
            MethodParameterMismatch => :error,
            MethodReturnTypeAnnotationMismatch => :hint,
            MultipleAssignmentConversionError => :hint,
            LibraryRBSError => :error,
            NoMethod => :error,
            ProcHintIgnored => :hint,
            ProcTypeExpected => :hint,
            RBSError => :information,
            RequiredBlockMissing => :error,
            ReturnTypeMismatch => :error,
            SetterBodyTypeMismatch => :information,
            SetterReturnTypeMismatch => :information,
            ClassModuleMismatch => :error,
            SyntaxError => :information,
            TypeArgumentMismatchError => :hint,
            UnannotatedEmptyCollection => :warning,
            UndeclaredMethodDefinition => :warning,
            UnexpectedBlockGiven => :warning,
            UnexpectedDynamicMethod => :hint,
            UnexpectedError => :hint,
            UnexpectedJump => :hint,
            UnexpectedJumpValue => :hint,
            UnexpectedKeywordArgument => :error,
            UnexpectedPositionalArgument => :error,
            UnexpectedSuper => :information,
            UnexpectedTypeArgument => :hint,
            UnexpectedYield => :warning,
            UnknownConstant => :warning,
            UnknownGlobalVariable => :warning,
            UnknownRecordKey => :information,
            UnknownInstanceVariable => :information,
            UnreachableBranch => :hint,
            UnreachableValueBranch => :hint,
            UnresolvedOverloading => :error,
            UnsatisfiableConstraint => :hint,
            UnsupportedSyntax => :hint,
            UntypedReceiver => nil,
          }
        ).freeze
      end

      def self.strict
        @strict ||= _ = all_error.merge(
          {
            AnnotationSyntaxError => :error,
            ArgumentTypeMismatch => :error,
            BlockBodyTypeMismatch => :error,
            BlockTypeMismatch => :error,
            BreakTypeMismatch => :error,
            DeprecatedReference => :warning,
            DifferentMethodParameterKind => :error,
            FallbackAny => :warning,
            FalseAssertion => :error,
            IncompatibleAnnotation => :error,
            IncompatibleArgumentForwarding => :error,
            IncompatibleAssignment => :error,
            InsufficientKeywordArguments => :error,
            InsufficientPositionalArguments => :error,
            InsufficientTypeArgument => :error,
            InvalidIgnoreComment => :warning,
            RedundantIgnoreComment => :warning,
            MethodArityMismatch => :error,
            MethodBodyTypeMismatch => :error,
            MethodDefinitionInUndeclaredModule => :warning,
            MethodDefinitionMissing => :hint,
            MethodParameterMismatch => :error,
            MethodReturnTypeAnnotationMismatch => :error,
            MultipleAssignmentConversionError => :error,
            NoMethod => :error,
            ProcHintIgnored => :information,
            ProcTypeExpected => :error,
            RBSError => :error,
            RequiredBlockMissing => :error,
            ReturnTypeMismatch => :error,
            SetterBodyTypeMismatch => :error,
            SetterReturnTypeMismatch => :error,
            ClassModuleMismatch => :error,
            SyntaxError => :information,
            TypeArgumentMismatchError => :error,
            UnannotatedEmptyCollection => :error,
            UndeclaredMethodDefinition => :warning,
            UnexpectedBlockGiven => :error,
            UnexpectedDynamicMethod => :information,
            UnexpectedError => :information,
            UnexpectedJump => :error,
            UnexpectedJumpValue => :error,
            UnexpectedKeywordArgument => :error,
            UnexpectedPositionalArgument => :error,
            UnexpectedSuper => :error,
            UnexpectedTypeArgument => :error,
            UnexpectedYield => :error,
            UnknownConstant => :error,
            UnknownGlobalVariable => :error,
            UnknownRecordKey => :warning,
            UnknownInstanceVariable => :error,
            UnreachableBranch => :information,
            UnreachableValueBranch => :warning,
            UnresolvedOverloading => :error,
            UnsatisfiableConstraint => :error,
            UnsupportedSyntax => :information,
            UntypedReceiver => :hint,
          }
        ).freeze
      end

      def self.lenient
        @lenient ||= _ = all_error.merge(
          {
            AnnotationSyntaxError => :error,
            ArgumentTypeMismatch => :information,
            BlockBodyTypeMismatch => :information,
            BlockTypeMismatch => :information,
            BreakTypeMismatch => :hint,
            DeprecatedReference => :warning,
            DifferentMethodParameterKind => nil,
            FallbackAny => nil,
            FalseAssertion => nil,
            IncompatibleAnnotation => nil,
            IncompatibleArgumentForwarding => :information,
            IncompatibleAssignment => :hint,
            InsufficientKeywordArguments => :information,
            InsufficientPositionalArguments => :information,
            InsufficientTypeArgument => nil,
            InvalidIgnoreComment => :warning,
            RedundantIgnoreComment => :hint,
            MethodArityMismatch => :information,
            MethodBodyTypeMismatch => :warning,
            MethodDefinitionInUndeclaredModule => :hint,
            MethodDefinitionMissing => nil,
            MethodParameterMismatch => :warning,
            MethodReturnTypeAnnotationMismatch => nil,
            MultipleAssignmentConversionError => nil,
            LibraryRBSError => :error,
            NoMethod => :information,
            ProcHintIgnored => nil,
            ProcTypeExpected => nil,
            RBSError => :information,
            RequiredBlockMissing => :hint,
            ReturnTypeMismatch => :warning,
            SetterBodyTypeMismatch => nil,
            SetterReturnTypeMismatch => nil,
            ClassModuleMismatch => nil,
            SyntaxError => :information,
            TypeArgumentMismatchError => nil,
            UnannotatedEmptyCollection => :hint,
            UndeclaredMethodDefinition => :information,
            UnexpectedBlockGiven => :hint,
            UnexpectedDynamicMethod => nil,
            UnexpectedError => :hint,
            UnexpectedJump => nil,
            UnexpectedJumpValue => nil,
            UnexpectedKeywordArgument => :information,
            UnexpectedPositionalArgument => :information,
            UnexpectedSuper => nil,
            UnexpectedTypeArgument => nil,
            UnexpectedYield => :information,
            UnknownConstant => :hint,
            UnknownGlobalVariable => :hint,
            UnknownRecordKey => :hint,
            UnknownInstanceVariable => :hint,
            UnreachableBranch => :hint,
            UnreachableValueBranch => :hint,
            UnresolvedOverloading => :information,
            UnsatisfiableConstraint => :hint,
            UnsupportedSyntax => :hint,
            UntypedReceiver => nil,
          }
        ).freeze
      end

      def self.silent
        @silent ||= ALL.each.with_object({}) do |klass, hash| #$ template
          hash[klass] = nil
        end.freeze
      end

      def self.const_missing(name)
        if name == :ImplicitBreakValueMismatch
          warn "`Steep::Diagnostic::Ruby::ImplicitBreakValueMismatch` has been removed and has no effect. Use `Steep::Diagnostic::Ruby::BreakTypeMismatch` instead.", uplevel: 1
          return @removed_diagnostic ||= _ = Class.new(Base)
        end

        super
      end
    end
  end
end
