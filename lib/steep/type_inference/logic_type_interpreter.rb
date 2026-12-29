module Steep
  module TypeInference
    class LogicTypeInterpreter
      class Result < Struct.new(:env, :type, :unreachable, keyword_init: true)
        def update_env
          env = yield()
          Result.new(type: type, env: env, unreachable: unreachable)
        end

        def update_type
          Result.new(type: yield, env: env, unreachable: unreachable)
        end

        def unreachable!
          self.unreachable = true
          self
        end
      end

      class RecordDiscriminant < Struct.new(:name, :entries, :nominal, keyword_init: true)
      end

      attr_reader :subtyping
      attr_reader :typing
      attr_reader :config

      def initialize(subtyping:, typing:, config:)
        @subtyping = subtyping
        @typing = typing
        @config = config
      end

      def factory
        subtyping.factory
      end

      def guess_type_from_method(node)
        if node.type == :send
          method = node.children[1]
          case method
          when :is_a?, :kind_of?, :instance_of?
            AST::Types::Logic::ReceiverIsArg.instance
          when :nil?
            AST::Types::Logic::ReceiverIsNil.instance
          when :!
            AST::Types::Logic::Not.instance
          when :===
            AST::Types::Logic::ArgIsReceiver.instance
          end
        end
      end

      TRUE = AST::Types::Literal.new(value: true)
      FALSE = AST::Types::Literal.new(value: false)
      BOOL = AST::Types::Boolean.instance
      BOT = AST::Types::Bot.instance
      UNTYPED = AST::Types::Any.instance

      # The fixnum range of 32 bit platforms, the conservative bound for integers
      # that are guaranteed to be interned on any platform
      FIXNUM_RANGE = (-(2**30)..(2**30 - 1)) #: Range[Integer]

      def eval(env:, node:)
        evaluate_node(env: env, node: node)
      end

      def evaluate_node(env:, node:, type: typing.type_of(node: node))
        if type.is_a?(AST::Types::Logic::Env)
          truthy_env = type.truthy
          falsy_env = type.falsy

          truthy_type, falsy_type = factory.partition_union(type.type)

          return [
            Result.new(env: truthy_env, type: truthy_type || TRUE, unreachable: !truthy_type),
            Result.new(env: falsy_env, type: falsy_type || FALSE, unreachable: !falsy_type)
          ]
        end

        if type.is_a?(AST::Types::Bot)
          return [
            Result.new(env: env, type: type, unreachable: true),
            Result.new(env: env, type: type, unreachable: true),
          ]
        end

        if type.is_a?(AST::Types::Var)
          type = config.upper_bound(type.name) || type
        end

        case node.type
        when :lvar
          name = node.children[0]
          truthy_type, falsy_type = factory.partition_union(type)

          truthy_result =
            if truthy_type
              Result.new(type: truthy_type, env: env.refine_types(local_variable_types: { name => truthy_type }), unreachable: false)
            else
              Result.new(type: type, env: env, unreachable: true)
            end

          falsy_result =
            if falsy_type
              Result.new(type: falsy_type, env: env.refine_types(local_variable_types: { name => falsy_type }), unreachable: false)
            else
              Result.new(type: type, env: env, unreachable: true)
            end

          return [truthy_result, falsy_result]

        when :lvasgn
          name, rhs = node.children
          if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
            return [
              Result.new(type: type, env: env, unreachable: false),
              Result.new(type: type, env: env, unreachable: false)
            ]
          end

          truthy_result, falsy_result = evaluate_node(env: env, node: rhs)

          return [
            truthy_result.update_env { evaluate_assignment(node, truthy_result.env, truthy_result.type) },
            falsy_result.update_env { evaluate_assignment(node, falsy_result.env, falsy_result.type) }
          ]

        when :masgn
          _, rhs = node.children
          truthy_result, falsy_result = evaluate_node(env: env, node: rhs)

          return [
            truthy_result.update_env { evaluate_assignment(node, truthy_result.env, truthy_result.type) },
            falsy_result.update_env { evaluate_assignment(node, falsy_result.env, falsy_result.type) }
          ]

        when :begin
          last_node = node.children.last or raise
          return evaluate_node(env: env, node: last_node)

        when :csend
          if type.is_a?(AST::Types::Any)
            type = guess_type_from_method(node) || type
          end

          receiver, _, *arguments = node.children
          receiver_type = typing.type_of(node: receiver)

          truthy_receiver, falsy_receiver = evaluate_node(env: env, node: receiver)
          truthy_type, _ = factory.partition_union(type)

          # The truthy result means the receiver is not `nil`, so the method is called as a regular send
          regular_send = node.updated(:send)
          truthy_env = truthy_receiver.env
          if (call, _ = env.pure_method_calls[node]) && !truthy_env[regular_send]
            truthy_env = truthy_env.add_pure_call(regular_send, call, nil)
          end

          truthy_result, falsy_result = evaluate_node(
            env: truthy_env,
            node: regular_send,
            type: truthy_type || type
          )
          truthy_result.unreachable! if truthy_receiver.unreachable

          falsy_result = Result.new(
            env: env.join(falsy_receiver.env, falsy_result.env),
            unreachable: falsy_result.unreachable && falsy_receiver.unreachable,
            type: falsy_result.type
          )

          return [truthy_result, falsy_result]

        when :send
          if type.is_a?(AST::Types::Any)
            type = guess_type_from_method(node) || type
          end

          case type
          when AST::Types::Logic::Base
            receiver, method, *arguments = node.children
            if (truthy_result, falsy_result = evaluate_method_call(env: env, type: type, receiver: receiver, method: method, arguments: arguments))
              return [truthy_result, falsy_result]
            end
          else
            receiver, *_ = node.children
            receiver_type = typing.type_of(node: receiver) if receiver

            if env[receiver] && receiver_type.is_a?(AST::Types::Union)
              result = evaluate_union_method_call(node: node, type: type, env: env, receiver: receiver, receiver_type: receiver_type)
              if result
                truthy_result = result[0] unless result[0].unreachable
                falsy_result = result[1] unless result[1].unreachable
              end
            end

            truthy_result ||= Result.new(type: type, env: env, unreachable: false)
            falsy_result ||= Result.new(type: type, env: env, unreachable: false)

            truthy_type, falsy_type = factory.partition_union(type)

            if truthy_type
              truthy_result = truthy_result.update_type { truthy_type }
            else
              truthy_result = truthy_result.update_type { BOT }.unreachable!
            end

            if falsy_type
              falsy_result = falsy_result.update_type { falsy_type }
            else
              falsy_result = falsy_result.update_type { BOT }.unreachable!
            end

            if truthy_result.env[node] && falsy_result.env[node]
              if truthy_type
                truthy_result = Result.new(type: truthy_type, env: refine_pure_call(truthy_result.env, node, truthy_type), unreachable: false)
              end

              if falsy_type
                falsy_result = Result.new(type: falsy_type, env: refine_pure_call(falsy_result.env, node, falsy_type), unreachable: false)
              end
            end

            return [truthy_result, falsy_result]
          end
        end

        truthy_type, falsy_type = factory.partition_union(type)
        return [
          Result.new(type: truthy_type || BOT, env: env, unreachable: truthy_type.nil?),
          Result.new(type: falsy_type || BOT, env: env, unreachable: falsy_type.nil?)
        ]
      end

      def evaluate_assignment(assignment_node, env, rhs_type)
        case assignment_node.type
        when :lvasgn
          name, _ = assignment_node.children
          if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
            env
          else
            env.refine_types(local_variable_types: { name => rhs_type })
          end
        when :masgn
          lhs, _ = assignment_node.children

          masgn = MultipleAssignment.new()
          assignments = masgn.expand(lhs, rhs_type, false)
          unless assignments
            rhs_type_converted = try_convert(rhs_type, :to_ary)
            rhs_type_converted ||= try_convert(rhs_type, :to_a)
            rhs_type_converted ||= AST::Types::Tuple.new(types: [rhs_type])
            assignments = masgn.expand(lhs, rhs_type_converted, false)
          end

          unless assignments
            raise "Multiple assignment rhs doesn't look correct: #{rhs_type.to_s} (#{assignment_node.location.expression&.source_line})"
          end

          assignments.each do |pair|
            node, type = pair
            env = evaluate_assignment(node, env, type)
          end

          env
        else
          env
        end
      end

      def refine_node_type(env:, node:, truthy_type:, falsy_type:)
        case node.type
        when :lvar
          name = node.children[0]

          if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
            [env, env]
          else
            truthy_env = env.refine_types(local_variable_types: { name => truthy_type })
            falsy_env = env.refine_types(local_variable_types: { name => falsy_type })

            if call_node = env.local_variable_alias(name)
              # Narrows the receiver of the call too, like `frame` of `type = frame[:type]`
              truthy_env, _ = refine_node_type(env: truthy_env, node: call_node, truthy_type: truthy_type, falsy_type: falsy_type)
              _, falsy_env = refine_node_type(env: falsy_env, node: call_node, truthy_type: truthy_type, falsy_type: falsy_type)
            end

            [truthy_env, falsy_env]
          end

        when :lvasgn
          name, rhs = node.children

          truthy_env, falsy_env = refine_node_type(env: env, node: rhs, truthy_type: truthy_type, falsy_type: falsy_type)

          if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
            [truthy_env, falsy_env]
          else
            [
              truthy_env.refine_types(local_variable_types: { name => truthy_type }),
              falsy_env.refine_types(local_variable_types: { name => falsy_type })
            ]
          end

        when :send
          if env[node]
            discriminant = record_discriminant(env, node)
            [
              refine_pure_call(env, node, truthy_type, discriminant),
              refine_pure_call(env, node, falsy_type, discriminant)
            ]
          else
            [env, env]
          end
        when :begin
          last_node = node.children.last or raise
          refine_node_type(env: env, node: last_node, truthy_type: truthy_type, falsy_type: falsy_type)
        else
          [env, env]
        end
      end

      def evaluate_method_call(env:, type:, receiver:, method:, arguments:)
        case type
        when AST::Types::Logic::ReceiverIsNil
          if receiver && arguments.size.zero?
            receiver_type = typing.type_of(node: receiver)
            unwrap = factory.unwrap_optional(receiver_type)
            truthy_receiver = AST::Builtin.nil_type
            falsy_receiver = unwrap || receiver_type

            truthy_env, falsy_env = refine_node_type(
              env: env,
              node: receiver,
              truthy_type: truthy_receiver,
              falsy_type: falsy_receiver
            )

            truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
            truthy_result.unreachable! if no_subtyping?(sub_type: AST::Builtin.nil_type, super_type: receiver_type)

            falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
            falsy_result.unreachable! unless unwrap

            [truthy_result, falsy_result]
          end

        when AST::Types::Logic::ReceiverIsArg
          if receiver && (arg = arguments[0])
            receiver_type = typing.type_of(node: receiver)
            arg_type = factory.deep_expand_alias(typing.type_of(node: arg))

            if arg_type.is_a?(AST::Types::Name::Singleton)
              truthy_type, falsy_type = type_case_select(receiver_type, arg_type.name)
              truthy_env, falsy_env = refine_node_type(
                env: env,
                node: receiver,
                truthy_type: truthy_type || factory.instance_type(arg_type.name),
                falsy_type: falsy_type || UNTYPED
              )

              truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
              truthy_result.unreachable! unless truthy_type

              falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
              falsy_result.unreachable! unless falsy_type

              [truthy_result, falsy_result]
            end
          end

        when AST::Types::Logic::ReceiverEqualsArg, AST::Types::Logic::ReceiverIdenticalToArg
          identity = type.is_a?(AST::Types::Logic::ReceiverIdenticalToArg)

          if receiver && (arg = arguments[0]) && (results = evaluate_tuple_size_equality(env: env, receiver: receiver, arg: arg))
            results
          elsif receiver && (arg = arguments[0])
            receiver_type = typing.type_of(node: receiver)

            if (truthy_types, falsy_types = literal_var_type_case_select(arg, receiver_type, for_receiver: true, identity: identity))
              # Handle literal equality: receiver == literal_value
              truthy_env, falsy_env = refine_node_type(
                env: env,
                node: receiver,
                truthy_type: truthy_types.empty? ? BOT : AST::Types::Union.build(types: truthy_types),
                falsy_type: falsy_types.empty? ? BOT : AST::Types::Union.build(types: falsy_types)
              )

              truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
              truthy_result.unreachable! if truthy_types.empty?

              falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
              falsy_result.unreachable! if falsy_types.empty?

              [truthy_result, falsy_result]
            end
          end

        when AST::Types::Logic::ArgIsReceiver
          if receiver && (arg = arguments[0])
            receiver_type = factory.deep_expand_alias(typing.type_of(node: receiver))
            arg_type = typing.type_of(node: arg)

            if receiver_type.is_a?(AST::Types::Name::Singleton)
              truthy_type, falsy_type = type_case_select(arg_type, receiver_type.name)
              truthy_env, falsy_env = refine_node_type(
                env: env,
                node: arg,
                truthy_type: truthy_type || factory.instance_type(receiver_type.name),
                falsy_type: falsy_type || UNTYPED
              )

              truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
              truthy_result.unreachable! unless truthy_type

              falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
              falsy_result.unreachable! unless falsy_type

              [truthy_result, falsy_result]
            end
          end
        when AST::Types::Logic::ArgEqualsReceiver
          if receiver && (arg = arguments[0])
            arg_type = factory.expand_alias(typing.type_of(node: arg))
            if (truthy_types, falsy_types = literal_var_type_case_select(receiver, arg_type))
              truthy_env, falsy_env = refine_node_type(
                env: env,
                node: arg,
                truthy_type: truthy_types.empty? ? BOT : AST::Types::Union.build(types: truthy_types),
                falsy_type: falsy_types.empty? ? BOT : AST::Types::Union.build(types: falsy_types)
              )

              truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
              truthy_result.unreachable! if truthy_types.empty?

              falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
              falsy_result.unreachable! if falsy_types.empty?

              [truthy_result, falsy_result]
            end
          end

        when AST::Types::Logic::ArgIsAncestor
          if receiver && (arg = arguments[0])
            receiver_type = typing.type_of(node: receiver)
            arg_type = factory.deep_expand_alias(typing.type_of(node: arg))

            if arg_type.is_a?(AST::Types::Name::Singleton)
              truthy_type = arg_type
              falsy_type = receiver_type
              truthy_env, falsy_env = refine_node_type(
                env: env,
                node: receiver,
                truthy_type: truthy_type,
                falsy_type: falsy_type
              )

              truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: false)
              truthy_result.unreachable! unless truthy_type

              falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: false)
              falsy_result.unreachable! unless falsy_type

              if (object = class_call_receiver(receiver))
                # `object.class < Klass` narrows `object` as `object.is_a?(Klass)` does
                truthy_object, falsy_object = class_comparison_select(typing.type_of(node: object), arg_type.name, strict: method == :<)

                truthy_env, _ = refine_node_type(env: truthy_result.env, node: object, truthy_type: truthy_object || BOT, falsy_type: BOT)
                _, falsy_env = refine_node_type(env: falsy_result.env, node: object, truthy_type: BOT, falsy_type: falsy_object || BOT)

                truthy_result = Result.new(type: TRUE, env: truthy_env, unreachable: truthy_object.nil?)
                falsy_result = Result.new(type: FALSE, env: falsy_env, unreachable: falsy_object.nil?)
              end

              [truthy_result, falsy_result]
            end
          end

        when AST::Types::Logic::Not
          if receiver
            truthy_result, falsy_result = evaluate_node(env: env, node: receiver)
            [
              falsy_result.update_type { TRUE },
              truthy_result.update_type { FALSE }
            ]
          end
        end
      end

      # Narrows a local variable typed as a union of tuples (or arrays) by its size, with `lvar.size == n` or `lvar.length == n`
      #
      # Tuples are kept in the truthy branch if they have `n` elements, and in the falsy branch otherwise. Arrays are kept in both.
      #
      def evaluate_tuple_size_equality(env:, receiver:, arg:)
        return unless receiver.type == :send && arg.type == :int

        var_node, method, *rest = receiver.children
        return unless (method == :size || method == :length) && rest.empty? && var_node&.type == :lvar

        name = var_node.children[0] #: Symbol
        return if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
        size = arg.children[0] #: Integer
        members = union_members(env[name]) or return

        truthy_types = [] #: Array[AST::Types::t]
        falsy_types = [] #: Array[AST::Types::t]

        members.each do |member|
          tuple = factory.deep_expand_alias(member)

          if tuple.is_a?(AST::Types::Tuple)
            (tuple.types.size == size ? truthy_types : falsy_types) << member
          else
            truthy_types << member
            falsy_types << member
          end
        end

        return if truthy_types.size == members.size && falsy_types.size == members.size

        truthy_env = env.narrow_types(local_variable_types: { name => truthy_types.empty? ? BOT : AST::Types::Union.build(types: truthy_types) })
        falsy_env = env.narrow_types(local_variable_types: { name => falsy_types.empty? ? BOT : AST::Types::Union.build(types: falsy_types) })

        [
          Result.new(type: TRUE, env: truthy_env, unreachable: truthy_types.empty?),
          Result.new(type: FALSE, env: falsy_env, unreachable: falsy_types.empty?)
        ]
      end

      def evaluate_union_method_call(node:, type:, env:, receiver:, receiver_type:)
        call_type = typing.call_of(node: node) rescue nil
        return unless call_type.is_a?(Steep::TypeInference::MethodCall::Typed)

        truthy_types = [] #: Array[AST::Types::t]
        falsy_types = [] #: Array[AST::Types::t]

        receiver_type.types.each do |type|
          if shape = subtyping.builder.shape(type, config)
            method = shape.methods[call_type.method_name] or raise
            method_type = method.method_types.find do |method_type|
              call_type.method_decls.any? {|decl| factory.method_type(decl.method_type) == method_type }
            end
            if method_type
              return_type = method_type.type.return_type
              truthy, falsy = factory.partition_union(return_type)
              truthy_types << type if truthy
              falsy_types << type if falsy
              next
            end
          end

          truthy_types << type
          falsy_types << type
        end

        truthy_type = truthy_types.empty? ? BOT : AST::Types::Union.build(types: truthy_types)
        falsy_type = falsy_types.empty? ? BOT : AST::Types::Union.build(types: falsy_types)

        truthy_env, falsy_env = refine_node_type(
          env: env,
          node: receiver,
          truthy_type: truthy_type,
          falsy_type: falsy_type
        )

        return [
          Result.new(type: type, env: truthy_env, unreachable: truthy_type.nil?),
          Result.new(type: type, env: falsy_env, unreachable: falsy_type.nil?)
        ]
      end

      def refine_pure_call(env, node, type, discriminant = record_discriminant(env, node))
        lvar_types = {} #: Hash[Symbol, AST::Types::t]
        if discriminant && (narrowed = narrow_record_receiver(discriminant, type))
          lvar_types[discriminant.name] = narrowed
        end
        env.narrow_types(local_variable_types: lvar_types, pure_call_types: { node => type })
      end

      # Not expanded inside `narrow_record_receiver` because that would repeat the same expansion for each of the truthy and falsy branches.
      def record_discriminant(env, node)
        tuple_discriminant(env, node) || record_discriminant0(env, node)
      end

      # Narrows a union of tuples (and arrays) through one of its elements, like `args.first` or `args[1]`.
      def tuple_discriminant(env, node)
        receiver, method, *args = node.children
        return unless receiver&.type == :lvar

        index =
          case
          when method == :first && args.empty?
            0
          when method == :last && args.empty?
            -1
          when method == :[] && args.size == 1 && args[0].type == :int
            args[0].children[0]
          end
        return unless index.is_a?(Integer)

        name = receiver.children[0] #: Symbol
        return if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
        members = union_members(env[name]) or return

        entries = members.map do |member|
          [member, tuple_element_types(member, index)] #: [AST::Types::t, Array[AST::Types::t]?]
        end

        RecordDiscriminant.new(name: name, entries: entries, nominal: true)
      end

      def tuple_element_types(member, index)
        expanded = factory.deep_expand_alias(member)

        types =
          case
          when expanded.is_a?(AST::Types::Tuple)
            [expanded.types[index] || AST::Builtin.nil_type]
          when expanded.is_a?(AST::Types::Name::Instance) && expanded.name == AST::Builtin::Array.module_name
            [expanded.args[0] || AST::Builtin.any_type, AST::Builtin.nil_type]
          else
            return
          end

        types = types.flat_map {|type| factory.flatten_union(factory.deep_expand_alias(type) || type) }
        types if types.all? {|type| disjoint_comparable?(type) }
      end

      # Literals, `nil`, and instances of classes can be compared to tell if they are disjoint.
      # Modules and interfaces cannot, because a value may be an instance of any class that includes or satisfies them.
      def disjoint_comparable?(type)
        case type
        when AST::Types::Literal, AST::Types::Nil
          true
        when AST::Types::Name::Instance
          subtyping.factory.env.class_entry(type.name) ? true : false
        else
          false
        end
      end

      def record_discriminant0(env, node)
        receiver, method, key_node, *rest = node.children
        return unless method == :[] && rest.empty? && receiver&.type == :lvar
        return unless key_node && (key_node.type == :sym || key_node.type == :str)

        name = receiver.children[0] #: Symbol
        key = key_node.children[0] #: Symbol | String
        return if TypeConstruction::SPECIAL_LVAR_NAMES.include?(name)
        members = union_members(env[name]) or return

        entries = members.map do |member|
          [member, discriminant_key_types(member, key)] #: [AST::Types::t, Array[AST::Types::t]?]
        end

        RecordDiscriminant.new(name: name, entries: entries)
      end

      def discriminant_key_types(member, key)
        record = factory.deep_expand_alias(member)
        return unless record.is_a?(AST::Types::Record) && record.elements.key?(key)

        key_type = record.elements.fetch(key)
        key_types = factory.flatten_union(factory.deep_expand_alias(key_type) || key_type)
        # Dropping members whose discriminant is non-literal (e.g. `String`) would wrongly exclude values that may still match.
        return unless key_types.all? {|t| t.is_a?(AST::Types::Literal) || t.is_a?(AST::Types::Nil) }

        key_types |= [AST::Builtin.nil_type] if record.optional?(key)
        key_types
      end

      def narrow_record_receiver(discriminant, type)
        return BOT if type.is_a?(AST::Types::Bot)

        type_expanded = factory.flatten_union(factory.deep_expand_alias(type) || type)

        if discriminant.nominal
          return unless type_expanded.all? {|t| disjoint_comparable?(t) }
        end

        kept = discriminant.entries.select do |_, key_types|
          key_types.nil? || !disjoint?(key_types, type_expanded)
        end

        return if kept.size == discriminant.entries.size
        kept.empty? ? BOT : AST::Types::Union.build(types: kept.map(&:first))
      end

      def union_members(type, visited = Set.new)
        case type
        when AST::Types::Union
          type.types.flat_map {|member| union_members(member, visited) || [member] }
        when AST::Types::Name::Alias
          return if visited.include?(type.name)
          union_members(factory.expand_alias(type), visited | [type.name])
        end
      end

      def disjoint?(key_types, type_expanded)
        key_types.product(type_expanded).none? do |k, t|
          subtyping?(sub_type: k, super_type: t) || subtyping?(sub_type: t, super_type: k)
        end
      end

      def decompose_value(node)
        case node.type
        when :lvar
          [node, Set[node.children[0]]]
        when :masgn
          _, rhs = node.children
          decompose_value(rhs)
        when :lvasgn
          var, rhs = node.children
          val, vars = decompose_value(rhs)
          [val, vars + [var]]
        when :begin
          decompose_value(node.children.last)
        when :and
          left, right = node.children
          _, left_vars = decompose_value(left)
          val, right_vars = decompose_value(right)
          [val, left_vars + right_vars]
        else
          [node, Set[]]
        end
      end

      def literal_var_type_case_select(value_node, arg_type, for_receiver: false, identity: false)
        case arg_type
        when AST::Types::Union
          # @type var truthy_types: Array[AST::Types::t]
          truthy_types = []
          # @type var falsy_types: Array[AST::Types::t]
          falsy_types = []

          arg_type.types.each do |type|
            if (ts, fs = literal_var_type_case_select(value_node, type, for_receiver: for_receiver, identity: identity))
              truthy_types.push(*ts)
              falsy_types.push(*fs)
            else
              return
            end
          end

          [truthy_types, falsy_types]
        when AST::Types::Boolean
          [[arg_type], [arg_type]]
        when AST::Types::Top, AST::Types::Any
          [[arg_type], [arg_type]]
        else
          types = [arg_type]

          case value_node.type
          when :nil
            types.partition do |type|
              type.is_a?(AST::Types::Nil) || AST::Builtin::NilClass.instance_type?(type)
            end
          when :true
            types.partition do |type|
              AST::Builtin::TrueClass.instance_type?(type) ||
                (type.is_a?(AST::Types::Literal) && type.value == true)
            end
          when :false
            types.partition do |type|
              AST::Builtin::FalseClass.instance_type?(type) ||
                (type.is_a?(AST::Types::Literal) && type.value == false)
            end
          when :int, :str, :sym
            # @type var pairs: [Array[AST::Types::t], Array[AST::Types::t]]
            pairs = [[], []]

            types.each_with_object(pairs) do |type, pair|
              true_types, false_types = pair

              case
              when type.is_a?(AST::Types::Literal)
                if type.value == value_node.children[0]
                  true_types << type
                  # For `equal?`, equal values may be distinct objects (String and
                  # non-fixnum Integer literals aren't interned), so a falsy result
                  # doesn't rule out the matched literal type.
                  false_types << type if identity && !interned_literal?(value_node)
                else
                  false_types << type
                end
              else
                # For `==`, narrow only when the literal can be a value of `type`.
                # e.g. `Symbol == :fatal` can be true, but `SomeClass == :fatal` cannot.
                literal_type = AST::Types::Literal.new(value: value_node.children[0])
                if !for_receiver || subtyping?(sub_type: literal_type, super_type: type)
                  true_types << literal_type
                end
                false_types << type
              end
            end
          end
        end
      end

      # Whether the literal node denotes a value for which Ruby guarantees that
      # value equality implies object identity: Symbols, fixnum Integers, `true`,
      # `false`, and `nil` are interned; Strings and non-fixnum Integers are not.
      def interned_literal?(value_node)
        case value_node.type
        when :sym, :true, :false, :nil
          true
        when :int
          int = value_node.children[0] #: Integer
          FIXNUM_RANGE.include?(int)
        else
          false
        end
      end

      # Returns the receiver of `object.class` call
      def class_call_receiver(node)
        if node.type == :send
          object, method, *args = node.children
          if object && method == :class && args.empty?
            object
          end
        end
      end

      def class_comparison_select(type, klass, strict:)
        truthy_types, falsy_types = type_case_select0(type, klass)

        if strict
          # `Klass < Klass` is false, so instances of exactly `Klass` may reach the falsy branch
          instance_type = factory.instance_type(klass)
          truthy_types.each do |ty|
            if direct_instance_type?(ty, instance_type) && falsy_types.none? {|falsy| subtyping?(sub_type: ty, super_type: falsy) }
              falsy_types << ty
            end
          end
        end

        [
          truthy_types.empty? ? nil : AST::Types::Union.build(types: truthy_types),
          falsy_types.empty? ? nil : AST::Types::Union.build(types: falsy_types)
        ]
      end

      # Returns `true` if a direct instance of the class of `instance_type` may have `type`, given that `type` is a subtype of `instance_type`
      #
      # `Integer <: 1` doesn't hold, but the class of `1` is `Integer`.
      # So the types that are more specific than the instance type of their class have to be tested with their class.
      def direct_instance_type?(type, instance_type)
        case type
        when AST::Types::Literal, AST::Types::Proc
          subtyping?(sub_type: instance_type, super_type: type.back_type)
        when AST::Types::Tuple
          subtyping?(sub_type: instance_type, super_type: AST::Builtin::Array.instance_type(fill_untyped: true))
        when AST::Types::Record
          subtyping?(sub_type: instance_type, super_type: AST::Builtin::Hash.instance_type(fill_untyped: true))
        when AST::Types::Intersection
          # Any object can `extend` modules, so only the types that are subtypes of `instance_type` tell something about the class
          type.types.all? do |ty|
            no_subtyping?(sub_type: ty, super_type: instance_type) || direct_instance_type?(ty, instance_type)
          end
        else
          subtyping?(sub_type: instance_type, super_type: type)
        end
      end

      def type_case_select(type, klass)
        truth_types, false_types = type_case_select0(type, klass)

        [
          truth_types.empty? ? nil : AST::Types::Union.build(types: truth_types),
          false_types.empty? ? nil : AST::Types::Union.build(types: false_types)
        ]
      end

      def type_case_select0(type, klass)
        instance_type = factory.instance_type(klass)

        case type
        when AST::Types::Union
          truthy_types = [] # :Array[AST::Types::t]
          falsy_types = [] #: Array[AST::Types::t]

          type.types.each do |ty|
            truths, falses = type_case_select0(ty, klass)

            if truths.empty?
              falsy_types.push(ty)
            else
              truthy_types.push(*truths)
              falsy_types.push(*falses)
            end
          end

          [truthy_types, falsy_types]

        when AST::Types::Name::Alias
          ty = factory.expand_alias(type)
          if ty == type
            [[type], [type]]
          else
            type_case_select0(ty, klass)
          end

        when AST::Types::Any, AST::Types::Top, AST::Types::Var
          [
            [instance_type],
            [type]
          ]

        when AST::Types::Name::Interface
          [
            [instance_type],
            [type]
          ]

        else
          # There are four possible relations between `type` and `instance_type`
          #
          # ```ruby
          # case object      # object: T
          # when K           # K: singleton(K)
          # when ...
          # end
          # ````
          #
          # 1. T <: K && K <: T (T == K, T = Integer, K = Numeric)
          # 2. T <: K           (example: T = Integer, K = Numeric)
          # 3. K <: T           (example: T = Numeric, K = Integer)
          # 4. none of the above (example: T = String, K = Integer)

          if subtyping?(sub_type: type, super_type: instance_type)
            # 1 or 2. Satisfies the condition, no narrowing because `type` is already more specific than/equals to `instance_type`
            [
              [type],
              []
            ]
          else
            if subtyping?(sub_type: instance_type, super_type: type)
              # 3. Satisfied the condition, narrows to `instance_type`, but cannot remove it from *falsy* list
              [
                [instance_type],
                [type]
              ]
            else
              # 4
              [
                [],
                [type]
              ]
            end
          end
        end
      end

      def no_subtyping?(sub_type:, super_type:)
        relation = Subtyping::Relation.new(sub_type: sub_type, super_type: super_type)
        result = subtyping.check(relation, constraints: Subtyping::Constraints.empty, self_type: AST::Types::Self.instance, instance_type: AST::Types::Instance.instance, class_type: AST::Types::Class.instance)

        if result.failure?
          result
        end
      end

      def subtyping?(sub_type:, super_type:)
        !no_subtyping?(sub_type: sub_type, super_type: super_type)
      end

      def try_convert(type, method)
        if shape = subtyping.builder.shape(type, config)
          if entry = shape.methods[method]
            method_type = entry.method_types.find do |method_type|
              method_type.type.params.nil? ||
                method_type.type.params.optional?
            end

            method_type.type.return_type if method_type
          end
        end
      end
    end
  end
end
