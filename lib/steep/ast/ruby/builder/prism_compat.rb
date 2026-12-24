module Steep
  module AST
    module Ruby
      class Builder
        module PrismCompat
          # The methods of the locations that Prism 2 renamed: the name of the method to define, the class of the
          # node, the name in Prism 2, and the name in Prism 1
          #
          READERS = [
            [:in_node_in_keyword_loc, Prism::InNode, :in_keyword_loc, :in_loc],
            [:in_node_then_keyword_loc, Prism::InNode, :then_keyword_loc, :then_loc],
            [:match_predicate_node_keyword_loc, Prism::MatchPredicateNode, :keyword_loc, :operator_loc],
            [:unless_node_unless_keyword_loc, Prism::UnlessNode, :unless_keyword_loc, :keyword_loc],
            [:until_node_until_keyword_loc, Prism::UntilNode, :until_keyword_loc, :keyword_loc],
            [:until_node_end_keyword_loc, Prism::UntilNode, :end_keyword_loc, :closing_loc],
            [:when_node_when_keyword_loc, Prism::WhenNode, :when_keyword_loc, :keyword_loc],
            [:while_node_while_keyword_loc, Prism::WhileNode, :while_keyword_loc, :keyword_loc],
            [:while_node_end_keyword_loc, Prism::WhileNode, :end_keyword_loc, :closing_loc]
          ] #: Array[[Symbol, Class, Symbol, Symbol]]

          # @dynamic in_node_in_keyword_loc, in_node_then_keyword_loc, match_predicate_node_keyword_loc
          # @dynamic unless_node_unless_keyword_loc, until_node_until_keyword_loc, until_node_end_keyword_loc
          # @dynamic when_node_when_keyword_loc, while_node_while_keyword_loc, while_node_end_keyword_loc

          READERS.each do |name, node_class, prism2_name, prism1_name|
            reader = node_class.method_defined?(prism2_name) ? prism2_name : prism1_name

            class_eval <<~RUBY, __FILE__, __LINE__ + 1
              def #{name}(node)
                node.#{reader}
              end
            RUBY
          end

          if Prism::SymbolNode.method_defined?(:content_loc)
            def symbol_node_content_loc(node)
              node.__send__(:content_loc)
            end
          else
            def symbol_node_content_loc(node)
              content = node.value_loc

              if content.nil? || content.start_offset < node.start_offset
                # Prism 1 doesn't have the correct location of the content of `:""`
                opening = node.opening_loc
                node.location.copy(start_offset: opening ? opening.end_offset : node.start_offset, length: 0)
              else
                content
              end
            end
          end

          if Prism::ForwardingSuperNode.method_defined?(:keyword_loc)
            def forwarding_super_node_keyword_loc(node)
              node.__send__(:keyword_loc)
            end
          else
            def forwarding_super_node_keyword_loc(node)
              # `super`
              node.location.copy(length: 5)
            end
          end
        end
      end
    end
  end
end
