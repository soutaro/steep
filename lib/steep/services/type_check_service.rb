module Steep
  module Services
    class TypeCheckService
      attr_reader :project
      attr_reader :signature_validation_diagnostics
      attr_reader :source_files
      attr_reader :signature_services

      class SourceFile
        attr_reader :path
        attr_reader :target
        attr_reader :content
        attr_reader :node
        attr_reader :typing
        attr_reader :errors
        attr_reader :ignores

        def initialize(path:, node:, content:, typing:, ignores:, errors:)
          @path = path
          @node = node
          @content = content
          @typing = typing
          @ignores = ignores
          @errors = errors
        end

        def self.with_syntax_error(path:, content:, error:)
          new(path: path, node: false, content: content, errors: [error], typing: nil, ignores: nil)
        end

        def self.with_diagnostics(path:, content:, diagnostics:)
          new(path: path, node: false, content: content, errors: diagnostics, typing: nil, ignores: nil)
        end

        def self.with_typing(path:, content:, typing:, node:, ignores:)
          new(path: path, node: node, content: content, errors: nil, typing: typing, ignores: ignores)
        end

        def self.no_data(path:, content:)
          new(path: path, content: content, node: false, errors: nil, typing: nil, ignores: nil)
        end

        def update_content(content)
          self.class.new(
            path: path,
            content: content,
            node: node,
            errors: errors,
            typing: typing,
            ignores: ignores
          )
        end

        def diagnostics
          case
          when errors
            errors
          when typing && ignores
            errors = [] #: Array[Diagnostic::Ruby::Base]

            used_comments = Set[].compare_by_identity #: Set[Source::IgnoreRanges::ignore]

            typing.errors.each do |diagnostic|
              case diagnostic.location
              when ::Parser::Source::Range
                if ignore = ignores.ignore?(diagnostic.location.first_line, diagnostic.location.last_line, diagnostic.diagnostic_code)
                  used_comments << ignore
                  next
                end
              when RBS::Location
                if ignore = ignores.ignore?(diagnostic.location.start_line, diagnostic.location.end_line, diagnostic.diagnostic_code)
                  used_comments << ignore
                  next
                end
              end

              errors << diagnostic
            end

            ignores.each_ignore do |ignore|
              next if used_comments.include?(ignore)

              case ignore
              when Array
                location = RBS::Location.new(ignore[0].location.buffer, ignore[0].location.start_pos, ignore[1].location.end_pos)
              else
                location = ignore.location
              end

              errors << Diagnostic::Ruby::RedundantIgnoreComment.new(location: location)
            end

            ignores.error_ignores.each do |ignore|
              errors << Diagnostic::Ruby::InvalidIgnoreComment.new(comment: ignore.comment)
            end

            errors
          else
            []
          end
        end
      end

      def initialize(project:)
        @project = project

        @source_files = {}
        @signature_services = {}

        base = nil #: SignatureService?
        project.targets.each do |target|
          loader = Project::Target.construct_env_loader(options: target.options, project: project)
          service = base&.derive(
            library_paths: SignatureService.library_paths(loader),
            changes: {},
            implicitly_returns_nil: target.implicitly_returns_nil
          )
          service ||= SignatureService.load_from(loader, implicitly_returns_nil: target.implicitly_returns_nil)
          base ||= service
          @signature_services[target.name] = service
        end
        @signature_validation_diagnostics = project.targets.each.with_object({}) do |target, hash| #$ Hash[Symbol, Hash[Pathname, Array[Diagnostic::Signature::Base]]]
          hash[target.name] = {}
        end
      end

      def signature_diagnostics
        # @type var signature_diagnostics: Hash[Pathname, Array[Diagnostic::Signature::Base]]
        signature_diagnostics = {}

        project.targets.each do |target|
          service = signature_services.fetch(target.name)

          service.each_rbs_path do |path|
            signature_diagnostics[path] ||= []
          end

          case service.status
          when SignatureService::SyntaxErrorStatus, SignatureService::AncestorErrorStatus
            service.status.diagnostics.group_by {|diag| diag.location&.buffer&.name&.to_s }.each do |path_string, diagnostics|
              if path_string
                path = Pathname(path_string)
                signature_diagnostics.fetch(path).push(*diagnostics)
              end
            end
          when SignatureService::LoadedStatus
            validation_diagnostics = signature_validation_diagnostics[target.name] || {}
            validation_diagnostics.each do |path, diagnostics|
              signature_diagnostics.fetch(path).push(*diagnostics)
            end
          end
        end

        signature_diagnostics
      end

      def update(changes:)
        resolved_paths = Steep.measure "#update_signature" do
          update_signature(changes: changes)
        end

        Steep.measure "#update_sources" do
          update_sources(changes: changes)
        end

        resolved_paths
      end

      def validate_signature(path:, target:, content: nil)
        Steep.logger.tagged "#validate_signature(path=#{path})" do
          Steep.measure "validation" do
            service = signature_services.fetch(target.name)

            unless target.possible_signature_file?(path) || target.possible_inline_source_file?(path) || service.env_rbs_paths.include?(path)
              raise "#{path} is not library nor signature of #{target.name}"
            end

            source = nil #: RBS::Source::RBS | RBS::Source::Ruby | RBS::ParsingError | Diagnostic::Signature::Base | nil

            case service.status
            when SignatureService::SyntaxErrorStatus
              if content
                # The content given reports its own syntax error: the file in the environment may be older, in its text,
                # than the content. The type names are not resolved, because the environment may not have the
                # declarations of the file.
                source = service.load_rbs_file(path, content, []).source
                diagnostics = parsing_error_diagnostics(source)
              else
                source = service.status.files[path]
                diagnostics = service.status.diagnostics.select do |diag|
                  diag.location or raise
                  Pathname(diag.location.buffer.name) == path &&
                    (diag.is_a?(Diagnostic::Signature::SyntaxError) || diag.is_a?(Diagnostic::Signature::UnexpectedError))
                end
              end

            when SignatureService::AncestorErrorStatus
              source = service.status.files[path]
              diagnostics = service.status.diagnostics.select do |diag|
                diag.location or raise
                Pathname(diag.location.buffer.name) == path
              end

            when SignatureService::LoadedStatus
              # The content given is validated as it is, with the environment as it is: the declarations of the file in
              # the environment may be older, in their text, than the content
              source =
                if content
                  service.resolve_source(path, content)
                else
                  service.latest_source(path)
                end

              case source
              when RBS::Source::RBS, RBS::Source::Ruby
                validator = Signature::Validator.new(checker: service.current_subtyping || raise)

                Steep.measure "Validating #{path}" do
                  validator.validate_source(source)
                end

                # Reports each error at its locations in the file, including the related locations
                #
                # The primary location of an error may be in a file that doesn't declare the validated type, like a method
                # imported from an interface, and the validation of the file doesn't find the error.
                #
                diagnostics = validator.each_error.flat_map do |error|
                  location = error.location or raise
                  [location, *error.related_locations].filter_map do |loc|
                    if Pathname(loc.buffer.name) == path
                      error.relocate(loc)
                    end
                  end
                end
              else
                diagnostics = parsing_error_diagnostics(source)
              end
            end

            if source.is_a?(RBS::Source::Ruby)
              source.diagnostics.each do |d|
                diagnostic = Diagnostic::Signature::InlineDiagnostic.new(d)
                diagnostics.push(diagnostic)
              end
            end

            signature_validation_diagnostics.fetch(target.name)[path] = diagnostics
          end
        end
      end

      def parsing_error_diagnostics(source)
        case source
        when RBS::ParsingError
          [Diagnostic::Signature.from_rbs_error(source, factory: _ = nil)]
        when Diagnostic::Signature::Base
          [source]
        else
          []
        end
      end

      def typecheck_source(path:, target:)
        return unless target

        Steep.logger.tagged "#typecheck_source(path=#{path})" do
          Steep.measure "typecheck" do
            signature_service = signature_services.fetch(target.name)
            subtyping = signature_service.current_subtyping

            if subtyping
              text = source_files.fetch(path).content
              file = type_check_file(target: target, subtyping: subtyping, path: path, text: text) { signature_service.latest_constant_resolver }

              # Keep the content only: the diagnostics and the Typing go to the master through the worker, and are dropped with the file
              source_files[path] = SourceFile.no_data(path: path, content: file.content)

              file
            else
              # Signature loading failed. If the errors originate from library RBS files,
              # they won't be reported by validate_signature (which filters by user file path).
              # Report them on source files so the user knows type checking is broken. (#2176)
              case signature_service.status
              when SignatureService::SyntaxErrorStatus, SignatureService::AncestorErrorStatus
                library_errors = signature_service.status.diagnostics.select do |diag|
                  diag_path = diag.location && Pathname(diag.location.buffer.name)
                  diag_path &&
                    signature_service.env_rbs_paths.include?(diag_path) &&
                    !signature_service.status.files.key?(diag_path)
                end

                unless library_errors.empty?
                  text = source_files.fetch(path).content
                  buffer = RBS::Buffer.new(name: path, content: text)
                  location = RBS::Location.new(buffer: buffer, start_pos: 0, end_pos: text.size)

                  errors = library_errors.map do |error|
                    Diagnostic::Ruby::LibraryRBSError.new(error: error, location: location)
                  end
                  SourceFile.with_diagnostics(path: path, content: text, diagnostics: errors)
                end
              end
            end
          end
        end
      end

      def update_signature(changes:)
        Steep.logger.tagged "#update_signature" do
          resolved_paths = {} #: Hash[Symbol, Set[Pathname]]
          signature_targets = {} #: Hash[Pathname, Project::Target]
          changes.each do |path, changes|
            next if same_content?(path, changes)

            if target = project.target_for_signature_path(path) || project.target_for_inline_source_path(path)
              signature_targets[path] = target
            end
          end

          project.targets.each do |target|
            Steep.logger.tagged "#{target.name}" do
              library_paths = signature_services.fetch(target.name).env_rbs_paths

              # Load signatures from all project targets but `#unreferenced` ones, and the ones the target loads as libraries
              target_changes = changes.select do |path, _|
                signature_target = signature_targets.fetch(path, nil) or next
                next if library_paths.include?(project.absolute_path(path))
                signature_target == target || !signature_target.unreferenced
              end

              unless target_changes.empty?
                service = signature_services.fetch(target.name)

                if service.files.empty? && target != base_target
                  derived = signature_services.fetch(base_target.name).derive(
                    library_paths: service.env_rbs_paths,
                    changes: target_changes,
                    implicitly_returns_nil: target.implicitly_returns_nil
                  )
                end

                if derived
                  signature_services[target.name] = derived
                else
                  paths = service.update(target_changes)
                  resolved_paths[target.name] = paths unless paths.empty?
                end
              end
            end
          end

          resolved_paths
        end
      end

      def base_target
        project.targets.first or raise "No targets"
      end

      def update_sources(changes:)
        changes.each do |path, changes|
          if source_file?(path)
            file = source_files[path] || SourceFile.no_data(path: path, content: "")
            content = changes.inject(file.content) {|text, change| change.apply_to(text) }
            source_files[path] = file.update_content(content)
          end
        end
      end

      def same_content?(path, changes)
        file = source_files[path]
        return false if file.nil? || file.content.empty?

        changes == [ContentChange.string(file.content)]
      end

      def type_check_file(target:, subtyping:, path:, text:)
        Steep.logger.tagged "#type_check_file(#{path}@#{target.name})" do
          source = Source.parse(text, path: path, factory: subtyping.factory)
          typing = TypeCheckService.type_check(source: source, subtyping: subtyping, constant_resolver: yield, cursor: nil)
          ignores = Source::IgnoreRanges.new(ignores: source.ignores)
          SourceFile.with_typing(path: path, content: text, node: source.node, typing: typing, ignores: ignores)
        end
      rescue AnnotationParser::SyntaxError => exn
        error = Diagnostic::Ruby::AnnotationSyntaxError.new(message: exn.message, location: exn.location)
        SourceFile.with_syntax_error(path: path, content: text, error: error)
      rescue ::Parser::SyntaxError => exn
        error = Diagnostic::Ruby::SyntaxError.new(message: exn.message, location: (_ = exn).diagnostic.location)
        SourceFile.with_syntax_error(path: path, content: text, error: error)
      rescue EncodingError => exn
        SourceFile.no_data(path: path, content: "")
      rescue RuntimeError => exn
        Steep.log_error(exn)
        # The file is not type checked. Report it on the file, or `steep check` succeeds without checking it. (#2356)
        buffer = RBS::Buffer.new(name: path, content: text)
        location = RBS::Location.new(buffer: buffer, start_pos: 0, end_pos: text.size)
        error = Diagnostic::Ruby::UnexpectedError.new(node: nil, error: exn, location: location)
        SourceFile.with_diagnostics(path: path, content: text, diagnostics: [error])
      end

      def self.type_check(source:, subtyping:, constant_resolver:, cursor:)
        annotations = source.annotations(block: source.node, factory: subtyping.factory, context: nil)

        case annotations.self_type
        when AST::Types::Name::Instance
          module_name = annotations.self_type.name
          module_type = AST::Types::Name::Singleton.new(name: module_name)
          instance_type = annotations.self_type
        when AST::Types::Name::Singleton
          module_name = annotations.self_type.name
          module_type = annotations.self_type
          instance_type = annotations.self_type
        else
          module_name = AST::Builtin::Object.module_name
          module_type = AST::Builtin::Object.module_type
          instance_type = AST::Builtin::Object.instance_type
        end

        definition = subtyping.factory.definition_builder.build_instance(module_name)

        const_env = TypeInference::ConstantEnv.new(
          factory: subtyping.factory,
          context: nil,
          resolver: constant_resolver
        )
        type_env = TypeInference::TypeEnv.new(const_env)
        type_env = TypeInference::TypeEnvBuilder.new(
          TypeInference::TypeEnvBuilder::Command::ImportConstantAnnotations.new(annotations),
          TypeInference::TypeEnvBuilder::Command::ImportGlobalDeclarations.new(subtyping.factory),
          TypeInference::TypeEnvBuilder::Command::ImportInstanceVariableDefinition.new(definition, subtyping.factory),
          TypeInference::TypeEnvBuilder::Command::ImportInstanceVariableAnnotations.new(annotations),
          TypeInference::TypeEnvBuilder::Command::ImportLocalVariableAnnotations.new(annotations)
        ).build(type_env)

        context = TypeInference::Context.new(
          block_context: nil,
          module_context: TypeInference::Context::ModuleContext.new(
            instance_type: instance_type,
            module_type: module_type,
            implement_name: nil,
            nesting: nil,
            class_name: module_name,
            instance_definition: subtyping.factory.definition_builder.build_instance(module_name),
            module_definition: subtyping.factory.definition_builder.build_singleton(module_name)
          ),
          method_context: nil,
          break_context: nil,
          self_type: instance_type,
          instance_type: instance_type,
          class_type: module_type,
          type_env: type_env,
          call_context: TypeInference::MethodCall::TopLevelContext.new,
          variable_context: TypeInference::Context::TypeVariableContext.empty
        )

        typing = Typing.new(source: source, root_context: context, cursor: cursor)

        construction = TypeConstruction.new(
          checker: subtyping,
          annotations: annotations,
          source: source,
          context: context,
          typing: typing
        )

        construction.synthesize(source.node) if source.node

        typing
      end

      def source_file?(path)
        return true if source_files.key?(path)
        return true if project.target_for_source_path(path)
        return true if project.target_for_inline_source_path(path)
        false
      end

      def signature_file?(path)
        relative_path = project.relative_path(path)
        targets = signature_services.select {|_, sig| sig.files.key?(relative_path) || sig.env_rbs_paths.include?(path) }
        unless targets.empty?
          targets.keys
        end
      end
    end
  end
end
