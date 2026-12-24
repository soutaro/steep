require_relative "test_helper"

class SourceTest < Minitest::Test
  AST = Steep::AST
  A = Steep::AST::Annotation
  T = Steep::AST::Types
  Namespace = RBS::Namespace

  include TestHelper
  include SubtypingHelper
  include FactoryHelper

  def test_foo
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
module Foo
  class Bar
  end
end
      RBS

      code = <<-EOF
# @type var x1: untyped

module Foo
  # @type var x2: untyped

  class Bar
    # @type instance: String
    # @type module: singleton(String)

    # @type var x3: untyped
    # @type method foo: -> untyped
    def foo
      # @type return: untyped
      # @type var x4: untyped
      self.tap do
        # @type var x5: untyped
        # @type block: Integer
      end
    end

    # @type method bar: () -> untyped
    def bar
    end
  end
end

Foo::Bar.new
      EOF

      source = Steep::Source.parse(code, path: Pathname("foo.rb"), factory: factory)

      # toplevel
      source.annotations(block: source.node,
                         factory: factory,
                         context: nil).yield_self do |annotations|
        assert_any annotations do |a|
          a.is_a?(A::VarType) && a.name == :x1 && a.type == T::Any.new
        end
      end

      # module
      source.annotations(block: dig(source.node, 0),
                         factory: factory,
                         context: [nil, RBS::TypeName.parse("::Foo")]).yield_self do |annotations|
        assert_any annotations do |a|
          a == A::VarType.new(name: :x2, type: T::Any.new)
        end
        assert_nil annotations.instance_type
        assert_nil annotations.module_type
      end

      # class

      source.annotations(block: dig(source.node, 0, :body, 0),
                         factory: factory,
                         context: [nil, RBS::TypeName.parse("::Foo::Bar")]).yield_self do |annotations|
        assert_equal 5, annotations.size
        assert_equal parse_type("::String"), annotations.instance_type
        assert_equal parse_type("singleton(::String)"), annotations.module_type
        assert_equal parse_type("untyped"), annotations.var_type(lvar: :x3)
      end

      # def
      source.annotations(block: dig(source.node, 0, :body, 0, :body, 0),
                         factory: factory,
                         context: [nil, RBS::TypeName.parse("::Foo::Bar")]).yield_self do |annotations|
        assert_equal 2, annotations.size
        assert_equal T::Any.new, annotations.var_type(lvar: :x4)
        assert_equal T::Any.new, annotations.return_type
      end

      # block
      source.annotations(block: dig(source.node, 0, :body, 0, :body, 0, :body, 0, :block),
                         factory: factory,
                         context: [nil, RBS::TypeName.parse("::Foo::Bar")]).yield_self do |annotations|
        assert_equal 2, annotations.size
        assert_equal T::Any.new, annotations.var_type(lvar: :x5)
        assert_equal parse_type("::Integer"), annotations.block_type
      end
    end
  end

  def test_if
    with_factory do |factory|
      code = <<-EOF
if foo
  # @type var x: String
  x + "foo"
else
  # @type var y: Integer
  y + "foo"
end
      EOF
      source = Steep::Source.parse(code, path: Pathname("foo.rb"), factory: factory)

      dig(source.node, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :subsequent).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        refute_nil annotations.var_type(lvar: :y)
      end
    end
  end

  def test_unless
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
unless foo then
  # @type var x: Integer
  x + 1
else
  # @type var y: String
  y + "foo"
end
      EOF

      dig(source.node, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :else_clause).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        refute_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end
    end
  end

  def test_elsif
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
if foo
  # @type var x: String
  x + "foo"
elsif bar
  # @type var y: Integer
  y + "foo"
end
      EOF

      dig(source.node, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :subsequent, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        refute_nil annotations.var_type(lvar: :y)
      end
    end
  end

  def test_postfix_if
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
x + 1 if foo
y + "foo" unless bar
      EOF

      source.annotations(block: source.node, factory: factory, context: nil)
    end
  end

  def test_if_then_else
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
x = if test then 1 else 2 end
      EOF

      source.annotations(block: source.node, factory: factory, context: nil)
    end
  end

  def test_while
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
while foo
  # @type var x: Integer
  x.foo
end
      EOF
      dig(source.node, 0, :predicate).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
      end
    end
  end

  def test_until
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
until foo
  # @type var x: Integer
  x.foo
end
      EOF

      dig(source.node, 0, :predicate).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
      end
    end
  end

  def test_postfix_while_until
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
x + 1 while foo
y + "foo" until bar
      EOF

      source.annotations(block: source.node, factory: factory, context: nil)
    end
  end

  def test_post_while
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
begin
  # @type var x: Integer
  x.foo
x.bar
end while foo()
      EOF

      dig(source.node, 0, :predicate).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
      end
    end
  end

  def test_post_until
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
begin
  # @type var x: Integer
  x.foo
x.bar
end until foo()
      EOF

      dig(source.node, 0, :predicate).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
      end

      dig(source.node, 0, :statements).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
      end
    end
  end

  def test_case
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
case foo
when bar
  # @type var x: String
  x+1
else
  # @type var y: Integer
  y - 1
end
      EOF

      dig(source.node, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :conditions, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :else_clause).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        refute_nil annotations.var_type(lvar: :y)
      end
    end
  end

  def test_empty_source
    with_factory do |factory|
      Steep::Source.parse("", path: Pathname("foo.rb"), factory: factory)
    end
  end

  def test_empty_clauses
    with_factory do |factory|
      Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
case
when bar
else
end

if foo
else
end

begin
rescue
else
end
      EOF
    end
  end

  def test_rescue
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
begin
 foo
rescue Z => x
  # @type var x: String
  x+1
else
  # @type var y: Integer
  y - 1
end
      EOF

      dig(source.node, 0).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :rescue_clause).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        refute_nil annotations.var_type(lvar: :x)
        assert_nil annotations.var_type(lvar: :y)
      end

      dig(source.node, 0, :else_clause).yield_self do |node|
        annotations = source.annotations(block: node, factory: factory, context: nil)
        assert_nil annotations.var_type(lvar: :x)
        refute_nil annotations.var_type(lvar: :y)
      end
    end
  end

  def test_postfix_rescue
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
x + 1 rescue foo
    EOF

      source.annotations(block: source.node, factory: factory, context: nil)
    end
  end

  def test_ternary_operator
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
a = test() ? foo : bar
      EOF

      source.annotations(block: source.node, factory: factory, context: nil)
    end
  end

  def test_defs
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class A
end
      RBS

      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
class A
  def self.foo()
    # @type var x: Integer
    x = 123
  end
end
      EOF
      def_node = dig(source.node, 0, :body, 0)

      annotations = source.annotations(block: def_node, factory: factory, context: [nil, RBS::TypeName.parse("::A")])
      assert_equal parse_type("::Integer"), annotations.var_type(lvar: :x)
    end
  end

  def test_find_node
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
class A
  def self.foo(bar)
    # @type var x: Integer
    x = 123
  end
end
      EOF

      program = source.node
      class_node = dig(program, 0)
      def_node = dig(class_node, :body, 0)
      class_parents = [class_node, program.statements, program]
      def_parents = [def_node, class_node.body, *class_parents]

      assert_equal class_parents,
                   source.find_nodes(line: 1, column: 2)    # class
      assert_equal [class_node.constant_path, *class_parents],
                   source.find_nodes(line: 1, column: 6)    # A
      assert_equal [class_node.constant_path, *class_parents],
                   source.find_nodes(line: 1, column: 7)    # A
      assert_equal [def_node.receiver, *def_parents],
                   source.find_nodes(line: 2, column: 6)    # self
      assert_equal def_parents,
                   source.find_nodes(line: 2, column: 11)   # def
      assert_equal [dig(def_node, :parameters, :requireds, 0), def_node.parameters, *def_parents],
                   source.find_nodes(line: 2, column: 15)   # bar
      assert_equal [dig(def_node, :body, 0), def_node.body, *def_parents],
                   source.find_nodes(line: 4, column: 5)    # x
    end
  end

  def test_delete_defs
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
require "thread"

class A < X
  def foo(bar)
    x = 123
  end

  attr_reader :baz

  module B
    def self.hello
      puts :world
    end

    class <<self
      define_method :hogehoge do
        1+2
      end
    end
  end

  C = Struct.new(:x, :y) do
    def test
    end
  end
end
      EOF

      source.without_unrelated_defs(line: 5, column: 4).tap do |s|
        assert_equal parse_ruby(<<-RB).node, s.node
require "thread"

class A < X
  def foo(bar)
    x = 123
  end

  attr_reader :baz

  module B
    self

    class <<self
      define_method :hogehoge do
        1+2
      end
    end
  end

  C = Struct.new(:x, :y) do
    nil
  end
end
        RB

      end
    end
  end

  def test_delete_defs_annotation
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
class Foo
  X = Struct.new do
    # @implements Foo::X

    def hello
    end

    def world
    end
  end
end
      EOF

      source.without_unrelated_defs(line: 6, column: 0).tap do |source|
        block = dig(source.node, 0, :body, 0, :value, :block)
        annots = source.annotations(block: block, factory: factory, context: nil)

        refute_nil annots.implement_module_annotation
      end
    end
  end

  def test_delete_defs_toplevel
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
class Foo
  def foo
  end
end

# @type var t: [Integer, String]
t = [10, ""]
      EOF

      source.without_unrelated_defs(line: 6, column: 0).tap do |source|
        annots = source.annotations(block: source.node, factory: factory, context: nil)

        refute_nil annots.var_type_annotations[:t]
      end
    end
  end

  def test_assertion_class_module_names
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        class Foo # : Integer
        end
        module Bar # : nil
        end
      RUBY

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::ClassNode, node
        assert_instance_of AST::Ruby::ConstantReadNode, node.constant_path
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::ModuleNode, node
        assert_instance_of AST::Ruby::ConstantReadNode, node.constant_path
      end
    end
  end

  def test_assertion_assignment
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
x = nil #  : String?
(y = nil) #: Integer?
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::LocalVariableWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeAssertionNode, node
        assert_instance_of AST::Ruby::ParenthesesNode, node.expression
      end
    end

    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
@x = nil #  : String?
@@a = nil #: Integer?
$a = nil #: Integer?
C = nil #: Integer?
x,y = [1,2] #: [Integer, Integer?]
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::InstanceVariableWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::ClassVariableWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end

      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::GlobalVariableWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end

      dig(source.node, 3).tap do |node|
        assert_instance_of AST::Ruby::ConstantWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end

      dig(source.node, 4).tap do |node|
        assert_instance_of AST::Ruby::MultiWriteNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, node.value
      end
    end
  end

  def test_assertion_voids
    with_factory do |factory|
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
return 123 #: Integer?
break 123 #: Integer?
next 123 #: Integer?
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::ReturnNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, dig(node, :arguments, 0)
      end
      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::BreakNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, dig(node, :arguments, 0)
      end
      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::NextNode, node
        assert_instance_of AST::Ruby::TypeAssertionNode, dig(node, :arguments, 0)
      end
    end
  end

  def test_assertion__skip
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        attr_reader :foo #: String
        attr_accessor :bar #: String
        attr_writer :baz #: String
      RUBY

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::CallNode, node
      end
      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::CallNode, node
      end
      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::CallNode, node
      end
    end
  end

  def test_assertion__no_skip
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        (attr_reader :foo) #: String
        (attr_accessor :bar) #: String
        (attr_writer :baz) #: String
      RUBY

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::TypeAssertionNode, node
      end
      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeAssertionNode, node
      end
      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::TypeAssertionNode, node
      end
    end
  end

  def test_assertion__def
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        def foo(x) #: String
        end

        def bar #: void
        end

        def baz(x) = 123 #: Numeric
      RUBY

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_instance_of AST::Ruby::RequiredParameterNode, dig(node, :parameters, :requireds, 0)
        assert_empty node.body.body
      end
      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_nil node.parameters
        assert_empty node.body.body
      end
      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_instance_of AST::Ruby::RequiredParameterNode, dig(node, :parameters, :requireds, 0)
        assert_instance_of AST::Ruby::TypeAssertionNode, dig(node, :body, 0)
      end
    end
  end

  def test_assertion__defs
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        def self.foo(x) #: String
        end

        def self.bar #: void
        end

        def self.baz(x) = 123 #: Numeric
      RUBY

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_instance_of AST::Ruby::SelfNode, node.receiver
        assert_instance_of AST::Ruby::RequiredParameterNode, dig(node, :parameters, :requireds, 0)
        assert_empty node.body.body
      end
      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_instance_of AST::Ruby::SelfNode, node.receiver
        assert_nil node.parameters
        assert_empty node.body.body
      end
      dig(source.node, 2).tap do |node|
        assert_instance_of AST::Ruby::DefNode, node
        assert_instance_of AST::Ruby::SelfNode, node.receiver
        assert_instance_of AST::Ruby::RequiredParameterNode, dig(node, :parameters, :requireds, 0)
        assert_instance_of AST::Ruby::TypeAssertionNode, dig(node, :body, 0)
      end
    end
  end

  def test_assertion__kwargs
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        foo(
          a: "", #: ""
          b: [], #: Array[String]
          c: ""
        )
      RUBY

      dig(source.node, 0, :arguments, 0).tap do |kwargs|
        assert_instance_of AST::Ruby::KeywordHashNode, kwargs

        kwargs.elements[0].tap do |pair|
          assert_instance_of AST::Ruby::AssocNode, pair
          assert_instance_of AST::Ruby::SymbolNode, pair.key
          assert_instance_of AST::Ruby::TypeAssertionNode, pair.value
        end

        kwargs.elements[1].tap do |pair|
          assert_instance_of AST::Ruby::AssocNode, pair
          assert_instance_of AST::Ruby::SymbolNode, pair.key
          assert_instance_of AST::Ruby::TypeAssertionNode, pair.value
        end

        kwargs.elements[2].tap do |pair|
          assert_instance_of AST::Ruby::AssocNode, pair
          assert_instance_of AST::Ruby::SymbolNode, pair.key
          assert_instance_of AST::Ruby::StringNode, pair.value
        end
      end
    end
  end

  def test_tapp_send
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
class Tapp
  def test: [T] (*T) -> T
end
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
Tapp.new.test # $ String
Tapp.new.test( # $ String
  1,
  2,
  3
)
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new.test # $ String", node.location.expression.source

        assert_instance_of AST::Ruby::CallNode, node.call
        assert_equal "String", node.application.type_str
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal <<~RUBY.chomp, node.location.expression.source
        Tapp.new.test( # $ String
          1,
          2,
          3
        )
        RUBY

        assert_instance_of AST::Ruby::CallNode, node.call
        assert_equal "String", node.application.type_str
      end
    end
  end

  def test_tapp_csend
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
class Tapp
  def test: [T] (*T) -> T
end
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
Tapp.new&.test # $ String
Tapp.new&.test( # $ String
  1,
  2,
  3
)
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new&.test # $ String", node.location.expression.source

        assert_instance_of AST::Ruby::CallNode, node.call
        assert_predicate node.call, :safe_navigation?
        assert_equal "String", node.application.type_str
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new&.test( # $ String\n  1,\n  2,\n  3\n)", node.location.expression.source

        assert_instance_of AST::Ruby::CallNode, node.call
        assert_predicate node.call, :safe_navigation?
        assert_equal "String", node.application.type_str
      end
    end
  end

  def test_tapp_block
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
class Tapp
  def test: [T] () { (T) -> void } -> T
end
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
Tapp.new.test {|x| x }# $ String
Tapp.new&.test do |x| # $ String
  x
end
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new.test {|x| x }# $ String", node.location.expression.source

        assert_instance_of AST::Ruby::BlockNode, node.call.block
        assert_equal "String", node.application.type_str
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new&.test do |x| # $ String\n  x\nend", node.location.expression.source

        assert_instance_of AST::Ruby::BlockNode, node.call.block
        assert_equal "String", node.application.type_str
      end
    end
  end

  def test_tapp_numblock
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
class Tapp
  def test: [T] () { (T) -> void } -> T
end
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
Tapp.new.test { _1 }# $ String
Tapp.new&.test do # $ String
  _1
end
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new.test { _1 }# $ String", node.location.expression.source

        assert_instance_of AST::Ruby::NumberedParametersNode, node.call.block.parameters
        assert_equal "String", node.application.type_str
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::TypeApplicationNode, node
        assert_equal "Tapp.new&.test do # $ String\n  _1\nend", node.location.expression.source

        assert_instance_of AST::Ruby::NumberedParametersNode, node.call.block.parameters
        assert_equal "String", node.application.type_str
      end
    end
  end

  def test_tapp_skip
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
class Tapp
  def test: [T] () { (T) -> void } -> T
end
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
-> { _1 } # $ String
super { } # $ nil
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::LambdaNode, node
      end

      dig(source.node, 1).tap do |node|
        assert_instance_of AST::Ruby::ForwardingSuperNode, node
      end
    end
  end

  def test_selectorless_sendish_node_with_annotation_comment
    with_factory({ Pathname("foo.rbs") => <<-RBS }) do |factory|
      RBS
      source = Steep::Source.parse(<<-EOF, path: Pathname("foo.rb"), factory: factory)
        proc{}.() do
          x #: nil
        end
      EOF

      dig(source.node, 0).tap do |node|
        assert_instance_of AST::Ruby::CallNode, node
      end
    end
  end

  def test_find_comment
    with_factory() do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        # comment 1
        # comment 2
        x = 123 # comment 3
      RUBY

      assert_nil source.find_comment(line: 1, column: 0)
      assert_equal "# comment 1", source.find_comment(line: 1, column: 1).text
      assert_equal "# comment 2", source.find_comment(line: 2, column: 1).text
      assert_equal "# comment 3", source.find_comment(line: 3, column: 13).text
    end
  end

  def test_annotation_attached_to_block
    with_factory do |factory|
      code = <<~RUBY
        [1,2,3].map do
          # @type block: String
          _1 + 2
        end.ffffffffff
      RUBY

      source = Steep::Source.parse(code, path: Pathname("foo.rb"), factory: factory)

      dig(source.node, 0).tap do |send|
        assert_instance_of AST::Ruby::CallNode, send
        source.annotations(block: send, factory: factory, context: nil).tap do |annotations|
          assert_empty annotations.annotations
        end

        send.receiver.block.tap do |block|
          assert_instance_of AST::Ruby::BlockNode, block
          source.annotations(block: block, factory: factory, context: nil).tap do |annotations|
            refute_nil annotations.block_type_annotation
          end
        end
      end
    end
  end

  def test_parse__magic_comment_encoding
    with_factory do |factory|
      code = <<~RUBY.encode(Encoding::EUC_JP).force_encoding(Encoding::UTF_8)
        # encoding: euc-jp
        名前 = "寿限無"
      RUBY

      source = Steep::Source.parse(code, path: Pathname("foo.rb"), factory: factory)

      assert_equal Encoding::UTF_8, source.buffer.content.encoding

      dig(source.node, 0).tap do |node|
        assert_equal :名前, node.name
        assert_equal "寿限無", node.value.unescaped
        assert_equal '名前 = "寿限無"', node.location.expression.source
      end
    end
  end

  def test_parse__invalid_byte_sequence
    with_factory do |factory|
      code = <<~RUBY.encode(Encoding::EUC_JP).force_encoding(Encoding::UTF_8)
        名前 = "寿限無"
      RUBY

      assert_raises EncodingError do
        Steep::Source.parse(code, path: Pathname("foo.rb"), factory: factory)
      end
    end
  end

  def test_without_unrelated_defs__annotations_in_def
    with_factory do |factory|
      source = Steep::Source.parse(<<~RUBY, path: Pathname("foo.rb"), factory: factory)
        class Foo
          def foo
            # @type var x: Integer
            x = 1
          end

          def bar
            # @type var y: String
            y = [] #: untyped
          end
        end
      RUBY

      source.without_unrelated_defs(line: 9, column: 4).tap do |source|
        nil_node, method = dig(source.node, 0, :body).body

        assert_instance_of AST::Ruby::NilNode, nil_node
        assert_equal :bar, method.name

        annotations = source.annotations(block: method, factory: factory, context: nil)
        refute_nil annotations.var_type_annotations[:y]
        assert_nil annotations.var_type_annotations[:x]

        assert_instance_of AST::Ruby::TypeAssertionNode, dig(method, :body, 0, :value)
      end
    end
  end
end
