require_relative "test_helper"

class ModuleHelperTest < Minitest::Test
  include TestHelper
  include FactoryHelper

  Namespace = RBS::Namespace

  include Steep::ModuleHelper

  def test_from_const_node
    with_factory do
      dig(parse_ruby("C").node, 0).tap do |node|
        assert_equal RBS::TypeName.parse("C"), module_name_from_node(constant_parent(node), node.name)
      end
      dig(parse_ruby("::C").node, 0).tap do |node|
        assert_equal RBS::TypeName.parse("::C"), module_name_from_node(constant_parent(node), node.name)
      end
      dig(parse_ruby("A::B::C").node, 0).tap do |node|
        assert_equal RBS::TypeName.parse("A::B::C"), module_name_from_node(constant_parent(node), node.name)
      end
    end
  end
end
