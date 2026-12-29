module Steep
  module ModuleHelper
    # Returns what qualifies the name of a constant
    #
    # * `nil` if the constant is not qualified, like `Foo`
    # * `:root` if the constant is qualified with nothing, like `::Foo`
    # * The node of the parent, like `Foo` of `Foo::Bar`
    #
    def constant_parent(node)
      case node
      when AST::Ruby::ConstantPathNode, AST::Ruby::ConstantPathTargetNode
        if parent = node.parent
          parent
        else
          :root
        end
      end
    end

    def module_name_from_node(parent_node, constant_name)
      if namespace = namespace_from_node(parent_node)
        RBS::TypeName.new(name: constant_name, namespace: namespace)
      end
    end

    def namespace_from_node(node)
      case node
      when nil
        RBS::Namespace.empty
      when :root
        RBS::Namespace.root
      when AST::Ruby::ConstantReadNode, AST::Ruby::ConstantPathNode
        if parent = namespace_from_node(constant_parent(node))
          parent.append(node.name)
        end
      end
    end
  end
end
