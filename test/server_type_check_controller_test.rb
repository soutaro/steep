require_relative "test_helper"

class ServerTypeCheckControllerTest < Minitest::Test
  include TestHelper
  include ShellHelper
  include LSPTestHelper

  include Steep
  TypeCheckController = Server::TypeCheckController
  WorkDoneProgress = Server::WorkDoneProgress

  def dirs
    @dirs ||= []
  end

  def test_initialize
    in_tmpdir do
      steepfile = current_dir + "Steepfile"
      steepfile.write(<<-EOF)
target :lib do
  check "lib"
  signature "sig"
end
      EOF

      project = Project.new(steepfile_path: steepfile)
      Project::DSL.parse(project, steepfile.read)

      controller = Server::TypeCheckController.new(project: project)

      assert_equal project, controller.project
      assert_empty controller.open_paths
      assert_empty controller.new_active_groups
      assert_empty controller.active_groups
      assert_empty controller.dirty_code_paths
      assert_empty controller.dirty_signature_paths
      assert_empty controller.dirty_inline_paths

      assert_predicate controller.files.library_paths, :empty?
      assert_predicate controller.files.source_paths, :empty?
      assert_predicate controller.files.signature_paths, :empty?
      assert_predicate controller.files.inline_paths, :empty?
    end
  end

  def test_load
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      (current_dir + "lib").mkdir
      (current_dir + "lib/customer.rb").write(<<-RUBY)
class Customer
end
      RUBY

      (current_dir + "sig").mkdir
      (current_dir + "sig/customer.rbs").write(<<-RBS)
class Customer
end
      RBS

      (current_dir + "app").mkdir
      (current_dir + "app/app.rb").write(<<-RBS)
class App
end
      RBS

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      assert_equal [:lib], controller.files.library_paths.keys
      assert_equal Set[current_dir + "lib/customer.rb"], controller.files.source_paths.paths.to_set
      assert_equal Set[current_dir + "sig/customer.rbs"], controller.files.signature_paths.paths.to_set
      assert_equal Set[current_dir + "app/app.rb"], controller.files.inline_paths.paths.to_set
    end
  end

  def test_load__groups
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          group :core do
            check "lib/core.rb"
            signature "sig/core.rbs"
          end

          check "lib"
          signature "sig"
        end
      end

      (current_dir + "lib").mkdir
      (current_dir + "lib/customer.rb").write("")
      (current_dir + "lib/core.rb").write("")

      (current_dir + "sig").mkdir
      (current_dir + "sig/customer.rbs").write("")
      (current_dir + "sig/core.rbs").write("")

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      assert_equal [:lib], controller.files.library_paths.keys
      assert_equal Set[current_dir + "lib/customer.rb", current_dir + "lib/core.rb"], controller.files.source_paths.paths.to_set
      assert_equal Set[current_dir + "sig/customer.rbs", current_dir + "sig/core.rbs"], controller.files.signature_paths.paths.to_set
    end
  end

  def test_add_dirty_path
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}
      controller.reset

      controller.add_dirty_code_path(current_dir + "lib/customer.rb")
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs")
      controller.add_dirty_inline_path(current_dir + "app/app.rb", "")
      controller.add_dirty_code_path(current_dir + "test/customer_test.rb")

      assert_equal Set[current_dir + "lib/customer.rb"], controller.files.source_paths.paths.to_set
      assert_equal Set[current_dir + "sig/customer.rbs"], controller.files.signature_paths.paths.to_set
      assert_equal Set[current_dir + "app/app.rb"], controller.files.inline_paths.paths.to_set

      assert_equal Set[current_dir + "lib/customer.rb"], controller.dirty_code_paths
      assert_equal Set[current_dir + "sig/customer.rbs"], controller.dirty_signature_paths
      assert_equal Set[current_dir + "app/app.rb"], controller.dirty_inline_paths
    end
  end

  def test_open_path
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          group :core do
            check "lib"
            signature "sig"
          end

          group :app do
            check "app", inline: true
          end
        end
      end

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      controller.open_path(current_dir + "lib/customer.rb")

      assert_equal Set[current_dir + "lib/customer.rb"], controller.open_paths
      assert_equal Set[:core], controller.active_groups.map(&:name).to_set
      assert_equal Set[:core], controller.new_active_groups.map(&:name).to_set

      controller.reset()

      controller.open_path(current_dir + "sig/customer.rbs")
      assert_equal Set[current_dir + "lib/customer.rb", current_dir + "sig/customer.rbs"], controller.open_paths
      assert_equal Set[:core], controller.active_groups.map(&:name).to_set
      assert_equal Set[], controller.new_active_groups.map(&:name).to_set
    end
  end

  def test_close_path
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          group :core do
            check "lib"
            signature "sig"
          end

          group :app do
            check "app", inline: true
          end
        end
      end

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      controller.open_path(current_dir + "lib/customer.rb")
      controller.open_path(current_dir + "sig/customer.rbs")

      controller.close_path(current_dir + "lib/customer.rb")

      assert_equal Set[current_dir + "sig/customer.rbs"], controller.open_paths
      assert_equal Set[:core], controller.active_groups.map(&:name).to_set
      assert_equal Set[:core], controller.new_active_groups.map(&:name).to_set

      controller.close_path(current_dir + "sig/customer.rbs")

      assert_equal Set[], controller.open_paths
      assert_equal Set[], controller.active_groups.map(&:name).to_set
      assert_equal Set[], controller.new_active_groups.map(&:name).to_set
    end
  end

  def test_make_request_empty
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      assert_nil controller.make_request(progress: WorkDoneProgress.new("guid") {})
    end
  end

  def test_make_all_request
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :core do
            check "lib/core"
            signature "sig/core"
          end

          group :app do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      project.targets.each do |target|
        controller.files.add_library_path(target, Pathname("/rbs/core/object.rbs"), Pathname("/rbs/core/string.rbs"))
        if target.name == :test
          controller.files.add_library_path(target, Pathname("/rbs/core/test_unit.rbs"))
        end
      end

      controller.files.add_path(current_dir + "lib/core/customer.rb")
      controller.files.add_path(current_dir + "lib/core/account.rb")
      controller.files.add_path(current_dir + "sig/core/customer.rbs")
      controller.files.add_path(current_dir + "sig/core/account.rbs")

      controller.files.add_path(current_dir + "lib/app/customer_service.rb")
      controller.files.add_path(current_dir + "lib/app/account_service.rb")

      controller.files.add_path(current_dir + "test/customer_test.rb")
      controller.files.add_path(current_dir + "test/account_test.rb")
      controller.files.add_path(current_dir + "sig/test/customer_test.rbs")
      controller.files.add_path(current_dir + "sig/test/account_test.rbs")

      request = controller.make_all_request(progress: nil)

      assert_equal Set[], request.library_paths
      assert_equal Set[
        [:app, current_dir + "sig/core/customer.rbs"], [:app, current_dir + "sig/core/account.rbs"],
        [:test, current_dir + "sig/test/customer_test.rbs"], [:test, current_dir + "sig/test/account_test.rbs"]
      ], request.signature_paths
      assert_equal Set[
        [:app, current_dir + "lib/core/customer.rb"], [:app, current_dir + "lib/core/account.rb"],
        [:test, current_dir + "test/customer_test.rb"], [:test, current_dir + "test/account_test.rb"]
      ], request.code_paths
      assert_equal Set[
        [:app, current_dir + "lib/app/customer_service.rb"], [:app, current_dir + "lib/app/account_service.rb"],
      ], request.inline_paths
    end
  end

  def test_make_request__update_code
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :core do
            check "lib/core"
            signature "sig/core"
          end

          group :frontend do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      controller.open_path(current_dir + "lib/core/customer.rb")
      controller.open_path(current_dir + "sig/core/customer.rbs")
      controller.open_path(current_dir + "test/customer_test.rb")
      controller.open_path(current_dir + "sig/test/customer_test.rbs")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:app, current_dir + "sig/core/customer.rbs"], [:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:app, current_dir + "lib/core/customer.rb"], [:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end

      # Edit the Ruby code
      controller.add_dirty_code_path(current_dir + "lib/core/customer.rb")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[], request.signature_paths
        assert_equal Set[[:app, current_dir + "lib/core/customer.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end

      # Edit the Ruby code (2)
      controller.add_dirty_code_path(current_dir + "test/customer_test.rb")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[], request.signature_paths
        assert_equal Set[[:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end
    end
  end

  def test_make_request__update_signature
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :core do
            check "lib/core"
            signature "sig/core"
          end

          group :frontend do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      controller.open_path(current_dir + "lib/core/customer.rb")
      controller.open_path(current_dir + "sig/core/customer.rbs")
      controller.open_path(current_dir + "test/customer_test.rb")
      controller.open_path(current_dir + "sig/test/customer_test.rbs")

      controller.make_request(progress: nil)

      # Edit the RBS in lib target
      controller.add_dirty_signature_path(current_dir + "sig/core/customer.rbs")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:app, current_dir + "sig/core/customer.rbs"], [:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:app, current_dir + "lib/core/customer.rb"], [:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end

      # Edit the RBS in test target
      controller.add_dirty_signature_path(current_dir + "sig/test/customer_test.rbs")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end
    end
  end

  def test_make_request__inline
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :frontend do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      controller.open_path(current_dir + "test/customer_test.rb")
      controller.open_path(current_dir + "sig/test/customer_test.rbs")
      controller.open_path(current_dir + "lib/app/customer.rb")
      controller.push_file_change(current_dir + "lib/app/customer.rb", <<-RUBY)
class Customer
  def initialize
  end
end
      RUBY

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[[:app, current_dir + "lib/app/customer.rb"]], request.inline_paths
      end

      # Edit the implementation of the inline Ruby code
      controller.add_dirty_inline_path(current_dir + "lib/app/customer.rb", <<-RUBY)
class Customer
  def initialize
    @name = "Alice"
  end
end
      RUBY

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[], request.signature_paths
        assert_equal Set[], request.code_paths
        assert_equal Set[[:app, current_dir + "lib/app/customer.rb"]], request.inline_paths
      end

      # Edit the type declaration of the inline Ruby code
      controller.add_dirty_inline_path(current_dir + "lib/app/customer.rb", <<-RUBY)
class Customer
  def initialize
    @name = "Alice"
  end

  def to_s
    "Customer: \#{@name}"
  end
end
      RUBY

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[[:app, current_dir + "lib/app/customer.rb"]], request.inline_paths
      end
    end
  end

  def test_make_request__active_targets
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :frontend do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      controller.open_path(current_dir + "test/customer_test.rb")
      controller.open_path(current_dir + "sig/test/customer_test.rbs")

      controller.make_request(progress: nil)

      # Edit test file, open targets are :test
      controller.add_dirty_signature_path(current_dir + "sig/test/customer_test.rbs")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[[:test, current_dir + "sig/test/customer_test.rbs"]], request.signature_paths
        assert_equal Set[[:test, current_dir + "test/customer_test.rb"]], request.code_paths
        assert_equal Set[], request.inline_paths
      end

      # Open :app file, open targets are :app, :test
      controller.open_path(current_dir + "lib/app/customer.rb")

      controller.make_request(progress: nil).tap do |request|
        request or raise

        assert_equal Set[], request.library_paths
        assert_equal Set[], request.signature_paths
        assert_equal Set[], request.code_paths
        assert_equal Set[[:app, current_dir + "lib/app/customer.rb"]], request.inline_paths
      end
    end
  end

  def test_make_group_request
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :app do
          group :core do
            check "lib/core"
            signature "sig/core"
          end

          group :frontend do
            check "lib/app", inline: true
          end
        end

        target :test do
          unreferenced!
          check "test"
          signature "sig/test"
        end
      end

      controller = Server::TypeCheckController.new(project: project)

      controller.files.add_path(current_dir + "lib/core/customer.rb")
      controller.files.add_path(current_dir + "lib/core/account.rb")
      controller.files.add_path(current_dir + "sig/core/customer.rbs")
      controller.files.add_path(current_dir + "sig/core/account.rbs")

      controller.files.add_path(current_dir + "lib/app/customer_service.rb")
      controller.files.add_path(current_dir + "lib/app/account_service.rb")

      controller.files.add_path(current_dir + "test/customer_test.rb")
      controller.files.add_path(current_dir + "test/account_test.rb")
      controller.files.add_path(current_dir + "sig/test/customer_test.rbs")
      controller.files.add_path(current_dir + "sig/test/account_test.rbs")

      # Test requesting a single group
      request = controller.make_group_request(["app.core"], progress: WorkDoneProgress.new("guid") {})

      assert_equal Set[[:app, current_dir + "sig/core/customer.rbs"], [:app, current_dir + "sig/core/account.rbs"]], request.signature_paths
      assert_equal Set[[:app, current_dir + "lib/core/customer.rb"], [:app, current_dir + "lib/core/account.rb"]], request.code_paths
      assert_equal Set[], request.inline_paths
      assert_equal Set[], request.library_paths

      # Test requesting multiple groups
      request = controller.make_group_request(["app.core", "app.frontend"], progress: WorkDoneProgress.new("guid") {})

      assert_equal Set[[:app, current_dir + "sig/core/customer.rbs"], [:app, current_dir + "sig/core/account.rbs"]], request.signature_paths
      assert_equal Set[[:app, current_dir + "lib/core/customer.rb"], [:app, current_dir + "lib/core/account.rb"]], request.code_paths
      assert_equal Set[[:app, current_dir + "lib/app/customer_service.rb"], [:app, current_dir + "lib/app/account_service.rb"]], request.inline_paths
      assert_equal Set[], request.library_paths

      # Test requesting a target
      request = controller.make_group_request(["test"], progress: WorkDoneProgress.new("guid") {})

      assert_equal Set[[:test, current_dir + "sig/test/customer_test.rbs"], [:test, current_dir + "sig/test/account_test.rbs"]], request.signature_paths
      assert_equal Set[[:test, current_dir + "test/customer_test.rb"], [:test, current_dir + "test/account_test.rb"]], request.code_paths
      assert_equal Set[], request.inline_paths
      assert_equal Set[], request.library_paths

      # Test with open paths and dirty paths
      controller.open_path(current_dir + "lib/core/customer.rb")
      controller.open_path(current_dir + "lib/app/customer_service.rb")
      controller.add_dirty_signature_path(current_dir + "sig/core/customer.rbs")
      controller.add_dirty_inline_path(current_dir + "lib/app/customer_service.rb", "")

      request = controller.make_group_request(["app.core"], progress: WorkDoneProgress.new("guid") {})

      assert_equal Set[[:app, current_dir + "sig/core/customer.rbs"], [:app, current_dir + "sig/core/account.rbs"]], request.signature_paths
      assert_equal Set[[:app, current_dir + "lib/core/customer.rb"], [:app, current_dir + "lib/core/account.rb"]], request.code_paths
      assert_equal Set[], request.inline_paths

      # Should include open paths that belong to the requested groups
      assert_equal Set[current_dir + "lib/core/customer.rb", current_dir + "lib/app/customer_service.rb"], request.priority_paths

      # Verify dirty paths are removed for the requested group
      assert_equal Set[current_dir + "lib/app/customer_service.rb"], controller.each_dirty_path.to_set

      # Test that new_active_groups is updated
      # Close all paths first to reset active groups
      controller.close_path(current_dir + "lib/core/customer.rb")
      controller.close_path(current_dir + "lib/app/customer_service.rb")

      # Open a path to add its group to new_active_groups
      controller.open_path(current_dir + "lib/core/customer.rb")
      assert_equal 1, controller.new_active_groups.size
      assert_equal :core, controller.new_active_groups.first.name

      controller.make_group_request(["app.core"], progress: WorkDoneProgress.new("guid") {})
      assert_equal 0, controller.new_active_groups.size

      # Test with empty groups (should raise)
      assert_raises do
        controller.make_group_request([], progress: WorkDoneProgress.new("guid") {})
      end

      # Test with non-existent group (should raise)
      assert_raises do
        controller.make_group_request(["nonexistent"], progress: WorkDoneProgress.new("guid") {})
      end
    end
  end

  def test_load_keeps_environment
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      (current_dir + "lib").mkdir
      (current_dir + "lib/customer.rb").write("class Customer\nend\n")
      (current_dir + "sig").mkdir
      (current_dir + "sig/customer.rbs").write("class Customer\nend\n")
      (current_dir + "app").mkdir
      (current_dir + "app/app.rb").write("class App\nend\n")

      controller = Server::TypeCheckController.new(project: project)
      assert_nil controller.type_check_service

      controller.load(command_line_args: []) {}

      # The environment has the libraries only, until the buffered changes are applied
      service = controller.type_check_service or raise
      env = service.signature_services.fetch(:lib).latest_env
      assert_operator env.class_decls, :key?, RBS::TypeName.parse("::String")
      refute_operator env.class_decls, :key?, RBS::TypeName.parse("::Customer")

      assert_equal "class Customer\nend\n", controller.file_contents.fetch(Pathname("lib/customer.rb")).text
      assert_equal 1, controller.file_contents.fetch(Pathname("lib/customer.rb")).version

      changes = controller.pop_file_changes
      assert_equal Set[Pathname("lib/customer.rb"), Pathname("sig/customer.rbs"), Pathname("app/app.rb")], changes.keys.to_set
      assert_empty controller.pop_file_changes

      service.update(changes: changes)
      env = service.signature_services.fetch(:lib).latest_env
      assert_operator env.class_decls, :key?, RBS::TypeName.parse("::Customer")
      assert_operator env.class_decls, :key?, RBS::TypeName.parse("::App")
      assert_equal "class Customer\nend\n", service.source_files.fetch(Pathname("lib/customer.rb")).content
    end
  end

  def test_declaration_changes
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      (current_dir + "lib").mkdir
      (current_dir + "lib/customer.rb").write("class Customer\nend\n")
      (current_dir + "sig").mkdir
      (current_dir + "sig/customer.rbs").write("class Customer\nend\n")
      (current_dir + "app").mkdir
      (current_dir + "app/app.rb").write("class App\n  def name = \"\"\nend\n")

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}
      controller.open_path(current_dir + "lib/customer.rb")
      controller.pop_file_changes
      controller.make_request(progress: nil)

      # The loaded contents are what the environments have
      assert_empty controller.pop_declaration_changes

      # A change of the text alone is not a change of the declarations
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", "# The customer\nclass Customer\nend\n")
      controller.add_dirty_inline_path(current_dir + "app/app.rb", "class App\n  def name = \"x\"\nend\n")
      controller.pop_file_changes
      assert_empty controller.pop_declaration_changes

      request = controller.make_request(progress: nil) or raise
      assert_equal Set[[:lib, current_dir + "sig/customer.rbs"]], request.signature_paths
      assert_equal Set[[:lib, current_dir + "app/app.rb"]], request.inline_paths
      assert_equal Set[], request.code_paths

      # A change of the declarations is detected once for the fork decision, and once for the request
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", "class Customer\n  def name: () -> String\nend\n")
      controller.pop_file_changes
      assert_equal Set[current_dir + "sig/customer.rbs"], controller.pop_declaration_changes
      assert_empty controller.pop_declaration_changes

      request = controller.make_request(progress: nil) or raise
      assert_equal Set[[:lib, current_dir + "lib/customer.rb"]], request.code_paths

      # The request made before the changes are popped detects them, and leaves them for the fork decision
      controller.add_dirty_inline_path(current_dir + "app/app.rb", "class App\n  def name = \"x\"\n  def id = 1\nend\n")
      request = controller.make_request(progress: nil) or raise
      assert_equal Set[[:lib, current_dir + "lib/customer.rb"]], request.code_paths
      controller.pop_file_changes
      assert_equal Set[current_dir + "app/app.rb"], controller.pop_declaration_changes

      # A content that cannot be parsed is not a change of the declarations
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", "class Customer\n  def name: () ->\nend\n")
      controller.pop_file_changes
      assert_empty controller.pop_declaration_changes
      request = controller.make_request(progress: nil) or raise
      assert_equal Set[], request.code_paths
    end
  end

  def test_file_changes
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :lib do
          check "lib"
          signature "sig"
          check "app", inline: true
        end
      end

      (current_dir + "lib").mkdir
      (current_dir + "lib/customer.rb").write("class Customer\nend\n")
      (current_dir + "sig").mkdir
      (current_dir + "sig/customer.rbs").write("class Customer\nend\n")
      (current_dir + "app").mkdir
      (current_dir + "app/app.rb").write("class App\nend\n")

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}
      controller.pop_file_changes

      # A dirty path without content leaves the contents as they are
      controller.add_dirty_code_path(current_dir + "lib/customer.rb")
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs")
      assert_empty controller.pop_file_changes

      # Incremental changes are applied to the content, and a String replaces it
      range = [Services::ContentChange::Position.new(line: 1, column: 0), Services::ContentChange::Position.new(line: 1, column: 5)]
      controller.add_dirty_code_path(current_dir + "lib/customer.rb", [Services::ContentChange.new(range: range, text: "module")])
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", [Services::ContentChange.string("class Customer\n  def name: () -> String\nend\n")])
      controller.add_dirty_inline_path(current_dir + "app/app.rb", [Services::ContentChange.string("class App\n  def name = \"\"\nend\n")])
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", "class Customer\nend\n")

      assert_equal "module Customer\nend\n", controller.file_contents.fetch(Pathname("lib/customer.rb")).text
      assert_equal 2, controller.file_contents.fetch(Pathname("lib/customer.rb")).version
      assert_equal 3, controller.file_contents.fetch(Pathname("sig/customer.rbs")).version

      changes = controller.pop_file_changes
      assert_equal ["module Customer\nend\n"], changes.fetch(Pathname("lib/customer.rb")).map(&:text)
      assert_equal ["class Customer\nend\n"], changes.fetch(Pathname("sig/customer.rbs")).map(&:text)
      assert_equal ["class App\n  def name = \"\"\nend\n"], changes.fetch(Pathname("app/app.rb")).map(&:text)
      assert_empty controller.pop_file_changes

      # The same content again changes nothing
      controller.add_dirty_signature_path(current_dir + "sig/customer.rbs", "class Customer\nend\n")
      assert_equal 3, controller.file_contents.fetch(Pathname("sig/customer.rbs")).version
      assert_empty controller.pop_file_changes

      # Library files are not recorded
      library_path = controller.files.library_paths.fetch(:lib).first or raise
      controller.add_dirty_signature_path(library_path, "")
      assert_empty controller.pop_file_changes
    end
  end

  def test_file_changes__signature_loaded_as_library
    in_tmpdir do
      project = Project.new(steepfile_path: current_dir + "Steepfile")
      Project::DSL.eval(project) do
        target :a do
          signature "gems/a/0"
        end

        target :b do
          repo_path "gems"
          library "a"
          signature "sig"
        end
      end

      (current_dir + "gems/a/0").mkpath
      (current_dir + "gems/a/0/a.rbs").write("module A\nend\n")
      (current_dir + "sig").mkdir
      (current_dir + "sig/b.rbs").write("module B\nend\n")

      controller = Server::TypeCheckController.new(project: project)
      controller.load(command_line_args: []) {}

      assert_includes controller.files.library_paths.fetch(:b), current_dir + "gems/a/0/a.rbs"

      changes = controller.pop_file_changes
      assert_equal ["module A\nend\n"], changes.fetch(Pathname("gems/a/0/a.rbs")).map(&:text)

      controller.add_dirty_signature_path(current_dir + "gems/a/0/a.rbs", "module A\n  VERSION: String\nend\n")
      changes = controller.pop_file_changes
      assert_equal ["module A\n  VERSION: String\nend\n"], changes.fetch(Pathname("gems/a/0/a.rbs")).map(&:text)
      request = controller.make_request(progress: nil) or raise
      assert_includes request.signature_paths, [:a, current_dir + "gems/a/0/a.rbs"]
    end
  end
end
