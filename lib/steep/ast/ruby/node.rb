module Steep
  module AST
    module Ruby
      class Node
        class Location
          attr_reader :expression

          def initialize(expression:)
            @expression = expression
          end
        end

        attr_reader :location

        def type
          raise NotImplementedError, "#{self.class}#type is not implemented"
        end

        def flag_names
          []
        end

        def each_child_node
          return to_enum(:each_child_node) unless block_given?
          nil
        end

        def child_nodes
          each_child_node.to_a
        end

        def deconstruct_keys(keys)
          { location: @location }
        end

        def eql?(other)
          self == other
        end

        def inspect
          attributes = [] #: Array[String]

          flag_names = flag_names()
          attributes << "flags=#{flag_names.inspect}" unless flag_names.empty?

          deconstruct_keys(nil).each do |key, value|
            attributes << "#{key}=#{value.inspect}" unless key == :location
          end

          "(#{[type, *attributes].join(" ")})"
        end
      end
    end
  end
end
