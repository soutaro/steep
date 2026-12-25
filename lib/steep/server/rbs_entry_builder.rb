module Steep
  module Server
    class RBSEntryBuilder
      attr_reader :entries

      def initialize(paths: nil)
        @entries = {}
        @seen = Set[]
        @paths = {}
        @only_paths = paths
      end

      def env(env)
        env.class_decls.each do |name, entry|
          entry.each_decl do |decl|
            class_decl(name, decl) if wanted?(decl.location)
          end
        end

        env.class_alias_decls.each do |name, entry|
          decl = entry.decl
          next unless wanted?(decl.location)

          case decl
          when RBS::AST::Declarations::ClassAlias
            definition(name.to_s, :class, child_location(decl.location, :new_name), decl.location)
            reference(decl.old_name, child_location(decl.location, :old_name))
          when RBS::AST::Declarations::ModuleAlias
            definition(name.to_s, :module, child_location(decl.location, :new_name), decl.location)
            reference(decl.old_name, child_location(decl.location, :old_name))
          when RBS::AST::Ruby::Declarations::ClassModuleAliasDecl
            kind = decl.annotation.is_a?(RBS::AST::Ruby::Annotations::ModuleAliasAnnotation) ? :module : :class #: TypeCheckDatabase::Entry::kind
            definition(name.to_s, kind, decl.name_location, decl.location)
            if (annotation = decl.annotation) && (old_name = annotation.type_name)
              reference(old_name, annotation.type_name_location)
            end
          end
        end

        env.interface_decls.each do |name, entry|
          decl = entry.decl
          next unless wanted?(decl.location)

          definition(name.to_s, :interface, child_location(decl.location, :name), decl.location)
          type_params(decl.type_params)
          members(name, decl.members)
        end

        env.type_alias_decls.each do |name, entry|
          decl = entry.decl
          next unless wanted?(decl.location)

          definition(name.to_s, :type_alias, child_location(decl.location, :name), decl.location)
          type_params(decl.type_params)
          type(decl.type)
        end

        env.constant_decls.each do |name, entry|
          decl = entry.decl
          next unless wanted?(decl.location)

          case decl
          when RBS::AST::Declarations::Constant
            definition(name.to_s, :constant, child_location(decl.location, :name), decl.location)
            type(decl.type)
          when RBS::AST::Ruby::Declarations::ConstantDecl
            definition(name.to_s, :constant, decl.name_location, decl.location)
            type(decl.type)
          end
        end

        env.global_decls.each do |name, entry|
          decl = entry.decl
          next unless wanted?(decl.location)

          definition(name.to_s, :global, child_location(decl.location, :name), decl.location)
          type(decl.type)
        end

        self
      end

      private

      def wanted?(location)
        paths = @only_paths or return true
        location ? paths.include?(Pathname(location.buffer.name)) : false
      end

      def class_decl(name, decl)
        case decl
        when RBS::AST::Declarations::Class
          definition(name.to_s, :class, child_location(decl.location, :name), decl.location)
          if super_class = decl.super_class
            reference(super_class.name, child_location(super_class.location, :name))
            super_class.args.each { |arg| type(arg) }
          end
          type_params(decl.type_params)
          members(name, decl.members)
        when RBS::AST::Declarations::Module
          definition(name.to_s, :module, child_location(decl.location, :name), decl.location)
          decl.self_types.each do |self_type|
            reference(self_type.name, child_location(self_type.location, :name))
            if self_type.is_a?(RBS::AST::Declarations::Module::Self)
              self_type.args.each { |arg| type(arg) }
            end
          end
          type_params(decl.type_params)
          members(name, decl.members)
        when RBS::AST::Ruby::Declarations::ClassDecl
          definition(name.to_s, :class, decl.name_location, decl.location)
          if super_class = decl.super_class
            reference(super_class.type_name, super_class.type_name_location)
            super_class.type_args.each { |arg| type(arg) }
          end
          members(name, decl.members)
        when RBS::AST::Ruby::Declarations::ModuleDecl
          definition(name.to_s, :module, decl.name_location, decl.location)
          members(name, decl.members)
        end
      end

      def members(type_name, members)
        members.each do |member|
          case member
          when RBS::AST::Members::MethodDefinition
            location = child_location(member.location, :name)
            method_definition(type_name, member.name, :instance, :method, location, member.location) if member.instance?
            method_definition(type_name, member.name, :singleton, :method, location, member.location) if member.singleton?
            member.overloads.each do |overload|
              method_type(overload.method_type)
            end
          when RBS::AST::Members::AttrReader, RBS::AST::Members::AttrWriter, RBS::AST::Members::AttrAccessor
            location = child_location(member.location, :name)
            unless member.is_a?(RBS::AST::Members::AttrWriter)
              method_definition(type_name, member.name, member.kind, :attribute, location, member.location)
            end
            unless member.is_a?(RBS::AST::Members::AttrReader)
              method_definition(type_name, :"#{member.name}=", member.kind, :attribute, location, member.location)
            end
            type(member.type)
          when RBS::AST::Members::Alias
            new_name = child_location(member.location, :new_name)
            old_name = child_location(member.location, :old_name)
            if member.instance?
              method_definition(type_name, member.new_name, :instance, :method, new_name, member.location)
              method_reference(type_name, member.old_name, :instance, old_name)
            end
            if member.singleton?
              method_definition(type_name, member.new_name, :singleton, :method, new_name, member.location)
              method_reference(type_name, member.old_name, :singleton, old_name)
            end
          when RBS::AST::Members::InstanceVariable, RBS::AST::Members::ClassVariable, RBS::AST::Members::ClassInstanceVariable
            type(member.type)
          when RBS::AST::Members::Include, RBS::AST::Members::Extend, RBS::AST::Members::Prepend
            reference(member.name, child_location(member.location, :name))
            member.args.each { |arg| type(arg) }
          when RBS::AST::Ruby::Members::DefMember
            method_definition(type_name, member.name, member.kind, :method, member.name_location, member.location)
            member.overloads.each do |overload|
              method_type(overload.method_type)
            end
          when RBS::AST::Ruby::Members::MixinMember
            reference(member.module_name, member.name_location)
            member.type_args.each { |arg| type(arg) }
          when RBS::AST::Ruby::Members::AttributeMember
            member.name_nodes.each do |node|
              name = node.unescaped.to_sym
              location = symbol_name_location(member.buffer, node)
              unless member.is_a?(RBS::AST::Ruby::Members::AttrWriterMember)
                method_definition(type_name, name, :instance, :attribute, location, member.location)
              end
              unless member.is_a?(RBS::AST::Ruby::Members::AttrReaderMember)
                method_definition(type_name, :"#{name}=", :instance, :attribute, location, member.location)
              end
            end
            if attr_type = member.type
              type(attr_type)
            end
          when RBS::AST::Ruby::Members::InstanceVariableMember
            type(member.type)
          when RBS::AST::Ruby::Members::ModuleSelfMember
            member.args.each { |arg| type(arg) }
          end
        end
      end

      def method_type(method_type)
        type_params(method_type.type_params)
        method_type.each_type { |type| type(type) }
      end

      def type_params(params)
        params.each do |param|
          if upper_bound = param.upper_bound_type
            type(upper_bound)
          end
          if lower_bound = param.lower_bound_type
            type(lower_bound)
          end
          if default = param.default_type
            type(default)
          end
        end
      end

      def type(type)
        case type
        when RBS::Types::ClassInstance, RBS::Types::ClassSingleton, RBS::Types::Interface, RBS::Types::Alias
          reference(type.name, child_location(type.location, :name))
        end

        type.each_type { |arg| type(arg) }
      end

      def definition(name, kind, location, full_location)
        push(name, :definition, location, kind: kind, full_location: full_location)
      end

      def reference(type_name, location)
        push(type_name.to_s, :reference, location)
      end

      def method_definition(type_name, method_name, kind, entry_kind, location, full_location)
        push(method_name_string(type_name, method_name, kind), :definition, location, kind: entry_kind, full_location: full_location)
      end

      def method_reference(type_name, method_name, kind, location)
        push(method_name_string(type_name, method_name, kind), :reference, location)
      end

      def method_name_string(type_name, method_name, kind)
        case kind
        when :instance
          InstanceMethodName.new(type_name: type_name, method_name: method_name).to_s
        when :singleton
          SingletonMethodName.new(type_name: type_name, method_name: method_name).to_s
        else
          raise "Unexpected method kind: #{kind}"
        end
      end

      def push(name, role, location, kind: nil, full_location: nil)
        return unless location

        buffer_name = location.buffer.name.to_s
        path = (@paths[buffer_name] ||= Pathname(buffer_name))

        key = [name, role, path, location.start_line, location.start_column, location.end_line, location.end_column] #: Array[untyped]
        return unless @seen.add?(key)

        (entries[path] ||= []) << TypeCheckDatabase::Entry.new(
          name: name,
          role: role,
          kind: kind,
          start_line: location.start_line - 1,
          start_character: location.start_column,
          end_line: location.end_line - 1,
          end_character: location.end_column,
          full_range: full_location && [full_location.start_line - 1, full_location.start_column, full_location.end_line - 1, full_location.end_column]
        )
      end

      def child_location(location, key)
        if location && location.key?(key)
          location[key]
        end
      end

      def symbol_name_location(buffer, node)
        location = node.value_loc || node.location
        RBS::Location.new(buffer, buffer.character_offset(location.start_offset), buffer.character_offset(location.end_offset))
      end
    end
  end
end
