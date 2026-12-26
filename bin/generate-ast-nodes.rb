# Generates the classes of the Ruby AST nodes of Steep, and their RBS.
#
#   $ bundle exec ruby bin/generate-ast-nodes.rb
#
# The nodes have the same structure as the nodes of Prism. This script reads the node definitions
# of Prism, `config.yml` in the prism gem, and applies the differences declared below.
#
# It writes the node classes and the methods of `Steep::AST::Ruby::Builder` that translate Prism nodes:
#
# * lib/steep/ast/ruby/nodes.rb
# * sig/steep/ast/ruby/nodes.rbs
# * lib/steep/ast/ruby/builder/generated.rb
# * sig/steep/ast/ruby/builder/generated.rbs
#

require "erb"
require "pathname"
require "yaml"

require "prism"

module ASTNodeGenerator
  ROOT = Pathname(__dir__ || raise).parent

  # The node definitions of Prism
  PRISM_CONFIG = YAML.load_file(File.join(Gem.loaded_specs.fetch("prism").gem_dir, "config.yml"))

  # The nodes of Prism that the AST doesn't have
  #
  # * `ErrorRecoveryNode` appears only in a tree with syntax errors, that Steep doesn't type check
  #
  DROPPED_NODES = %w[ErrorRecoveryNode]

  # Returns `true` if the AST doesn't have the field of a Prism node
  #
  # Steep keeps track of local variables by itself.
  #
  def self.dropped_field?(field)
    (field["name"] == "locals" && field["type"] == "constant[]") || field["name"] == "depth"
  end

  # The flags of Prism that the AST keeps
  #
  # The flags are to tell the syntax apart, like `&.` and `...`, or to summarize the syntax.
  # The AST doesn't have the other flags of Prism, that are for compilers:
  # the forced encodings, the frozen string literals, the bases of integers, and the modes of shareable constants.
  #
  KEPT_FLAGS = {
    "ArgumentsNodeFlags" => %w[CONTAINS_FORWARDING CONTAINS_KEYWORDS CONTAINS_KEYWORD_SPLAT CONTAINS_SPLAT CONTAINS_MULTIPLE_SPLATS],
    "ArrayNodeFlags" => %w[CONTAINS_SPLAT],
    "CallNodeFlags" => %w[SAFE_NAVIGATION VARIABLE_CALL ATTRIBUTE_WRITE IGNORE_VISIBILITY],
    "KeywordHashNodeFlags" => %w[SYMBOL_KEYS],
    "LoopFlags" => %w[BEGIN_MODIFIER],
    "ParameterFlags" => %w[REPEATED_PARAMETER],
    "ParenthesesNodeFlags" => %w[MULTIPLE_STATEMENTS],
    "RangeFlags" => %w[EXCLUDE_END],
    "RegularExpressionFlags" => %w[IGNORE_CASE EXTENDED MULTI_LINE ONCE EUC_JP ASCII_8BIT WINDOWS_31J UTF_8],
  }

  # The fields that are optional in Prism but always have a node in the AST
  #
  # They are the bodies that annotations are attached to. Prism has `nil` for an empty body.
  #
  ALWAYS_PRESENT_BODIES = {
    "IfNode" => %w[statements],
    "UnlessNode" => %w[statements],
    "ElseNode" => %w[statements],
    "WhileNode" => %w[statements],
    "UntilNode" => %w[statements],
    "ForNode" => %w[statements],
    "WhenNode" => %w[statements],
    "InNode" => %w[statements],
    "BeginNode" => %w[statements],
    "RescueNode" => %w[statements],
    "EnsureNode" => %w[statements],
    "PreExecutionNode" => %w[statements],
    "PostExecutionNode" => %w[statements],
    "DefNode" => %w[body],
    "ClassNode" => %w[body],
    "ModuleNode" => %w[body],
    "SingletonClassNode" => %w[body],
    "BlockNode" => %w[body],
    "LambdaNode" => %w[body],
  }

  ALWAYS_PRESENT_NOTE = "Prism has `nil` for an empty body, but the AST always has a node here."

  # The fields that are `nil` in Prism only if the code has a syntax error
  #
  ALWAYS_PRESENT_VALUES = {
    "ConstantPathNode" => %w[name],
    "ConstantPathTargetNode" => %w[name],
  }

  HEREDOC_BODY_FIELD = {
    "name" => "heredoc_body_loc",
    "type" => "location?",
    "builder" => "heredoc_body_loc",
    "note" => "The body of a heredoc, from the line next to the opening to the closing. `nil` unless the node is a heredoc. " \
      "The `expression` of a heredoc is only its opening, like `<<~EOS`.",
  }

  # The fields that Prism nodes don't have
  #
  # A field with `rbs` is not a field of the types of Prism, and it has the given type.
  # A field with `equality: false` is ignored by `#==` and `#hash`.
  #
  ADDED_FIELDS = {
    "StatementsNode" => [
      {
        "name" => "annotations",
        "rbs" => "Array[AST::Annotation::t]",
        "equality" => false,
        "note" => "The annotations written in the `region` of the statements, like `@type var`.",
      },
      {
        "name" => "region_loc",
        "type" => "location",
        "note" => "The range of the source code where the statements are written. " \
          "It is from the end of `foo` to the beginning of `end` for the statements of `if foo ... end`, " \
          "while the `expression` is from the first statement to the last one.",
      },
    ],
    "StringNode" => [HEREDOC_BODY_FIELD],
    "InterpolatedStringNode" => [HEREDOC_BODY_FIELD],
    "XStringNode" => [HEREDOC_BODY_FIELD],
    "InterpolatedXStringNode" => [HEREDOC_BODY_FIELD],
  }

  # The nodes that Prism doesn't have
  ADDED_NODES = [
    {
      "name" => "TypeAssertionNode",
      "comment" => "Represents an expression with a type assertion comment.\n\n    foo #: Integer\n    ^^^^^^^^^^^^^^",
      "fields" => [
        { "name" => "expression", "type" => "node" },
        { "name" => "assertion", "rbs" => "AST::Node::TypeAssertion" },
      ],
    },
    {
      "name" => "TypeApplicationNode",
      "comment" => "Represents a method call with a type application comment.\n\n    foo.bar(1) #$ Integer\n    ^^^^^^^^^^^^^^^^^^^^^",
      "fields" => [
        { "name" => "call", "type" => "node", "kind" => "CallNode" },
        { "name" => "application", "rbs" => "AST::Node::TypeApplication" },
      ],
    },
  ]

  # The nodes that `Builder` translates without a generated method
  #
  # They need the context of the parent node to have the ranges of their bodies.
  #
  HANDWRITTEN_NODES = %w[StatementsNode BeginNode RescueNode WhenNode InNode]

  # The fields that `Builder` translates without generated code, in addition to `ALWAYS_PRESENT_BODIES`
  #
  # The generated method calls `Builder#<node>_<field>`, like `Builder#if_node_statements`.
  #
  BUILDER_FIELDS = {
    # The bodies and the clauses, that need the ranges of the bodies
    "ProgramNode" => %w[statements],
    "ParenthesesNode" => %w[body],
    "EmbeddedStatementsNode" => %w[statements],
    "CaseNode" => %w[conditions],
    "CaseMatchNode" => %w[conditions],
    # The nodes that type assertion comments are not attached to
    "AssocNode" => %w[key],
    "ClassNode" => %w[constant_path superclass],
    "ConstantPathWriteNode" => %w[target],
    "ModuleNode" => %w[constant_path],
    "DefNode" => %w[receiver parameters],
    "MultiWriteNode" => %w[lefts rest rights],
  }

  # The fields that Prism 1 has in other names, or doesn't have
  #
  # The generated method calls `Builder::PrismCompat#<node>_<field>`, that returns the location with Prism 1 and 2.
  #
  PRISM_COMPAT_FIELDS = {
    "ForwardingSuperNode" => %w[keyword_loc],
    "MatchPredicateNode" => %w[keyword_loc],
    "SymbolNode" => %w[content_loc],
    "UnlessNode" => %w[unless_keyword_loc],
    "UntilNode" => %w[until_keyword_loc end_keyword_loc],
    "WhileNode" => %w[while_keyword_loc end_keyword_loc],
  }

  # The nodes that Prism 1 doesn't have
  #
  # The RBS of Prism 1 is used to type check Steep, and the nodes are `untyped` in the generated RBS.
  #
  PRISM_2_NODES = %w[NoBlockParameterNode]

  VALUE_TYPES = {
    "constant" => "Symbol",
    "constant?" => "Symbol?",
    "constant[]" => "Array[Symbol]",
    "string" => "String",
    "integer" => "Integer",
    "uint8" => "Integer",
    "uint32" => "Integer",
    "double" => "Float",
  }

  class Field
    attr_reader :name, :type, :kinds, :note

    def initialize(definition, node_names:)
      @name = definition.fetch("name")
      @type = definition["type"]
      @rbs = definition["rbs"]
      @equality = definition.fetch("equality", true)
      @note = definition["note"]
      @builder = definition["builder"]
      @unwrap = definition.fetch("unwrap", false)
      # A `kind` of Prism is one or more names of node classes, or a description like `non-void expression`
      kinds = Array(definition["kind"]).reject { DROPPED_NODES.include?(_1) }
      @kinds = kinds.all? { node_names.include?(_1) } ? kinds : []
      @pattern = kinds.include?("pattern expression")
    end

    # Returns `true` if the field has nodes of any class that are expressions
    #
    # A node in the field can be replaced with a `TypeAssertionNode` or `TypeApplicationNode`.
    #
    def expression?
      node? && kinds.empty? && !@pattern
    end

    # The Ruby code that gives the value of the field from the Prism node `node`
    def builder_code(node)
      if node.builder_fields.include?(name)
        return "#{node.type}_#{name}(node)"
      end

      return "#{@builder}(node)" if @builder

      source = node.prism_compat_fields.include?(name) ? "#{node.type}_#{name}(node)" : "node.#{name}"

      case type
      when "node"
        expression? ? "convert_expression(#{source})" : "convert(#{source})"
      when "node?"
        expression? ? "convert_optional_expression(#{source})" : "convert_optional(#{source})"
      when "node[]"
        expression? ? "convert_expressions(#{source})" : "convert_all(#{source})"
      when "location"
        "loc(#{source})"
      when "location?"
        "optional_loc(#{source})"
      else
        @unwrap ? "#{source} || raise" : source
      end
    end

    def location?
      type == "location" || type == "location?"
    end

    def node?
      type == "node" || type == "node?" || type == "node[]"
    end

    def equality?
      @equality
    end

    # The name of the attribute, which is of the node, or of the `Location` of the node if it is a location
    def attr_name
      location? ? name.delete_suffix("_loc") : name
    end

    def rbs_type
      return @rbs if @rbs

      node_type = kinds.empty? ? "Node" : kinds.join(" | ")

      case type
      when "node"
        node_type
      when "node?"
        kinds.size > 1 ? "(#{node_type})?" : "#{node_type}?"
      when "node[]"
        "Array[#{node_type}]"
      when "location"
        "loc"
      when "location?"
        "loc?"
      else
        VALUE_TYPES.fetch(type)
      end
    end
  end

  class Flags
    attr_reader :name, :values

    def initialize(name, values)
      @name = name
      @values = values
    end

    def predicate(value)
      "#{value.downcase}?"
    end
  end

  class Node
    attr_reader :name, :prism_name, :comment, :flags, :fields

    def initialize(definition, flags:, node_names:)
      @name = definition.fetch("name")
      @prism_name = definition["prism"]
      @comment = definition["comment"]
      @flags = flags
      @fields = definition.fetch("fields", []).map { Field.new(_1, node_names: node_names) }
    end

    # The value of `#type`: `:call_node` for `CallNode`
    def type
      name.gsub(/([a-z])([A-Z])/, '\1_\2').gsub(/([A-Z])([A-Z][a-z])/, '\1_\2').downcase
    end

    def location_fields
      fields.select(&:location?)
    end

    def value_fields
      fields.reject(&:location?)
    end

    def node_fields
      fields.select(&:node?)
    end

    def equality_fields
      value_fields.select(&:equality?)
    end

    def location_class
      location_fields.empty? ? "Node::Location" : "Location"
    end

    # Returns `true` if `Builder` has a generated method for the node
    def generated_builder?
      prism_name && !HANDWRITTEN_NODES.include?(name) ? true : false
    end

    def builder_fields
      ALWAYS_PRESENT_BODIES.fetch(name, []) + BUILDER_FIELDS.fetch(name, [])
    end

    def prism_compat_fields
      PRISM_COMPAT_FIELDS.fetch(name, [])
    end

    def prism_type
      PRISM_2_NODES.include?(name) ? "untyped" : "Prism::#{prism_name}"
    end

    # The Ruby code that gives the flags from the Prism node `node`
    def builder_flags_code
      flags or raise
      flags.values.map { "(node.#{flags.predicate(_1)} ? #{flags.name}::#{_1} : 0)" }
    end

    def parameters
      [
        *value_fields.map { "#{_1.name}:" },
        *("flags: 0" if flags),
        "location:"
      ].join(", ")
    end

    def rbs_parameters
      [
        *value_fields.map { "#{_1.name}: #{_1.rbs_type}" },
        *("?flags: Integer" if flags),
        "location: #{location_class}"
      ].join(", ")
    end

    def doc
      lines = []

      if prism_name
        lines << "`#{name}` has the same structure as `Prism::#{prism_name}`."
      else
        lines.concat(comment.lines(chomp: true))
        lines << ""
        lines << "Prism doesn't have this node."
      end

      fields.select(&:note).each do |field|
        lines << ""
        lines << "* `#{field.location? ? "location.#{field.attr_name}" : field.attr_name}`: #{field.note}"
      end

      lines
    end
  end

  def self.load
    prism_nodes = PRISM_CONFIG.fetch("nodes").reject { DROPPED_NODES.include?(_1.fetch("name")) }
    node_names = prism_nodes.map { _1.fetch("name") } + ADDED_NODES.map { _1.fetch("name") }

    flags = PRISM_CONFIG.fetch("flags").filter_map do |flag|
      kept = KEPT_FLAGS[flag.fetch("name")] or next
      # Keeps the order of the values in Prism
      Flags.new(flag.fetch("name"), flag.fetch("values").map { _1.fetch("name") } & kept)
    end

    definitions = prism_nodes.map do |node|
      name = node.fetch("name")
      always_present = ALWAYS_PRESENT_BODIES.fetch(name, [])
      always_present_values = ALWAYS_PRESENT_VALUES.fetch(name, [])

      fields = node.fetch("fields", []).reject { dropped_field?(_1) }.map do |field|
        field = field.slice("name", "type", "kind")
        if always_present.include?(field.fetch("name"))
          field.fetch("type") == "node?" or raise "#{name}##{field["name"]} is not an optional node"
          field = field.merge("type" => "node", "note" => ALWAYS_PRESENT_NOTE)
        end
        if always_present_values.include?(field.fetch("name"))
          field.fetch("type") == "constant?" or raise "#{name}##{field["name"]} is not an optional name"
          field = field.merge("type" => "constant", "unwrap" => true)
        end
        field
      end

      {
        "name" => name,
        "prism" => name,
        "flags" => node["flags"],
        "fields" => fields + ADDED_FIELDS.fetch(name, []),
      }
    end

    nodes = (definitions + ADDED_NODES).map do |definition|
      Node.new(definition, flags: flags.find { _1.name == definition["flags"] }, node_names: node_names)
    end

    [flags, nodes]
  end

  def self.render(template, flags, nodes)
    ERB.new(template, trim_mode: "-").result_with_hash(flags: flags, nodes: nodes)
  end

  RUBY_TEMPLATE = <<~'ERB'
    # This file is generated by `bin/generate-ast-nodes.rb`. Do not edit it by hand.

    module Steep
      module AST
        module Ruby
    <%- flags.each do |flag| -%>
          module <%= flag.name %>
    <%- flag.values.each_with_index do |value, index| -%>
            <%= value %> = 1 << <%= index %>
    <%- end -%>
          end

    <%- end -%>
    <%- nodes.each_with_index do |node, index| -%>
          class <%= node.name %> < Node
    <%- unless node.location_fields.empty? -%>
            class Location < Node::Location
    <%- node.location_fields.each do |field| -%>
              attr_reader :<%= field.attr_name %>
    <%- end -%>

              def initialize(<%= ["expression:", *node.location_fields.map { "#{_1.attr_name}:" }].join(", ") %>)
                @expression = expression
    <%- node.location_fields.each do |field| -%>
                @<%= field.attr_name %> = <%= field.attr_name %>
    <%- end -%>
              end
            end

    <%- end -%>
    <%- node.value_fields.each do |field| -%>
            attr_reader :<%= field.name %>
    <%- end -%>
    <%- if node.flags -%>
            attr_reader :flags
    <%- end -%>
    <%- unless node.location_fields.empty? -%>
            attr_reader :location
    <%- end -%>
    <%- if node.value_fields.any? || node.flags || node.location_fields.any? -%>

    <%- end -%>
            def initialize(<%= node.parameters %>)
    <%- node.value_fields.each do |field| -%>
              @<%= field.name %> = <%= field.name %>
    <%- end -%>
    <%- if node.flags -%>
              @flags = flags
    <%- end -%>
              @location = location
            end

            def type
              :<%= node.type %>
            end
    <%- if (flag = node.flags) -%>
    <%- flag.values.each do |value| -%>

            def <%= flag.predicate(value) %>
              @flags.anybits?(<%= flag.name %>::<%= value %>)
            end
    <%- end -%>

            def flag_names
              names = [] #: Array[Symbol]
    <%- flag.values.each do |value| -%>
              names << :<%= value.downcase %> if <%= flag.predicate(value) %>
    <%- end -%>
              names
            end
    <%- end -%>
    <%- unless node.node_fields.empty? -%>

            def each_child_node
              return to_enum(:each_child_node) unless block_given?

    <%- node.node_fields.each do |field| -%>
    <%- case field.type -%>
    <%- when "node" -%>
              yield @<%= field.name %>
    <%- when "node?" -%>
              if (node = @<%= field.name %>)
                yield node
              end
    <%- when "node[]" -%>
              @<%= field.name %>.each { |node| yield node }
    <%- end -%>
    <%- end -%>
              nil
            end
    <%- end -%>

            def deconstruct_keys(keys)
              { <%= [*node.value_fields.map(&:name), "location"].map { "#{_1}: @#{_1}" }.join(", ") %> }
            end

            def ==(other)
    <%- conditions = [*("@flags == other.flags" if node.flags), *node.equality_fields.map { "@#{_1.name} == other.#{_1.name}" }] -%>
    <%- if conditions.empty? -%>
              other.is_a?(<%= node.name %>)
    <%- else -%>
              other.is_a?(<%= node.name %>) &&
    <%- conditions.each_with_index do |condition, i| -%>
                <%= condition %><%= " &&" unless i == conditions.size - 1 %>
    <%- end -%>
    <%- end -%>
            end

            def hash
              @hash ||= [<%= [node.name, *("@flags" if node.flags), *node.equality_fields.map { "@#{_1.name}" }].join(", ") %>].hash
            end
          end
    <%- unless index == nodes.size - 1 -%>

    <%- end -%>
    <%- end -%>
        end
      end
    end
  ERB

  RBS_TEMPLATE = <<~'ERB'
    # This file is generated by `bin/generate-ast-nodes.rb`. Do not edit it by hand.

    module Steep
      module AST
        module Ruby
    <%- flags.each do |flag| -%>
          module <%= flag.name %>
    <%- flag.values.each do |value| -%>
            <%= value %>: Integer
    <%- end -%>
          end

    <%- end -%>
    <%- nodes.each_with_index do |node, index| -%>
    <%- node.doc.each do |line| -%>
          #<%= " #{line}" unless line.empty? %>
    <%- end -%>
          #
          class <%= node.name %> < Node
    <%- unless node.location_fields.empty? -%>
            class Location < Node::Location
    <%- node.location_fields.each do |field| -%>
              attr_reader <%= field.attr_name %>: <%= field.rbs_type %>
    <%- end -%>

              def initialize: (<%= ["expression: loc", *node.location_fields.map { "#{_1.attr_name}: #{_1.rbs_type}" }].join(", ") %>) -> void
            end

    <%- end -%>
    <%- node.value_fields.each do |field| -%>
            attr_reader <%= field.name %>: <%= field.rbs_type %>
    <%- end -%>
    <%- if node.flags -%>
            attr_reader flags: Integer
    <%- end -%>
    <%- unless node.location_fields.empty? -%>
            attr_reader location (): Location
    <%- end -%>
    <%- if node.value_fields.any? || node.flags || node.location_fields.any? -%>

    <%- end -%>
            def initialize: (<%= node.rbs_parameters %>) -> void

            def type: () -> :<%= node.type %>
    <%- if (flag = node.flags) -%>
    <%- flag.values.each do |value| -%>

            def <%= flag.predicate(value) %>: () -> bool
    <%- end -%>
    <%- end -%>
          end
    <%- unless index == nodes.size - 1 -%>

    <%- end -%>
    <%- end -%>
        end
      end
    end
  ERB

  BUILDER_RUBY_TEMPLATE = <<~'ERB'
    # This file is generated by `bin/generate-ast-nodes.rb`. Do not edit it by hand.

    module Steep
      module AST
        module Ruby
          class Builder
    <%- nodes.select(&:generated_builder?).each_with_index do |node, index| -%>
    <%- unless index == 0 -%>

    <%- end -%>
            def visit_<%= node.type %>(node)
              <%= node.name %>.new(
    <%- node.value_fields.each do |field| -%>
                <%= field.name %>: <%= field.builder_code(node) %>,
    <%- end -%>
    <%- if node.flags -%>
                flags: <%= node.builder_flags_code.join(" |\n              ") %>,
    <%- end -%>
    <%- if node.location_fields.empty? -%>
                location: Node::Location.new(expression: expression_loc(node))
    <%- else -%>
                location: <%= node.name %>::Location.new(
                  expression: expression_loc(node),
    <%- node.location_fields.each_with_index do |field, i| -%>
                  <%= field.attr_name %>: <%= field.builder_code(node) %><%= "," unless i == node.location_fields.size - 1 %>
    <%- end -%>
                )
    <%- end -%>
              )
            end
    <%- end -%>
          end
        end
      end
    end
  ERB

  BUILDER_RBS_TEMPLATE = <<~'ERB'
    # This file is generated by `bin/generate-ast-nodes.rb`. Do not edit it by hand.

    module Steep
      module AST
        module Ruby
          class Builder
    <%- nodes.select(&:generated_builder?).each do |node| -%>
            def visit_<%= node.type %>: (<%= node.prism_type %> node) -> <%= node.name %>
    <%- end -%>
          end
        end
      end
    end
  ERB

  def self.run
    flags, nodes = load

    {
      "lib/steep/ast/ruby/nodes.rb" => RUBY_TEMPLATE,
      "sig/steep/ast/ruby/nodes.rbs" => RBS_TEMPLATE,
      "lib/steep/ast/ruby/builder/generated.rb" => BUILDER_RUBY_TEMPLATE,
      "sig/steep/ast/ruby/builder/generated.rbs" => BUILDER_RBS_TEMPLATE,
    }.each do |path, template|
      (ROOT + path).dirname.mkpath
      (ROOT + path).write(render(template, flags, nodes))
      puts "Generated #{path}"
    end
  end
end

ASTNodeGenerator.run
