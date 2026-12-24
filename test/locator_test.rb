require_relative "test_helper"

# @rbs use Steep::*

class LocatorTest < Minitest::Test
  include Steep
  include TestHelper
  include FactoryHelper

  def test_ruby__find
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class Foo
end
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
class Foo
  def bar
    puts "hello"
  end
end
      RUBY

      locator = Locator::Ruby.new(source)

      # Test finding at the beginning of 'puts'
      locator.find(3, 4).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :call_node, result.node.type
        assert_equal 'puts "hello"', result.node.location.expression.source
        assert_equal [:statements_node, :def_node, :statements_node, :class_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      # Test finding in the middle of 'puts'
      locator.find(3, 9).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :string_node, result.node.type
        assert_equal '"hello"', result.node.location.expression.source
        assert_equal [:arguments_node, :call_node, :statements_node, :def_node, :statements_node, :class_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__params
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class Foo
end
      RBS
      source = parse_ruby(<<-'RUBY', factory: factory)
class Foo
  def bar(x, y = 123)
  end
end
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(2, 10).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :required_parameter_node, result.node.type
        assert_equal 'x', result.node.location.expression.source
        assert_equal [:parameters_node, :def_node, :statements_node, :class_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(2, 17).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :integer_node, result.node.type
        assert_equal '123', result.node.location.expression.source
        assert_equal [:optional_parameter_node, :parameters_node, :def_node, :statements_node, :class_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__dstr
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS
      source = parse_ruby(<<-'RUBY', factory: factory)
x = "#{123}"
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 8).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :integer_node, result.node.type
        assert_equal '123', result.node.location.expression.source
        assert_equal [:statements_node, :embedded_statements_node, :interpolated_string_node, :local_variable_write_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__block
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS
      source = parse_ruby(<<-'RUBY', factory: factory)
[1, 2, 3].map {|x| x + 1 }
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 1).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :integer_node, result.node.type
        assert_equal '1', result.node.location.expression.source
        assert_equal [:array_node, :call_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(1, 14).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :block_node, result.node.type
        assert_equal '{|x| x + 1 }', result.node.location.expression.source
        assert_equal [:call_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(1, 22).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :call_node, result.node.type
        assert_equal 'x + 1', result.node.location.expression.source
        assert_equal [:statements_node, :block_node, :call_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__heredoc
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS
      source = parse_ruby(<<-'RUBY', factory: factory)
[<<TEXT, <<TEXT2]
hello
TEXT
#{1+2}
TEXT2
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 8).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :array_node, result.node.type
        assert_equal '[<<TEXT, <<TEXT2]', result.node.location.expression.source
        assert_equal [:statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(1, 3).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :string_node, result.node.type
        assert_equal '<<TEXT', result.node.location.expression.source
        assert_equal [:array_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(2, 3).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :string_node, result.node.type
        assert_equal '<<TEXT', result.node.location.expression.source
        assert_equal [:array_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(4, 3).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :integer_node, result.node.type
        assert_equal '1', result.node.location.expression.source
        assert_equal [:call_node, :statements_node, :embedded_statements_node, :interpolated_string_node, :array_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__assertion
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
path = nil #: Pathname?
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 3).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :local_variable_write_node, result.node.type
        assert_equal 'path = nil #: Pathname?', result.node.location.expression.source
        assert_equal [:statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(1, 11).tap do |result|
        assert_instance_of Locator::TypeAssertionResult, result

        assert_equal 'nil #: Pathname?', result.node.node.location.expression.source
        assert_equal :type_assertion_node, result.node.node.type
        assert_equal [:local_variable_write_node, :statements_node, :program_node], result.node.parents.map(&:type)
      end

      locator.find(1, 8).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :nil_node, result.node.type
        assert_equal 'nil', result.node.location.expression.source
        assert_equal [:type_assertion_node, :local_variable_write_node, :statements_node, :program_node], result.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__application
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
[].yield_self { nil } #$ String?
[].yield_self { nil } #$
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 3).tap do |result|
        assert_instance_of Locator::NodeResult, result
        assert_equal :call_node, result.node.type
        assert_equal '[].yield_self { nil }', result.node.location.expression.source
        assert_equal [:type_application_node, :statements_node, :program_node], result.parents.map(&:type)
      end

      locator.find(1, 27).tap do |result|
        assert_instance_of Locator::TypeApplicationResult, result
        assert_equal '[].yield_self { nil } #$ String?', result.node.node.location.expression.source
        assert_equal :type_application_node, result.node.node.type
        assert_equal [:statements_node, :program_node], result.node.parents.map(&:type)
      end
    end
  end

  def test_ruby__find__annotations
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
def foo
  # @type self: String?
  123
end
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(2, 5).tap do |result|
        assert_instance_of Locator::AnnotationResult, result
        assert_instance_of Steep::AST::Annotation::SelfType, result.annotation
      end
    end
  end

  def test_ruby__find__comment
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
def foo
  # Returns an integer
  123
end
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(2, 5).tap do |result|
        assert_instance_of Locator::CommentResult, result
        assert_equal "# Returns an integer", result.comment.location.source
      end
    end
  end

  def test_ruby__find__comment__no_node
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      source = parse_ruby(<<-'RUBY', factory: factory)
# Returns an integer
      RUBY

      locator = Locator::Ruby.new(source)

      locator.find(1, 5).tap do |result|
        assert_instance_of Locator::CommentResult, result
        assert_equal "# Returns an integer", result.comment.location.source
        assert_nil result.node
      end
    end
  end

  # @rbs (String, ?path: Pathname) -> RBS::Source::Ruby
  def parse_inline(source, path: Pathname("a.rb"))
    buffer = RBS::Buffer.new(name: path, content: source)
    prism = Prism.parse(source, filepath: path.to_s)
    result = RBS::InlineParser.parse(buffer, prism)
    RBS::Source::Ruby.new(buffer, prism, result.declarations, result.diagnostics)
  end

  def test_inline__nil
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(1, 3).tap do |result|
        assert_nil result
      end
    end
  end

  def test_inline__annotation_return
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  # @rbs return: String?
  def foo
  end
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(2, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "@rbs return: String?", result.annotation.location.source
      end

      locator.find(2, 24).tap do |result|
        assert_instance_of Locator::InlineTypeResult, result
        assert_equal "String?", result.type.location.source
      end

      locator.find(2, 20).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end
    end
  end

  def test_inline__annotation__colon
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  #: () -> [Foo]
  def foo
  end
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(2, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": () -> [Foo]", result.annotation.location.source
      end

      locator.find(2, 11).tap do |result|
        assert_instance_of Locator::InlineTypeResult, result
        assert_equal "[Foo]", result.type.location.source
      end

      locator.find(2, 12).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Foo", result.type_name.to_s
      end
    end
  end

  def test_inline__annotation__method_type
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  # @rbs () -> void
  #    | (Symbol) -> void
  def foo
  end
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(2, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "@rbs () -> void\n  #    | (Symbol) -> void", result.annotation.location.source
      end

      locator.find(2, 18).tap do |result|
        assert_instance_of Locator::InlineTypeResult, result
        assert_equal "void", result.type.location.source
      end

      locator.find(3, 14).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Symbol", result.type_name.to_s
      end
    end
  end

  def test_inline__mixin_type_application
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
module Enumerable[T]
end

class Array[T]
  include Enumerable[T]
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  include Enumerable #[String]

  extend Enumerable #[Integer]

  prepend Enumerable #[Symbol]
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on 'String' type name in include type application
      locator.find(2, 24).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end

      # Test finding on 'Integer' type name in extend type application
      locator.find(4, 24).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end

      # Test finding on 'Symbol' type name in prepend type application
      locator.find(6, 23).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Symbol", result.type_name.to_s
      end

      # Test finding on the type application annotation itself
      locator.find(2, 22).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "[String]", result.annotation.location.source
      end
    end
  end

  def test_inline__attr_reader
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  attr_reader :name #: String
  attr_reader :age #: Integer?
  attr_writer :email #: String?
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on the type annotation for :name
      locator.find(2, 22).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": String", result.annotation.location.source
      end

      # Test finding on 'String' type in :name annotation
      locator.find(2, 26).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end

      # Test finding on the type annotation for :age
      locator.find(3, 21).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": Integer?", result.annotation.location.source
      end

      # Test finding on 'Integer' type in :age annotation
      locator.find(3, 26).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end

      # Test finding on the type annotation for :email
      locator.find(4, 23).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": String?", result.annotation.location.source
      end

      # Test finding on 'String' type in :email annotation
      locator.find(4, 27).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end
    end
  end

  def test_inline__attr_accessor
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Foo
  attr_accessor :count #: Integer
  attr_accessor :items #: Array[String]
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on the type annotation for :count
      locator.find(2, 24).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": Integer", result.annotation.location.source
      end

      # Test finding on 'Integer' type in :count annotation
      locator.find(2, 28).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end

      # Test finding on the type annotation for :items
      locator.find(3, 24).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": Array[String]", result.annotation.location.source
      end

      # Test finding on 'Array' type name in :items annotation
      locator.find(3, 28).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Array", result.type_name.to_s
      end

      # Test finding on 'String' type name in :items annotation
      locator.find(3, 34).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end
    end
  end

  def test_inline__inheritance_super_class
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class Parent
end

class GenericParent[T]
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Child < Parent
end

class GenericChild < GenericParent #[String]
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on 'Parent' in inheritance
      locator.find(1, 15).tap do |result|
        assert_nil result
      end

      # Test finding on 'GenericParent' in inheritance
      locator.find(4, 22).tap do |result|
        assert_nil result
      end

      # Test finding on 'String' type argument
      locator.find(4, 38).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end
    end
  end

  def test_inline__instance_variable
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class Person
  # @rbs @name: String
  # @rbs @age: Integer? --
  #   how old is the person?
  #   `nil` means it's unspecified.

  # @rbs (String name, Integer? age) -> void
  def initialize(name, age)
    @name = name
    @age = age
  end
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on the @name instance variable annotation
      locator.find(2, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "@rbs @name: String", result.annotation.location.source
      end

      # Test finding on 'String' type in @name annotation
      locator.find(2, 16).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::String", result.type_name.to_s
      end

      # Test finding on the @age instance variable annotation
      locator.find(3, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "@rbs @age: Integer? --\n  #   how old is the person?\n  #   `nil` means it's unspecified.", result.annotation.location.source
      end

      # Test finding on 'Integer' type in @age annotation
      locator.find(3, 17).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end

      # Test finding on the method type annotation
      locator.find(6, 10).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal "@rbs (String name, Integer? age) -> void", result.annotation.location.source
      end

      # Test finding on instance variable usage inside method
      locator.find(8, 5).tap do |result|
        assert_nil result
      end

      # Test finding on instance variable usage inside method
      locator.find(9, 5).tap do |result|
        assert_nil result
      end
    end
  end

  def test_inline__find__constant_type_assertion
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class MyClass
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
class MyClass
  MAX_SIZE = 100 #: Integer
  CONFIG = { timeout: 30 } #: Hash[Symbol, Integer]
end
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on type annotation for MAX_SIZE
      locator.find(2, 18).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": Integer", result.annotation.location.source
      end

      # Test finding on 'Integer' type name
      locator.find(2, 20).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end

      # Test finding on 'Symbol' type name
      locator.find(3, 36).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Symbol", result.type_name.to_s
      end

      # Test finding on 'Integer' type name in Hash
      locator.find(3, 48).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::Integer", result.type_name.to_s
      end
    end
  end

  def test_inline__class_alias_basic
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class OriginalClass
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
MyClass = OriginalClass #: class-alias
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(1, 25).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": class-alias", result.annotation.location.source
      end

      locator.find(1, 34).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": class-alias", result.annotation.location.source
      end
    end
  end

  def test_inline__module_alias_basic
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
module OriginalModule
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
MyModule = OriginalModule #: module-alias
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      locator.find(1, 27).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": module-alias", result.annotation.location.source
      end

      locator.find(1, 36).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": module-alias", result.annotation.location.source
      end
    end
  end

  def test_inline__class_alias_with_explicit_type
    with_factory({ "a.rbs" => <<-RBS }) do |factory|
class SomeClass
end
      RBS

      env = factory.env

      env.add_source parse_inline(<<-'RUBY', path: Pathname("a.rb"))
klass = SomeClass
AliasedClass = klass #: class-alias SomeClass
      RUBY

      env = env.resolve_type_names()

      source = env.sources.find { _1.buffer.name == Pathname("a.rb") }

      locator = Locator::Inline.new(source)

      # Test finding on the class-alias annotation itself
      locator.find(2, 22).tap do |result|
        assert_instance_of Locator::InlineAnnotationResult, result
        assert_equal ": class-alias SomeClass", result.annotation.location.source
      end

      # Test finding on the explicit type name 'SomeClass'
      locator.find(2, 40).tap do |result|
        assert_instance_of Locator::InlineTypeNameResult, result
        assert_equal "::SomeClass", result.type_name.to_s
      end
    end
  end
end
