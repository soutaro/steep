require_relative "test_helper"

# @rbs use Steep::*

class TypeCheckWorkerTest < Minitest::Test
  include TestHelper
  include ShellHelper
  include LSPTestHelper

  include Steep

  LSP = LanguageServer::Protocol::Interface

  TypeCheckWorker = Server::TypeCheckWorker
  ContentChange = Services::ContentChange

  include Server::CustomMethods

  def dirs
    @dirs ||= []
  end

  # Returns the wire entries as `[name, kind (or role without kind), start_line, start_character, end_line, end_character]`
  def summarize_entries(entries) #: Array[Array[untyped]]
    entries.map do |wire|
      entry = Server::TypeCheckDatabase::Entry.from_wire(wire)
      [entry.name, entry.kind || entry.role, entry.start_line, entry.start_character, entry.end_line, entry.end_character]
    end
  end

  # @rbs (Server::TypeCheckWorker) { (Thread) -> void } -> void
  def run_worker(worker)
    t = Thread.new do
      worker.run()
    end

    yield t

  ensure
    t.join

    reader_pipe[1].close
    writer_pipe[1].close
  end

  def test_worker_exit
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        run_worker(
          Server::TypeCheckWorker.new(
            project: project,
            reader: worker_reader,
            writer: worker_writer)
        ) do |worker|
          # The worker stops at `exit`, without a `shutdown` request
          master_writer.write(
            method: :exit
          )
        end
      end
    end
  end

  def test_handle_request_initialize
    in_tmpdir do
      with_master_read_queue do
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        worker.handle_request(
          {
            id: 0,
            method: "initialize",
            params: nil
          }
        )

        jobs = flush_queue(worker.queue)
        assert_empty jobs
      end
    end
  end

  def test_handle_request_file_load
    in_tmpdir do
      with_master_read_queue do
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        worker.handle_request(
          {
            method: FileLoad::METHOD,
            params: {
              content: { "lib/hello.rb" => "class Foo\nend\n" }
            }
          }
        )

        jobs = flush_queue(worker.queue)
        assert_empty jobs

        changes = worker.pop_buffer
        assert_equal({ Pathname("lib/hello.rb") => [Services::ContentChange.string("class Foo\nend\n")] }, changes)
      end
    end
  end

  def test_handle_request_typecheck_file
    in_tmpdir do
      with_master_read_queue do
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        # A request with the content of the file buffers the content and enqueues the job
        worker.handle_request(
          {
            id: "request-1",
            method: TypeCheck__File::METHOD,
            params: {
              guid: "guid1",
              kind: "code",
              target: "lib",
              uri: "#{file_scheme}#{current_dir}/lib/hello.rb",
              content: "class Foo\nend\n"
            }
          }
        )
        # The content of an RBS file goes to the job, and is not buffered
        worker.handle_request(
          {
            id: "request-2",
            method: TypeCheck__File::METHOD,
            params: { guid: "guid1", kind: "signature", target: "lib", uri: "#{file_scheme}#{current_dir}/sig/hello.rbs", content: "class Hello\nend\n" }
          }
        )
        worker.handle_request(
          {
            id: "request-3",
            method: TypeCheck__File::METHOD,
            params: { guid: "guid1", kind: "library", target: "lib", uri: "#{file_scheme}#{RBS::EnvironmentLoader::DEFAULT_CORE_ROOT + "object.rbs"}", content: nil }
          }
        )

        jobs = flush_queue(worker.queue)
        assert_equal 3, jobs.size

        jobs[0].tap do |job|
          assert_instance_of TypeCheckWorker::TypeCheckCodeJob, job
          assert_equal "request-1", job.id
          assert_equal current_dir + "lib/hello.rb", job.path
        end
        jobs[1].tap do |job|
          assert_instance_of TypeCheckWorker::ValidateAppSignatureJob, job
          assert_equal "request-2", job.id
          assert_equal current_dir + "sig/hello.rbs", job.path
          assert_equal "class Hello\nend\n", job.content
        end
        jobs[2].tap do |job|
          assert_instance_of TypeCheckWorker::ValidateLibrarySignatureJob, job
          assert_equal "request-3", job.id
          assert_equal RBS::EnvironmentLoader::DEFAULT_CORE_ROOT + "object.rbs", job.path
        end

        assert_equal({ Pathname("lib/hello.rb") => [Services::ContentChange.string("class Foo\nend\n")] }, worker.pop_buffer)
      end
    end
  end

  def test_handle_job_validate_app_signature
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            Hello.new.world(10)
          RUBY
          changes[Pathname("sig/hello.rbs")] = [Services::ContentChange.string(<<~RBS)]
            class Hello
              def world: () -> void
            end
          RBS
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::ValidateAppSignatureJob.new(id: "guid", path: current_dir + "sig/hello.rbs", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]
          assert_empty message[:result][:signature][:diagnostics]
        end

        # A job with a content validates the content, without updating the environments
        content = <<~RBS
          # Hello
          class Hello
            def world: () -> Strin
          end
        RBS
        job = TypeCheckWorker::ValidateAppSignatureJob.new(id: "guid2", path: current_dir + "sig/hello.rbs", target: project.targets[0], content: content)
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid2", message[:id]
          assert_equal ["RBS::UnknownTypeName"], message[:result][:signature][:diagnostics].map { _1[:code] }
          assert_equal 2, message[:result][:signature][:diagnostics][0][:range][:start][:line]
        end

        signature_service = worker.service.signature_services.fetch(:lib)
        assert_equal "class Hello\n  def world: () -> void\nend\n", signature_service.files.fetch(Pathname("sig/hello.rbs")).content

        # A content that cannot be parsed reports the syntax error
        job = TypeCheckWorker::ValidateAppSignatureJob.new(id: "guid3", path: current_dir + "sig/hello.rbs", target: project.targets[0], content: "class Hello\n  def\nend\n")
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid3", message[:id]
          assert_equal ["RBS::SyntaxError"], message[:result][:signature][:diagnostics].map { _1[:code] }
        end
      end
    end
  end

  def test_handle_job_validate_lib_signature
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            Hello.new.world(10)
          RUBY
          changes[Pathname("sig/hello.rbs")] = [Services::ContentChange.string(<<~RBS)]
            class Hello
              def world: () -> void
            end
          RBS
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::ValidateLibrarySignatureJob.new(
          id: "guid",
          path: RBS::EnvironmentLoader::DEFAULT_CORE_ROOT + "object.rbs",
          target: project.targets[0]
        )
        worker.handle_job(job)

        master_read_queue.deq.tap do |message|
          assert_equal "guid", message[:id]
          assert_empty message[:result][:signature][:diagnostics]
        end
      end
    end
  end

  def test_handle_job_typecheck_code
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            Hello.new.world(10)
          RUBY
          changes[Pathname("sig/hello.rbs")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              def world: () -> void
            end
          RUBY
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]
          assert_equal 1, message[:result][:source][:diagnostics].size
        end
      end
    end
  end

  def test_handle_job_typecheck_code_entries
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          target :lib do
            check "lib"
            signature "sig"
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              def world
              end
            end

            Hello.new.world()
          RUBY
          changes[Pathname("sig/hello.rbs")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              def world: () -> void
            end
          RUBY
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]

          entries = message[:result][:source][:entries]

          # Constant definition and reference of ::Hello
          assert_includes entries, ["::Hello", 0, 0, 6, 0, 11, 0, 0, 3, 3]
          assert_includes entries, ["::Hello", 1, 5, 0, 5, 5]

          # Method definition and reference of ::Hello#world
          assert_includes entries, ["::Hello#world", 0, 1, 6, 1, 11, 1, 2, 2, 5]
          assert_includes entries, ["::Hello#world", 1, 5, 10, 5, 15]

          # The reference of `.new` points at the selector
          assert(entries.any? {|_, role, line, character, _, _| role == 1 && line == 5 && character == 6 })

          # The method calls are counted for `$/steep/stats`
          assert_equal({ typed_calls: 2, untyped_calls: 0, error_calls: 0 }, message[:result][:source][:stats])

          # The worker keeps the content of the file only
          assert_nil worker.service.source_files[Pathname("lib/hello.rb")].typing
        end
      end
    end
  end

  def test_handle_job_typecheck_code_diagnostics
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.parse(project, <<~RUBY)
          D = Steep::Diagnostic

          target :lib do
            check "lib"
            signature "sig"

            configure_code_diagnostics do |hash|
              hash[D::Ruby::UnexpectedPositionalArgument] = :error
              hash[D::Ruby::UnknownConstant] = :information
              hash[D::Ruby::NoMethod] = nil
            end
          end
        RUBY

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            Hello.new.world(10)
            UnKnownConStant = 123
            "hello".world()
          RUBY
          changes[Pathname("sig/hello.rbs")] = [Services::ContentChange.string(<<~RBS)]
            class Hello
              def world: () -> void
            end
          RBS
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]

          assert_any!(message[:result][:source][:diagnostics], size: 2) do |diagnostic|
            assert_equal "Ruby::UnexpectedPositionalArgument", diagnostic[:code]
            assert_equal 1, diagnostic[:severity]
          end

          assert_any!(message[:result][:source][:diagnostics], size: 2) do |diagnostic|
            assert_equal "Ruby::UnknownConstant", diagnostic[:code]
            assert_equal 3, diagnostic[:severity]
          end
        end
      end
    end
  end

  def test_handle_job_typecheck_inline__no_error
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.eval(project) do
          target :lib do
            check "lib", inline: true
            signature "sig"
          end
        end

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              # @rbs (Integer) -> String
              def world(x)
                x.to_s
              end
            end
            Hello.new.world(10)
          RUBY
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckInlineCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]
          assert_equal 0, message[:result][:source][:diagnostics].size
        end
      end
    end
  end

  def test_handle_job_typecheck_inline__implementation_error
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.eval(project) do
          target :lib do
            check "lib", inline: true
            signature "sig"
          end
        end

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              # @rbs (Integer) -> String
              def world(x)
                x.to_s
              end
            end
            Hello.new.world("10")
          RUBY
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckInlineCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]
          assert_equal 1, message[:result][:source][:diagnostics].size
          assert_equal "Ruby::ArgumentTypeMismatch", message[:result][:source][:diagnostics][0][:code]
        end
      end
    end
  end

  def test_handle_job_typecheck_inline__type_decl_error
    in_tmpdir do
      with_master_read_queue do |master_read_queue|
        project = Project.new(steepfile_path: current_dir + "Steepfile")
        Project::DSL.eval(project) do
          target :lib do
            check "lib", inline: true
            signature "sig"
          end
        end

        worker = Server::TypeCheckWorker.new(
          project: project,
          reader: worker_reader,
          writer: worker_writer
        )

        {}.tap do |changes|
          changes[Pathname("lib/hello.rb")] = [Services::ContentChange.string(<<~RUBY)]
            class Hello
              # @rbs (Integer) ->
              def world(x)
                x.to_s
              end
            end
            Hello.new.world(10)
          RUBY
          worker.push_buffer { |buffer| buffer.merge!(changes) }
        end

        job = TypeCheckWorker::TypeCheckInlineCodeJob.new(id: "guid", path: current_dir + "lib/hello.rb", target: project.targets[0])
        worker.handle_job(job)

        master_read_queue.pop.tap do |message|
          assert_equal "guid", message[:id]
          assert_equal 1, message[:result][:signature][:diagnostics].size
          pp message[:result][:signature][:diagnostics][0]
          assert_equal "RBS::InlineDiagnostic", message[:result][:signature][:diagnostics][0][:code]
        end
      end
    end
  end
end
