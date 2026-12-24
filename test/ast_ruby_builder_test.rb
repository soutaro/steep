require_relative "test_helper"

class ASTRubyBuilderTest < Minitest::Test
  include TestHelper

  Ruby = Steep::AST::Ruby
  Annotation = Steep::AST::Annotation

  # @rbs @factory: Steep::AST::Types::Factory?

  def factory
    @factory ||= Steep::AST::Types::Factory.new(builder: RBS::DefinitionBuilder.new(env: RBS::Environment.new))
  end

  # Returns the `ProgramNode` and the comments of the source code
  #
  def parse(source, path: "a.rb")
    buffer = RBS::Buffer.new(name: Pathname(path), content: source)
    Ruby::Builder.parse(buffer, factory: factory)
  end

  # Returns the statements of the source code
  #
  def statements(source)
    node, _ = parse(source)
    node.statements.body
  end

  # Returns the first statement of the source code
  #
  def statement(source)
    statements(source).fetch(0)
  end

  def each_node(node, &block)
    return enum_for(:each_node, node) unless block

    yield node
    node.each_child_node { each_node(_1, &block) }
  end

  # Returns the nodes of the class in the source code
  #
  def nodes(source, node_class)
    node, _ = parse(source)
    each_node(node).select { _1.is_a?(node_class) }
  end

  # Returns the `StatementsNode` of the bodies in the source code, without the one of the program
  #
  def bodies(source)
    nodes(source, Ruby::StatementsNode).drop(1)
  end

  def assert_region(expected, statements)
    assert_instance_of Ruby::StatementsNode, statements
    assert_equal expected, statements.location.region.source
  end

  def assert_annotations(expected, statements)
    assert_instance_of Ruby::StatementsNode, statements
    assert_equal expected, statements.annotations.map { _1.location.source }
  end

  def assert_type_assertion(type, source, node)
    assert_instance_of Ruby::TypeAssertionNode, node
    assert_equal type, node.assertion.type_str
    assert_equal source, node.location.expression.source
  end

  def assert_type_application(type, source, node)
    assert_instance_of Ruby::TypeApplicationNode, node
    assert_equal type, node.application.type_str
    assert_equal source, node.location.expression.source
  end

  def test_nodes
    node, comments = parse(<<~RUBY)
      x = foo&.bar(1, "2") # Hello
    RUBY

    assert_instance_of Ruby::ProgramNode, node
    assert_equal 1, comments.size

    write = node.statements.body[0]
    assert_instance_of Ruby::LocalVariableWriteNode, write
    assert_equal :x, write.name
    assert_equal "x", write.location.name.source
    assert_equal "=", write.location.operator.source

    call = write.value
    assert_instance_of Ruby::CallNode, call
    assert_equal :bar, call.name
    assert_predicate call, :safe_navigation?
    refute_predicate call, :attribute_write?
    assert_equal "foo&.bar(1, \"2\")", call.location.expression.source
    assert_equal "&.", call.location.call_operator.source
    assert_equal "bar", call.location.message.source
    assert_equal "(", call.location.opening.source
    assert_equal ")", call.location.closing.source
    assert_nil call.block

    assert_instance_of Ruby::CallNode, call.receiver
    assert_predicate call.receiver, :variable_call?

    integer, string = call.arguments.arguments
    assert_instance_of Ruby::IntegerNode, integer
    assert_equal 1, integer.value
    assert_instance_of Ruby::StringNode, string
    assert_equal "2", string.unescaped
    assert_equal "2", string.location.content.source
  end

  def test_nodes__empty
    node, comments = parse("")

    assert_instance_of Ruby::ProgramNode, node
    assert_empty node.statements.body
    assert_empty comments
  end

  def test_locations__characters
    statements = statements(<<~RUBY)
      a = "こんにちは" # 挨拶
      b = :"世界"
      c = a.size #: Integer
    RUBY

    assert_equal 'a = "こんにちは"', statements[0].location.expression.source
    assert_equal "こんにちは", statements[0].value.location.content.source
    assert_equal 'b = :"世界"', statements[1].location.expression.source
    assert_equal "世界", statements[1].value.location.content.source
    assert_type_assertion "Integer", "a.size #: Integer", statements[2].value
    assert_equal 3, statements[2].location.expression.start_line
  end

  def test_comments
    _, comments = parse(<<~RUBY)
      # Hello
      foo # World
      =begin
      doc
      =end
    RUBY

    assert_equal 3, comments.size
    assert_equal "# Hello", comments[0].text
    assert_predicate comments[0], :inline?
    assert_equal "# World", comments[1].text
    assert_predicate comments[1], :inline?
    assert_equal "=begin\ndoc\n=end\n", comments[2].text
    refute_predicate comments[2], :inline?
  end

  def test_syntax_error
    error = assert_raises(Ruby::Builder::SyntaxError) do
      parse(<<~RUBY)
        foo
        bar(
      RUBY
    end

    assert_equal 2, error.location.start_line
    refute_empty error.message
  end

  def test_annotation_syntax_error
    assert_raises(Steep::AnnotationParser::SyntaxError) do
      parse(<<~RUBY)
        # @type var foo: Array[
        foo = []
      RUBY
    end
  end

  def test_body__def
    bodies = bodies(<<~RUBY)
      def a(x, y)
        x
      end

      def b x
      end

      def c; end

      def d() = 1

      def self.e
      end
    RUBY

    assert_region "\n  x\n", bodies[0]
    assert_equal "x", bodies[0].location.expression.source
    assert_region "\n", bodies[1]
    assert_empty bodies[1].body
    assert_equal "", bodies[1].location.expression.source
    assert_equal bodies[1].location.region.start_pos, bodies[1].location.expression.start_pos
    assert_region "; ", bodies[2]
    assert_region " 1", bodies[3]
    assert_region "\n", bodies[4]
  end

  def test_body__class_module
    bodies = bodies(<<~RUBY)
      class A < B
        foo
      end

      class C
      end

      module D
      end

      class << self
        bar
      end
    RUBY

    assert_region "\n  foo\n", bodies[0]
    assert_region "\n", bodies[1]
    assert_empty bodies[1].body
    assert_region "\n", bodies[2]
    assert_empty bodies[2].body
    assert_region "\n  bar\n", bodies[3]
  end

  def test_body__block_lambda
    bodies = bodies(<<~RUBY)
      foo { |x| x }
      foo do
      end
      foo { _1 }
      foo { it }
      -> (x) { x }
      -> do end
    RUBY

    assert_region " x ", bodies[0]
    assert_region "\n", bodies[1]
    assert_empty bodies[1].body
    assert_region " _1 ", bodies[2]
    assert_region " it ", bodies[3]
    assert_region " x ", bodies[4]
    assert_region " ", bodies[5]
    assert_empty bodies[5].body
  end

  def test_body__if
    bodies = bodies(<<~RUBY)
      if a
        1
      elsif b then 2
      else
        3
      end

      if a
      end

      unless a
        4
      else
        5
      end
    RUBY

    assert_region "\n  1\n", bodies[0]
    assert_region " 2\n", bodies[1]
    assert_region "\n  3\n", bodies[2]
    assert_region "\n", bodies[3]
    assert_empty bodies[3].body
    assert_region "\n  4\n", bodies[4]
    assert_region "\n  5\n", bodies[5]
  end

  def test_body__if_modifier_ternary
    statements = statements(<<~RUBY)
      foo if a
      foo unless a
      a ? 1 : 2
    RUBY

    assert_region "foo ", statements[0].statements
    assert_nil statements[0].subsequent
    assert_region "foo ", statements[1].statements
    assert_nil statements[1].else_clause
    assert_region " 1 ", statements[2].statements
    assert_region " 2", statements[2].subsequent.statements
  end

  def test_body__loop
    statements = statements(<<~RUBY)
      while a
        1
      end
      until a do 2 end
      foo while a
      begin
        3
      end until a
      for x in a
        4
      end
      for x in a do end
    RUBY

    assert_region "\n  1\n", statements[0].statements
    assert_region " 2 ", statements[1].statements
    assert_region "foo ", statements[2].statements
    refute_predicate statements[2], :begin_modifier?
    assert_region "begin\n  3\nend ", statements[3].statements
    assert_predicate statements[3], :begin_modifier?
    assert_region "\n  4\n", statements[4].statements
    assert_region " ", statements[5].statements
    assert_empty statements[5].statements.body
  end

  def test_body__case
    statements = statements(<<~RUBY)
      case a
      when 1, 2
        foo
      when 3 then bar
      when 4
      else
        baz
      end

      case a
      in Integer
        foo
      in String if b then bar
      in nil
      end
    RUBY

    statements[0].tap do |node|
      assert_instance_of Ruby::CaseNode, node
      assert_equal 3, node.conditions.size
      assert_region "\n  foo\n", node.conditions[0].statements
      assert_equal "when", node.conditions[0].location.when_keyword.source
      assert_region " bar\n", node.conditions[1].statements
      assert_equal "then", node.conditions[1].location.then_keyword.source
      assert_region "\n", node.conditions[2].statements
      assert_empty node.conditions[2].statements.body
      assert_region "\n  baz\n", node.else_clause.statements
    end

    statements[1].tap do |node|
      assert_instance_of Ruby::CaseMatchNode, node
      assert_equal 3, node.conditions.size
      assert_region "\n  foo\n", node.conditions[0].statements
      assert_equal "in", node.conditions[0].location.in_keyword.source
      assert_region " bar\n", node.conditions[1].statements
      assert_instance_of Ruby::IfNode, node.conditions[1].pattern
      assert_region "\n", node.conditions[2].statements
      assert_empty node.conditions[2].statements.body
    end
  end

  def test_body__begin
    node = statement(<<~RUBY)
      begin
        a
      rescue A => e
        b
      rescue B, C then c
      rescue
      else
        d
      ensure
        e
      end
    RUBY

    assert_instance_of Ruby::BeginNode, node
    assert_equal "begin", node.location.begin_keyword.source
    assert_region "\n  a\n", node.statements

    rescue1 = node.rescue_clause
    assert_region "\n  b\n", rescue1.statements
    assert_instance_of Ruby::LocalVariableTargetNode, rescue1.reference
    rescue2 = rescue1.subsequent
    assert_region " c\n", rescue2.statements
    assert_equal 2, rescue2.exceptions.size
    rescue3 = rescue2.subsequent
    assert_region "\n", rescue3.statements
    assert_empty rescue3.statements.body
    assert_nil rescue3.subsequent

    assert_region "\n  d\n", node.else_clause.statements
    assert_region "\n  e\n", node.ensure_clause.statements
  end

  def test_body__begin_empty
    node = statement(<<~RUBY)
      begin
      end
    RUBY

    assert_instance_of Ruby::BeginNode, node
    assert_region "\n", node.statements
    assert_empty node.statements.body
    assert_nil node.rescue_clause
  end

  def test_body__implicit_begin
    statements = statements(<<~RUBY)
      def foo(x)
        a
      rescue
        b
      ensure
        c
      end

      foo do |x|
        a
      rescue
        b
      end
    RUBY

    statements[0].body.tap do |node|
      assert_instance_of Ruby::BeginNode, node
      assert_nil node.location.begin_keyword
      assert_equal "end", node.location.end_keyword.source
      assert_equal "\n  a\nrescue\n  b\nensure\n  c\nend", node.location.expression.source
      assert_region "\n  a\n", node.statements
      assert_region "\n  b\n", node.rescue_clause.statements
      assert_region "\n  c\n", node.ensure_clause.statements
    end

    statements[1].block.body.tap do |node|
      assert_instance_of Ruby::BeginNode, node
      assert_equal "\n  a\nrescue\n  b\nend", node.location.expression.source
      assert_region "\n  a\n", node.statements
      assert_region "\n  b\n", node.rescue_clause.statements
    end
  end

  def test_body__others
    statements = statements(<<~'RUBY')
      (a; b)
      ()
      "#{a} #{}"
      BEGIN { a }
      END { }
    RUBY

    assert_region "a; b", statements[0].body
    assert_nil statements[1].body
    assert_region "a", statements[2].parts[0].statements
    assert_nil statements[2].parts[2].statements
    assert_region " a ", statements[3].statements
    assert_region " ", statements[4].statements
    assert_empty statements[4].statements.body
  end

  def test_annotations
    node, _ = parse(<<~RUBY)
      # @type var a: Integer

      class Foo
        # @type instance: Foo

        def foo(x)
          # @type var b: String
          x.each do |y|
            # @type var c: Symbol
          end
        end

        # @type module: singleton(Foo)
      end

      # @type var d: bool
    RUBY

    assert_annotations ["@type var a: Integer", "@type var d: bool"], node.statements

    class_node = node.statements.body[0]
    assert_annotations ["@type instance: Foo", "@type module: singleton(Foo)"], class_node.body
    assert_instance_of Annotation::InstanceType, class_node.body.annotations[0]

    def_node = class_node.body.body[0]
    assert_annotations ["@type var b: String"], def_node.body

    block_node = def_node.body.body[0].block
    assert_annotations ["@type var c: Symbol"], block_node.body
    assert_empty block_node.body.body
  end

  def test_annotations__header
    statements = statements(<<~RUBY)
      def foo(x, # @type var a: Integer
              y)
      end

      class Foo < Bar # @type var b: Integer
      end

      foo do |x| # @type var c: Integer
      end

      -> (x) do # @type var d: Integer
      end

      def bar # @type var e: Integer
        1
      rescue
        2
      end
    RUBY

    assert_annotations ["@type var a: Integer"], statements[0].body
    assert_annotations ["@type var b: Integer"], statements[1].body
    assert_annotations ["@type var c: Integer"], statements[2].block.body
    assert_annotations ["@type var d: Integer"], statements[3].body
    assert_annotations ["@type var e: Integer"], statements[4].body.statements
  end

  def test_annotations__branches
    node, _ = parse(<<~RUBY)
      if a # @type var a: Integer
        1
      elsif b
        # @type var b: Integer
      else
        # @type var c: Integer
        3
      end

      while a
        # @type var d: Integer
      end

      case a
      when 1 # @type var e: Integer
        1
      when 2
        2
        # @type var f: Integer
      else
        # @type var g: Integer
      end

      for x in a
        # @type var h: Integer
      end
    RUBY

    assert_empty node.statements.annotations

    if_node, while_node, case_node, for_node = node.statements.body

    assert_annotations ["@type var a: Integer"], if_node.statements
    assert_annotations ["@type var b: Integer"], if_node.subsequent.statements
    assert_annotations ["@type var c: Integer"], if_node.subsequent.subsequent.statements
    assert_annotations ["@type var d: Integer"], while_node.statements
    assert_annotations ["@type var e: Integer"], case_node.conditions[0].statements
    assert_annotations ["@type var f: Integer"], case_node.conditions[1].statements
    assert_annotations ["@type var g: Integer"], case_node.else_clause.statements
    assert_annotations ["@type var h: Integer"], for_node.statements
  end

  def test_annotations__rescue
    node, _ = parse(<<~RUBY)
      def foo
        # @type var a: Integer
        1
      rescue => e
        # @type var b: Integer
        2
      else
        # @type var c: Integer
      ensure
        # @type var d: Integer
      end
    RUBY

    begin_node = node.statements.body[0].body

    assert_annotations ["@type var a: Integer"], begin_node.statements
    assert_annotations ["@type var b: Integer"], begin_node.rescue_clause.statements
    assert_annotations ["@type var c: Integer"], begin_node.else_clause.statements
    assert_annotations ["@type var d: Integer"], begin_node.ensure_clause.statements
  end

  def test_annotations__begin
    node, _ = parse(<<~'RUBY')
      def foo
        begin
          # @type var a: Integer
          1
        rescue
          # @type var b: Integer
        end

        (
          # @type var c: Integer
          2
        )

        "#{
          # @type var d: Integer
          3
        }"
      end

      begin
        # @type var e: Integer
      end while foo
    RUBY

    def_node, while_node = node.statements.body

    assert_annotations ["@type var a: Integer", "@type var c: Integer", "@type var d: Integer"], def_node.body

    begin_node, parentheses_node, string_node = def_node.body.body
    assert_empty begin_node.statements.annotations
    assert_annotations ["@type var b: Integer"], begin_node.rescue_clause.statements
    assert_empty parentheses_node.body.annotations
    assert_empty string_node.parts[0].statements.annotations

    assert_annotations ["@type var e: Integer"], while_node.statements
    assert_empty while_node.statements.body[0].statements.annotations
  end

  def test_type_assertion
    statements = statements(<<~RUBY)
      foo #: String
      foo(1, 2) # : Integer
      [
        1
      ] #: Array[Integer]
      foo.bar do
      end #: Symbol
      foo # Not a type
    RUBY

    assert_type_assertion "String", "foo #: String", statements[0]
    assert_instance_of Ruby::CallNode, statements[0].expression
    assert_equal "foo", statements[0].expression.location.expression.source

    assert_type_assertion "Integer", "foo(1, 2) # : Integer", statements[1]
    assert_instance_of Ruby::IntegerNode, statements[1].expression.arguments.arguments[0]

    assert_type_assertion "Array[Integer]", "[\n  1\n] #: Array[Integer]", statements[2]
    assert_type_assertion "Symbol", "foo.bar do\nend #: Symbol", statements[3]
    assert_instance_of Ruby::CallNode, statements[4]
  end

  def test_type_assertion__assignment
    statements = statements(<<~RUBY)
      x = nil #: String?
      @x = nil #: String?
      @@x = nil #: String?
      $x = nil #: String?
      X = nil #: String?
      X::Y = nil #: String?
      x, y = [1, 2] #: [Integer, Integer?]
      (z = nil) #: String?
      x ||= nil #: String?
    RUBY

    assert_instance_of Ruby::LocalVariableWriteNode, statements[0]
    assert_type_assertion "String?", "nil #: String?", statements[0].value
    assert_equal "x = nil #: String?", statements[0].location.expression.source

    assert_instance_of Ruby::InstanceVariableWriteNode, statements[1]
    assert_type_assertion "String?", "nil #: String?", statements[1].value
    assert_instance_of Ruby::ClassVariableWriteNode, statements[2]
    assert_type_assertion "String?", "nil #: String?", statements[2].value
    assert_instance_of Ruby::GlobalVariableWriteNode, statements[3]
    assert_type_assertion "String?", "nil #: String?", statements[3].value
    assert_instance_of Ruby::ConstantWriteNode, statements[4]
    assert_type_assertion "String?", "nil #: String?", statements[4].value

    assert_instance_of Ruby::ConstantPathWriteNode, statements[5]
    assert_instance_of Ruby::ConstantReadNode, statements[5].target.parent
    assert_type_assertion "String?", "nil #: String?", statements[5].value

    assert_instance_of Ruby::MultiWriteNode, statements[6]
    assert_instance_of Ruby::LocalVariableTargetNode, statements[6].lefts[0]
    assert_type_assertion "[Integer, Integer?]", "[1, 2] #: [Integer, Integer?]", statements[6].value

    assert_type_assertion "String?", "(z = nil) #: String?", statements[7]
    assert_instance_of Ruby::ParenthesesNode, statements[7].expression
    assert_instance_of Ruby::NilNode, statements[7].expression.body.body[0].value

    assert_type_assertion "String?", "x ||= nil #: String?", statements[8]
    assert_instance_of Ruby::LocalVariableOrWriteNode, statements[8].expression
  end

  def test_type_assertion__jump
    node = statement(<<~RUBY)
      foo do
        next 1 #: Integer?
        break 2 #: Integer?
        return 3 #: Integer?
      end
    RUBY

    next_node, break_node, return_node = node.block.body.body

    assert_instance_of Ruby::NextNode, next_node
    assert_type_assertion "Integer?", "1 #: Integer?", next_node.arguments.arguments[0]
    assert_instance_of Ruby::BreakNode, break_node
    assert_type_assertion "Integer?", "2 #: Integer?", break_node.arguments.arguments[0]
    assert_instance_of Ruby::ReturnNode, return_node
    assert_type_assertion "Integer?", "3 #: Integer?", return_node.arguments.arguments[0]
  end

  def test_type_assertion__def
    statements = statements(<<~RUBY)
      def foo(x = 1) #: String
      end

      def bar #: void
        1
      end

      def baz(x) = 123 #: Numeric

      def self.foo(x) #: String
      end

      def self.baz(x) = 123 #: Numeric
    RUBY

    statements[0].tap do |node|
      assert_instance_of Ruby::DefNode, node
      assert_instance_of Ruby::IntegerNode, node.parameters.optionals[0].value
      assert_empty node.body.body
    end

    statements[1].tap do |node|
      assert_instance_of Ruby::DefNode, node
      assert_nil node.parameters
      assert_instance_of Ruby::IntegerNode, node.body.body[0]
    end

    statements[2].tap do |node|
      assert_instance_of Ruby::DefNode, node
      assert_instance_of Ruby::RequiredParameterNode, node.parameters.requireds[0]
      assert_type_assertion "Numeric", "123 #: Numeric", node.body.body[0]
    end

    statements[3].tap do |node|
      assert_instance_of Ruby::DefNode, node
      assert_instance_of Ruby::SelfNode, node.receiver
      assert_empty node.body.body
    end

    statements[4].tap do |node|
      assert_instance_of Ruby::DefNode, node
      assert_instance_of Ruby::SelfNode, node.receiver
      assert_type_assertion "Numeric", "123 #: Numeric", node.body.body[0]
    end
  end

  def test_type_assertion__class_module
    statements = statements(<<~RUBY)
      class Foo < Bar # : Integer
        1 #: Integer
      end
      module Baz # : nil
      end
    RUBY

    statements[0].tap do |node|
      assert_instance_of Ruby::ClassNode, node
      assert_instance_of Ruby::ConstantReadNode, node.constant_path
      assert_instance_of Ruby::ConstantReadNode, node.superclass
      assert_type_assertion "Integer", "1 #: Integer", node.body.body[0]
    end

    statements[1].tap do |node|
      assert_instance_of Ruby::ModuleNode, node
      assert_instance_of Ruby::ConstantReadNode, node.constant_path
    end
  end

  def test_type_assertion__attribute
    statements = statements(<<~RUBY)
      attr_reader :foo #: String
      attr_accessor :bar #: String
      attr_writer :baz #: String
      (attr_reader :foo) #: String
      self.attr_reader :foo #: String
    RUBY

    assert_instance_of Ruby::CallNode, statements[0]
    assert_instance_of Ruby::SymbolNode, statements[0].arguments.arguments[0]
    assert_instance_of Ruby::CallNode, statements[1]
    assert_instance_of Ruby::CallNode, statements[2]
    assert_type_assertion "String", "(attr_reader :foo) #: String", statements[3]
    assert_type_assertion "String", "self.attr_reader :foo #: String", statements[4]
  end

  def test_type_assertion__hash
    statements = statements(<<~RUBY)
      foo(
        a: "", #: ""
        b: [], #: Array[String]
        c: ""
      )
      {
        "a" => 1, #: Integer
        **b #: Hash[String, Integer]
      }
      foo(a: 1) #: Integer
    RUBY

    statements[0].arguments.arguments[0].tap do |node|
      assert_instance_of Ruby::KeywordHashNode, node

      assert_instance_of Ruby::SymbolNode, node.elements[0].key
      assert_type_assertion '""', '"", #: ""', node.elements[0].value
      assert_instance_of Ruby::SymbolNode, node.elements[1].key
      assert_type_assertion "Array[String]", "[], #: Array[String]", node.elements[1].value
      assert_instance_of Ruby::StringNode, node.elements[2].value
    end

    statements[1].tap do |node|
      assert_instance_of Ruby::HashNode, node

      assert_instance_of Ruby::StringNode, node.elements[0].key
      assert_type_assertion "Integer", "1, #: Integer", node.elements[0].value
      assert_instance_of Ruby::AssocSplatNode, node.elements[1]
      assert_type_assertion "Hash[String, Integer]", "b #: Hash[String, Integer]", node.elements[1].value
    end

    assert_type_assertion "Integer", "foo(a: 1) #: Integer", statements[2]
    assert_instance_of Ruby::KeywordHashNode, statements[2].expression.arguments.arguments[0]
  end

  def test_type_assertion__splat
    node = statement(<<~RUBY)
      foo(
        *a, #: Array[Integer]
        b
      )
    RUBY

    splat, b = node.arguments.arguments

    assert_instance_of Ruby::SplatNode, splat
    assert_type_assertion "Array[Integer]", "a, #: Array[Integer]", splat.expression
    assert_instance_of Ruby::CallNode, b
  end

  def test_type_assertion__struct
    statements = statements(<<~RUBY)
      Foo = Struct.new(
        :name, #: String
        :size #: Integer
      ) do
        def foo
          [] #: Array[String]
        end
      end

      Bar = Data.define(
        :name, #: String
        :size #: Integer
      )

      Baz = ::Struct.new(
        :name, #: String
        keyword_init: true
      )

      Baz.new(
        1, #: Integer
        2
      )
    RUBY

    statements[0].value.tap do |node|
      assert_instance_of Ruby::CallNode, node
      assert_instance_of Ruby::SymbolNode, node.arguments.arguments[0]
      assert_instance_of Ruby::SymbolNode, node.arguments.arguments[1]
      assert_type_assertion "Array[String]", "[] #: Array[String]", node.block.body.body[0].body.body[0]
    end

    statements[1].value.tap do |node|
      assert_instance_of Ruby::CallNode, node
      assert_instance_of Ruby::SymbolNode, node.arguments.arguments[0]
      assert_instance_of Ruby::SymbolNode, node.arguments.arguments[1]
    end

    statements[2].value.tap do |node|
      assert_instance_of Ruby::CallNode, node
      assert_instance_of Ruby::SymbolNode, node.arguments.arguments[0]
    end

    statements[3].tap do |node|
      assert_instance_of Ruby::CallNode, node
      assert_type_assertion "Integer", "1, #: Integer", node.arguments.arguments[0]
    end
  end

  def test_type_assertion__clauses
    statements = statements(<<~RUBY)
      begin
        foo
      rescue
        [] #: Array[String]
      end

      if foo
        1
      elsif bar
        2
      else
        [] #: Array[Integer]
      end

      foo rescue [] #: Array[Symbol]
    RUBY

    assert_instance_of Ruby::BeginNode, statements[0]
    assert_instance_of Ruby::CallNode, statements[0].statements.body[0]
    assert_type_assertion "Array[String]", "[] #: Array[String]", statements[0].rescue_clause.statements.body[0]

    assert_instance_of Ruby::IfNode, statements[1]
    assert_instance_of Ruby::IfNode, statements[1].subsequent
    assert_type_assertion "Array[Integer]", "[] #: Array[Integer]", statements[1].subsequent.subsequent.statements.body[0]

    assert_type_assertion "Array[Symbol]", "foo rescue [] #: Array[Symbol]", statements[2]
    assert_instance_of Ruby::RescueModifierNode, statements[2].expression
  end

  def test_type_assertion__location
    node, _ = parse(<<~RUBY)
      def foo
        x = [
          y = bar #: Integer
        ]
      end
      baz = 1 #: Integer
    RUBY

    def_node, write_node = node.statements.body

    def_node.body.body[0].tap do |x|
      y = x.value.elements[0]
      assert_equal "y = bar #: Integer", y.location.expression.source
      assert_equal "bar #: Integer", y.value.location.expression.source
      assert_equal "bar", y.value.expression.location.expression.source
      assert_equal "[\n    y = bar #: Integer\n  ]", x.value.location.expression.source
    end

    assert_equal "x = [\n    y = bar #: Integer\n  ]", def_node.body.location.expression.source
    assert_equal "baz = 1 #: Integer", write_node.location.expression.source
    assert_equal "1 #: Integer", write_node.value.location.expression.source
    assert_equal "1", write_node.value.expression.location.expression.source
    assert_equal node.statements.location.expression.end_pos, write_node.location.expression.end_pos
  end

  def test_type_application
    statements = statements(<<~RUBY)
      Tapp.new.test # $ String
      Tapp.new&.test( #$ Integer
        1,
        2
      )
      test #$ Symbol
      foo
        .bar #$ String
        .baz
    RUBY

    assert_type_application "String", "Tapp.new.test # $ String", statements[0]
    assert_instance_of Ruby::CallNode, statements[0].call
    assert_equal :test, statements[0].call.name
    assert_equal "Tapp.new.test", statements[0].call.location.expression.source

    assert_type_application "Integer", "Tapp.new&.test( #$ Integer\n  1,\n  2\n)", statements[1]
    assert_predicate statements[1].call, :safe_navigation?

    assert_type_application "Symbol", "test #$ Symbol", statements[2]

    assert_instance_of Ruby::CallNode, statements[3]
    assert_equal :baz, statements[3].name
    assert_type_application "String", "foo\n  .bar #$ String", statements[3].receiver
  end

  def test_type_application__block
    statements = statements(<<~RUBY)
      Tapp.new.test {|x| x }# $ String
      Tapp.new&.test do |x| # $ String
        x #: Integer
      end
      Tapp.new.test { _1 }# $ String
    RUBY

    assert_type_application "String", "Tapp.new.test {|x| x }# $ String", statements[0]
    assert_instance_of Ruby::BlockNode, statements[0].call.block

    assert_type_application "String", "Tapp.new&.test do |x| # $ String\n  x #: Integer\nend", statements[1]
    assert_type_assertion "Integer", "x #: Integer", statements[1].call.block.body.body[0]

    assert_type_application "String", "Tapp.new.test { _1 }# $ String", statements[2]
    assert_instance_of Ruby::NumberedParametersNode, statements[2].call.block.parameters
  end

  def test_type_application__skip
    statements = statements(<<~RUBY)
      -> { _1 } # $ String
      super { } # $ nil
      foo.() # $ String
      foo + bar # $ String
      foo[1] # $ String
    RUBY

    assert_instance_of Ruby::LambdaNode, statements[0]
    assert_instance_of Ruby::ForwardingSuperNode, statements[1]
    assert_instance_of Ruby::CallNode, statements[2]
    assert_instance_of Ruby::CallNode, statements[3]
    assert_instance_of Ruby::CallNode, statements[4]
  end

  def test_type_application__assertion
    node = statement(<<~RUBY)
      foo.bar(
        baz #$ String
      ) #: Integer
    RUBY

    assert_type_assertion "Integer", "foo.bar(\n  baz #$ String\n) #: Integer", node
    assert_instance_of Ruby::CallNode, node.expression
    assert_type_application "String", "baz #$ String", node.expression.arguments.arguments[0]
  end

  def test_heredoc
    statements = statements(<<~'RUBY')
      a = <<EOS
      foo
      EOS
      b = <<~EOS
        foo #{bar}
        baz
      EOS
      foo(<<-A, <<~B, "c")
        aaa
        A
        #{bbb}
      B
      d = <<~`EOS`
        ls
      EOS
      e = <<~EOS
      EOS
    RUBY

    statements[0].value.tap do |node|
      assert_instance_of Ruby::StringNode, node
      assert_equal "<<EOS", node.location.expression.source
      assert_equal "foo\n", node.location.heredoc_body.source
    end

    statements[1].value.tap do |node|
      assert_instance_of Ruby::InterpolatedStringNode, node
      assert_equal "  foo \#{bar}\n  baz\n", node.location.heredoc_body.source
    end

    statements[2].arguments.arguments.tap do |a, b, c|
      assert_instance_of Ruby::StringNode, a
      assert_equal "  aaa\n", a.location.heredoc_body.source
      assert_instance_of Ruby::InterpolatedStringNode, b
      assert_equal "  \#{bbb}\n", b.location.heredoc_body.source
      assert_instance_of Ruby::StringNode, c
      assert_nil c.location.heredoc_body
    end

    statements[3].value.tap do |node|
      assert_instance_of Ruby::XStringNode, node
      assert_equal "  ls\n", node.location.heredoc_body.source
    end

    statements[4].value.tap do |node|
      assert_instance_of Ruby::StringNode, node
      assert_equal "", node.location.heredoc_body.source
      assert_equal 17, node.location.heredoc_body.start_line
    end
  end

  def test_prism_locations
    statements = statements(<<~RUBY)
      :""
      def foo = super
      foo unless bar
      foo in Integer
      until foo
      end
      while foo do end
    RUBY

    assert_instance_of Ruby::SymbolNode, statements[0]
    assert_equal "", statements[0].location.content.source
    assert_equal 2, statements[0].location.content.start_pos

    assert_instance_of Ruby::ForwardingSuperNode, statements[1].body.body[0]
    assert_equal "super", statements[1].body.body[0].location.keyword.source

    assert_instance_of Ruby::UnlessNode, statements[2]
    assert_equal "unless", statements[2].location.unless_keyword.source

    assert_instance_of Ruby::MatchPredicateNode, statements[3]
    assert_equal "in", statements[3].location.keyword.source

    assert_instance_of Ruby::UntilNode, statements[4]
    assert_equal "until", statements[4].location.until_keyword.source
    assert_equal "end", statements[4].location.end_keyword.source

    assert_instance_of Ruby::WhileNode, statements[5]
    assert_equal "while", statements[5].location.while_keyword.source
    assert_equal "end", statements[5].location.end_keyword.source
  end

  # Returns the node without the nodes of type comments
  #
  def unwrap(node)
    case node
    when Ruby::TypeAssertionNode
      unwrap(node.expression)
    when Ruby::TypeApplicationNode
      unwrap(node.call)
    else
      node
    end
  end

  def empty_statements?(node)
    case node
    when Ruby::StatementsNode, Prism::StatementsNode
      node.body.empty?
    else
      false
    end
  end

  # Asserts that the node has the same structure as the Prism node
  #
  # `exact` is `true` if the locations should be equal to the ones of Prism: the source code has only ASCII
  # characters and no type comment.
  #
  def assert_prism_node(prism, node, exact:)
    node = unwrap(node)
    type = node.type

    assert_equal prism.type, type

    node.class.public_instance_methods(false).each do |name|
      if name.end_with?("?")
        prism.public_send(name) == node.public_send(name) or flunk "#{type}##{name}"
      end
    end

    node.deconstruct_keys(nil).each do |key, value|
      case value
      when Symbol, String, Integer, Float
        prism.public_send(key) == value or flunk "#{type}##{key}"
      end
    end

    if exact
      location = node.location
      location.instance_variables.each do |variable|
        loc = location.instance_variable_get(variable)

        case variable
        when :@expression
          # The range of `BeginNode` without `begin` is different from Prism
          if !node.is_a?(Ruby::BeginNode) || node.location.begin_keyword
            (prism.start_offset == loc.start_pos && prism.end_offset == loc.end_pos) or flunk "#{type} expression"
          end
        when :@region, :@heredoc_body
          # Prism doesn't have them
        else
          prism_loc = prism.public_send(:"#{variable.name.delete_prefix("@")}_loc")
          if prism_loc
            (prism_loc.start_offset == loc.start_pos && prism_loc.end_offset == loc.end_pos) or flunk "#{type} #{variable}"
          else
            loc.nil? or flunk "#{type} #{variable}"
          end
        end
      end
    end

    if node.is_a?(Ruby::StatementsNode) && !node.body.empty?
      region = node.location.region
      expression = node.location.expression
      (region.start_pos <= expression.start_pos && expression.end_pos <= region.end_pos) or flunk "#{type} region"
    end

    prism_children = prism.compact_child_nodes.reject { empty_statements?(_1) }
    children = node.each_child_node.reject { empty_statements?(_1) }

    prism_children.size == children.size or flunk "#{type} has #{children.size} child nodes"

    prism_children.zip(children) do |prism_child, child|
      assert_prism_node(prism_child, child, exact: exact)
    end
  end

  def test_ruby_files
    root = Pathname(__dir__ || raise).parent
    paths = Pathname.glob(["lib/**/*.rb", "smoke/**/*.rb", "sample/**/*.rb", "bin/*.rb"], base: root)

    refute_empty paths

    annotation_parser = Steep::AnnotationParser.new(factory: factory)

    paths.each do |path|
      source = (root + path).read

      prism = Prism.parse(source, filepath: path.to_s, version: "3.4.0", partial_script: true, encoding: false)
      next unless prism.success?

      begin
        node, comments = parse(source, path: path.to_s)
      rescue Steep::AnnotationParser::SyntaxError
        next
      end

      assert_equal prism.comments.size, comments.size, path.to_s

      type_comments = each_node(node).any? { _1.is_a?(Ruby::TypeAssertionNode) || _1.is_a?(Ruby::TypeApplicationNode) }
      assert_prism_node(prism.value, node, exact: source.ascii_only? && !type_comments)

      # Each annotation is in a `StatementsNode`
      annotations = each_node(node).select { _1.is_a?(Ruby::StatementsNode) }.flat_map { _1.annotations }
      annotation_comments = comments.select do |comment|
        text = comment.text
        text.include?("@") && annotation_parser.parse(text.delete_prefix("#").strip, location: comment.location)
      end
      assert_equal annotation_comments.size, annotations.size, path.to_s
    end
  end
end
