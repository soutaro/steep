require_relative "test_helper"

class ASTRubyNodeTest < Minitest::Test
  include TestHelper

  Ruby = Steep::AST::Ruby

  # Returns a location object of `source` in the content of the buffer
  #
  # The content is `a&.foo(1)` by default.
  #
  def loc(source, content = "a&.foo(1)")
    buffer = RBS::Buffer.new(name: Pathname("a.rb"), content: content)
    start_pos = content.index(source) or raise
    RBS::Location.new(buffer, start_pos, start_pos + source.size)
  end

  def lvar_node(name, location: Ruby::Node::Location.new(expression: loc(name.to_s)))
    Ruby::LocalVariableReadNode.new(name: name, location: location)
  end

  def integer_node(value, location: Ruby::Node::Location.new(expression: loc(value.to_s)))
    Ruby::IntegerNode.new(value: value, location: location)
  end

  def arguments_node(*arguments, location: Ruby::Node::Location.new(expression: loc("1")))
    Ruby::ArgumentsNode.new(arguments: arguments, location: location)
  end

  # Returns the node of `a&.foo(1)`
  #
  def call_node(receiver: lvar_node(:a), name: :foo, arguments: arguments_node(integer_node(1)), flags: Ruby::CallNodeFlags::SAFE_NAVIGATION, content: "a&.foo(1)")
    Ruby::CallNode.new(
      receiver: receiver,
      name: name,
      arguments: arguments,
      block: nil,
      flags: flags,
      location: Ruby::CallNode::Location.new(
        expression: loc("a&.foo(1)", content),
        call_operator: loc("&.", content),
        message: loc("foo", content),
        opening: loc("(", content),
        closing: loc(")", content),
        equal: nil
      )
    )
  end

  def test_fields
    node = call_node()

    assert_equal :foo, node.name
    assert_instance_of Ruby::LocalVariableReadNode, node.receiver
    assert_instance_of Ruby::ArgumentsNode, node.arguments
    assert_nil node.block
  end

  def test_location
    node = call_node()

    assert_instance_of Ruby::CallNode::Location, node.location
    assert_equal "a&.foo(1)", node.location.expression.source
    assert_equal "&.", node.location.call_operator&.source
    assert_equal "foo", node.location.message&.source
    assert_equal "(", node.location.opening&.source
    assert_equal ")", node.location.closing&.source
    assert_nil node.location.equal

    # A node without locations other than `expression` shares the `Location` class
    assert_instance_of Ruby::Node::Location, lvar_node(:a).location
    assert_equal "a", lvar_node(:a).location.expression.source
  end

  def test_type
    assert_equal :call_node, call_node().type
    assert_equal :local_variable_read_node, lvar_node(:a).type
  end

  def test_type__prism
    classes = Ruby::Node.subclasses
    refute_empty classes

    classes.each do |klass|
      name = klass.name&.split("::")&.last or raise
      next unless Prism.const_defined?(name)

      assert_equal Prism.const_get(name).type, klass.allocate.type
    end
  end

  def test_flags
    node = call_node()

    assert_predicate node, :safe_navigation?
    refute_predicate node, :variable_call?
    refute_predicate node, :attribute_write?
    refute_predicate node, :ignore_visibility?
    assert_equal [:safe_navigation], node.flag_names

    node = call_node(flags: Ruby::CallNodeFlags::ATTRIBUTE_WRITE | Ruby::CallNodeFlags::IGNORE_VISIBILITY)

    refute_predicate node, :safe_navigation?
    assert_predicate node, :attribute_write?
    assert_predicate node, :ignore_visibility?
    assert_equal [:attribute_write, :ignore_visibility], node.flag_names

    assert_equal [], lvar_node(:a).flag_names
  end

  def test_flags__default
    node = Ruby::RangeNode.new(
      left: integer_node(1),
      right: nil,
      location: Ruby::RangeNode::Location.new(expression: loc("1..", "1.."), operator: loc("..", "1.."))
    )

    refute_predicate node, :exclude_end?
    assert_equal [], node.flag_names
  end

  def test_each_child_node
    node = call_node()

    assert_equal [node.receiver, node.arguments], node.each_child_node.to_a
    assert_equal [node.receiver, node.arguments], node.child_nodes

    yielded = [] #: Array[Steep::AST::Ruby::Node]
    node.each_child_node { yielded << _1 }
    assert_equal [node.receiver, node.arguments], yielded

    # Nodes in an array
    assert_equal [:integer_node, :integer_node], arguments_node(integer_node(1), integer_node(1)).child_nodes.map(&:type)

    # A node without child nodes
    assert_equal [], lvar_node(:a).child_nodes
  end

  def test_equality
    node = call_node()

    # The locations are ignored
    assert_equal node, call_node(content: "x = 1\na&.foo(1)")
    assert_operator node, :eql?, call_node(content: "x = 1\na&.foo(1)")
    assert_equal node.hash, call_node(content: "x = 1\na&.foo(1)").hash

    # The fields, the child nodes, and the flags are compared
    refute_equal node, call_node(name: :bar)
    refute_equal node, call_node(receiver: lvar_node(:foo))
    refute_equal node, call_node(arguments: nil)
    refute_equal node, call_node(flags: 0)

    # Nodes of different classes are different
    refute_equal lvar_node(:a), Ruby::InstanceVariableReadNode.new(name: :a, location: Ruby::Node::Location.new(expression: loc("a")))
    refute_equal lvar_node(:a), :a
  end

  def test_equality__hash_key
    hash = { call_node() => 1 }

    assert_equal 1, hash[call_node(content: "x = 1\na&.foo(1)")]
    assert_nil hash[call_node(flags: 0)]
    assert_nil hash[call_node(name: :bar)]
  end

  def test_equality__annotations
    statements = ->(annotations) do
      Ruby::StatementsNode.new(
        body: [lvar_node(:a)],
        annotations: annotations,
        location: Ruby::StatementsNode::Location.new(expression: loc("a"), region: loc("a&.foo(1)"))
      )
    end

    annotation = Steep::AST::Annotation::Dynamic.new(names: [])

    assert_equal [annotation], statements[[annotation]].annotations
    assert_equal statements[[]], statements[[annotation]]
    assert_equal statements[[]].hash, statements[[annotation]].hash
  end

  def test_deconstruct_keys
    node = call_node()

    assert_equal(
      { receiver: node.receiver, name: :foo, arguments: node.arguments, block: nil, location: node.location },
      node.deconstruct_keys(nil)
    )
  end

  def test_inspect
    assert_equal "(local_variable_read_node name=:a)", lvar_node(:a).inspect
    assert_equal(
      "(call_node flags=[:safe_navigation] receiver=(local_variable_read_node name=:a) name=:foo arguments=(arguments_node arguments=[(integer_node value=1)]) block=nil)",
      call_node().inspect
    )
  end

  def test_steep_nodes
    assertion = Steep::AST::Node::TypeAssertion.new(loc(": String", "a #: String"))
    node = Ruby::TypeAssertionNode.new(
      expression: lvar_node(:a),
      assertion: assertion,
      location: Ruby::Node::Location.new(expression: loc("a #: String", "a #: String"))
    )

    assert_equal :type_assertion_node, node.type
    assert_same assertion, node.assertion
    assert_equal [node.expression], node.child_nodes
    assert_equal "a #: String", node.location.expression.source
  end
end
