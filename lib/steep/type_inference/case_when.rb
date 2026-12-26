module Steep
  module TypeInference
    class CaseWhen
      class WhenPatterns
        attr_reader :logic, :initial_constr, :unreachable_clause, :pattern_results
        attr_reader :var_name, :condition_node

        def initialize(logic, initial_constr, unreachable_clause, var_name, condition_node)
          @logic = logic
          @initial_constr = initial_constr
          @unreachable_clause = unreachable_clause
          @var_name = var_name
          @condition_node = condition_node

          @pattern_results = []
        end

        def add_pattern(pat)
          test_node = pattern_test_node(pat)

          latest_constr, unreachable_pattern = latest_result

          yield(test_node, latest_constr, unreachable_pattern)
          truthy_result, falsy_result = logic.eval(env: latest_constr.context.type_env, node: test_node)

          pattern_results << [pat, truthy_result, falsy_result]
        end

        def latest_result
          if (_, _, falsy = pattern_results.last)
            [
              initial_constr.update_type_env { falsy.env },
              falsy.unreachable
            ]
          else
            [initial_constr, unreachable_clause]
          end
        end

        def body_result
          raise if pattern_results.empty?

          type_envs = pattern_results.map {|_, truthy, _| truthy.env }
          env = initial_constr.context.type_env.join(*type_envs)

          env = yield(env) || env

          [
            initial_constr.update_type_env { env },
            unreachable_clause || pattern_results.all? {|_, truthy, _| truthy.unreachable }
          ]
        end

        def falsy_result
          (_, _, falsy = pattern_results.last) or raise

          [
            initial_constr.update_type_env { falsy.env },
            unreachable_clause || falsy.unreachable
          ]
        end

        # Returns the node of `pattern === condition`
        def pattern_test_node(pattern)
          # The types are associated to the identity of nodes, and each test needs new nodes
          _, assignment_node = CaseWhen.rewrite_condition_node(var_name, condition_node)
          expression = pattern.location.expression

          AST::Ruby::CallNode.new(
            receiver: pattern,
            name: :===,
            arguments: AST::Ruby::ArgumentsNode.new(
              arguments: [assignment_node],
              location: AST::Ruby::Node::Location.new(expression: expression)
            ),
            block: nil,
            location: AST::Ruby::CallNode::Location.new(
              expression: expression,
              call_operator: nil,
              message: nil,
              opening: nil,
              closing: nil,
              equal: nil
            )
          )
        end
      end

      def self.type_check(constr, node, logic, hint:, condition:)
        case_when = new(node, logic) do |condition_node|
          constr.synthesize(condition_node)
        end

        case_when.when_clauses() do |when_pats, when_node|
          when_node.conditions.each do |pat|
            when_pats.add_pattern(pat) {|test, constr| constr.synthesize(test) }
          end

          body_constr, body_unreachable = when_pats.body_result() do |env|
            case_when.propagate_value_node_type(env)
          end

          body_constr = body_constr.for_branch(when_node.statements)
          body_constr.typing.cursor_context.set_node_context(when_node.statements, body_constr.context)
          type, body_constr = body_constr.synthesize(when_node.statements, hint: hint, condition: condition)

          body_result = LogicTypeInterpreter::Result.new(
            type: type,
            env: body_constr.context.type_env,
            unreachable: body_unreachable
          )

          falsy_constr, falsy_unreachable = when_pats.falsy_result
          next_result = LogicTypeInterpreter::Result.new(
            type: AST::Builtin.any_type,    # Unused for falsy pattern
            env: falsy_constr.context.type_env,
            unreachable: falsy_unreachable
          )

          [body_result, next_result]
        end

        case_when.else_clause do |else_node, constr|
          constr.synthesize(else_node.statements, hint: hint, condition: condition)
        end

        case_when.result()
      end

      attr_reader :node, :condition_node
      attr_reader :initial_constr, :logic, :clause_results, :else_result
      attr_reader :value_node, :var_name

      def initialize(node, logic)
        @node = node
        @condition_node = node.predicate || raise("CaseWhen works for case-when syntax with condition node")
        @logic = logic
        @clause_results = []

        type, constr = yield(condition_node)

        @var_name = "__case_when:#{SecureRandom.alphanumeric(5)}__".to_sym
        @value_node, _ = self.class.rewrite_condition_node(var_name, condition_node)

        @initial_constr = constr.update_type_env do |env|
          env.merge(local_variable_types: { var_name => [type, nil] })
        end
      end

      def when_clauses()
        node.conditions.each do |when_node|
          clause_constr, unreachable = latest_result

          when_pats = WhenPatterns.new(
            logic,
            clause_constr,
            unreachable,
            var_name,
            condition_node
          )

          body_result, next_result = yield(when_pats, when_node)

          if body_result.unreachable
            if body_result.type.is_a?(AST::Types::Any) || initial_constr.no_subtyping?(sub_type: body_result.type, super_type: AST::Builtin.bottom_type)
              typing.add_error(
                Diagnostic::Ruby::UnreachableValueBranch.new(
                  node: when_node,
                  type: body_result.type,
                  location: when_node.location.when_keyword
                )
              )
            end
          end

          clause_results << [body_result, next_result]
        end
      end

      def else_clause()
        else_node = node.else_clause or return

        constr, unreachable = latest_result

        constr = constr.update_type_env do |env|
          propagate_value_node_type(env) || env
        end

        constr.typing.cursor_context.set_node_context(else_node.statements, constr.context)
        else_result = @else_result = yield(else_node, constr)

        if unreachable
          if else_result.type.is_a?(AST::Types::Any) || initial_constr.no_subtyping?(sub_type: else_result.type, super_type: AST::Builtin.bottom_type)
            typing.add_error(
              Diagnostic::Ruby::UnreachableValueBranch.new(
                node: else_node,
                type: else_result.type,
                location: else_node.location.else_keyword
              )
            )
          end
        end
      end

      def latest_result
        if (_, falsy_result = clause_results.last)
          [
            initial_constr.update_type_env { falsy_result.env },
            falsy_result.unreachable
          ]
        else
          [initial_constr, false]
        end
      end

      def result
        results = clause_results.filter_map do |body, _|
          unless body.unreachable
            body
          end
        end
        next_constr, next_clause_unreachable = latest_result

        unless next_clause_unreachable
          if else_result
            results << LogicTypeInterpreter::Result.new(
              type: else_result.type,
              env: else_result.context.type_env,
              unreachable: false    # Unused
            )
          else
            results << LogicTypeInterpreter::Result.new(
              type: AST::Builtin.nil_type,
              env: next_constr.context.type_env,
              unreachable: false
            )
          end
        end

        results.reject! { _1.type.is_a?(AST::Types::Bot) }

        types = results.map {|result| result.type }
        envs = results.map {|result| result.env }

        [
          types,
          envs
        ]
      end

      def typing
        logic.typing
      end

      # Returns the pair of the node of the value to test, and the node that evaluates to the local variable `var_name`
      #
      # The first one is `nil` if the value is a local variable.
      #
      def self.rewrite_condition_node(var_name, node)
        case node
        when AST::Ruby::LocalVariableWriteNode
          value_node, rhs = rewrite_condition_node(var_name, node.value)
          [
            value_node,
            AST::Ruby::LocalVariableWriteNode.new(name: node.name, value: rhs, location: node.location)
          ]
        when AST::Ruby::LocalVariableReadNode, AST::Ruby::ItLocalVariableReadNode
          expression = node.location.expression
          [
            nil,
            AST::Ruby::LocalVariableWriteNode.new(
              name: node.is_a?(AST::Ruby::LocalVariableReadNode) ? node.name : :it,
              value: AST::Ruby::LocalVariableReadNode.new(name: var_name, location: node.location),
              location: AST::Ruby::LocalVariableWriteNode::Location.new(expression: expression, name: expression, operator: expression)
            )
          ]
        when AST::Ruby::ParenthesesNode
          if (body = node.body).is_a?(AST::Ruby::StatementsNode)
            *statements, last = body.body
            if last
              value_node, last = rewrite_condition_node(var_name, last)
              return [
                value_node,
                AST::Ruby::ParenthesesNode.new(
                  body: AST::Ruby::StatementsNode.new(
                    body: [*statements, last],
                    annotations: body.annotations,
                    location: body.location
                  ),
                  flags: node.flags,
                  location: node.location
                )
              ]
            end
          end

          [node, read_variable_node(var_name, node)]
        else
          [node, read_variable_node(var_name, node)]
        end
      end

      def self.read_variable_node(var_name, node)
        AST::Ruby::LocalVariableReadNode.new(
          name: var_name,
          location: AST::Ruby::Node::Location.new(expression: node.location.expression)
        )
      end

      def propagate_value_node_type(env)
        if value_node
          if initial_constr.typing.method_calls[value_node].is_a?(MethodCall::Typed)
            if env[value_node]
              logic.refine_pure_call(env, value_node, env[var_name] || raise)
            end
          end
        end
      end
    end
  end
end
