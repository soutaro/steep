module Steep
  module AST
    module Ruby
      class Builder
        class SyntaxError < StandardError
          attr_reader :location

          def initialize(message, location:)
            super(message)
            @location = location
          end
        end

        include PrismCompat

        NO_ANNOTATIONS = [] #: Array[AST::Annotation::t]
        NO_ANNOTATIONS.freeze

        # The nodes that a type assertion comment is attached to one of the child nodes, not to the node itself
        TRANSPARENT_NODES = [
          Prism::LocalVariableWriteNode,
          Prism::InstanceVariableWriteNode,
          Prism::GlobalVariableWriteNode,
          Prism::ClassVariableWriteNode,
          Prism::ConstantWriteNode,
          Prism::ConstantPathWriteNode,
          Prism::MultiWriteNode,
          Prism::ReturnNode,
          Prism::BreakNode,
          Prism::NextNode,
          Prism::DefNode,
          Prism::KeywordHashNode,
          Prism::SplatNode
        ].to_set.compare_by_identity.freeze #: Set[Class]

        ATTRIBUTE_METHODS = [:attr_reader, :attr_writer, :attr_accessor].freeze #: Array[Symbol]

        attr_reader :buffer

        attr_reader :factory

        def self.parse(buffer, factory:)
          new(buffer, factory: factory).parse
        end

        def initialize(buffer, factory:)
          @buffer = buffer
          @factory = factory
          @source = buffer.content
          @annotations = []
          @type_comments = @no_type_comments = {}
          @extension_start = -1
          @extension_node_end = -1
          @extension_end = -1
        end

        def parse
          source = @source
          @char_offsets = char_offsets(source) unless source.ascii_only?

          result = Prism.parse(source, filepath: buffer.name.to_s, version: "3.4.0", partial_script: true, encoding: false)

          if error = result.errors.first
            raise SyntaxError.new(error.message, location: loc(error.location))
          end

          comments = result.comments.map do |comment|
            Comment.new(location: loc(comment.location), inline: comment.is_a?(Prism::InlineComment))
          end
          comments.sort_by! { _1.location.start_pos }

          scan_comments(comments)

          [visit_program_node(result.value), comments]
        end

        def visit_statements_node(node)
          build_statements(node, node.start_offset, node.end_offset, nil)
        end

        def visit_begin_node(node)
          if begin_keyword = node.begin_keyword_loc
            # The statements in `begin` are a part of the body that has the `begin`, and have no annotation
            build_begin_node(node, begin_keyword.end_offset, nil, expression_loc(node))
          else
            build_implicit_begin_node(node, node.start_offset, node.start_offset)
          end
        end

        def visit_rescue_node(node)
          build_rescue_node(node, node.end_offset)
        end

        def visit_when_node(node)
          build_when_node(node, node.end_offset)
        end

        def visit_in_node(node)
          build_in_node(node, node.end_offset)
        end

        def visit_missing_node(node)
          raise "Unexpected node: #{node.class}"
        end

        alias visit_error_recovery_node visit_missing_node

        private

        # Positions

        def char_offsets(source)
          offsets = [] #: Array[Integer]
          offset = 0

          source.each_char do |char|
            char.bytesize.times { offsets << offset }
            offset += 1
          end
          offsets << offset

          offsets
        end

        def char_offset(byte_offset)
          if offsets = @char_offsets
            offsets.fetch(byte_offset)
          else
            byte_offset
          end
        end

        def loc(location)
          RBS::Location.new(@buffer, char_offset(location.start_offset), char_offset(location.end_offset))
        end

        def optional_loc(location)
          if location
            RBS::Location.new(@buffer, char_offset(location.start_offset), char_offset(location.end_offset))
          end
        end

        def range_loc(start_offset, end_offset)
          RBS::Location.new(@buffer, char_offset(start_offset), char_offset(end_offset))
        end

        # The range of a node, which is extended to the end of the type comment that is attached to a node inside of it
        def expression_loc(node)
          start_pos = char_offset(node.start_offset)
          end_pos = char_offset(node.end_offset)

          if start_pos <= @extension_start && @extension_node_end <= end_pos && end_pos < @extension_end
            end_pos = @extension_end
          end

          RBS::Location.new(@buffer, start_pos, end_pos)
        end

        def line_of(pos)
          @buffer.pos_to_loc(pos)[0]
        end

        def heredoc_body_loc(node)
          opening = node.opening_loc or return
          # `<`: only heredocs have the opening that starts with it
          return unless @source.getbyte(opening.start_offset) == 60

          closing = node.closing_loc or return
          body_end = closing.start_offset

          body_start =
            case node
            when Prism::StringNode, Prism::XStringNode
              node.content_loc.start_offset
            else
              node.parts.first&.start_offset || body_end
            end

          # The first part of a heredoc with interpolations starts after the indentation
          while body_start > 0 && @source.getbyte(body_start - 1) != 10
            body_start -= 1
          end

          range_loc(body_start, body_end)
        end

        # Comments

        def scan_comments(comments)
          annotation_parser = AnnotationParser.new(factory: factory)
          type_comments = {} #: Hash[Integer, type_comment]
          type_comment_starts = {} #: Hash[Integer, Integer]

          comments.each do |comment|
            next unless comment.inline?

            text = comment.text
            content = text.delete_prefix("#")
            content.lstrip!
            prefix = text.size - content.size
            content.rstrip!
            suffix = text.size - content.size - prefix

            location = RBS::Location.new(@buffer, comment.location.start_pos + prefix, comment.location.end_pos - suffix)

            case
            when content.include?("@") && (annotation = annotation_parser.parse(content, location: location))
              # Every annotation has a keyword that starts with `@`
              @annotations << [comment.location.start_pos, annotation]
            when type_comment = AST::Node::TypeAssertion.parse(location) || AST::Node::TypeApplication.parse(location)
              type_comments[type_comment.line] = type_comment
              type_comment_starts[type_comment.line] = comment.location.start_pos
            end
          end

          unless type_comments.empty?
            @type_comments = type_comments

            # A byte of the string is `1` if a node that ends at the position may have a type comment.
            lines = "\0".b * (@buffer.content.size + 1)
            type_comment_starts.each do |line, comment_start|
              line_start = @buffer.loc_to_pos([line, 0])
              lines[line_start..comment_start] = "\1".b * (comment_start - line_start + 1)
            end
            @type_comment_lines = lines
          end
        end

        def claim_annotations(start_pos, end_pos)
          annotations = @annotations
          return NO_ANNOTATIONS if annotations.empty?

          first = annotations.bsearch_index { |pos, _| pos >= start_pos } or return NO_ANNOTATIONS
          size = 0
          while (pair = annotations[first + size]) && pair[0] < end_pos
            size += 1
          end
          return NO_ANNOTATIONS if size == 0

          claimed = annotations.slice!(first, size) or raise
          claimed.map { _1[1] }
        end

        # Nodes

        def convert(node)
          node.accept(self)
        end

        def convert_optional(node)
          node.accept(self) if node
        end

        def convert_all(nodes)
          nodes.map { _1.accept(self) }
        end

        def convert_expression(node)
          if @type_comments.empty?
            node.accept(self) #: Node
          else
            convert_expression_with_type_comment(node)
          end
        end

        def convert_optional_expression(node)
          convert_expression(node) if node
        end

        def convert_expressions(nodes)
          nodes.map { convert_expression(_1) }
        end

        # Type comments

        def type_comment_at(pos)
          lines = @type_comment_lines or raise

          if lines.getbyte(pos) == 1
            @type_comments[line_of(pos)]
          end
        end

        def without_type_comment(line)
          if comment = @type_comments.delete(line)
            begin
              yield
            ensure
              @type_comments[line] = comment
            end
          else
            yield
          end
        end

        def without_type_comments
          type_comments = @type_comments
          @type_comments = @no_type_comments

          begin
            yield
          ensure
            @type_comments = type_comments
          end
        end

        def convert_expression_with_type_comment(node)
          end_pos = char_offset(node.end_offset)
          comment = type_comment_at(end_pos)

          if comment.is_a?(AST::Node::TypeAssertion)
            case
            when TRANSPARENT_NODES.include?(node.class)
              return convert(node)
            when node.is_a?(Prism::CallNode) && node.receiver.nil? && ATTRIBUTE_METHODS.include?(node.name)
              # The comment is the type of the attribute
              return without_type_comment(comment.line) { convert(node) }
            else
              expression = without_type_comment(comment.line) { convert(node) } #: Node
              return TypeAssertionNode.new(
                expression: expression,
                assertion: comment,
                location: Node::Location.new(expression: type_comment_loc(node, comment))
              )
            end
          end

          if node.is_a?(Prism::CallNode)
            if (message = node.message_loc) && (node.receiver.nil? || node.call_operator_loc)
              comment = type_comment_at(char_offset(message.start_offset))

              if comment.is_a?(AST::Node::TypeApplication)
                call = without_type_comment(comment.line) { convert(node) } #: CallNode
                return TypeApplicationNode.new(
                  call: call,
                  application: comment,
                  location: Node::Location.new(expression: type_comment_loc(node, comment))
                )
              end
            end

            if struct_definition?(node)
              # The comments in the arguments are the types of the attributes
              arguments_end = node.closing_loc&.end_offset || node.arguments&.end_offset || node.end_offset
              first_line = line_of(char_offset(node.start_offset))
              last_line = line_of(char_offset(arguments_end))
              @type_comments.delete_if { |line, _| first_line < line && line < last_line }
            end
          end

          convert(node)
        end

        # The range of a node with a type comment
        #
        # The range of the nodes that have the node are extended to the end of the comment.
        #
        def type_comment_loc(node, comment)
          start_pos = char_offset(node.start_offset)
          end_pos = char_offset(node.end_offset)
          comment_end = comment.location.end_pos

          if end_pos < comment_end
            @extension_start = start_pos
            @extension_node_end = end_pos
            @extension_end = comment_end
            end_pos = comment_end
          end

          RBS::Location.new(@buffer, start_pos, end_pos)
        end

        # Returns `true` if the node is `Data.define(...)` or `Struct.new(...)`
        def struct_definition?(node)
          receiver = node.receiver

          constant_name =
            case receiver
            when Prism::ConstantReadNode
              receiver.name
            when Prism::ConstantPathNode
              receiver.name unless receiver.parent
            end

          case node.name
          when :define
            constant_name == :Data
          when :new
            constant_name == :Struct
          else
            false
          end
        end

        # Bodies

        # Builds a `StatementsNode` from the statements of a body, that may be `nil`, and the range of the body
        #
        # The node has the annotations written from `claim_start` to `region_end`, which the bodies inside don't have.
        # It has no annotation if `claim_start` is `nil`, and the annotations are left to the body that has the node.
        #
        def build_statements(node, region_start, region_end, claim_start = region_start)
          region = range_loc(region_start, region_end)

          if node
            body = convert_expressions(node.body)
            expression = expression_loc(node)
          else
            body = [] #: Array[Node]
            expression = RBS::Location.new(@buffer, region.start_pos, region.start_pos)
          end

          StatementsNode.new(
            body: body,
            annotations: claim_start ? claim_annotations(char_offset(claim_start), region.end_pos) : NO_ANNOTATIONS,
            location: StatementsNode::Location.new(expression: expression, region: region)
          )
        end

        # Builds the node of the body of a definition, a block, or a lambda
        #
        # The annotations in the header of the node, from `node_start` to `region_start`, are given to the body.
        #
        def build_body(node, region_start, region_end, node_start)
          if node.is_a?(Prism::BeginNode)
            build_implicit_begin_node(node, region_start, node_start)
          else
            build_statements(node, region_start, region_end, node_start)
          end
        end

        # Builds a `BeginNode` without `begin` keyword, which is the body with `rescue` or `ensure` clauses
        #
        # The range of the node is from the end of the header of the parent node, while Prism gives one that has the
        # header.
        #
        def build_implicit_begin_node(node, region_start, claim_start)
          end_offset = node.end_keyword_loc&.end_offset || node.end_offset
          build_begin_node(node, region_start, claim_start, range_loc(region_start, end_offset))
        end

        def build_begin_node(node, region_start, claim_start, expression)
          rescue_clause = node.rescue_clause
          else_clause = node.else_clause
          ensure_clause = node.ensure_clause

          body_end = node.end_keyword_loc&.start_offset || node.end_offset
          rescue_end = (else_clause || ensure_clause)&.start_offset || body_end
          statements_end = rescue_clause&.start_offset || rescue_end

          BeginNode.new(
            statements: build_statements(node.statements, region_start, statements_end, claim_start),
            rescue_clause: rescue_clause ? build_rescue_node(rescue_clause, rescue_end) : nil,
            else_clause: convert_optional(else_clause),
            ensure_clause: convert_optional(ensure_clause),
            location: BeginNode::Location.new(
              expression: expression,
              begin_keyword: optional_loc(node.begin_keyword_loc),
              end_keyword: optional_loc(node.end_keyword_loc)
            )
          )
        end

        # Builds a `RescueNode` with the following `rescue` clauses
        #
        # `rescue_end` is the end of the body of the last `rescue` clause.
        #
        def build_rescue_node(node, rescue_end)
          subsequent = node.subsequent

          region_start =
            node.then_keyword_loc&.end_offset ||
              node.reference&.end_offset ||
              node.exceptions.last&.end_offset ||
              node.keyword_loc.end_offset
          region_end = subsequent&.start_offset || rescue_end

          RescueNode.new(
            exceptions: convert_expressions(node.exceptions),
            reference: convert_optional(node.reference),
            statements: build_statements(node.statements, region_start, region_end),
            subsequent: subsequent ? build_rescue_node(subsequent, rescue_end) : nil,
            location: RescueNode::Location.new(
              expression: expression_loc(node),
              keyword: loc(node.keyword_loc),
              operator: optional_loc(node.operator_loc),
              then_keyword: optional_loc(node.then_keyword_loc)
            )
          )
        end

        def build_when_node(node, region_end)
          when_keyword = when_node_when_keyword_loc(node)
          region_start =
            node.then_keyword_loc&.end_offset ||
              node.conditions.last&.end_offset ||
              when_keyword.end_offset

          WhenNode.new(
            conditions: convert_expressions(node.conditions),
            statements: build_statements(node.statements, region_start, region_end),
            location: WhenNode::Location.new(
              expression: expression_loc(node),
              when_keyword: loc(when_keyword),
              then_keyword: optional_loc(node.then_keyword_loc)
            )
          )
        end

        def build_in_node(node, region_end)
          then_keyword = in_node_then_keyword_loc(node)
          region_start = then_keyword&.end_offset || node.pattern.end_offset

          InNode.new(
            pattern: convert(node.pattern),
            statements: build_statements(node.statements, region_start, region_end),
            location: InNode::Location.new(
              expression: expression_loc(node),
              in_keyword: loc(in_node_in_keyword_loc(node)),
              then_keyword: optional_loc(then_keyword)
            )
          )
        end

        # Builds the clauses of `case`, with the bodies that end at the start of the next clause
        def build_clauses(node, conditions)
          clauses_end = node.else_clause&.start_offset || node.end_keyword_loc.start_offset

          conditions.map.with_index do |condition, index|
            region_end = conditions[index + 1]&.start_offset || clauses_end
            yield condition, region_end
          end
        end

        # Builds the body of `if` and `unless`
        #
        # `keyword` is `nil` if the node is a ternary operator.
        #
        def build_branch(node, keyword, subsequent)
          case
          when keyword.nil?
            region_start = node.then_keyword_loc&.end_offset || node.predicate.end_offset
            region_end = subsequent&.start_offset || node.end_offset
          when keyword.start_offset == node.start_offset
            region_start = node.then_keyword_loc&.end_offset || node.predicate.end_offset
            region_end = subsequent&.start_offset || node.end_keyword_loc&.start_offset || node.end_offset
          else
            # The modifier form
            region_start = node.start_offset
            region_end = keyword.start_offset
          end

          build_statements(node.statements, region_start, region_end)
        end

        # Builds the body of `while` and `until`
        def build_loop(node, keyword, end_keyword)
          if keyword.start_offset == node.start_offset
            region_start = node.do_keyword_loc&.end_offset || node.predicate.end_offset
            region_end = end_keyword&.start_offset || node.end_offset
          else
            # The modifier form, and `begin ... end while ...`
            region_start = node.start_offset
            region_end = keyword.start_offset
          end

          build_statements(node.statements, region_start, region_end)
        end

        # The fields of the nodes

        def program_node_statements(node)
          build_statements(node.statements, 0, @source.bytesize)
        end

        def def_node_body(node)
          if equal = node.equal_loc
            region_start = equal.end_offset
            region_end = node.end_offset
          else
            region_start = def_node_header_end(node)
            region_end = node.end_keyword_loc&.start_offset || node.end_offset
          end

          build_body(node.body, region_start, region_end, node.start_offset)
        end

        def def_node_header_end(node)
          node.rparen_loc&.end_offset || node.parameters&.end_offset || node.name_loc.end_offset
        end

        # The type comment at the end of the parameters is the return type of the method
        def without_return_type_comment(node, &block)
          if @type_comments.empty?
            yield
          else
            without_type_comment(line_of(char_offset(def_node_header_end(node))), &block)
          end
        end

        def def_node_receiver(node)
          without_return_type_comment(node) { convert_optional_expression(node.receiver) }
        end

        def def_node_parameters(node)
          without_return_type_comment(node) { convert_optional(node.parameters) }
        end

        def class_node_constant_path(node)
          without_type_comments { convert(node.constant_path) }
        end

        def class_node_superclass(node)
          without_type_comments { convert_optional_expression(node.superclass) }
        end

        def class_node_body(node)
          region_start = (node.superclass || node.constant_path).end_offset
          build_body(node.body, region_start, node.end_keyword_loc.start_offset, node.start_offset)
        end

        def module_node_constant_path(node)
          without_type_comments { convert(node.constant_path) }
        end

        def module_node_body(node)
          build_body(node.body, node.constant_path.end_offset, node.end_keyword_loc.start_offset, node.start_offset)
        end

        def singleton_class_node_body(node)
          build_body(node.body, node.expression.end_offset, node.end_keyword_loc.start_offset, node.start_offset)
        end

        def block_node_body(node)
          parameters = node.parameters
          region_start =
            if parameters.is_a?(Prism::BlockParametersNode)
              parameters.end_offset
            else
              # The range of numbered parameters and `it` is the block
              node.opening_loc.end_offset
            end

          build_body(node.body, region_start, node.closing_loc.start_offset, node.start_offset)
        end

        def lambda_node_body(node)
          build_body(node.body, node.opening_loc.end_offset, node.closing_loc.start_offset, node.start_offset)
        end

        def if_node_statements(node)
          build_branch(node, node.if_keyword_loc, node.subsequent)
        end

        def unless_node_statements(node)
          build_branch(node, unless_node_unless_keyword_loc(node), node.else_clause)
        end

        def else_node_statements(node)
          # A ternary operator has no keyword after the body
          region_end = node.end_keyword_loc&.start_offset || node.end_offset
          build_statements(node.statements, node.else_keyword_loc.end_offset, region_end)
        end

        def ensure_node_statements(node)
          build_statements(node.statements, node.ensure_keyword_loc.end_offset, node.end_keyword_loc.start_offset)
        end

        def while_node_statements(node)
          build_loop(node, while_node_while_keyword_loc(node), while_node_end_keyword_loc(node))
        end

        def until_node_statements(node)
          build_loop(node, until_node_until_keyword_loc(node), until_node_end_keyword_loc(node))
        end

        def for_node_statements(node)
          region_start = node.do_keyword_loc&.end_offset || node.collection.end_offset
          build_statements(node.statements, region_start, node.end_keyword_loc.start_offset)
        end

        def case_node_conditions(node)
          build_clauses(node, node.conditions) do |condition, region_end|
            build_when_node(condition, region_end)
          end
        end

        def case_match_node_conditions(node)
          build_clauses(node, node.conditions) do |condition, region_end|
            build_in_node(condition, region_end)
          end
        end

        def pre_execution_node_statements(node)
          build_statements(node.statements, node.opening_loc.end_offset, node.closing_loc.start_offset)
        end

        def post_execution_node_statements(node)
          build_statements(node.statements, node.opening_loc.end_offset, node.closing_loc.start_offset)
        end

        def parentheses_node_body(node)
          body = node.body

          case body
          when nil
            nil
          when Prism::StatementsNode
            build_statements(body, node.opening_loc.end_offset, node.closing_loc.start_offset, nil)
          else
            # A pattern in parentheses
            convert(body)
          end
        end

        def embedded_statements_node_statements(node)
          if statements = node.statements
            build_statements(statements, node.opening_loc.end_offset, node.closing_loc.start_offset, nil)
          end
        end

        def assoc_node_key(node)
          if @type_comments.empty?
            convert_expression(node.key)
          else
            # The type comment at the end of the association is for the value
            without_type_comment(line_of(char_offset(node.end_offset))) { convert_expression(node.key) }
          end
        end

        def constant_path_write_node_target(node)
          without_type_comments { convert(node.target) }
        end

        def multi_write_node_lefts(node)
          without_type_comments { convert_all(node.lefts) }
        end

        def multi_write_node_rest(node)
          without_type_comments { convert_optional(node.rest) }
        end

        def multi_write_node_rights(node)
          without_type_comments { convert_all(node.rights) }
        end

        # Builds the tree that has only the method definitions that have the position in it
        #
        # `nil` takes the place of the other method definitions. `def self.foo` is replaced with `self`.
        #
        class PartialBuilder < Builder
          attr_reader :position

          def initialize(buffer, position:, factory:)
            super(buffer, factory: factory)
            @position = position
          end

          def visit_def_node(node)
            location = loc(node.location)

            if location.start_pos <= position && position <= location.end_pos
              super
            else
              # The annotations in the method definition are not for the body that has the definition
              claim_annotations(location.start_pos, location.end_pos)

              if receiver = node.receiver
                convert(receiver)
              else
                NilNode.new(location: Node::Location.new(expression: location))
              end
            end
          end
        end
      end
    end
  end
end
