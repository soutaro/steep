require_relative "test_helper"

# (Almost) end-to-end type checking test
#
# Specify the type definition, Ruby code, and expected diagnostics.
# Running test here allows using debuggers.
#
# You can use `Add type_check_test case` VSCode snippet to add new test case.
#
class TypeCheckTest < Minitest::Test
  include TestHelper
  include TypeErrorAssertions
  include FactoryHelper
  include SubtypingHelper
  include TypeConstructionHelper

  include Steep

  # @rbs signatures: Hash[String, String]
  # @rbs code: Hash[String, String]
  # @rbs inline_code: Hash[String, String]
  # @rbs expectations: String?
  # @rbs untyped_receiver: bool -- Report `Ruby::UntypedReceiver` diagnostics
  # @rbs &block: ? (Hash[String, Steep::Typing]) -> void
  # @rbs return: void
  def run_type_check_test(signatures: {}, code: {}, inline_code: {}, expectations: nil, untyped_receiver: false, &block)
    typings = {}

    with_factory(signatures, inline_code, nostdlib: false) do |factory|
      builder = Interface::Builder.new(factory, implicitly_returns_nil: true)
      subtyping = Subtyping::Check.new(builder: builder)

      code.merge(inline_code).each do |path, content|
        source = Source.parse(content, path: Pathname(path), factory: factory)
        with_standard_construction(subtyping, source) do |construction, typing|
          if source.node
            construction.synthesize(source.node)
          end

          typings[path] = typing
        end
      end
    end

    yield typings if block_given?

    config = untyped_receiver ? {} : { Diagnostic::Ruby::UntypedReceiver => nil }
    formatter = Diagnostic::LSPFormatter.new(config)

    diagnostics = typings.transform_values do |typing|
      typing.errors.filter_map do |error|
        if lsp = formatter.format(error)
          Expectations::Diagnostic.from_lsp(lsp)
        end
      end
    end

    if expectations
      exps = Expectations.empty
      diagnostics.each do |path, ds|
        exps.diagnostics[path] = ds
      end
      exps.to_yaml

      assert_equal expectations, exps.to_yaml
    end
  end

  def test_setter_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SetterReturnType
            def foo=: (String) -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SetterReturnType
            def foo=(value)
              if _ = value
                return
              else
                123
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 10
            severity: ERROR
            message: |-
              Setter method `foo=` cannot have type `::Integer` because declared as type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::SetterBodyTypeMismatch
          - range:
              start:
                line: 4
                character: 6
              end:
                line: 4
                character: 12
            severity: ERROR
            message: |-
              The setter method `foo=` cannot return a value of type `nil` because declared as type `::String`
                nil <: ::String
            code: Ruby::SetterReturnTypeMismatch
      YAML
    )
  end

  def test_lambda_method
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          # @type var f: ^(Integer) -> Integer
          f = lambda {|x| x + 1 }

          g = lambda {|x| x + 1 } #: ^(Integer) -> String
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 4
              end:
                line: 4
                character: 47
            severity: ERROR
            message: 'Assertion cannot hold: no relationship between inferred type (`^(::Integer)
              -> ::Integer`) and asserted type (`^(::Integer) -> ::String`)'
            code: Ruby::FalseAssertion
      YAML
    )
  end

  def test_back_ref
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var x: String
          x = $&
          x = $'
          x = $+
          x = $,
          x = $'
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 6
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::String | nil)` to a variable of type `::String`
                (::String | nil) <: ::String
                  nil <: ::String
            code: Ruby::IncompatibleAssignment
          - range:
              start:
                line: 3
                character: 0
              end:
                line: 3
                character: 6
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::String | nil)` to a variable of type `::String`
                (::String | nil) <: ::String
                  nil <: ::String
            code: Ruby::IncompatibleAssignment
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 6
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::String | nil)` to a variable of type `::String`
                (::String | nil) <: ::String
                  nil <: ::String
            code: Ruby::IncompatibleAssignment
          - range:
              start:
                line: 5
                character: 0
              end:
                line: 5
                character: 6
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::String | nil)` to a variable of type `::String`
                (::String | nil) <: ::String
                  nil <: ::String
            code: Ruby::IncompatibleAssignment
          - range:
              start:
                line: 6
                character: 0
              end:
                line: 6
                character: 6
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::String | nil)` to a variable of type `::String`
                (::String | nil) <: ::String
                  nil <: ::String
            code: Ruby::IncompatibleAssignment
      YAML
    )
  end

  def test_type_variable_in_Set_new
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var array: _Each[Integer]
          array = [1,2,3]

          a = Set.new([1, 2, 3])
          a.each do |x|
            x.fooo
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 4
              end:
                line: 6
                character: 8
            severity: ERROR
            message: Type `::Integer` does not have method `fooo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_if_unreachable
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          x = 123 #: Integer

          if x.is_a?(String)
            foo()
          end

          if x.is_a?(Integer)
          else
            bar()
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 0
              end:
                line: 3
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 4
                character: 2
              end:
                line: 4
                character: 5
            severity: ERROR
            message: Type `::Object` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 8
                character: 0
              end:
                line: 8
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 5
            severity: ERROR
            message: Type `::Object` does not have method `bar`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_if_unreachable__if_then
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # Then branch is unreachable
          if nil then
            123
          else
            123
          end

          if nil
            123
          else
            123
          end

          if nil
            123
          end

          123 if nil
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 7
              end:
                line: 2
                character: 11
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 8
                character: 0
              end:
                line: 8
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 14
                character: 0
              end:
                line: 14
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 18
                character: 4
              end:
                line: 18
                character: 6
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_if_unreachable__if_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # Else branch is unreachable
          if 123 then
            123
          else
            123
          end

          if 123
            123
          else
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 10
                character: 0
              end:
                line: 10
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_if_unreachable__unless_then
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # Then branch is unreachable
          unless true then
            123
          else
            123
          end

          unless true
            123
          else
            123
          end

          unless true
            123
          end

          123 unless true
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 12
              end:
                line: 2
                character: 16
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 8
                character: 0
              end:
                line: 8
                character: 6
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 14
                character: 0
              end:
                line: 14
                character: 6
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 18
                character: 4
              end:
                line: 18
                character: 10
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end


  def test_if_unreachable__unless_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          # Else branch is unreachable
          unless false then
            123
          else
            123
          end

          unless false
            123
          else
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 10
                character: 0
              end:
                line: 10
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_if_unreachable__if_void
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def void: () -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # Both branches are unreachable
          if Foo.new.void
            123
          else
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end
  def test_if_unreachable__if_bot
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def bot: () -> bot
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # Both branches are unreachable
          if Foo.new.bot
            123
          else
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_case_unreachable_1
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          x = 123

          case x
          when String
            x.is_a_string
          when Integer
            x + 1
          when Array
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `untyped` but unreachable
            code: Ruby::UnreachableValueBranch
          - range:
              start:
                line: 5
                character: 4
              end:
                line: 5
                character: 15
            severity: ERROR
            message: Type `::String` does not have method `is_a_string`
            code: Ruby::NoMethod
          - range:
              start:
                line: 8
                character: 0
              end:
                line: 8
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `nil` but unreachable
            code: Ruby::UnreachableValueBranch
      YAML
    )
  end

  def test_case_unreachable_2
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = 123
          case
          when x.is_a?(String)
            x.is_a_string
          when x.is_a?(Integer)
            x+1
          when x.is_a?(Array)
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 0
              end:
                line: 3
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `untyped` but unreachable
            code: Ruby::UnreachableValueBranch
          - range:
              start:
                line: 4
                character: 4
              end:
                line: 4
                character: 15
            severity: ERROR
            message: Type `::String` does not have method `is_a_string`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_case_unreachable_3
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case x = 123
          when Integer
            x+1
          else
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `nil` but unreachable
            code: Ruby::UnreachableValueBranch
      YAML
    )
  end

  def test_flow_sensitive__csend
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = nil #: Integer?

          if x&.nonzero?
            x.no_method_in_then
          else
            x.no_method_in_else
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 4
              end:
                line: 4
                character: 21
            severity: ERROR
            message: Type `::Integer` does not have method `no_method_in_then`
            code: Ruby::NoMethod
          - range:
              start:
                line: 6
                character: 4
              end:
                line: 6
                character: 21
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `no_method_in_else`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_flow_sensitive__csend_on_pure_call
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Tree
            attr_reader right: Tree?
            attr_reader left: Tree?
            attr_reader value: Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          tree = Tree.new

          if tree.right&.left
            tree.right.left.value
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_flow_sensitive__csend_on_pure_call_defined_in_nil
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Tree
            attr_reader right: Tree?
            %a{pure} def size: () -> Integer
          end

          class NilClass
            %a{pure} def size: () -> nil
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          tree = Tree.new

          tree.right&.size
          tree.right&.size
          tree.right.size + 1

          if tree.right&.size
            tree.right.size + 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 16
              end:
                line: 5
                character: 17
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_flow_sensitive__csend2
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = nil #: Integer?

          if x&.is_a?(String)
            x.no_method_in_then
          else
            x.no_method_in_else
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 0
              end:
                line: 3
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 4
                character: 4
              end:
                line: 4
                character: 21
            severity: ERROR
            message: Type `::String` does not have method `no_method_in_then`
            code: Ruby::NoMethod
          - range:
              start:
                line: 6
                character: 4
              end:
                line: 6
                character: 21
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `no_method_in_else`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_flow_sensitive__self
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            attr_reader name: String?
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Hello.new.instance_eval do
            if self.name
              self.name + "!"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_flow_sensitive__self2
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            attr_reader name: String?

            def foo: { () [self: self] -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Hello.new.foo do
            if self.name
              Hello.new.foo do
                self.name + "!"
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 16
              end:
                line: 4
                character: 17
            severity: ERROR
            message: Type `(::String | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_flow_sensitive__self3
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            attr_reader name: String?

            def foo: { () -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Hello.new.foo do
            # @type self: Hello
            if self.name
              Hello.new.foo do
                # @type self: Hello
                self.name + "!"
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 16
              end:
                line: 6
                character: 17
            severity: ERROR
            message: Type `(::String | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_flow_sensitive__self4
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            attr_reader name: String?

            def foo: { () -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Hello.new.foo do
            # @type self: Hello
            if self.name
              Hello.new.foo do
                self.name + "!"
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_and_shortcut__truthy
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          x = [1].find { true }
          1 and return unless x
          x + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_and_shortcut__false
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          x = [1].find { true }
          false and return unless x
          x + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 2
              end:
                line: 3
                character: 3
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_or_shortcut__nil
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          x = [1].find { true }
          nil or return unless x
          x + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_or_shortcut__false
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          x = [1].find { true }
          x or return unless x
          x + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_assertion__generic_type_error
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            class Bar
            end
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            a = [] #: Array[Bar]
            a.map {|x| x } #$ Bar
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_case__local_variable_narrowing
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type foo = Integer | String | nil
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          foo = 3 #: foo

          case foo
          when Integer
            1
          when String, nil
            2
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 3, column: 6)
      node or raise

      assert_equal "::foo", typing.type_of(node: node).to_s
    end
  end

  def test_branch_unreachable__logic_type
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          x = 1
          y = x.is_a?(String)

          if y
            z = 1
          else
            z = 2
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_case__returns_nil_untyped_union
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          x = _ = 1
          y = _ = 2
          z = _ = 3

          a =
            case x
            when :foo
              y
            when :bar
              z
            end

          a.is_untyped
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 13
                character: 2
              end:
                line: 13
                character: 12
            severity: ERROR
            message: Type `nil` does not have method `is_untyped`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_case_when__no_subject__reachability
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case
          when false
            :a
          when nil
            :b
          when "".is_a?(NilClass)
            :c
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `::Symbol` but unreachable
            code: Ruby::UnreachableValueBranch
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `::Symbol` but unreachable
            code: Ruby::UnreachableValueBranch
          - range:
              start:
                line: 6
                character: 0
              end:
                line: 6
                character: 4
            severity: ERROR
            message: The branch may evaluate to a value of `::Symbol` but unreachable
            code: Ruby::UnreachableValueBranch
      YAML
    )
  end

  def test_case_when__no_subject__reachability_no_continue
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case
          when true
            :a
          when 1
            :b
          else
            :c
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_case_when__untyped_value
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          foo = true #: untyped

          case foo
          when nil
            1
          when true
            2
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_case_when__narrow_pure_call
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class CaseWhenNarrowPure
            attr_reader foo: Integer | String | Array[String]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          test = CaseWhenNarrowPure.new

          case test.foo
          when Integer
            test.foo + 1
          when String
            test.foo + ""
          else
            test.foo.each
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  RECORD_UNION_RBS = <<~RBS
    type position    = { x: Integer, y: Integer }
    type click_event = { type: "CLICK", position: position }
    type keyup_event = { type: "KEYUP", key: String }
    type event       = click_event | keyup_event
  RBS

  def test_case_when__narrow_record_union
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          case event[:type]
          when "CLICK"
            event
          when "KEYUP"
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::click_event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 7, column: 2)
      assert_equal "::keyup_event", typing.type_of(node: node).to_s
    end
  end

  def test_case_when__narrow_record_union__else
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          case event[:type]
          when "CLICK"
            event
          else
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::click_event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 7, column: 2)
      assert_equal "::keyup_event", typing.type_of(node: node).to_s
    end
  end

  def test_case_when__narrow_record_union__multiple_patterns
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          case event[:type]
          when "CLICK", "KEYUP"
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_record_union
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          if event[:type] == "CLICK"
            event
          else
            event
          end

          unless event[:type] == "CLICK"
            event
          else
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::click_event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 6, column: 2)
      assert_equal "::keyup_event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 10, column: 2)
      assert_equal "::keyup_event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 12, column: 2)
      assert_equal "::click_event", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_record_union__nilable_literal_discriminant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a = { type: "A" | nil, a: Integer }
          type b = { type: "B", b: String }
          type ab = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: ab
          if x[:type] == "B"
            x[:b].size
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_if__narrow_tuple_union__first
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Request
          end

          type args = [Request] | Array[Request] | [String, Integer] | [Array[String]]
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          args = (_ = nil) #: args

          if args.first.is_a?(Request)
            args
          else
            args
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "([::Request] | ::Array[::Request])", typing.type_of(node: node).to_s

      # `Array[Request]` may be empty, so `first` may be `nil`
      node, * = typing.source.find_nodes(line: 6, column: 2)
      assert_equal "(::Array[::Request] | [::String, ::Integer] | [::Array[::String]])", typing.type_of(node: node).to_s
    end
  end

  def test_case_when__narrow_tuple_union__index_and_last
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type pair = [:get, String] | [:post, String, Hash[Symbol, String]] | [:head, Integer]
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          pair = (_ = nil) #: pair

          case pair[1]
          when Integer
            pair
          end

          if pair.last.is_a?(Hash)
            pair
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 4)
      assert_equal "[:head, ::Integer]", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 9, column: 2)
      assert_equal "[:post, ::String, ::Hash[::Symbol, ::String]]", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_tuple_union__size
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type args = [Array[[String, String]]] | [String, String] | [String, Array[String]] | Array[Integer]
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          args = (_ = nil) #: args

          if args.size == 1
            args
          else
            args
          end

          if args.length == 3
            args
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "([::Array[[::String, ::String]]] | ::Array[::Integer])", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 6, column: 2)
      assert_equal "([::String, ::String] | [::String, ::Array[::String]] | ::Array[::Integer])", typing.type_of(node: node).to_s

      # The size of an array isn't known, so it's kept
      node, * = typing.source.find_nodes(line: 10, column: 2)
      assert_equal "::Array[::Integer]", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_tuple_union__module_and_interface_members_kept
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Request
          end

          module Mixin
          end

          interface _Named
            def name: () -> String
          end

          type args = [Request] | [Mixin] | [_Named] | [String]
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          args = (_ = nil) #: args

          case args.first
          when Request
            args
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      # A `Request` may include `Mixin` or satisfy `_Named`, so only `[String]` is dropped
      node, * = typing.source.find_nodes(line: 5, column: 4)
      assert_equal "([::Request] | [::Mixin] | [::_Named])", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__non_literal_key_member_kept
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type loose  = { type: String }
          type strict = { type: "CLICK" }
          type other  = { type: "OTHER" }
          type mixed  = loose | strict | other
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          m = (_ = nil) #: mixed

          case m[:type]
          when "CLICK"
            m
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "(::loose | ::strict)", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__keeps_previously_refined_pure_calls
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a = { type: "A", ?name: String, ?v: Integer | String }
          type b = { type: "B", name: String, ?v: Integer | String }
          type ab = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: ab

          return unless x[:name]
          case x[:type]
          when "A"
            x[:name].size
          end

          if x[:name] && x[:type] == "A"
            x[:name].size
          end

          if x[:v].is_a?(Integer) && x[:type] == "A"
            x[:v] + 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_narrow_record_union__refined_pure_call_is_narrowed_again_by_receiver
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a = { type: "A", v: Integer }
          type b = { type: "B", v: String? }
          type ab = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: ab

          if x[:v] && x[:type] == "A"
            x[:v] + 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_narrow_record_union__untyped_member_keeps_refined_pure_call
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a = { type: "A", v: untyped }
          type b = { type: "B", v: String }
          type ab = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: ab

          if x[:v].is_a?(Integer) && x[:type] == "A"
            x[:v]
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      _, node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::Integer", typing.type_of(node: node || raise).to_s
    end
  end

  def test_narrow_record_union__optional_key
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type opt_click = { ?type: "CLICK", position: Integer }
          type opt_keyup = { ?type: "KEYUP", key: String }
          type opt_event = opt_click | opt_keyup
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: opt_event

          case event[:type]
          when "CLICK"
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::opt_click", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__alias_preserved
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          case event[:type]
          when String
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_case_when__narrow_record_union__invalidates_dependent_pure_call
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event
          event[:position]

          case event[:type]
          when "CLICK"
            event[:position]
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 6, column: 18)
      assert_equal "::position", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_record_union__case_eq_reversed
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          if "CLICK" === event[:type]
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::click_event", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_record_union__eq_reversed_no_narrow
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          if "CLICK" == event[:type]
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_if__narrow_record_union__not_equal_no_narrow
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          if event[:type] != "CLICK"
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__optional_key_nil_check
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a = { ?type: "A", x: Integer }
          type b = { type: "B", y: Integer }
          type v = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          v = (_ = nil) #: v

          if v[:type].nil?
            v[:x]
          end

          # Re-declared so the narrowing above doesn't leak into the env below.
          v = (_ = nil) #: v

          if v[:type]
            v
          else
            v[:x]
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 7)
      assert_equal "::Integer", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 11, column: 2)
      assert_equal "::v", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 13, column: 7)
      assert_equal "::Integer", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__is_a_no_narrow
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event

          if event[:type].is_a?(String)
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 4, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__member_without_key_kept
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type click_event = { type: "CLICK", position: Integer }
          type keyup_event = { type: "KEYUP", key: String }
          type other       = { name: String }
          type ev          = click_event | keyup_event | other
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          ev = (_ = nil) #: ev

          case ev[:type]
          when "CLICK"
            ev
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "(::click_event | ::other)", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__alias_key_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type a_kind = "A"
          type a = { type: a_kind, x: Integer }
          type b = { type: "B", y: Integer }
          type ab = a | b
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          v = (_ = nil) #: ab

          case v[:type]
          when "B"
            v
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::b", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__union_key_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type e1 = { type: "A" | "B" }
          type e2 = { type: "C" }
          type ev = e1 | e2
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          ev = (_ = nil) #: ev

          case ev[:type]
          when "C"
            ev
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::e2", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__nested_hash_key_no_narrow
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type e1 = { type: { kind: "A" } }
          type e2 = { type: "C" }
          type ev = e1 | e2
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          ev = (_ = nil) #: ev

          case ev[:type]
          when "C"
            ev
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::ev", typing.type_of(node: node).to_s
    end
  end

  def test_narrow_record_union__non_lvar_receiver_and_dynamic_key_no_narrow
    run_type_check_test(
      signatures: { "a.rbs" => RECORD_UNION_RBS },
      code: {
        "a.rb" => <<~RUBY
          event = (_ = nil) #: event
          k = :type #: Symbol

          if (event2 = event)[:type] == "CLICK"
            event2
          end

          if event[k] == "CLICK"
            event
          end

          if event.fetch(:type) == "CLICK"
            event
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    ) do |typings|
      typing = typings["a.rb"] or raise

      node, * = typing.source.find_nodes(line: 5, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 9, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s

      node, * = typing.source.find_nodes(line: 13, column: 2)
      assert_equal "::event", typing.type_of(node: node).to_s
    end
  end

  def test_case_when__bool_value
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          foo = true #: bool

          case foo
          when false
            1
          when true
            2
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_inference__nested_block
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          a = 123.yield_self do
            "abc".yield_self do
              :hogehoge
            end
          end

          a.is_symbol
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 7
                character: 2
              end:
                line: 7
                character: 11
            severity: ERROR
            message: Type `::Symbol` does not have method `is_symbol`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__nested_block_free_variable
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo[T]
            def foo: () -> T
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # Type error is reported because `::Symbol`` cannot be `T`
          class Foo
            def foo
              "".yield_self do
                :symbol
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 6
              end:
                line: 3
                character: 9
            severity: ERROR
            message: |-
              Cannot allow method body have type `::Symbol` because declared as type `T`
                ::Symbol <: T
            code: Ruby::MethodBodyTypeMismatch
        YAML
    )
  end

  def test_type_inference__block_call_masgn
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.pair: () -> [Integer, String]
            def self.ints: () -> Array[Integer]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a, b = BlockCall.measure { BlockCall.pair }
          a.foo
          b.foo

          c, d = BlockCall.measure do
            [1, "foo"]
          end
          c.foo
          d.foo

          e, f = [BlockCall.measure { 1 }, :foo]
          e.foo

          g, h = BlockCall.measure { BlockCall.ints }
          g.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 2
              end:
                line: 2
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 3
                character: 2
              end:
                line: 3
                character: 5
            severity: ERROR
            message: Type `::String` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 8
                character: 2
              end:
                line: 8
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 5
            severity: ERROR
            message: Type `::String` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 12
                character: 2
              end:
                line: 12
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 15
                character: 2
              end:
                line: 15
                character: 5
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_masgn_variables
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.pair: () -> [Integer, String]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var a: Integer?
          a, b = BlockCall.measure { BlockCall.pair }
          b.foo

          c = 1
          d = 2
          c, d = BlockCall.measure { ["foo", 3] }
          c.foo
          d.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 2
              end:
                line: 3
                character: 5
            severity: ERROR
            message: Type `::String` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 8
                character: 2
              end:
                line: 8
                character: 5
            severity: ERROR
            message: Type `::String` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_hint
    # The block body is typed with the hint, and `Box` gets `Integer?` from the hint because it's invariant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.wrap: [A] () { () -> A } -> BlockCall::Box[A]
          end

          class BlockCall::Box[A]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var x: [:ok, untyped]
          x = BlockCall.measure { [:ok, 1] }

          # @type var y: BlockCall::Box[Integer?]
          y = BlockCall.wrap { 1 }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_inference__block_call_hint_unsatisfiable
    # The hint is ignored, and the mismatch is reported at the assignment
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var x: String
          x = BlockCall.measure { 1 }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 27
            severity: ERROR
            message: |-
              Cannot assign a value of type `::Integer` to a variable of type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::IncompatibleAssignment
      YAML
    )
  end

  def test_type_inference__block_call_hint_jump
    # The values of `next` are given to the type variable, and the values of `break` to the block call
    # `a` and `c` are `Integer?`
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a, b = BlockCall.measure do
            next [nil, nil] if BlockCall.cond
            [1, "foo"]
          end
          a.foo

          c, d = BlockCall.measure do
            break [nil, nil] if BlockCall.cond
            [1, "foo"]
          end
          c.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 5
            severity: ERROR
            message: Type `(nil | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 11
                character: 2
              end:
                line: 11
                character: 5
            severity: ERROR
            message: Type `(nil | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_hint_next
    # The hint is ignored when the value of `next` is incompatible with it, and the mismatch is reported at the assignment, as it is for the block body
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # @type var x: String
          x = BlockCall.measure do
            next 1 if BlockCall.cond
            "foo"
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 5
                character: 3
            severity: ERROR
            message: |-
              Cannot assign a value of type `(::Integer | ::String)` to a variable of type `::String`
                (::Integer | ::String) <: ::String
                  ::Integer <: ::String
                    ::Numeric <: ::String
                      ::Object <: ::String
                        ::BasicObject <: ::String
            code: Ruby::IncompatibleAssignment
      YAML
    )
  end

  def test_type_inference__block_call_break_type_variable
    # The value of `break` has the type of a type variable that is solved after the block body, and gets the solution
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.gen: [A] () { (A) -> A } -> A
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = BlockCall.gen do |x|
            break x if BlockCall.cond
            1
          end
          a.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_break_overload
    # The value of `break` is typed with each of the overloads of `over`, and the type is from the one that is chosen
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.each_int: () { (Integer) -> void } -> self
            def self.over: (Array[Integer], untyped, String) -> void
                         | (Array[String], untyped, Integer) -> void
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = BlockCall.each_int do |i|
            BlockCall.over(z = [], (if BlockCall.cond then break z else 1 end), 1)
          end
          a.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 2
              end:
                line: 4
                character: 5
            severity: ERROR
            message: Type `(singleton(::BlockCall) | ::Array[::String])` does not have method
              `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_jump_scope
    # The `break` and `next` in the nested blocks and loops are not of the outer block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.each_int: () { (Integer) -> void } -> self
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = BlockCall.each_int do |i|
            BlockCall.each_int { break "foo" }
            while BlockCall.cond
              break :sym
            end
            -> { next 1.0 }
            break 3 if i > 1
          end
          a.foo

          b = BlockCall.measure do
            BlockCall.measure { next "foo" }
            -> { next 1.0 }
            next 3 if BlockCall.cond
            :sym
          end
          b.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 5
            severity: ERROR
            message: Type `(singleton(::BlockCall) | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 17
                character: 2
              end:
                line: 17
                character: 5
            severity: ERROR
            message: Type `(::Integer | ::Symbol)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_break
    # The block call evaluates to the return type of the method or the values of `break`
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.map_like: [A] () { () -> A } -> Array[A]
            def self.each_int: () { (Integer) -> void } -> self
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = BlockCall.measure do
            break 1 if BlockCall.cond
            "foo"
          end
          a.foo

          b = BlockCall.map_like do
            break :sym if BlockCall.cond
            "foo"
          end
          b.foo

          c = BlockCall.each_int do |i|
            break i if i > 1
          end
          c.foo

          d = BlockCall.each_int do |i|
            break if i > 1
          end
          d.foo

          # @type var e: Array[Integer] | singleton(BlockCall)
          e = BlockCall.each_int do |i|
            break [] if i > 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 5
            severity: ERROR
            message: Type `(::String | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 11
                character: 2
              end:
                line: 11
                character: 5
            severity: ERROR
            message: Type `(::Array[::String] | ::Symbol)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 16
                character: 2
              end:
                line: 16
                character: 5
            severity: ERROR
            message: Type `(singleton(::BlockCall) | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 21
                character: 2
              end:
                line: 21
                character: 5
            severity: ERROR
            message: Type `(singleton(::BlockCall) | nil)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__block_call_next
    # The block evaluates to the values of `next`, which are given to the type variables
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.measure: [A] () { () -> A } -> A
            def self.ints: () { (Integer) -> Integer } -> void
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = BlockCall.measure do
            next 1 if BlockCall.cond
            "foo"
          end
          a.foo

          b = -> do
            next 1 if BlockCall.cond
            "foo"
          end
          b.foo

          BlockCall.ints do |i|
            next "foo" if BlockCall.cond
            i
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 5
            severity: ERROR
            message: Type `(::Integer | ::String)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 11
                character: 2
              end:
                line: 11
                character: 5
            severity: ERROR
            message: Type `^() -> (::String | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 14
                character: 2
              end:
                line: 14
                character: 12
            severity: ERROR
            message: |-
              Cannot break with a value of type `::String` because type `::Integer` is assumed
                ::String <: ::Integer
                  ::Object <: ::Integer
                    ::BasicObject <: ::Integer
            code: Ruby::BreakTypeMismatch
      YAML
    )
  end

  def test_type_inference__loop_break
    # The loop evaluates to `nil` or the values of `break`
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class BlockCall
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = while BlockCall.cond
            break 1 if BlockCall.cond
          end
          a.foo

          b = (begin
            break "foo" if BlockCall.cond
          end until BlockCall.cond)
          b.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 2
              end:
                line: 4
                character: 5
            severity: ERROR
            message: Type `(nil | ::Integer)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 5
            severity: ERROR
            message: Type `(nil | ::String)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_inference__for_break
    # The `for` loop evaluates to the collection or the values of `break`
    # The `break` and `next` in the loop are not of the outer block or loop
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class ForTest
            def self.ints: () -> Array[Integer]
            def self.measure: [A] () { () -> A } -> A
            def self.cond: () -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = ForTest.ints.each do |i|
            f = for j in [1, 2]
              break :sym if ForTest.cond
            end
            f.foo
          end
          a.foo

          b = ForTest.measure do
            for j in [1, 2]
              next "str" if ForTest.cond
            end
            1
          end
          b.foo

          c = while ForTest.cond
            for j in [1, 2]
              break 1.0 if ForTest.cond
            end
          end
          c.foo

          for j in [1, 2]
            break if ForTest.cond
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 4
              end:
                line: 5
                character: 7
            severity: ERROR
            message: Type `(::Array[::Integer] | ::Symbol)` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 7
                character: 2
              end:
                line: 7
                character: 5
            severity: ERROR
            message: Type `::Array[::Integer]` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 11
                character: 4
              end:
                line: 11
                character: 14
            severity: ERROR
            message: The value given to next will be ignored
            code: Ruby::UnexpectedJumpValue
          - range:
              start:
                line: 15
                character: 2
              end:
                line: 15
                character: 5
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 22
                character: 2
              end:
                line: 22
                character: 5
            severity: ERROR
            message: Type `nil` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_type_narrowing__local_variable_safe_navigation_operator
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            type context = [context, String | false] | nil
            def foo: (context) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def foo(context)
              context&.[](0)
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_narrowing__union_send
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Object
            def present?: () -> bool
          end

          class NilClass
            def present?: () -> false
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = [1].first
          a + 1 if a.present?
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_narrowing__union_send2
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            attr_reader foo: String?

            def foo!: () -> void
          end

          class Bar
            attr_reader foo: nil
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          foo = rand > 0.1 ? Foo.new : Bar.new
          if x = foo.foo
            foo.foo!
            x + ""
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  # Regression test for `==` narrowing against a literal whose superclass is the
  # receiver type. `Symbol`/`Integer`/`String` include the corresponding literal
  # values, so the truthy branch is reachable.
  def test_type_narrowing__literal_equality_with_supertype
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class A
            def foo_symbol: (Symbol symbol) -> void
            def foo_integer: (Integer integer) -> void
            def foo_string: (String string) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class A
            def foo_symbol(symbol)
              if symbol == :qux
                puts "qux"
              else
                puts "other"
              end
            end

            def foo_integer(integer)
              if integer == 1
                puts "one"
              else
                puts "other"
              end
            end

            def foo_string(string)
              if string == "x"
                puts "x"
              else
                puts "other"
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_narrowing__literal_equality_with_eql_and_equal
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class A
            def foo: () -> (String | :some_symbol)
            def bar: () -> ("foo" | "bar")
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class A
            def foo
              "hello"
            end

            def bar
              "foo"
            end
          end

          a = A.new

          x = a.foo
          if x.eql?(:some_symbol)
            # @type var sym: :some_symbol
            sym = x
          else
            # @type var str: String
            str = x
          end

          y = a.foo
          if y.equal?(:some_symbol)
            # @type var sym: :some_symbol
            sym = y
          else
            # Symbols are interned, so the else branch is narrowed
            # @type var str: String
            str = y
          end

          z = a.bar
          if z.eql?("foo")
            # @type var foo: "foo"
            foo = z
          else
            # @type var bar: "bar"
            bar = z
          end

          w = a.bar
          if w.equal?("foo")
            # @type var foo: "foo"
            foo = w
          else
            # Equal strings may be distinct objects, so the else branch is not narrowed
            # @type var union: "foo" | "bar"
            union = w
            # @type var bar: "bar"
            bar = w
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 50
                character: 2
              end:
                line: 50
                character: 9
            severity: ERROR
            message: |-
              Cannot assign a value of type `("foo" | "bar")` to a variable of type `"bar"`
                ("foo" | "bar") <: "bar"
                  "foo" <: "bar"
            code: Ruby::IncompatibleAssignment
      YAML
    )
  end

  def test_type_narrowing__class_object_equality
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class A
            def klass: () -> Class
            def mod: () -> Module
            def value: () -> (String | Integer)
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          # @type method test: (A) -> void
          def test(a)
            k = a.klass
            if k.eql?(String)
              k.instance_methods
            else
              k.instance_methods
            end

            k = a.klass
            if k.equal?(String)
              k.instance_methods
            else
              k.instance_methods
            end

            m = a.mod
            if m.eql?(Kernel)
              m.instance_methods
            else
              m.instance_methods
            end

            # `v` is not narrowed to an instance of `String`, because it is compared with the class object
            v = a.value
            if v.eql?(String)
              v.unknown
            else
              v.unknown
            end

            v = a.value
            if v == String
              v.unknown
            else
              v.unknown
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 27
                character: 6
              end:
                line: 27
                character: 13
            severity: ERROR
            message: Type `(::String | ::Integer)` does not have method `unknown`
            code: Ruby::NoMethod
          - range:
              start:
                line: 29
                character: 6
              end:
                line: 29
                character: 13
            severity: ERROR
            message: Type `(::String | ::Integer)` does not have method `unknown`
            code: Ruby::NoMethod
          - range:
              start:
                line: 34
                character: 6
              end:
                line: 34
                character: 13
            severity: ERROR
            message: Type `(::String | ::Integer)` does not have method `unknown`
            code: Ruby::NoMethod
          - range:
              start:
                line: 36
                character: 6
              end:
                line: 36
                character: 13
            severity: ERROR
            message: Type `(::String | ::Integer)` does not have method `unknown`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_argument_error__unexpected_unexpected_positional_argument
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: () -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new.foo(hello_world: true)
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 12
              end:
                line: 1
                character: 23
            severity: ERROR
            message: Unexpected keyword argument
            code: Ruby::UnexpectedKeywordArgument
      YAML
    )
  end

  def test_type_assertion__type_error
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          nil #: Int
          [1].map {} #$ Int
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 7
              end:
                line: 1
                character: 10
            severity: ERROR
            message: Cannot find type `::Int`
            code: Ruby::RBSError
          - range:
              start:
                line: 2
                character: 14
              end:
                line: 2
                character: 17
            severity: ERROR
            message: Cannot find type `::Int`
            code: Ruby::RBSError
      YAML
    )
  end

  def test_nilq_unreachable
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          if 1.nil?
            123
          else
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_type_case__type_variable
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def foo: [A] (A) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def foo(x)
              case x
              when Hash
                123
              when String
                123
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_lambda__hint_is_untyped
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          a = _ = ->(x) { x + 1 }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_safe_navigation_operator__or_hint
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def foo: (Integer?) -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def foo(a)
              a&.then {|x| x.infinite? } || -1
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_type_check__elsif
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          x = nil #: Symbol?

          if x.is_a?(Integer)
            1
          elsif x.is_a?(String)
            2
          elsif x.is_a?(NilClass)
            3
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 0
              end:
                line: 3
                character: 2
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
          - range:
              start:
                line: 5
                character: 0
              end:
                line: 5
                character: 5
            severity: ERROR
            message: The branch is unreachable
            code: Ruby::UnreachableBranch
      YAML
    )
  end

  def test_untyped_nilp
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          a = _ = nil

          if a.nil?
            1
          else
            2
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_paren_conditional
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          a = [1].first
          b = [2].first

          if (a && b)
            a + b
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_self_constant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class ConstantTest
            NAME: String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class ConstantTest
            self::NAME
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_class_narrowing
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          module Foo
            def self.foo: () -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          klass = Class.new()

          if klass < Foo
            klass.foo()
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_calls_with_index_writer_methods
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class WithIndexWriter
            def []=: (String, String) -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          obj = WithIndexWriter.new
          obj.[]=("hoge", "huga").foo
          obj&.[]=("hoge", "huga").foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 24
              end:
                line: 2
                character: 27
            severity: ERROR
            message: Type `::Integer` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 3
                character: 25
              end:
                line: 3
                character: 28
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_underscore_opt_param
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: (?String, *untyped, **untyped) -> void

            def bar: () { (?String, *untyped, **untyped) -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo(_ = "", *_, **_)
              bar {|_ = "", *_, **_| }
            end

            def bar
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_rescue_assignment
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          begin
            x = 123
          rescue
            raise
          end

          x + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_ensure_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          begin
            x = "hello"
            x + ""
          ensure
            # @type var x: String?
            if x
              x + ""
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_defined?
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          defined? foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_string_match
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          "" =~ ""
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 8
            severity: ERROR
            message: |-
              Cannot find compatible overloading of method `=~` of type `::String`
              Method types:
                def =~: (::Regexp) -> (::Integer | nil)
                      | [T] (::String::_MatchAgainst[::String, T]) -> T
            code: Ruby::UnresolvedOverloading
      YAML
    )
  end

  def test_big_literal_union_type
    names = 100.times.map {|i| "'#{i}'"}

    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type names = #{names.join(" | ")}
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: names
          x + ""
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_nilp_flow_sensitive_typing_error__or
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Event
            attr_reader pubkey: String?
            attr_reader id: String?
            attr_reader sig: String?

            def foo: (String, String, String) -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          event = Event.new()

          return if event.pubkey.nil? || event.id.nil? || event.sig.nil?

          event.pubkey.strip
          event.id.size
          event.sig.encoding
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_nilp_flow_sensitive_typing_error__and
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Event
            attr_reader pubkey: String?
            attr_reader id: String?
            attr_reader sig: String?

            def foo: (String, String, String) -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          event = Event.new()

          return unless !event.pubkey.nil? && !event.id.nil? && !event.sig.nil?

          event.pubkey.strip
          event.id.size
          event.sig.encoding
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_method_call__untyped
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def f: (?) -> void

            def g: () { (?) -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          hello = Hello.new()

          hello.f(1, 2, 3)
          hello.f() { }
          hello.f(&-> { 1 })

          hello.g {|x,y| x + y }
          hello.g(&-> (x, y) { x + y })
          hello.g(&-> (x) { x.foo })
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_method_call__untyped_block_body
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def f: (?) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          hello = Hello.new()

          hello.f() do |x|
            # @type var x: String
            x.foo
            1.bar
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 4
              end:
                line: 5
                character: 7
            severity: ERROR
            message: Type `::String` does not have method `foo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 6
                character: 4
              end:
                line: 6
                character: 7
            severity: ERROR
            message: Type `::Integer` does not have method `bar`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_method_def__untyped
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def f: (?) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def f(x, y, z)
              x + y + z
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_method_yield__untyped
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def f: () { (?) -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def f(&block)
              yield 1, 2, 3
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_args_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello
            def foo: (String) -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Hello
            def foo(x) #: Integer
              3
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_struct_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Hello < Data
            attr_reader name(): String

            def self.new: (String name) -> instance
                        | (name: String) -> instance
          end

          class World < Struct[untyped]
            attr_accessor size(): Integer

            def self.new: (Integer size) -> instance
                        | (size: Integer) -> instance
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Hello = Data.define(
            :name #: String
          )

          World = Struct.new(
            :size #: Integer
          )
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer
            attr_reader unit(): String

            def self.new: (Integer amount, String unit) -> instance
                        | (amount: Integer, unit: String) -> instance

            def to_s: () -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount, :unit) do
            def to_s
              "\#{amount} \#{unit}"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block__body_type_mismatch
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer

            def to_s: () -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
            def to_s
              amount
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 10
            severity: ERROR
            message: |-
              Cannot allow method body have type `::Integer` because declared as type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::MethodBodyTypeMismatch
      YAML
    )
  end

  def test_data_define_block__undeclared_method
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
            def foo
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 9
            severity: ERROR
            message: Method `::Measure#foo` is not declared in RBS
            code: Ruby::UndeclaredMethodDefinition
      YAML
    )
  end

  def test_data_define_block__singleton_method
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer

            def self.new: (amount: Integer) -> instance
            def self.parse: (String) -> Measure
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
            def self.parse(string)
              new(amount: Integer(string))
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block__cbase
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer

            def to_s: () -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = ::Data.define(:amount) do
            def to_s
              amount.to_s
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block__empty_body
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block__super_reader
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
            def amount = super
          end
        RUBY
      },
      # `Data.define` defines the readers on the returned class itself, so a reader override in
      # the block replaces them and `super` raises NoMethodError at runtime. The diagnostic
      # matches the runtime behavior. (The inheritance form `class Measure < Data.define(...)`
      # keeps the readers on the anonymous superclass, so `super` works there.)
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 15
              end:
                line: 2
                character: 20
            severity: ERROR
            message: No superclass method `amount` defined
            code: Ruby::UnexpectedSuper
      YAML
    )
  end

  def test_data_define_block__implements_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Measure < Data
            attr_reader amount(): Integer
          end

          class Other
            def foo: () -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Measure = Data.define(:amount) do
            # @implements Other

            def foo
              1
            end
          end
        RUBY
      },
      # An explicit `@implements` annotation takes precedence over the assigned constant
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_data_define_block__nonclass_constant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          Frame: Integer
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Frame = Data.define(:a) do
            def b = 1
          end
        RUBY
      },
      # The constant is declared but is not a class
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 7
            severity: ERROR
            message: Method `b` is defined in undeclared module
            code: Ruby::MethodDefinitionInUndeclaredModule
      YAML
    )
  end

  def test_data_define_block__initialize_super
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Frame < Data
            attr_reader name(): String
            attr_reader elems(): Array[String]

            def self.new: (name: String, ?elems: Array[String]) -> instance

            def initialize: (name: String, ?elems: Array[String]) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Frame = Data.define(:name, :elems) do
            def initialize(name:, elems: [])
              super(name: name, elems: elems)
            end
          end
        RUBY
      },
      # The `UnexpectedKeywordArgument` diagnostics are a pre-existing limitation, not specific to
      # the block form: RBS core doesn't declare `Data#initialize`, so `super` resolves to
      # `Object#initialize`. `class Frame < Data.define(:name, :elems)` reports exactly the same.
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 10
              end:
                line: 3
                character: 14
            severity: ERROR
            message: Unexpected keyword argument
            code: Ruby::UnexpectedKeywordArgument
          - range:
              start:
                line: 3
                character: 22
              end:
                line: 3
                character: 27
            severity: ERROR
            message: Unexpected keyword argument
            code: Ruby::UnexpectedKeywordArgument
      YAML
    )
  end

  def test_data_define_block__unassigned
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          ::Data.define(:foo) do
            def self.bar
            end
          end
        RUBY
      },
      # No `Ruby::UnexpectedError` -- the `def self.bar` used to crash with
      # `Unexpected self_type: untyped` because the type of `self` in the block cannot be solved
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 11
              end:
                line: 2
                character: 14
            severity: ERROR
            message: Method `bar` is defined in undeclared module
            code: Ruby::MethodDefinitionInUndeclaredModule
      YAML
    )
  end

  def test_data_define_block__undeclared_constant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Frame = Data.define(:a) do
            def self.b
            end
          end
        RUBY
      },
      # No `Ruby::UnexpectedError` even when the constant is not declared in RBS
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 5
            severity: ERROR
            message: 'Cannot find the declaration of constant: `Frame`'
            code: Ruby::UnknownConstant
          - range:
              start:
                line: 2
                character: 11
              end:
                line: 2
                character: 12
            severity: ERROR
            message: Method `b` is defined in undeclared module
            code: Ruby::MethodDefinitionInUndeclaredModule
      YAML
    )
  end

  def test_struct_new_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class World < Struct[untyped]
            attr_accessor size(): Integer

            def double_size: () -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          World = Struct.new(:size) do
            def double_size
              size * 2
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_any_upperbound
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: [X < String?] (X) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo(x)
              if x
                x.encoding
              end

              x.encoding
            end
          end

          foo = Foo.new
          foo.foo("123") #$ String
          foo.foo("foo") #$ String?
          foo.foo(nil)
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 7
                character: 6
              end:
                line: 7
                character: 14
            severity: ERROR
            message: Type `(::String | nil)` does not have method `encoding`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_generics_upperbound_default
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo[X = Integer]
            def foo: (X) -> X
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo(x)
              x
            end
          end

          x = Foo.new
          x.foo(1) + 1

          y = Foo.new #: Foo[String]
          y.foo("foo") + ""

          z = Foo.new #: Foo
          z.foo(1) + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_record__optional_key__assignment
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          # @type var record: { id: Integer, ?name: String }

          record = { id: 123, name: "Hello" }
          record = { id: 123 }

          record = { id: 123, name: 123 }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 0
              end:
                line: 6
                character: 31
            severity: ERROR
            message: |-
              Cannot assign a value of type `{ :id => ::Integer, ?:name => ::Integer }` to a variable of type `{ :id => ::Integer, ?:name => ::String }`
                { :id => ::Integer, ?:name => ::Integer } <: { :id => ::Integer, ?:name => ::String }
                  ::Integer <: ::String
                    ::Numeric <: ::String
                      ::Object <: ::String
                        ::BasicObject <: ::String
            code: Ruby::IncompatibleAssignment
      YAML
    )
  end

  def test_record__optional_key__get
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          # @type var record: { id: Integer, ?name: String }

          record = _ = nil

          record[:id] + 1
          record[:name] + ""

          record.fetch(:id) + 1
          record.fetch(:name) + ""
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 14
              end:
                line: 6
                character: 15
            severity: ERROR
            message: Type `(::String | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_generics__tuple
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo[X < Object?]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = Foo.new #$ [Integer]
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_yield_self_union
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = (_ = nil) #: String | Integer
          x.yield_self do
            ""
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_class_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def initialize: (Integer) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new(1).class.fooo
          Foo.class.barr
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 17
              end:
                line: 1
                character: 21
            severity: ERROR
            message: Type `singleton(::Foo)` does not have method `fooo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 2
                character: 10
              end:
                line: 2
                character: 14
            severity: ERROR
            message: Type `::Class` does not have method `barr`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_record_type__keys
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          a = { 1 => "one", "two" => 2, true => [] } #: { 1 => String, "two" => Integer, true => Array[String] }

          a[1] + ""
          a["two"] + 1
          a[true].pop
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_implicitly_returns_nil
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            %a{implicitly-returns-nil} def foo: () -> Integer

            def bar: (Integer) -> String
                   | %a{implicitly-returns-nil} () -> String

            alias baz foo
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          foo = Foo.new
          foo.foo + 1

          foo.bar(1) + ""

          foo.bar() + ""

          foo.baz + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 8
              end:
                line: 2
                character: 9
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
          - range:
              start:
                line: 6
                character: 10
              end:
                line: 6
                character: 11
            severity: ERROR
            message: Type `(::String | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_untyped_hash
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          { foo: 1} #: Hash[untyped, untyped] | String
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_empty_collection
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = []
          b = {}

          x = [] #: Array[String]
          y = {} #: Hash[String, untyped]

          t = [] #: untyped
          s = {} #: untyped
        RUBY
      },
      expectations: <<~YAML
      ---
      - file: a.rb
        diagnostics:
        - range:
            start:
              line: 1
              character: 4
            end:
              line: 1
              character: 6
          severity: ERROR
          message: Empty array doesn't have type annotation
          code: Ruby::UnannotatedEmptyCollection
        - range:
            start:
              line: 2
              character: 4
            end:
              line: 2
              character: 6
          severity: ERROR
          message: Empty hash doesn't have type annotation
          code: Ruby::UnannotatedEmptyCollection
      YAML
    )
  end

  def test_masgn_splat
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          array = %w(a b c)
          a, b = *//.match('hoge')

          a.ffffff
          b.ffffff
        RUBY
      },
      expectations: <<~YAML
      ---
      - file: a.rb
        diagnostics:
        - range:
            start:
              line: 4
              character: 2
            end:
              line: 4
              character: 8
          severity: ERROR
          message: Type `(::String | nil)` does not have method `ffffff`
          code: Ruby::NoMethod
        - range:
            start:
              line: 5
              character: 2
            end:
              line: 5
              character: 8
          severity: ERROR
          message: Type `(::String | nil)` does not have method `ffffff`
          code: Ruby::NoMethod
      YAML
    )
  end

  def test_class_module_mismatch
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
          end

          module Bar
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          module Foo
          end

          class Bar
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 7
              end:
                line: 1
                character: 10
            severity: ERROR
            message: \"::Foo is declared as a class in RBS\"
            code: Ruby::ClassModuleMismatch
          - range:
              start:
                line: 4
                character: 6
              end:
                line: 4
                character: 9
            severity: ERROR
            message: \"::Bar is declared as a module in RBS\"
            code: Ruby::ClassModuleMismatch
      YAML
    )
  end

  def test_unknown_record_key
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          var = { name: "soutaro", email: "soutaro@example.com" } #: { name: String }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 25
              end:
                line: 1
                character: 30
            severity: ERROR
            message: Unknown key `:email` is given to a record type
            code: Ruby::UnknownRecordKey
      YAML
    )
  end

  def test_undeclared_method
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo = nil

            def self.foo = nil
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 9
            severity: ERROR
            message: Method `::Foo#foo` is not declared in RBS
            code: Ruby::UndeclaredMethodDefinition
          - range:
              start:
                line: 4
                character: 11
              end:
                line: 4
                character: 14
            severity: ERROR
            message: Method `::Foo.foo` is not declared in RBS
            code: Ruby::UndeclaredMethodDefinition
      YAML
    )
  end

  def test_undeclared_method2
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo = nil
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 6
              end:
                line: 1
                character: 9
            severity: ERROR
            message: 'Cannot find the declaration of class: `Foo`'
            code: Ruby::UnknownConstant
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 9
            severity: ERROR
            message: Method `foo` is defined in undeclared module
            code: Ruby::MethodDefinitionInUndeclaredModule
      YAML
    )
  end

  def test_when__assertion
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = case [1,2,3].sample
          when Integer
            ["foo", 1] #: [String, Integer]
          end

          a.foo()  # To confirm the type of `a`
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 2
              end:
                line: 6
                character: 5
            severity: ERROR
            message: Type `([::String, ::Integer] | nil)` does not have method `foo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_when__type_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = [1, ""].sample

          case
          when 1.even?
            # @type var a: String
            a + ""
          when 2.even?
            # @type var a: Integer
            a + 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_tuple_type_assertion
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          [1, ""] #: [1, "", bool]
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 24
            severity: ERROR
            message: 'Assertion cannot hold: no relationship between inferred type (`[1, \"\"]`)
              and asserted type (`[1, \"\", bool]`)'
            code: Ruby::FalseAssertion
      YAML
    )
  end

  def test_case_when__no_subject__assignment_in_when__raise_in_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case
          when 1
            v = 1
          when 2
            v = 10
          else
            raise
          end

          v + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_self_type_union_assertion
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def bar: (bool) -> self?
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def bar(var)
              return nil if var
              self
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_case_when__no_subject__assignment_in_when__no_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case
          when 1
            v = 1
          when 2
            v = 10
          else
          end

          v + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 3
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_case_when__with_subject__assignment_in_when__raise_in_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case rand(3)
          when 1
            v = 1
          when 2
            v = 10
          else
            raise
          end

          v + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_case_when__with_subject__assignment_in_when__empty_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case rand(3)
          when 1
            v = 1
          when 2
            v = 10
          else
          end

          v + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 9
                character: 2
              end:
                line: 9
                character: 3
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_case_when__with_subject__assignment_in_when__no_else
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          case rand(3)
          when 1
            v = 1
          when 2
            v = 10
          end

          v + 1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 8
                character: 2
              end:
                line: 8
                character: 3
            severity: ERROR
            message: Type `(::Integer | nil)` does not have method `+`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_deprecated_method
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            %a{steep:deprecated} def foo: () -> void

            %a{deprecated:Don't use bar} def bar: () -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new.foo()

          Foo.new.bar()
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 8
              end:
                line: 1
                character: 11
            severity: ERROR
            message: The method is deprecated
            code: Ruby::DeprecatedReference
          - range:
              start:
                line: 3
                character: 8
              end:
                line: 3
                character: 11
            severity: ERROR
            message: 'The method is deprecated: Don''t use bar'
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_method_alias
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: () -> void

            %a{steep:deprecated} alias bar foo
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new.bar()
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 8
              end:
                line: 1
                character: 11
            severity: ERROR
            message: The method is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_method_overload
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: () -> void
                   | %a{deprecated} (Integer) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new.foo()
          Foo.new.foo(1)
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 8
              end:
                line: 2
                character: 11
            severity: ERROR
            message: The method is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_class_module
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          %a{deprecated} class Foo
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 3
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_class_module_alias
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          %a{deprecated} class Foo
          end

          class Bar = Foo

          %a{deprecated} class Baz = Foo
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Bar
          Baz
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 3
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_constant
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          %a{deprecated} FOO: Integer
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          FOO = 123
          FOO
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 3
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 3
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_deprecated_global
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          %a{deprecated} $FOO: Integer
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          $FOO = 123
          $FOO
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 4
            severity: ERROR
            message: The global variable is deprecated
            code: Ruby::DeprecatedReference
          - range:
              start:
                line: 2
                character: 0
              end:
                line: 2
                character: 4
            severity: ERROR
            message: The global variable is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_class_module_decl__deprecated
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          %a{deprecated} class Foo end
          %a{deprecated} module Bar end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
          end
          module Bar
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 6
              end:
                line: 1
                character: 9
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
          - range:
              start:
                line: 3
                character: 7
              end:
                line: 3
                character: 10
            severity: ERROR
            message: The constant is deprecated
            code: Ruby::DeprecatedReference
      YAML
    )
  end

  def test_argument_forwarding__dynamic
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: (?) -> void

            def bar: (Integer) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo(...)
              bar(...)
            end

            def bar(x)
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_argument_forwarding__undeclared
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def foo(...)
              1.to_s(...)
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 6
              end:
                line: 2
                character: 9
            severity: ERROR
            message: Method `::Foo#foo` is not declared in RBS
            code: Ruby::UndeclaredMethodDefinition
      YAML
    )
  end

  def test_type_check_untyped_calls_with_blocks
    run_type_check_test(
      signatures: {
      },
      code: {
        "a.rb" => <<~RUBY
          Foo
            .foo {}
            .foo {}
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 0
              end:
                line: 1
                character: 3
            severity: ERROR
            message: 'Cannot find the declaration of constant: `Foo`'
            code: Ruby::UnknownConstant
      YAML
    )
  end

  def test_generics_optional_arg #: void
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Test
            def foo: [T] (?T) { () -> T } -> T
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Test.new.foo(1) { 1 }.fooo
          Test.new.foo() { 1 }.fooo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 22
              end:
                line: 1
                character: 26
            severity: ERROR
            message: Type `::Integer` does not have method `fooo`
            code: Ruby::NoMethod
          - range:
              start:
                line: 2
                character: 21
              end:
                line: 2
                character: 25
            severity: ERROR
            message: Type `::Integer` does not have method `fooo`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_self_type__block_hint
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Test
            def self.foo: () { () [self: self] -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Test
            # @dynamic self.foo

            foo { no_such_method }
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 8
              end:
                line: 4
                character: 22
            severity: ERROR
            message: Type `singleton(::Test)` does not have method `no_such_method`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_self_type__block_annotation
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Test
            def self.foo: () { () [self: self] -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Test
            # @dynamic self.foo

            foo do
              # @type self: singleton(Test)
              no_such_method
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 6
                character: 4
              end:
                line: 6
                character: 18
            severity: ERROR
            message: Type `singleton(::Test)` does not have method `no_such_method`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_self_type__lambda_hint
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Test
            def self.foo: (^() [self: self] -> void) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Test
            # @dynamic self.foo

            foo(-> { no_such_method })
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 4
                character: 11
              end:
                line: 4
                character: 25
            severity: ERROR
            message: Type `singleton(::Test)` does not have method `no_such_method`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_block_type_comment__call
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          [1,2,3].map do |x|
            # @type block: String
            123
          end.ffffffffff
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 12
              end:
                line: 4
                character: 3
            severity: ERROR
            message: |-
              Cannot allow block body have type `::Integer` because declared as type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::BlockBodyTypeMismatch
          - range:
              start:
                line: 4
                character: 4
              end:
                line: 4
                character: 14
            severity: ERROR
            message: Type `::Array[::String]` does not have method `ffffffffff`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_block_type_comment__untyped
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          (_ = 123).foo do
            # @type block: String
            123
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 14
              end:
                line: 4
                character: 3
            severity: ERROR
            message: |-
              Cannot allow block body have type `::Integer` because declared as type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::BlockBodyTypeMismatch
      YAML
    )
  end

  def test_block_type_comment__lambda
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          x = -> do
            # @type block: String
            123
          end
          x.ffffffffff
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 7
              end:
                line: 4
                character: 3
            severity: ERROR
            message: |-
              Cannot allow block body have type `::Integer` because declared as type `::String`
                ::Integer <: ::String
                  ::Numeric <: ::String
                    ::Object <: ::String
                      ::BasicObject <: ::String
            code: Ruby::BlockBodyTypeMismatch
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 12
            severity: ERROR
            message: Type `^() -> ::String` does not have method `ffffffffff`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_splat_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def foo: () { ([Integer, String]) -> void } -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          Foo.new.foo do |x, *|
            x + 1
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_unnamed_splat_method_definition
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def bar: (Integer, *String) -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def bar(x, *)
              x + 1
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_unnamed_kwsplat_method_definition
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Foo
            def bar: (x: Integer, **String) -> Integer
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class Foo
            def bar(x:, **)
              x + 1
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline__module_include
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          module M[T]
            def foo: () -> T
          end
        RBS
      },
      inline_code: {
        "a.rb" => <<~RUBY
          class Foo
            include M #[String]
          end

          Foo.new.foo.bar
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 5
                character: 12
              end:
                line: 5
                character: 15
            severity: ERROR
            message: Type `::String` does not have method `bar`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_inline__attributes
    run_type_check_test(
      signatures: {},
      inline_code: {
        "a.rb" => <<~RUBY
          class Foo
            attr_reader :foo

            attr_writer :bar #: Integer

            # @rbs skip
            attr_accessor :baz
          end

          foo = Foo.new
          foo.foo.bar
          foo.bar = ""
          foo.baz
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 12
                character: 10
              end:
                line: 12
                character: 12
            severity: ERROR
            message: |-
              Cannot pass a value of type `::String` as an argument of type `::Integer`
                ::String <: ::Integer
                  ::Object <: ::Integer
                    ::BasicObject <: ::Integer
            code: Ruby::ArgumentTypeMismatch
          - range:
              start:
                line: 13
                character: 4
              end:
                line: 13
                character: 7
            severity: ERROR
            message: Type `::Foo` does not have method `baz`
            code: Ruby::NoMethod
      YAML
    )
  end

  def test_inline__inheritance
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Parent
            def foo: () -> String
          end

          class GenericParent[T]
            def bar: () -> T
          end
        RBS
      },
      inline_code: {
        "a.rb" => <<~RUBY
          class Child < Parent
            def call_foo
              foo
            end
          end

          class GenericChild < GenericParent #[Integer]
            def call_bar
              bar + 1
            end
          end

          class StringChild < GenericParent #[String]
            def call_bar
              bar + "!"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline__instance_variables
    run_type_check_test(
      signatures: {
      },
      inline_code: {
        "a.rb" => <<~RUBY
          class Foo
            # @rbs @name: String

            def initialize
              @name = "Soutaro"
            end

            def to_s
              "{ name => #{@name.inspect} }"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_basic
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class MyClass
            CONSTANT = "hello" #: String
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_type_mismatch
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class MyClass
            NUMBER = 42 #: String
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 11
              end:
                line: 2
                character: 23
            severity: ERROR
            message: 'Assertion cannot hold: no relationship between inferred type (`::Integer`)
              and asserted type (`::String`)'
            code: Ruby::FalseAssertion
      YAML
    )
  end

  def test_inline_constant_declaration_with_complex_type
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class MyClass
            CONFIG = { name: "test", count: 42 } #: Hash[Symbol, String | Integer]
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_nested_class
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class Outer
            class Inner
              VALUE = ["a", "b", "c"] #: Array[String]
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_module
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          module MyModule
            DEFAULT_SIZE = 100 #: Integer
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_with_nil
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class MyClass
            OPTIONAL = nil #: String?
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_generic_type
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class Container
            ITEMS = [{ "count" => 1 }, { "total" => 100 }] #: Array[Hash[String, Integer]]
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_inheritance
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class Parent
            BASE_VALUE = "parent" #: String
          end

          class Child < Parent
            CHILD_VALUE = 42 #: Integer
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_top_level
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          # Version of the library
          VERSION = "1.2.3".freeze #: String

          ITEMS = [1, "hello"] #: [Integer, String]
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_constant_declaration_type_inference
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class Config
            MAX_SIZE = 100           # Should infer as Integer
            PI = 3.14159            # Should infer as Float
            DEBUG = false           # Should infer as bool
            APP_NAME = "MyApp"      # Should infer as String
            DEFAULT_MODE = :strict  # Should infer as :strict
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_class_alias_basic
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class OriginalClass
            def foo
              "hello"
            end
          end

          MyClass = OriginalClass #: class-alias

          # Should be able to use MyClass as OriginalClass
          obj = MyClass.new
          obj.foo
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_module_alias_basic
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          module OriginalModule
            def bar
              42
            end
          end

          MyModule = OriginalModule #: module-alias

          class MyClass
            include MyModule

            def my_test
              bar
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_class_alias_with_explicit_type
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          class SomeClass
            def method1
              "test"
            end
          end

          # Using a variable that references the class
          klass = SomeClass
          AliasedClass = klass #: class-alias SomeClass

          # Should work with the explicit type annotation
          instance = AliasedClass.new
          instance.method1
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_module_alias_with_explicit_type
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          module SomeModule
            def helper
              true
            end
          end

          # Using a variable that references the module
          mod = SomeModule
          AliasedModule = mod #: module-alias SomeModule

          class TestClass
            include AliasedModule

            def use_helper
              helper
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_class_alias_nested
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          module Namespace
            class InnerClass
              def inner_method
                "inner"
              end
            end

            MyInnerClass = InnerClass #: class-alias
          end

          # Should work with nested alias
          obj = Namespace::MyInnerClass.new
          obj.inner_method
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_inline_class_alias_type_name
    run_type_check_test(
      inline_code: {
        "a.rb" => <<~RUBY
          MyString = String #: class-alias
          MyKernel = Kernel #: module-alias

          string = nil #: MyString?
          kernel = nil #: MyKernel?
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_tuple_type_with_if_branch
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          module M
            def test_if: (bool flag) -> (["yes", "ok"] | ["no", "error"])
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          module M
            def test_if(flag)
              if flag
                ['yes', 'ok']
              else
                ['no', 'error']
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_or_asgn_send_chain
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class OrAssignBox[T]
            attr_accessor value: T?
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          array = OrAssignBox.new #: OrAssignBox[Array[String]]
          (array.value ||= []) << "foo"

          string = OrAssignBox.new #: OrAssignBox[String]
          (string.value ||= "").encoding

          integer = OrAssignBox.new #: OrAssignBox[Integer]
          (integer.value ||= 0) + 1

          symbol = OrAssignBox.new #: OrAssignBox[Symbol]
          (symbol.value ||= :default).to_s

          hash = OrAssignBox.new #: OrAssignBox[Hash[Symbol, String]]
          (hash.value ||= {}).keys
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_block_pass_optional_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class Object
            def stringify: (Integer value) -> String
          end

          class OptionalBlockTest
            def sum: (?untyped init) ?{ (Integer e) -> untyped } -> untyped

            def map: () ?{ (Integer element) -> String } -> Array[String]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          def stringify(value)
            value.to_s
          end

          test = OptionalBlockTest.new

          test.sum(&:to_r)
          test.sum(0, &:to_r)
          test.map(&:to_s)
          test.map(&method(:stringify))

          test.map
          test.map {|element| element.to_s }
          test.map(&(-> (element) { element.to_s }))
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_block_pass_optional_block_mismatch
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class OptionalBlockTest
            def map: () ?{ (Integer element) -> Integer } -> Array[Integer]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          OptionalBlockTest.new.map(&:to_s)
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 26
              end:
                line: 1
                character: 32
            severity: ERROR
            message: |-
              Cannot pass a value of type `^(::Integer) -> ::String` as a block-pass-argument of type `(^(::Integer) -> ::Integer | nil)`
                ^(::Integer) -> ::String <: (^(::Integer) -> ::Integer | nil)
                  ^(::Integer) -> ::String <: ^(::Integer) -> ::Integer
                    ::String <: ::Integer
                      ::Object <: ::Integer
                        ::BasicObject <: ::Integer
            code: Ruby::BlockTypeMismatch
      YAML
    )
  end

  def test_lambda_block_param_type_alias
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type callback = ^(Integer) -> void

          type optional_callback = ^(Integer) -> void | nil
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          required = -> (&blk) {
            # @type var blk: callback
            blk.call(1)
          }

          optional = -> (&blk) {
            # @type var blk: callback?
            blk&.call(1)
          }

          expanded = -> (&blk) {
            # @type var blk: optional_callback
            blk&.call(1)
          }

          inline = -> (&blk) {
            # @type var blk: ^(Integer) -> void
            blk.call(1)
          }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_lambda_block_param_type_alias_not_proc
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          type not_proc = Integer
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          lambda = -> (&blk) {
            # @type var blk: not_proc
            blk
          }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 1
                character: 13
              end:
                line: 1
                character: 17
            severity: ERROR
            message: Proc type is expected but `::not_proc` is specified
            code: Ruby::ProcTypeExpected
      YAML
    )
  end

  def test_array_literal_with_pair_interface_hint
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          interface _KeyValue[K, V]
            def to_ary: () -> [K, V]
          end

          class PairMaker
            def make: [K, V] () { (String) -> _KeyValue[K, V] } -> Hash[K, V]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          maker = PairMaker.new
          hash = maker.make {|string| [string, string.size] }
          hash.each_key {|key| key.upcase }
          hash.each_value {|value| value + 1 }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_array_literal_with_pair_interface_intersection_hint
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          interface _KeyValue[K, V]
            def to_ary: () -> [K, V]
          end

          class PairMaker
            def make_pair: () { (String) -> ([Symbol, Integer] & _KeyValue[Symbol, Integer]) } -> Hash[Symbol, Integer]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          maker = PairMaker.new
          maker.make_pair {|string| [string.to_sym, string.size] }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_array_literal_with_pair_interface_hint_two_params_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          interface _KeyValue[K, V]
            def to_ary: () -> [K, V]
          end

          class PairMaker
            def make_from_pairs: [K, V] () { (Symbol, Integer) -> _KeyValue[K, V] } -> Hash[K, V]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          maker = PairMaker.new
          hash = maker.make_from_pairs {|key, value| [key.to_s, value.to_f] }
          hash.each_key {|key| key.upcase }
          hash.each_value {|value| value.floor }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_array_literal_with_pair_interface_hint_mismatch
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          interface _KeyValue[K, V]
            def to_ary: () -> [K, V]
          end

          class PairMaker
            def make_exact: () { (String) -> _KeyValue[Symbol, Integer] } -> Hash[Symbol, Integer]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          maker = PairMaker.new
          maker.make_exact {|string| [string, 1] }
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 17
              end:
                line: 2
                character: 40
            severity: ERROR
            message: |-
              Cannot allow block body have type `[::String, ::Integer]` because declared as type `::_KeyValue[::Symbol, ::Integer]`
                [::String, ::Integer] <: ::_KeyValue[::Symbol, ::Integer]
                  () -> [::String, ::Integer] <: () -> [::Symbol, ::Integer]
                    [::String, ::Integer] <: [::Symbol, ::Integer]
                      ::String <: ::Symbol
                        ::Object <: ::Symbol
                          ::BasicObject <: ::Symbol
            code: Ruby::BlockBodyTypeMismatch
      YAML
    )
  end

  def test_defs_on_untyped_receiver
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class DefsOnUntypedReceiver
            def foo: (untyped) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class DefsOnUntypedReceiver
            def foo(object)
              def object.bar = 1
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 3
                character: 15
              end:
                line: 3
                character: 18
            severity: ERROR
            message: Method `bar` is defined in undeclared module
            code: Ruby::MethodDefinitionInUndeclaredModule
      YAML
    )
  end

  def test_sclass_method_instance_and_class_types
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassMethod
            def self.build: () -> instance

            def self.klass: () -> class

            def self.name_of: (instance) -> String

            def self.each_instance: () { (instance) -> void } -> void

            def self.not_instance: () -> instance

            def self.not_class: () -> class

            def name: () -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SclassMethod
            class << self
              def build
                new
              end

              def klass
                SclassMethod
              end

              def name_of(object)
                object.name
              end

              def each_instance
                yield new
              end

              def not_instance
                SclassMethod
              end

              def not_class
                Class.new
              end
            end

            def name
              "name"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 19
                character: 8
              end:
                line: 19
                character: 20
            severity: ERROR
            message: |-
              Cannot allow method body have type `singleton(::SclassMethod)` because declared as type `instance`
                singleton(::SclassMethod) <: instance
                  singleton(::SclassMethod) <: ::SclassMethod
                    singleton(::Object) <: ::SclassMethod
                      singleton(::BasicObject) <: ::SclassMethod
                        ::Class <: ::SclassMethod
                          ::Module <: ::SclassMethod
                            ::Object <: ::SclassMethod
                              ::BasicObject <: ::SclassMethod
            code: Ruby::MethodBodyTypeMismatch
          - range:
              start:
                line: 23
                character: 8
              end:
                line: 23
                character: 17
            severity: ERROR
            message: |-
              Cannot allow method body have type `::Class` because declared as type `class`
                ::Class <: class
                  ::Class <: singleton(::SclassMethod)
                    ::Module <: singleton(::SclassMethod)
                      ::Object <: singleton(::SclassMethod)
                        ::BasicObject <: singleton(::SclassMethod)
            code: Ruby::MethodBodyTypeMismatch
      YAML
    )
  end

  def test_sclass_method_annotations
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassMethodAnnotation
            def self.build: () -> instance

            def self.itself: (instance) -> instance
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SclassMethodAnnotation
            class << self
              def build
                # @type return: SclassMethodAnnotation
                new
              end

              def itself(object)
                # @type var object: SclassMethodAnnotation
                object
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_sclass_method_nested_def
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassMethodNestedDef
            def self.define: () -> void

            def self.build: () -> instance
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SclassMethodNestedDef
            class << self
              def define
                def build
                  new
                end
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_sclass_method_block
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassMethodBlock
            def self.build: () -> instance

            def self.build_all: () -> Array[instance]
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SclassMethodBlock
            class << self
              def build
                [1].each do
                  return new
                end

                new
              end

              def build_all
                [1].map { new }
              end
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_sclass_body_instance_and_class_types
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassBody
            def self.build: () -> instance

            def name: () -> String
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class SclassBody
            class << self
              object = (_ = nil) #: instance
              object.name

              klass = (_ = nil) #: class
              klass.build

              def build
                new
              end
            end

            def name
              "name"
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_sclass_method_instance_type_on_const
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class SclassOnConst
            def self.build: () -> instance
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class << SclassOnConst
            def build
              new
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_defs_on_const_instance_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class DefsOnConst
            def self.build: () -> instance

            def self.not_instance: () -> instance
          end

          class DefsOnConstOther
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          def DefsOnConst.build
            # @type return: DefsOnConst
            new
          end

          class DefsOnConstOther
            def DefsOnConst.not_instance
              DefsOnConstOther.new
            end
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 7
                character: 18
              end:
                line: 7
                character: 30
            severity: ERROR
            message: |-
              Cannot allow method body have type `::DefsOnConstOther` because declared as type `instance`
                ::DefsOnConstOther <: instance
                  ::DefsOnConstOther <: ::DefsOnConst
                    ::Object <: ::DefsOnConst
                      ::BasicObject <: ::DefsOnConst
            code: Ruby::MethodBodyTypeMismatch
      YAML
    )
  end

  def test_defs_on_instance_instance_type
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class DefsOnInstance
            def name: () -> String

            def same_name?: (instance) -> bool
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          class DefsOnInstance
            def name
              "name"
            end

            def same_name?(other)
              true
            end
          end

          object = DefsOnInstance.new

          def object.same_name?(other)
            other.name == name
          end
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_untyped_receiver
    run_type_check_test(
      untyped_receiver: true,
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          x = _ = 123
          x.foo
          x.bar(1) { |y| y }
          x&.baz
          x + 1
          123.to_s
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 2
                character: 2
              end:
                line: 2
                character: 5
            severity: ERROR
            message: Method `foo` is called on `untyped` receiver
            code: Ruby::UntypedReceiver
          - range:
              start:
                line: 3
                character: 2
              end:
                line: 3
                character: 5
            severity: ERROR
            message: Method `bar` is called on `untyped` receiver
            code: Ruby::UntypedReceiver
          - range:
              start:
                line: 4
                character: 0
              end:
                line: 4
                character: 6
            severity: ERROR
            message: Method `baz` is called on `untyped` receiver
            code: Ruby::UntypedReceiver
          - range:
              start:
                line: 5
                character: 2
              end:
                line: 5
                character: 3
            severity: ERROR
            message: Method `+` is called on `untyped` receiver
            code: Ruby::UntypedReceiver
      YAML
    )
  end

  def test_tuple_splat_into_core_methods
    run_type_check_test(
      signatures: {},
      code: {
        "a.rb" => <<~RUBY
          10.gcd(*[6])

          h1 = { 1 => 2.0 }
          h2 = { 0 => 1.0 }
          h1.each_with_index { |pair, _index| h2.[]=(*pair) }

          "a".concat(*["b"])
          b = ["b"]
          "a".concat(*b)

          [1, 2].fetch(*[0, 3])
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics: []
      YAML
    )
  end

  def test_tuple_splat_args
    run_type_check_test(
      signatures: {
        "a.rbs" => <<~RBS
          class TupleSplatArgs
            def req_rest: (String, *Integer) -> void
            def opt: (String, ?Integer) -> void
            def gen: (String, Integer) -> void
            def gen3: (String, Integer, Integer) -> void
          end
        RBS
      },
      code: {
        "a.rb" => <<~RUBY
          a = TupleSplatArgs.new
          pair = ["1", 2] #: [String, Integer]

          a.req_rest(*["1", 2, 3])
          a.opt(*["1"])
          a.opt(*["1", 2])
          a.gen3(*pair, 3)

          a.opt(*["1", "2"])
          a.gen(*["1"])
          a.gen(*["1", 2, 3])
        RUBY
      },
      expectations: <<~YAML
        ---
        - file: a.rb
          diagnostics:
          - range:
              start:
                line: 9
                character: 6
              end:
                line: 9
                character: 17
            severity: ERROR
            message: |-
              Cannot pass a value of type `[::String, ::String]` as an argument of type `[::String, ::Integer]`
                [::String, ::String] <: [::String, ::Integer]
                  ::String <: ::Integer
                    ::Object <: ::Integer
                      ::BasicObject <: ::Integer
            code: Ruby::ArgumentTypeMismatch
          - range:
              start:
                line: 10
                character: 2
              end:
                line: 10
                character: 13
            severity: ERROR
            message: More positional arguments are required
            code: Ruby::InsufficientPositionalArguments
          - range:
              start:
                line: 11
                character: 6
              end:
                line: 11
                character: 18
            severity: ERROR
            message: Unexpected positional argument
            code: Ruby::UnexpectedPositionalArgument
      YAML
    )
  end
end
