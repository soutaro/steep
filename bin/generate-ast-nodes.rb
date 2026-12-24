# Generates the classes of the Ruby AST nodes of Steep, and their RBS.
#
#   $ bundle exec ruby bin/generate-ast-nodes.rb
#
# The nodes have the same structure as the nodes of Prism. This script reads the node definitions
# of Prism, `config.yml` in the prism gem, and applies the differences declared below.
#
# It writes two files:
#
# * lib/steep/ast/ruby/nodes.rb
# * sig/steep/ast/ruby/nodes.rbs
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

  HEREDOC_BODY_FIELD = {
    "name" => "heredoc_body_loc",
    "type" => "location?",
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
      # A `kind` of Prism is one or more names of node classes, or a description like `non-void expression`
      kinds = Array(definition["kind"]).reject { DROPPED_NODES.include?(_1) }
      @kinds = kinds.all? { node_names.include?(_1) } ? kinds : []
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

      fields = node.fetch("fields", []).reject { dropped_field?(_1) }.map do |field|
        field = field.slice("name", "type", "kind")
        if always_present.include?(field.fetch("name"))
          field.fetch("type") == "node?" or raise "#{name}##{field["name"]} is not an optional node"
          field = field.merge("type" => "node", "note" => ALWAYS_PRESENT_NOTE)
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

  def self.run
    flags, nodes = load

    {
      "lib/steep/ast/ruby/nodes.rb" => RUBY_TEMPLATE,
      "sig/steep/ast/ruby/nodes.rbs" => RBS_TEMPLATE,
    }.each do |path, template|
      (ROOT + path).write(render(template, flags, nodes))
      puts "Generated #{path}: #{nodes.size} nodes"
    end
  end
end

ASTNodeGenerator.run
