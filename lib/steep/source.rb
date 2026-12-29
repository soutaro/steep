module Steep
  class Source
    attr_reader :buffer
    attr_reader :path
    attr_reader :factory
    attr_reader :node
    attr_reader :comments
    attr_reader :ignores

    include NodeHelper

    def initialize(buffer:, path:, factory:, node:, comments:, ignores:)
      @buffer = buffer
      @path = path
      @factory = factory
      @node = node
      @comments = comments
      @ignores = ignores
    end

    def self.parse(source_code, path:, factory:)
      buffer = RBS::Buffer.new(name: path, content: utf8_source(source_code))
      node, comments = AST::Ruby::Builder.parse(buffer, factory: factory)
      ignores = comments.filter_map {|comment| AST::Ignore.parse(comment) }

      new(buffer: buffer, path: path, factory: factory, node: node, comments: comments, ignores: ignores)
    end

    # Returns the source code in UTF-8
    #
    # The magic comment about the encoding in the source code tells the actual encoding, if the string is not valid.
    #
    def self.utf8_source(source_code)
      return source_code if source_code.valid_encoding?

      encoding = Prism.parse(source_code).encoding
      source_code = source_code.dup.force_encoding(encoding)
      raise EncodingError, "invalid byte sequence in #{encoding}" unless source_code.valid_encoding?

      source_code.encode(Encoding::UTF_8)
    end

    # Returns the annotations given to the body of the node
    def annotations(block:, factory:, context:)
      statements = annotated_statements(block)

      AST::Annotation::Collection.new(
        annotations: statements ? statements.annotations : [],
        factory: factory,
        context: context
      )
    end

    # Yields the nodes with annotations and their annotations
    #
    # The nodes are the ones that have the body with the annotations.
    #
    def each_annotation(&block)
      if block
        each_annotated_statements(node, node) do |owner, statements|
          yield [owner, statements.annotations]
        end
      else
        enum_for :each_annotation
      end
    end

    # Returns the annotation at the position, and the node that has the body with the annotation
    def find_annotation(position)
      each_annotation do |node, annotations|
        annotations.each do |annotation|
          if location = annotation.location
            if location.start_pos <= position && position <= location.end_pos
              return [annotation, node]
            end
          end
        end
      end

      nil
    end

    def each_heredoc_node(node = self.node, parents = [], &block)
      if block
        case node
        when AST::Ruby::StringNode, AST::Ruby::InterpolatedStringNode, AST::Ruby::XStringNode, AST::Ruby::InterpolatedXStringNode
          if heredoc_body = node.location.heredoc_body
            yield [[node, *parents], heredoc_body]
          end
        end

        parents.unshift(node)
        node.each_child_node do |child|
          each_heredoc_node(child, parents, &block)
        end
        parents.shift()
      else
        enum_for :each_heredoc_node, node
      end
    end

    # Returns the node of the heredoc that has the position in its body, and its parents
    def find_heredoc_nodes(position)
      each_heredoc_node() do |nodes, heredoc_body|
        if heredoc_body.start_pos <= position && position <= heredoc_body.end_pos
          return nodes
        end
      end

      nil
    end

    def find_nodes_loc(node, position, parents)
      return if node.is_a?(AST::Ruby::StatementsNode) && node.body.empty?

      expression = node.location.expression

      if expression.start_pos <= position && position <= expression.end_pos
        parents.unshift node

        node.each_child_node do |child|
          if ns = find_nodes_loc(child, position, parents)
            return ns
          end
        end

        parents
      end
    end

    # Returns the innermost node at the position, and its parents
    #
    # Returns `nil` if the position is before the first statement or after the last one.
    #
    def find_nodes(line:, column:)
      return if node.statements.body.empty?

      position = buffer.loc_to_pos([line, column])

      if heredoc_nodes = find_heredoc_nodes(position)
        heredoc_nodes.fetch(0).each_child_node do |child|
          if nodes = find_nodes_loc(child, position, heredoc_nodes)
            return nodes
          end
        end

        heredoc_nodes
      else
        find_nodes_loc(node, position, [])
      end
    end

    def find_comment(line:, column:)
      pos = buffer.loc_to_pos([line, column])

      comment = comments.bsearch do |comment|
        pos <= comment.location.end_pos
      end

      if comment
        if comment.location.start_pos < pos
          comment
        end
      end
    end

    # Returns a `Source` without the method definitions that the position is outside of
    def without_unrelated_defs(line:, column:)
      position = buffer.loc_to_pos([line, column])
      node, _ = AST::Ruby::Builder::PartialBuilder.new(buffer, position: position, factory: factory).parse

      Source.new(buffer: buffer, path: path, factory: factory, node: node, comments: comments, ignores: ignores)
    end

    private

    def each_annotated_statements(node, owner, &block)
      if node.is_a?(AST::Ruby::StatementsNode)
        yield [owner, node] unless node.annotations.empty?
      end

      # `BeginNode` without `begin` is the body of a definition or a block
      owner = node unless node.is_a?(AST::Ruby::BeginNode) && !node.location.begin_keyword

      node.each_child_node do |child|
        each_annotated_statements(child, owner, &block)
      end
    end
  end
end
