require_relative "../test_helper"

class Steep::Server::GotoResolverTest < Minitest::Test
  include TestHelper

  include Steep

  # @rbs skip
  TypeCheckDatabase = Server::TypeCheckDatabase
  # @rbs skip
  GotoResolver = Server::GotoResolver

  # @rbs!
  #   class TypeCheckDatabase = Steep::Server::TypeCheckDatabase
  #   class GotoResolver = Steep::Server::GotoResolver

  RUBY_PATH = Pathname("/app/lib/customer.rb")
  RBS_PATH = Pathname("/app/sig/customer.rbs")

  def entry(name, at:, full: nil) #: TypeCheckDatabase::Entry
    start_line, start_character, end_line, end_character = at
    TypeCheckDatabase::Entry.new(
      name: name,
      role: :definition,
      start_line: start_line,
      start_character: start_character,
      end_line: end_line,
      end_character: end_character,
      full_range: full
    )
  end

  def database #: TypeCheckDatabase
    @database ||= TypeCheckDatabase.new().tap do |database|
      database.update_source(
        path: RUBY_PATH,
        target: :app,
        diagnostics: [],
        entries: [
          entry("::Customer", at: [0, 6, 0, 14], full: [0, 0, 7, 3]),
          entry("::Customer#initialize", at: [1, 6, 1, 16], full: [1, 2, 2, 5]),
          entry("::Customer#name", at: [4, 6, 4, 10], full: [4, 2, 6, 5])
        ]
      )
      database.update_rbs(
        path: RBS_PATH,
        target: :app,
        entries: [
          entry("::Customer", at: [0, 6, 0, 14], full: [0, 0, 3, 3]),
          entry("::Customer#initialize", at: [1, 6, 1, 16], full: [1, 2, 1, 28]),
          entry("::Customer#name", at: [2, 6, 2, 10], full: [2, 2, 2, 24]),
          entry("::_Greeter", at: [5, 10, 5, 18]),
          entry("::greeting", at: [8, 5, 8, 13])
        ]
      )
    end
  end

  def resolver #: GotoResolver
    GotoResolver.new(database: database)
  end

  def uri(path) #: String
    PathHelper.to_uri(path).to_s
  end

  # Returns `[uri, start line]` pairs of the links to the definitions
  def summarize(locations) #: Array[[String, Integer]]
    locations.map { |location| [location[:targetUri] || location[:uri], location[:targetSelectionRange][:start][:line]] }
  end

  def result(constant: nil, type_name: nil, method_names: nil, type: nil) #: Steep::Server::InteractionProvider::SourceSymbol::result
    result = {} #: Steep::Server::InteractionProvider::SourceSymbol::result
    result[:constant] = constant if constant
    result[:type_name] = type_name if type_name
    result[:method_names] = method_names if method_names
    result[:type] = type if type
    result
  end

  def test_definition_from_ruby_jumps_to_rbs
    locations = resolver.goto(kind: :definition, from: :ruby, result: result(constant: "::Customer", method_names: ["::Customer#name"]))

    assert_equal [[uri(RBS_PATH), 0], [uri(RBS_PATH), 2]], summarize(locations)
    assert_equal(
      {
        targetUri: uri(RBS_PATH),
        targetRange: { start: { line: 2, character: 2 }, end: { line: 2, character: 24 } },
        targetSelectionRange: { start: { line: 2, character: 6 }, end: { line: 2, character: 10 } }
      },
      locations[1]
    )
  end

  def test_definition_from_rbs_jumps_to_ruby
    locations = resolver.goto(kind: :definition, from: :rbs, result: result(constant: "::Customer", method_names: ["::Customer#name"]))

    assert_equal [[uri(RUBY_PATH), 0], [uri(RUBY_PATH), 4]], summarize(locations)
  end

  def test_definition_of_type_name_jumps_to_rbs
    # A type name written in a type goes to its RBS declaration, whichever side the cursor is on
    locations = resolver.goto(kind: :definition, from: :ruby, result: result(type_name: "::_Greeter"))
    assert_equal [[uri(RBS_PATH), 5]], summarize(locations)

    locations = resolver.goto(kind: :definition, from: :rbs, result: result(type_name: "::Customer"))
    assert_equal [[uri(RBS_PATH), 0]], summarize(locations)
  end

  def test_implementation_jumps_to_ruby
    locations = resolver.goto(kind: :implementation, from: :ruby, result: result(constant: "::Customer", method_names: ["::Customer#name"]))
    assert_equal [[uri(RUBY_PATH), 0], [uri(RUBY_PATH), 4]], summarize(locations)

    locations = resolver.goto(kind: :implementation, from: :rbs, result: result(method_names: ["::Customer#name"]))
    assert_equal [[uri(RUBY_PATH), 4]], summarize(locations)

    # The implementation of a type name is the Ruby class
    locations = resolver.goto(kind: :implementation, from: :rbs, result: result(type_name: "::Customer"))
    assert_equal [[uri(RUBY_PATH), 0]], summarize(locations)
  end

  def test_new_falls_back_to_initialize
    locations = resolver.goto(kind: :definition, from: :ruby, result: result(method_names: ["::Customer.new"]))
    assert_equal [[uri(RBS_PATH), 1]], summarize(locations)

    locations = resolver.goto(kind: :implementation, from: :ruby, result: result(method_names: ["::Customer.new"]))
    assert_equal [[uri(RUBY_PATH), 1]], summarize(locations)
  end

  def test_type_definition_jumps_to_rbs_declarations
    locations = resolver.goto(
      kind: :type_definition,
      from: :ruby,
      result: result(method_names: ["::Customer#name"], type: "::Array[::_Greeter | ::greeting] | ::Customer")
    )

    assert_equal [[uri(RBS_PATH), 5], [uri(RBS_PATH), 8], [uri(RBS_PATH), 0]], summarize(locations)
  end

  def test_each_type_name
    names = [] #: Array[String]
    resolver.each_type_name("::Array[::String | nil] | { a: ::Integer } | singleton(::Foo) | 1 | bool | X") do |name|
      names << name.to_s
    end

    # Literals, `nil`, and `bool` are their classes, and the type variable `X` is skipped
    assert_equal ["::Array", "::String", "::NilClass", "::Integer", "::Foo", "::TrueClass", "::FalseClass"], names

    # A type that is not RBS syntax yields nothing
    names = [] #: Array[String]
    resolver.each_type_name("<% Logic %>") { names << _1.to_s }
    assert_equal [], names
  end

  def test_unknown_symbol
    assert_equal [], resolver.goto(kind: :definition, from: :ruby, result: result(constant: "::Nothing"))
    assert_equal [], resolver.goto(kind: :definition, from: :ruby, result: result(type_name: "::Nothing"))
    assert_equal [], resolver.goto(kind: :type_definition, from: :ruby, result: result(type: "::Nothing"))
  end

  def test_parse_name_type_name
    GotoResolver.parse_name("RBS::Location").tap do |name|
      assert_instance_of RBS::TypeName, name
      assert_equal RBS::TypeName.parse("::RBS::Location"), name
    end

    GotoResolver.parse_name("::Customer").tap do |name|
      assert_instance_of RBS::TypeName, name
      assert_equal RBS::TypeName.parse("::Customer"), name
    end

    GotoResolver.parse_name("_Each").tap do |name|
      assert_instance_of RBS::TypeName, name
      assert_equal RBS::TypeName.parse("::_Each"), name
    end
  end

  def test_parse_name_instance_method
    GotoResolver.parse_name("RBS::Parser#parse_type").tap do |name|
      assert_instance_of Steep::InstanceMethodName, name
      assert_equal RBS::TypeName.parse("::RBS::Parser"), name.type_name
      assert_equal :parse_type, name.method_name
    end
  end

  def test_parse_name_singleton_method
    GotoResolver.parse_name("RBS::Parser.parse_signature").tap do |name|
      assert_instance_of Steep::SingletonMethodName, name
      assert_equal RBS::TypeName.parse("::RBS::Parser"), name.type_name
      assert_equal :parse_signature, name.method_name
    end
  end

  def test_parse_name_returns_nil_for_empty
    assert_nil GotoResolver.parse_name("")
    assert_nil GotoResolver.parse_name(nil)
  end

  def test_query_definition_method
    result = resolver.query_definition("Customer#name")

    assert_equal "Customer#name", result[:name]
    assert_equal "instance_method", result[:kind]
    assert_equal(
      [
        {
          uri: uri(RUBY_PATH),
          targetRange: { start: { line: 4, character: 2 }, end: { line: 6, character: 5 } },
          targetSelectionRange: { start: { line: 4, character: 6 }, end: { line: 4, character: 10 } },
          source: "ruby"
        },
        {
          uri: uri(RBS_PATH),
          targetRange: { start: { line: 2, character: 2 }, end: { line: 2, character: 24 } },
          targetSelectionRange: { start: { line: 2, character: 6 }, end: { line: 2, character: 10 } },
          source: "rbs"
        }
      ],
      result[:locations]
    )
  end

  def test_query_definition_new
    result = resolver.query_definition("Customer.new")

    assert_equal "singleton_method", result[:kind]
    assert_equal [[uri(RUBY_PATH), 1], [uri(RBS_PATH), 1]], summarize(result[:locations])
  end

  def test_query_definition_type_name
    result = resolver.query_definition("Customer")
    assert_equal "type_name", result[:kind]
    assert_equal [[uri(RUBY_PATH), 0], [uri(RBS_PATH), 0]], summarize(result[:locations])

    result = resolver.query_definition("_Greeter")
    assert_equal "type_name", result[:kind]
    assert_equal [[uri(RBS_PATH), 5]], summarize(result[:locations])

    result = resolver.query_definition("greeting")
    assert_equal "type_name", result[:kind]
    assert_equal [[uri(RBS_PATH), 8]], summarize(result[:locations])
  end

  def test_query_definition_unknown
    # A method name without the method part cannot be parsed
    result = resolver.query_definition("Customer#")

    assert_equal "unknown", result[:kind]
    assert_equal [], result[:locations]

    # A type name that is declared nowhere
    result = resolver.query_definition("Nothing")

    assert_equal "type_name", result[:kind]
    assert_equal [], result[:locations]
  end
end
