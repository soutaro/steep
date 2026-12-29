require_relative "test_helper"

class TypeCheckServiceTest < Minitest::Test
  include Steep
  include TestHelper
  include ShellHelper

  ContentChange = Services::ContentChange
  TypeCheckService = Services::TypeCheckService

  def dirs
    @dirs ||= []
  end

  def project
    @project ||= Project.new(steepfile_path: Pathname.pwd + "Steepfile").tap do |project|
      Project::DSL.eval(project) do
        target :core do
          check "lib/core.rb"
          signature "sig/core.rbs"
        end

        target :main do
          check "lib/main.rb"
          signature "sig/main.rbs"
        end

        target :inline do
          check "lib/inline.rb", inline: true
        end

        target :test do
          unreferenced!

          check "test/core_test.rb"
          signature "sig/core_test.rbs"
        end
      end
    end
  end

  def reset_changes
    {
      Pathname("lib/core.rb") => [ContentChange.string("")],
      Pathname("sig/core.rbs") => [ContentChange.string("")],
      Pathname("lib/main.rb") => [ContentChange.string("")],
      Pathname("sig/main.rbs") => [ContentChange.string("")],
      Pathname("lib/inline.rb") => [ContentChange.string("")],
      Pathname("test/core_test.rb") => [ContentChange.string("")],
      Pathname("sig/core_test.rbs") => [ContentChange.string("")],
    }
  end

  def method_types(service, type_name, method_name)
    definition = service.latest_builder.build_instance(RBS::TypeName.parse(type_name))
    definition.methods.fetch(method_name).defs.map { _1.type.to_s }
  end

  def test_initialize__derived_libraries
    project = Project.new(steepfile_path: Pathname.pwd + "Steepfile").tap do |project|
      Project::DSL.eval(project) do
        target :core do
          check "lib/core.rb"
          signature "sig/core.rbs"
          library "securerandom"
        end

        target :main do
          check "lib/main.rb"
          signature "sig/main.rbs"
          library "digest"
        end
      end
    end

    service = TypeCheckService.new(project: project)
    core = service.signature_services.fetch(:core)
    main = service.signature_services.fetch(:main)

    # `main` is derived from `core`: `securerandom` is removed and `digest` is added
    assert_operator core.latest_env.class_decls, :key?, RBS::TypeName.parse("::SecureRandom")
    refute_operator core.latest_env.class_decls, :key?, RBS::TypeName.parse("::Digest")
    refute_operator main.latest_env.class_decls, :key?, RBS::TypeName.parse("::SecureRandom")
    assert_operator main.latest_env.class_decls, :key?, RBS::TypeName.parse("::Digest")

    project.targets.each do |target|
      derived = service.signature_services.fetch(target.name)
      fresh = Services::SignatureService.load_from(target.new_env_loader, implicitly_returns_nil: target.implicitly_returns_nil)

      assert_equal fresh.env_rbs_paths, derived.env_rbs_paths
      assert_equal(
        fresh.latest_env.sources.to_h { [_1.buffer.name, _1.declarations] },
        derived.latest_env.sources.to_h { [_1.buffer.name, _1.declarations] }
      )
    end
  end

  def test_update__derived_files
    service = Services::TypeCheckService.new(project: project)

    paths = service.update(changes: reset_changes.merge(
      Pathname("sig/core.rbs") => [ContentChange.string(<<~RBS)],
        module M
          class A
            def foo: () -> B
          end
        end

        class B
        end
      RBS
      Pathname("sig/core_test.rbs") => [ContentChange.string(<<~RBS)]
        module M
          class B
          end
        end
      RBS
    ))
    # The targets other than the base are derived, and no file is resolved again in place
    assert_equal({}, paths)

    core = service.signature_services.fetch(:core)
    main = service.signature_services.fetch(:main)
    test = service.signature_services.fetch(:test)

    # `test` is unreferenced: only the target loads `sig/core_test.rbs`
    assert_equal ["() -> ::B"], method_types(core, "::M::A", :foo)
    assert_equal ["() -> ::B"], method_types(main, "::M::A", :foo)
    assert_equal ["() -> ::M::B"], method_types(test, "::M::A", :foo)
    refute_operator core.files, :key?, Pathname("sig/core_test.rbs")
    assert_operator test.files, :key?, Pathname("sig/core_test.rbs")

    # The sources are shared unless they are affected
    assert_same core.latest_source(Pathname("sig/main.rbs")), main.latest_source(Pathname("sig/main.rbs"))
    assert_same core.latest_source(Pathname("sig/main.rbs")), test.latest_source(Pathname("sig/main.rbs"))
    assert_same core.latest_source(Pathname("sig/core.rbs")), main.latest_source(Pathname("sig/core.rbs"))
    refute_same core.latest_source(Pathname("sig/core.rbs")), test.latest_source(Pathname("sig/core.rbs"))

    project.targets.each do |target|
      derived = service.signature_services.fetch(target.name)
      fresh = Services::SignatureService.load_from(target.new_env_loader, implicitly_returns_nil: target.implicitly_returns_nil)
      fresh.update(reset_changes.merge(
        Pathname("sig/core.rbs") => [ContentChange.string(core.files.fetch(Pathname("sig/core.rbs")).content)],
        Pathname("sig/core_test.rbs") => [ContentChange.string(test.files.fetch(Pathname("sig/core_test.rbs")).content)]
      ).select {|path, _| (t = project.target_for_signature_path(path) || project.target_for_inline_source_path(path)) && (t == target || !t.unreferenced) })

      assert_equal fresh.files.keys.sort, derived.files.keys.sort
      assert_equal(
        fresh.latest_env.sources.to_h { [_1.buffer.name, _1.declarations] },
        derived.latest_env.sources.to_h { [_1.buffer.name, _1.declarations] }
      )
    end

    # The derived services are updated in place after
    paths = service.update(changes: { Pathname("sig/core_test.rbs") => [ContentChange.string("")] })
    assert_equal({ test: Set[Pathname("sig/core.rbs")] }, paths)
    assert_same test, service.signature_services.fetch(:test)
    assert_equal ["() -> ::B"], method_types(test, "::M::A", :foo)
  end

  def test_update__signature_loaded_as_library
    in_tmpdir do
      (current_dir + "gems/a/0").mkpath
      (current_dir + "gems/a/0/a.rbs").write("type a = Integer\n")

      [[:a, :b], [:b, :a]].each do |names|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.eval(project) do
          names.each do |name|
            target name do
              case name
              when :a
                signature "gems/a/0"
              when :b
                repo_path "gems"
                library "a"
                signature "sig"
              end
            end
          end
        end

        service = Services::TypeCheckService.new(project: project)
        service.update(changes: {
          Pathname("gems/a/0/a.rbs") => [ContentChange.string("type a = Integer\n")],
          Pathname("sig/b.rbs") => [ContentChange.string("type b = a\n")]
        })

        a = service.signature_services.fetch(:a)
        b = service.signature_services.fetch(:b)

        # `b` has the file as a library, and doesn't load it again as a signature of `a`
        assert_equal [Pathname("gems/a/0/a.rbs"), Pathname("sig/b.rbs")], a.files.keys.sort
        assert_equal [Pathname("sig/b.rbs")], b.files.keys
        refute_nil a.current_subtyping
        refute_nil b.current_subtyping
        assert_operator a.latest_env.type_alias_decls, :key?, RBS::TypeName.parse("::a")
        assert_operator b.latest_env.type_alias_decls, :key?, RBS::TypeName.parse("::a")
      end
    end
  end

  def test_update_file__signature
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("sig/main.rbs") => [ContentChange.string(<<RBS)],
class Customer
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.signature_services[:core].files, :key?, Pathname("sig/main.rbs")
      assert_operator service.signature_services[:main].files, :key?, Pathname("sig/main.rbs")
      assert_operator service.signature_services[:test].files, :key?, Pathname("sig/main.rbs")
    end
  end

  def test_update__resolved_paths
    service = Services::TypeCheckService.new(project: project)

    service.update(changes: reset_changes.merge(
      Pathname("sig/core.rbs") => [ContentChange.string(<<~RBS)]
        module M
          class A
            def foo: () -> B
          end
        end

        class B
        end
      RBS
    ))

    # `test` is unreferenced, and only the target loads `sig/core_test.rbs`
    paths = service.update(changes: {
      Pathname("sig/core_test.rbs") => [ContentChange.string(<<~RBS)]
        module M
          class B
          end
        end
      RBS
    })
    assert_equal({ test: Set[Pathname("sig/core.rbs")] }, paths)

    # Every target loads `sig/main.rbs`
    paths = service.update(changes: {
      Pathname("sig/core_test.rbs") => [ContentChange.string("")],
      Pathname("sig/main.rbs") => [ContentChange.string(<<~RBS)]
        module M
          class B
          end
        end
      RBS
    })
    assert_equal({ core: Set[Pathname("sig/core.rbs")], main: Set[Pathname("sig/core.rbs")], inline: Set[Pathname("sig/core.rbs")] }, paths)
  end

  def test_update_file__signature_unreferenced
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("sig/core_test.rbs") => [ContentChange.string(<<RBS)],
class Customer
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      refute_operator service.signature_services[:core].files, :key?, Pathname("sig/core_test.rbs")
      refute_operator service.signature_services[:main].files, :key?, Pathname("sig/core_test.rbs")
      assert_operator service.signature_services[:test].files, :key?, Pathname("sig/core_test.rbs")
    end
  end

  def test_update_file__ruby
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/main.rb") => [ContentChange.string(<<RBS)],
class Customer
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/main.rb")
    end
  end

  def test_typecheck__ruby_syntax_error
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
class Account
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise

      assert_any!(file.errors, size: 1) do |error|
        assert_instance_of Diagnostic::Ruby::SyntaxError, error
        assert_equal 1, error.location.line
        assert_equal 13, error.location.column
        assert_equal 2, error.location.last_line
        assert_equal 0, error.location.last_column
      end

      # The service keeps the content of the file only
      assert_nil service.source_files[Pathname("lib/core.rb")].errors
    end
  end

  def test_typecheck__ruby_encoding_error
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    broken = "寿限無寿限無".encode(Encoding::EUC_JP)

    broken.force_encoding(Encoding::UTF_8)

    {
      Pathname("lib/core.rb") => [ContentChange.string(broken)]
    }.tap do |changes|
      service.update(changes: changes)
      service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core })

      service.source_files[Pathname("lib/core.rb")].tap do |file|
        assert_nil file.errors
        assert_equal "", file.content
      end
    end
  end

  def test_type_check__ruby_annotation_syntax_error
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
class Account
  # @type self: Array[
end
RUBY
    }.tap do |changes|
      service.update(changes: changes)
      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise

      assert_any!(file.errors, size: 1) do |error|
        assert_instance_of Diagnostic::Ruby::AnnotationSyntaxError, error
        assert_equal "Array[", error.location.source
        assert_equal "Syntax error caused by token `pEOF`", error.message
      end
    end
  end

  def test_typecheck__ruby_errors
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Core
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
class Core
end
RUBY
      Pathname("lib/main.rb") => [ContentChange.string(<<RUBY)],
1+""
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      core = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise
      main = service.typecheck_source(path: Pathname("lib/main.rb"), target: project.targets.find { _1.name == :main }) or raise

      assert_equal [], core.diagnostics

      main.diagnostics.tap do |errors|
        assert_equal 1, errors.size
        assert_instance_of Diagnostic::Ruby::UnresolvedOverloading, errors[0]
      end
    end
  end

  def test_typecheck__ruby_project_class
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Core
end
RBS
      Pathname("sig/main.rbs") => [ContentChange.string(<<RBS)],
class Main
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
Core.new
Main.new
RUBY
      Pathname("lib/main.rb") => [ContentChange.string(<<RUBY)],
Core.new
Main.new
RUBY
      Pathname("test/core_test.rb") => [ContentChange.string(<<RUBY)],
Core.new
Main.new
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      core = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise
      main = service.typecheck_source(path: Pathname("lib/main.rb"), target: project.targets.find { _1.name == :main }) or raise
      core_test = service.typecheck_source(path: Pathname("test/core_test.rb"), target: project.targets.find { _1.name == :test }) or raise

      assert_equal [], core.diagnostics
      assert_equal [], main.diagnostics
      assert_equal [], core_test.diagnostics
    end
  end

  def test_typecheck__ruby_unreferenced_target
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core_test.rbs") => [ContentChange.string(<<RBS)],
class CoreTest
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
CoreTest.new
RUBY
      Pathname("lib/main.rb") => [ContentChange.string(<<RUBY)],
CoreTest.new
RUBY
      Pathname("test/core_test.rb") => [ContentChange.string(<<RUBY)],
CoreTest.new
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      core = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise
      main = service.typecheck_source(path: Pathname("lib/main.rb"), target: project.targets.find { _1.name == :main }) or raise
      core_test = service.typecheck_source(path: Pathname("test/core_test.rb"), target: project.targets.find { _1.name == :test }) or raise

      core.diagnostics.tap do |errors|
        assert_equal [Diagnostic::Ruby::UnknownConstant, Diagnostic::Ruby::UntypedReceiver], errors.map(&:class)
        assert_equal :CoreTest, errors[0].name
        assert_equal :new, errors[1].method_name
      end
      main.diagnostics.tap do |errors|
        assert_equal [Diagnostic::Ruby::UnknownConstant, Diagnostic::Ruby::UntypedReceiver], errors.map(&:class)
        assert_equal :CoreTest, errors[0].name
        assert_equal :new, errors[1].method_name
      end
      assert_equal [], core_test.diagnostics
    end
  end

  def test_validate__signature
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RUBY)],
type core = Array
RUBY
      Pathname("sig/main.rbs") => [ContentChange.string(<<RUBY)],
type main = Array[Integer]
RUBY
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })
      service.validate_signature(path: Pathname("sig/main.rbs"), target: project.targets.find { _1.name == :main })

      service.signature_diagnostics[Pathname("sig/core.rbs")].tap do |errors|
        assert_any!(errors, size: 1) do |error|
          assert_instance_of Diagnostic::Signature::InvalidTypeApplication, error
        end
      end

      assert_empty service.signature_diagnostics[Pathname("sig/main.rbs")]
    end
  end

  def test_validate__content
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)
    core = project.targets.find { _1.name == :core } or raise

    service.update(changes: { Pathname("sig/core.rbs") => [ContentChange.string("class Core\n  def foo: () -> Strin\nend\n")] })

    # The content is validated as it is, with the environment as it is
    service.validate_signature(path: Pathname("sig/core.rbs"), target: core, content: "# Core\n\nclass Core\n  def foo: () -> Strin\nend\n").tap do |diagnostics|
      assert_any!(diagnostics, size: 1) do |error|
        assert_instance_of Diagnostic::Signature::UnknownTypeName, error
        assert_equal 4, error.location.start_line
      end
    end

    assert_equal "class Core\n  def foo: () -> Strin\nend\n", service.signature_services.fetch(:core).files.fetch(Pathname("sig/core.rbs")).content

    # A content that cannot be parsed reports the syntax error
    service.validate_signature(path: Pathname("sig/core.rbs"), target: core, content: "class Core\n  def\nend\n").tap do |diagnostics|
      assert_any!(diagnostics, size: 1) do |error|
        assert_instance_of Diagnostic::Signature::SyntaxError, error
      end
    end
  end

  def test_validate__content__syntax_error
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)
    core = project.targets.find { _1.name == :core } or raise

    service.update(changes: { Pathname("sig/core.rbs") => [ContentChange.string("class Core\n  def foo: () -> )\nend\n")] })
    assert_instance_of Services::SignatureService::SyntaxErrorStatus, service.signature_services.fetch(:core).status

    # The content reports its own syntax error, not the one of the text in the environment
    service.validate_signature(path: Pathname("sig/core.rbs"), target: core, content: "# Core\n\nclass Core\n  def foo: () -> )\nend\n").tap do |diagnostics|
      assert_any!(diagnostics, size: 1) do |error|
        assert_instance_of Diagnostic::Signature::SyntaxError, error
        assert_equal 4, error.location.start_line
      end
    end

    # A content that can be parsed has no syntax error
    assert_empty service.validate_signature(path: Pathname("sig/core.rbs"), target: core, content: "class Core\n  def foo: () -> String\nend\n")
  end

  def test_validate__other_target
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Core
  def foo: () -> Array[Main]
end
RBS
      Pathname("sig/main.rbs") => [ContentChange.string(<<RBS)],
class Main
  def foo: () -> Array[Core]
end
RBS
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })
      service.validate_signature(path: Pathname("sig/main.rbs"), target: project.targets.find { _1.name == :main })

      assert_empty service.signature_diagnostics[Pathname("sig/core.rbs")]
      assert_empty service.signature_diagnostics[Pathname("sig/main.rbs")]
    end
  end

  def test_validate__unreferenced_target
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
type core = CoreTest
RBS
      Pathname("sig/main.rbs") => [ContentChange.string(<<RBS)],
type main = CoreTest
RBS
      Pathname("sig/core_test.rbs") => [ContentChange.string(<<RBS)],
class CoreTest
end
RBS
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })
      service.validate_signature(path: Pathname("sig/main.rbs"), target: project.targets.find { _1.name == :main })
      service.validate_signature(path: Pathname("sig/core_test.rbs"), target: project.targets.find { _1.name == :test })

      service.signature_diagnostics[Pathname("sig/core.rbs")].tap do |errors|
        assert_any!(errors, size: 1) do |error|
          assert_instance_of Diagnostic::Signature::UnknownTypeName, error
        end
      end
      service.signature_diagnostics[Pathname("sig/main.rbs")].tap do |errors|
        assert_any!(errors, size: 1) do |error|
          assert_instance_of Diagnostic::Signature::UnknownTypeName, error
        end
      end
      assert_empty service.signature_diagnostics[Pathname("sig/core_test.rbs")]
    end
  end


  def test_validate__duplicated_method_definition__interface_in_other_file
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
interface _HasItems
  def items: () -> Array[Integer]
end
RBS
      Pathname("sig/main.rbs") => [ContentChange.string(<<RBS)],
class Main
  include _HasItems

  attr_reader items: Array[Integer]
end
RBS
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })
      service.validate_signature(path: Pathname("sig/main.rbs"), target: project.targets.find { _1.name == :main })

      # The interface doesn't know the class including it
      assert_empty service.signature_diagnostics[Pathname("sig/core.rbs")]

      service.signature_diagnostics[Pathname("sig/main.rbs")].tap do |errors|
        assert_any!(errors, size: 1) do |error|
          assert_instance_of Diagnostic::Signature::DuplicatedMethodDefinition, error
          assert_equal "attr_reader items: Array[Integer]", error.location.source
          assert_equal ["sig/core.rbs:2:2...2:33"], error.related_locations.map { RBS::Location.to_string(_1) }
        end
      end
    end
  end

  def test_validate__duplicated_method_definition__same_file
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Core
  def foo: () -> void
  def foo: () -> Integer
end
RBS
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })

      # Reported at each of the definitions, with the other definition as the related location
      service.signature_diagnostics[Pathname("sig/core.rbs")].tap do |errors|
        assert_equal 2, errors.size
        errors.each do |error|
          assert_instance_of Diagnostic::Signature::DuplicatedMethodDefinition, error
        end

        assert_equal(
          [
            ["def foo: () -> Integer", ["def foo: () -> void"]],
            ["def foo: () -> void", ["def foo: () -> Integer"]]
          ],
          errors.map { [_1.location.source, _1.related_locations.map(&:source)] }.sort
        )
      end
    end
  end

  def test_update_signature_3
    # Syntax error in RBS will be reported
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Account[z]
end
RBS
    }.tap do |changes|
      service.update(changes: changes)
      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })

      # SyntaxError is reported to all of the targets
      service.signature_diagnostics[Pathname("sig/core.rbs")].tap do |errors|
        assert_equal 4, errors.size
        errors.each do |error|
          assert_instance_of Diagnostic::Signature::SyntaxError, error
        end
      end
    end
  end

  def test_signature_error_unknown_outer_module
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Foo::Bar::Baz
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      service.validate_signature(path: Pathname("sig/core.rbs"), target: project.targets.find { _1.name == :core })

      service.signature_diagnostics[Pathname("sig/core.rbs")].tap do |errors|
        assert_any!(errors, size: 1) do |error|
          assert_instance_of Diagnostic::Signature::UnknownTypeName, errors[0]
          assert_equal "Cannot find type `::Foo::Bar`", error.header_line
        end
      end
    end
  end

  def test_typecheck__ignore
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("lib/core.rb") => [ContentChange.string(<<~RUBY)],
        # steep:ignore:start
        1+""
        # steep:ignore:end

        foo() # steep:ignore

        bar() # steep:ignore NoMethod
      RUBY
    }.tap do |changes|
      service.update(changes: changes)
      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise

      assert_equal [], file.diagnostics
    end
  end

  def test_typecheck__ignore_error
    # Ignore diagnostics based on ignore comment

    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("lib/core.rb") => [ContentChange.string(<<~RUBY)],
        # steep:ignore:start

        # steep:ignore

        foo()
      RUBY
    }.tap do |changes|
      service.update(changes: changes)

      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise

      assert_equal(
        [Diagnostic::Ruby::NoMethod, Diagnostic::Ruby::InvalidIgnoreComment, Diagnostic::Ruby::InvalidIgnoreComment],
        file.diagnostics.map {|d| d.class }
      )
    end
  end

  def test_typecheck__ignore_redundant
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class A
  def foo: -> void
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
class A
  def foo # steep:ignore
  end
end

1+"" # steep:ignore

# steep:ignore:start
1+2
# steep:ignore:end
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core }) or raise

      assert_any!(file.diagnostics) do |error|
        assert_instance_of Diagnostic::Ruby::RedundantIgnoreComment, error
        assert_equal "steep:ignore", error.location.source
      end

      assert_any!(file.diagnostics) do |error|
        assert_instance_of Diagnostic::Ruby::RedundantIgnoreComment, error
        assert_equal "steep:ignore:start\n1+2\n# steep:ignore:end", error.location.source
      end
    end
  end

  def test_update__inline
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RBS)],
class Inline
  def foo #: String
    ""
  end
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")

      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_empty diagnostics
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_empty diagnostics
    end
  end

  def test_update__inline__same_content #: void
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)
    inline = project.targets.find { _1.name == :inline } or raise

    content = <<~RUBY
      class Inline
        def foo #: String
          ""
        end
      end
    RUBY

    service.update(changes: { Pathname("lib/inline.rb") => [ContentChange.string(content)] })
    env = service.signature_services.fetch(:inline).latest_env

    service.update(changes: { Pathname("lib/inline.rb") => [ContentChange.string(content)] })
    assert_same env, service.signature_services.fetch(:inline).latest_env

    file = service.typecheck_source(path: Pathname("lib/inline.rb"), target: inline) or raise
    assert_empty file.diagnostics

    service.update(changes: { Pathname("lib/inline.rb") => [ContentChange.string(content.sub("String", "Integer"))] })

    file = service.typecheck_source(path: Pathname("lib/inline.rb"), target: inline) or raise
    assert_any!(file.diagnostics, size: 1) do |error|
      assert_instance_of Diagnostic::Ruby::MethodBodyTypeMismatch, error
    end
  end

  def test_update__inline__deleted_after_encoding_error #: void
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)
    main = project.targets.find { _1.name == :main } or raise
    inline = project.targets.find { _1.name == :inline } or raise

    service.update(changes: {
      Pathname("lib/inline.rb") => [ContentChange.string(<<~RUBY)],
        # encoding: us-ascii
        class Inline
          def foo #: String
            "あ"
          end
        end
      RUBY
      Pathname("lib/main.rb") => [ContentChange.string(<<~RUBY)]
        Inline
      RUBY
    })

    service.typecheck_source(path: Pathname("lib/inline.rb"), target: inline)
    assert_equal "", service.source_files.fetch(Pathname("lib/inline.rb")).content

    file = service.typecheck_source(path: Pathname("lib/main.rb"), target: main) or raise
    assert_empty file.diagnostics

    service.update(changes: { Pathname("lib/inline.rb") => [ContentChange.string("")] })

    file = service.typecheck_source(path: Pathname("lib/main.rb"), target: main) or raise
    assert_any!(file.diagnostics, size: 1) do |error|
      assert_instance_of Diagnostic::Ruby::UnknownConstant, error
      assert_equal :Inline, error.name
    end
  end

  def test_update__inline__type_error #: void
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RBS)],
class Inline
  def foo #: String
    123
  end
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")

      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Ruby::MethodBodyTypeMismatch, error
      end
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_empty diagnostics
    end
  end

  def test_update__inline__validation_error #: void
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RBS)],
class Inline
  def foo #: String)
    ""
  end
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")

      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_empty diagnostics
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InlineDiagnostic, error
        assert_instance_of RBS::InlineParser::Diagnostic::AnnotationSyntaxError, error.diagnostic
        assert_equal ": String)", error.location.source
      end
    end
  end

  def test_update__inline__mixin_unknown_type_name
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
module M[T]
  def foo: () -> T
end
RBS
      Pathname("lib/inline.rb") => [ContentChange.string(<<RUBY)],
class Example
  include M #[Str]
end
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")
      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::UnknownTypeName, error
        assert_equal ::RBS::TypeName.parse("Str"), error.name
        assert_equal "Cannot find type `Str`", error.header_line
      end
    end
  end

  def test_update__inline__mixin_passing_unexpected_type_arguments
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RBS)],
module M
end

class A
  include M #[String, Integer]
end

class B
  extend M #[String]
end
RBS
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")
      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Ruby::UnexpectedError, error
        assert_instance_of RBS::InvalidTypeApplicationError, error.error
      end
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics

      # Check for too many type arguments error
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InvalidTypeApplication, error
        assert_equal ::RBS::TypeName.new(name: :M, namespace: RBS::Namespace.root), error.name
        assert_equal 2, error.args.size
        assert_equal [], error.params
        assert_equal "include M", error.location.source
        assert_equal "Type `::M` is not generic but used as a generic type with 2 arguments", error.header_line
      end

      # Check for too few type arguments error
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InvalidTypeApplication, error
        assert_equal ::RBS::TypeName.new(name: :M, namespace: RBS::Namespace.root), error.name
        assert_equal 1, error.args.size
        assert_equal [], error.params
        assert_equal "extend M", error.location.source
        assert_equal "Type `::M` is not generic but used as a generic type with 1 arguments", error.header_line
      end
    end
  end

  def test_update__inline__inheritance_non_constant_super_class
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RUBY)],
class MyClass
end

klass = MyClass

# Super class is not a constant - this should be detected as a limitation
class Foo < klass
  #: () -> String
  def test
    "foo"
  end
end
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")
      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      assert_empty diagnostics
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics

      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InlineDiagnostic, error
        assert_instance_of RBS::InlineParser::Diagnostic::NonConstantSuperClassName, error.diagnostic
        assert_equal "klass", error.location.source
      end
    end
  end

  def test_update__inline__inheritance_generic_missing_type_args
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class SuperClass[T]
  def foo: () -> T
end
RBS
      Pathname("lib/inline.rb") => [ContentChange.string(<<RUBY)],
class ChildClass < SuperClass
end

class ChildClass2 < SuperClass #[String, void]
end
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")
      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    # The type checking is skipped while the signatures fail to load
    assert_nil service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline })

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics

      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InvalidTypeApplication, error
        assert_equal "SuperClass", error.location.source
      end

      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InvalidTypeApplication, error
        assert_equal "SuperClass #[String, void]", error.location.source
      end
    end
  end

  def test_update__inline__instance_variable_duplication
    service = Services::TypeCheckService.new(project: project)

    {
      Pathname("lib/inline.rb") => [ContentChange.string(<<RUBY)],
class Person
  # @rbs @name: String
  # @rbs @age: Integer
  # @rbs @name: String? -- This is a duplicate

  def initialize(name, age)
    @name = name
    @age = age
  end
end
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      assert_operator service.source_files, :key?, Pathname("lib/inline.rb")
      assert_operator service, :signature_file?, Pathname("lib/inline.rb")
      assert_operator service, :source_file?, Pathname("lib/inline.rb")
    end

    (service.typecheck_source(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }) or raise).diagnostics.tap do |diagnostics|
      assert_instance_of Array, diagnostics
      # Type checking may pass or fail depending on when the duplication is detected
    end

    service.validate_signature(path: Pathname("lib/inline.rb"), target: project.targets.find { _1.name == :inline }).tap do |diagnostics|
      assert_instance_of Array, diagnostics
      # The duplication error is reported during signature validation
      assert_any!(diagnostics) do |error|
        assert_instance_of Diagnostic::Signature::InstanceVariableDuplicationError, error
        assert_equal :@name, error.variable_name
        assert_equal RBS::TypeName.new(name: :Person, namespace: RBS::Namespace.root), error.type_name
        assert_equal "Duplicated instance variable name `@name` in `::Person`", error.header_line
        assert_equal "@rbs @name: String? -- This is a duplicate", error.location.source
      end
    end
  end

  def test_typecheck_source__ancestor_error_with_library_location
    # Regression test for #2176: When conflicting RBS signatures cause
    # AncestorErrorStatus and the error location points to a library file,
    # typecheck_source should report the errors on source files so the user
    # knows type checking is broken.
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      # Integer is declared as `class Integer < Numeric` in the core library.
      # Redefining it with a different superclass causes SuperclassMismatchError
      # whose location points to the library file, not the user's file.
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Integer < String
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
1 + 2
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      sig_service = service.signature_services[:core]
      assert_instance_of Services::SignatureService::AncestorErrorStatus, sig_service.status

      # typecheck_source should return LibraryRBSError diagnostics for each signature error
      file = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core })
      refute_nil file, "Library-originated diagnostics should be reported on source files"
      assert_any!((file or raise).diagnostics) do |error|
        assert_instance_of Diagnostic::Ruby::LibraryRBSError, error
        assert_equal Pathname("lib/core.rb"), Pathname(error.location.buffer.name)
        assert_instance_of Diagnostic::Signature::SuperclassMismatch, error.error
      end
    end
  end

  def test_typecheck_source__ancestor_error_with_user_file_location
    # When the error location is in a user's RBS file (not a library file),
    # typecheck_source should NOT report it on source files — validate_signature
    # will handle it.
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    {
      Pathname("sig/core.rbs") => [ContentChange.string(<<RBS)],
class Hello
end

module Hello
end
RBS
      Pathname("lib/core.rb") => [ContentChange.string(<<RUBY)],
1 + 2
RUBY
    }.tap do |changes|
      service.update(changes: changes)

      sig_service = service.signature_services[:core]
      assert_instance_of Services::SignatureService::AncestorErrorStatus, sig_service.status

      # Error is in a user file, so typecheck_source should not report it
      diagnostics = service.typecheck_source(path: Pathname("lib/core.rb"), target: project.targets.find { _1.name == :core })
      assert_nil diagnostics
    end
  end

  def test_type_check_file__runtime_error
    # A RuntimeError that stops the type check of a file is reported on the file (#2356)
    service = Services::TypeCheckService.new(project: project)
    service.update(changes: reset_changes)

    target = project.targets.find { _1.name == :core } or raise
    subtyping = service.signature_services.fetch(:core).current_subtyping or raise
    path = Pathname("lib/core.rb")

    ["", "1 + 2\n", "# こんにちは\nputs 1"].each do |text|
      file = service.type_check_file(target: target, subtyping: subtyping, path: path, text: text) { raise "boom" }

      assert_nil file.typing
      assert_equal text, file.content
      assert_any!(file.diagnostics, size: 1) do |error|
        assert_instance_of Diagnostic::Ruby::UnexpectedError, error
        assert_nil error.node
        assert_instance_of RuntimeError, error.error
        assert_equal "boom", error.error.message
        assert_equal path, Pathname(error.location.buffer.name)
        assert_equal text, error.location.source
      end
    end
  end
end
