require_relative "test_helper"

class MultipleAssignmentTest < Minitest::Test
  include TestHelper
  include FactoryHelper
  include SubtypingHelper

  include Steep

  MultipleAssignment = TypeInference::MultipleAssignment
  TypeEnv = TypeInference::TypeEnv
  ConstantEnv = TypeInference::ConstantEnv

  # Returns the node of the target of the assignment to local variable
  def target(name)
    AST::Ruby::LocalVariableTargetNode.new(name: name, location: nil)
  end

  # Returns the node of the target with `*`
  def splat_target(name)
    AST::Ruby::SplatNode.new(expression: target(name), location: nil)
  end

  def constant_env(context: nil)
    ConstantEnv.new(
      factory: factory,
      context: context,
      resolver: RBS::Resolver::ConstantResolver.new(builder: factory.definition_builder)
    )
  end

  def test_tuple_assignment
    with_checker do
      source = parse_ruby("a, *b, c = _")
      node = dig(source.node, 0)

      masgn = MultipleAssignment.new()
      asgns = masgn.expand(node, parse_type("[::Integer, ::String, ::Symbol]"), false)

      assert_equal(
        MultipleAssignment::Assignments.new(
          rhs_type: parse_type("[::Integer, ::String, ::Symbol]"),
          optional: false,
          leading_assignments: [[target(:a), parse_type("::Integer")]],
          trailing_assignments: [[target(:c), parse_type("::Symbol")]],
          splat_assignment: [splat_target(:b), parse_type("[::String]")]
        ),
        asgns
      )
    end
  end

  def test_tuple_assignment_optional
    with_checker do
      source = parse_ruby("a, *b, c = _")
      node = dig(source.node, 0)

      masgn = MultipleAssignment.new()
      asgns = masgn.expand(node, parse_type("[::Integer, ::String, ::Symbol]"), true)

      assert_equal(
        MultipleAssignment::Assignments.new(
          rhs_type: parse_type("[::Integer, ::String, ::Symbol]"),
          optional: true,
          leading_assignments: [[target(:a), parse_type("::Integer")]],
          trailing_assignments: [[target(:c), parse_type("::Symbol")]],
          splat_assignment: [splat_target(:b), parse_type("[::String]")]
        ),
        asgns
      )
    end
  end

  def test_array_assignment
    with_checker do
      source = parse_ruby("a, *b, c = _")
      node = dig(source.node, 0)

      masgn = MultipleAssignment.new()
      asgns = masgn.expand(node, parse_type("::Array[::Integer]"), false)

      assert_equal(
        MultipleAssignment::Assignments.new(
          rhs_type: parse_type("::Array[::Integer]"),
          optional: false,
          leading_assignments: [[target(:a), parse_type("::Integer?")]],
          trailing_assignments: [[target(:c), parse_type("::Integer?")]],
          splat_assignment: [splat_target(:b), parse_type("::Array[::Integer]")]
        ),
        asgns
      )
    end
  end

  def test_array_assignment_optional
    with_checker do
      source = parse_ruby("a, *b, c = _")
      node = dig(source.node, 0)

      masgn = MultipleAssignment.new()
      asgns = masgn.expand(node, parse_type("::Array[::Integer]"), true)

      assert_equal(
        MultipleAssignment::Assignments.new(
          rhs_type: parse_type("::Array[::Integer]"),
          optional: true,
          leading_assignments: [[target(:a), parse_type("::Integer?")]],
          trailing_assignments: [[target(:c), parse_type("::Integer?")]],
          splat_assignment: [splat_target(:b), parse_type("::Array[::Integer]")]
        ),
        asgns
      )
    end
  end

  def test_hint_for_mlhs
    with_checker do
      masgn = MultipleAssignment.new()

      masgn.hint_for_mlhs(
        dig(parse_ruby("a, b = _").node, 0),
        TypeEnv.new(constant_env)
      ).tap do |hint|
        assert_equal parse_type("[untyped, untyped]"), hint
      end

      masgn.hint_for_mlhs(
        dig(parse_ruby("a, b, *c = _").node, 0),
        TypeEnv.new(constant_env)
      ).tap do |hint|
        assert_nil hint
      end

      masgn.hint_for_mlhs(
        dig(parse_ruby("a, (b, c) = _").node, 0),
        TypeEnv.new(constant_env)
      ).tap do |hint|
        assert_equal parse_type("[untyped, [untyped, untyped]]"), hint
      end

      masgn.hint_for_mlhs(
        dig(parse_ruby("a, @b, $c = _").node, 0),
        TypeEnv.new(constant_env)
          .assign_local_variables({ a: parse_type("::String") })
          .update(instance_variable_types: { :"@b" => parse_type("::Symbol") }, global_types: { :"$c" => parse_type("::Integer") })
      ).tap do |hint|
        assert_equal parse_type("[::String, ::Symbol, ::Integer]"), hint
      end
    end
  end
end
