require_relative "test_helper"

class CLITest < Minitest::Test
  include ShellHelper
  include TestHelper

  def dirs
    @dirs ||= []
  end

  def envs
    @envs ||= []
  end

  def steep
    [
      "bundle",
      "exec",
      "--gemfile=#{__dir__}/../Gemfile",
      RUBY_PATH,
      "#{__dir__}/../exe/steep"
    ]
  end

  def test_version
    in_tmpdir do
      stdout = sh!(*steep, "version")

      assert_equal "#{Steep::VERSION}", stdout.chomp
    end
  end

  def test_jobs_count
    sub_test = -> (command, args) do
      in_tmpdir do
        (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
        EOF

        (current_dir + "foo.rb").write(<<-EOF)
1 + 2
        EOF

        stdout, status = sh(*steep, command, *args)

        assert_predicate status, :success?, stdout
        assert_match(/No type error detected\./, stdout)
      end
    end
    sub_test.call("check", %w(-j 1))
    sub_test.call("check", %w(-j 0))
    sub_test.call("check", %w(-j -1))
  end

  def test_steep_command_option
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      if Gem.win_platform?
        (current_dir + "wrap-steep.bat").write(<<-EOF)
@echo off
ECHO "This is Wrap!" 1>&2
steep %*
        EOF
        stdout, status = sh(*steep, "check", "--steep-command=./wrap-steep.bat")
      else
        (current_dir + "wrap-steep.sh").write(<<-EOF)
echo "This is Wrap!" >&2
steep $@
        EOF
        FileUtils.chmod("u+x", current_dir + "wrap-steep.sh")
        stdout, status = sh(*steep, "check", "--steep-command=./wrap-steep.sh")
      end

      assert_predicate status, :success?, stdout
      assert_match(/No type error detected\./, stdout)
    end
  end

  def test_check_exits_when_worker_exits_unexpectedly
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      if Gem.win_platform?
        (current_dir + "dead-worker.bat").write(<<-EOF)
@echo off
exit /b 1
        EOF
        steep_command = "./dead-worker.bat"
      else
        (current_dir + "dead-worker.sh").write(<<-EOF)
#!/bin/sh
exit 1
        EOF
        FileUtils.chmod("u+x", current_dir + "dead-worker.sh")
        steep_command = "./dead-worker.sh"
      end

      log = current_dir + "output.log"
      pid = Bundler.with_unbundled_env do
        spawn(env_vars, *steep, "check", "--steep-command=#{steep_command}", chdir: current_dir.to_s, out: log.to_s, err: log.to_s)
      end

      # `steep check` used to wait forever for the response to `shutdown` from the master that stopped on the exit of the worker
      begin
        _, status = Timeout.timeout(60) { Process.wait2(pid) }
      rescue Timeout::Error
        Process.kill(:KILL, pid)
        Process.wait(pid)
        flunk "steep check didn't exit: #{log.read}"
      end

      refute_predicate status, :success?, log.read
      assert_match(/Unexpected worker process exit/, log.read)
    end
  end

  def test_check_success
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh(*steep, "check")

      assert_predicate status, :success?, stdout
      assert_match(/No type error detected\./, stdout)
    end
  end

  def test_check_failure
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check")

      refute_predicate status, :success?, stdout
      assert_match(/Detected 1 problem from 1 file/, stdout)
    end
  end

  def test_check_failure_with_formatter
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--format", "github")

      refute_predicate status, :success?, stdout
      assert_match(/^::error file=foo.rb,line=1,endLine=1,col=0,endColumn=7/, stdout)
    end
  end

  def test_check_group__target
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end

target :test do
  check "test.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF
      (current_dir + "test.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, _ = sh(*steep, "check", "--group=app")

      assert_match(/^foo.rb:1:0/, stdout)
      refute_match(/^test.rb/, stdout)
    end
  end

  def test_check_group__group
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  group :foo do
    check "foo.rb"
  end

  group :bar do
    check "test.rb"
  end
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF
      (current_dir + "test.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, _ = sh(*steep, "check", "--group=app.foo")

      assert_match(/^foo.rb:1:0/, stdout)
      refute_match(/^test.rb/, stdout)
    end
  end

  def test_check_group__group__target
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  group :foo do
    check "foo.rb"
  end

  group :bar do
    check "bar.rb"
  end

  check "baz.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF
      (current_dir + "bar.rb").write(<<-EOF)
1 + "2"
      EOF
      (current_dir + "baz.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, _ = sh(*steep, "check", "--group=app.foo")

      assert_match(/^foo.rb:1:0/, stdout)
      refute_match(/^bar.rb/, stdout)
      refute_match(/^baz.rb/, stdout)

      stdout, _ = sh(*steep, "check", "--group=app.bar")

      refute_match(/^foo.rb/, stdout)
      assert_match(/^bar.rb:1:0/, stdout)
      refute_match(/^baz.rb/, stdout)

      stdout, _ = sh(*steep, "check", "--group=app.*")

      assert_match(/^foo.rb:1:0/, stdout)
      assert_match(/^bar.rb:1:0/, stdout)
      assert_match(/^baz.rb:1:0/, stdout)

      stdout, _ = sh(*steep, "check", "--group=app")

      refute_match(/^foo.rb/, stdout)
      refute_match(/^bar.rb/, stdout)
      assert_match(/^baz.rb:1:0/, stdout)
    end
  end

  def test_check_failure_severity_level
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
D = Steep::Diagnostic
target :app do
  check "foo.rb"

  configure_code_diagnostics do |hash|
    hash[D::Ruby::NoMethod] = :warning
    hash[D::Ruby::UnresolvedOverloading] = :information
  end
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
1.no_method_error
      EOF

      stdout, status = sh(*steep, "check", "--severity-level=warning")

      refute_predicate status, :success?, stdout
      assert_match(/Detected 1 problem from 1 file/, stdout)

      assert_match(/Ruby::NoMethod/, stdout)
      refute_match(/Ruby::UnresolvedOverloading/, stdout)
    end
  end

  def test_check_expectations_success
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--save-expectation=foo.yml")
      assert_predicate status, :success?
      assert_match(/Saved expectations in foo\.yml\.\.\./, stdout)

      stdout, status = sh(*steep, "check", "--with-expectation=foo.yml")
      assert_predicate status, :success?
      assert_match(/Expectations satisfied:/, stdout)
    end
  end

  def test_check_expectations_lineno_changed
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)



1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--save-expectation=foo.yml")
      assert_predicate status, :success?, stdout
      assert_match(/Saved expectations in foo\.yml\.\.\./, stdout)

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--with-expectation=foo.yml")
      refute_predicate status, :success?, stdout

      assert_match(/Expectations unsatisfied:/, stdout)
      assert_match(/0 expected diagnostics/, stdout)
      assert_match(/1 unexpected diagnostic/, stdout)
      assert_match(/1 missing diagnostic/, stdout)
    end
  end

  def test_check_expectations_fail
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--save-expectation=foo.yml")
      assert_predicate status, :success?, stdout
      assert_match(/Saved expectations in foo\.yml\.\.\./, stdout)

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh(*steep, "check", "--with-expectation=foo.yml")
      refute_predicate status, :success?, stdout

      assert_match(/Expectations unsatisfied:/, stdout)
      assert_match(/0 expected diagnostics/, stdout)
      assert_match(/0 unexpected diagnostics/, stdout)
      assert_match(/1 missing diagnostic/, stdout)
    end
  end

  def test_check_expectations_fail2
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb", "bar.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + "2"
      EOF

      (current_dir + "bar.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "--save-expectation")
      assert_predicate status, :success?, stdout
      assert_match(/Saved expectations in steep_expectations\.yml\.\.\./, stdout)

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh(*steep, "check", "--with-expectation", "foo.rb")
      refute_predicate status, :success?, stdout

      assert_match(/Expectations unsatisfied:/, stdout)
      assert_match(/0 expected diagnostics/, stdout)
      assert_match(/0 unexpected diagnostics/, stdout)
      assert_match(/1 missing diagnostic/, stdout)

      stdout, status = sh(*steep, "check", "--with-expectation", "bar.rb")
      assert_predicate status, :success?, stdout

      assert_match(/Expectations satisfied:/, stdout)
      assert_match(/1 expected diagnostic/, stdout)
    end
  end

  def test_check__implicitly_returns_nil
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  implicitly_returns_nil!
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
array = [1,2,3]
array[0] + 1
      EOF

      stdout, status = sh(*steep, "check")

      refute_predicate status, :success?, stdout
      assert_includes stdout, "foo.rb:2:9: [error]"
    end
  end

  def test_check_utf8_signature_in_c_locale
    in_tmpdir do
      (current_dir + "Steepfile").write(<<~RUBY)
        target :app do
          signature "foo.rbs"
          check "foo.rb"
        end
      RUBY

      (current_dir + "foo.rbs").write("# café\nclass Foo\nend\n")
      (current_dir + "foo.rb").write('1 + "2"')

      push_env({ "LC_ALL" => "C" }) do
        stdout, status = sh(*steep, "check")

        refute_predicate status, :success?, stdout
        assert_includes stdout, "Ruby::UnresolvedOverloading"
      end
    end
  end

  def test_check_broken
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  signature "foo.rbs"
end
      EOF

      (current_dir + "foo.rbs").write(<<-EOF.encode(Encoding::EUC_JP).force_encoding(Encoding::UTF_8))
無効なUTF-8ファイル
      EOF

      stdout, status = sh(*steep, "check")
      refute_predicate status, :success?, stdout
      assert_match(
        /Unexpected error: invalid byte sequence in UTF-8/,
        stdout.force_encoding(Encoding::ASCII_8BIT)
      )
    end
  end

  def test_check_repo_path_rbs_syntax_error
    in_tmpdir do
      (current_dir + "my_repo/broken_lib/0").mkpath

      (current_dir + "my_repo/broken_lib/0/broken.rbs").write(<<~RBS)
        class BrokenLib
          def bar: () ->
        end
      RBS

      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "a.rb"
  repo_path "my_repo"
  library "broken_lib"
end
      EOF

      (current_dir + "a.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh(*steep, "check")

      refute_predicate status, :success?, stdout
    end
  end

  def test_check_unknown
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "bar.rb").write("")

      stdout, status = sh(*steep, "check", "bar.rb")
      assert_predicate status, :success?, stdout
    end
  end

  def test_check_no_steepfile
    in_tmpdir do
      (current_dir + "foo.rb").write(<<~EOF)
        1 + 2
      EOF

      stdout, stderr, status = sh3(*steep, 'check')

      assert_predicate status, :success?, stdout
      assert_match(/current directory/, stderr)
      assert_match(/steep init/, stderr)
      assert_match(/No type error detected\./, stdout)
    end
  end

  def test_annotations
    in_tmpdir do
      (current_dir + "foo.rb").write(<<-RUBY)
class Foo
  # @dynamic name, email

  def hello(x, y)
    # @type var x: Foo[Integer]
    x + y
  end
end
      RUBY

      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      stdout = sh!(*steep, "annotations", "foo.rb")

      assert_equal <<-RBS, stdout
foo.rb:1:0:class:\tclass Foo
  @dynamic name, email
foo.rb:4:2:def:\tdef hello(x, y)
  @type var x: Foo[Integer]
      RBS
    end
  end

  def test_watch
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "app"
  signature "sig"
end
      EOF

      (current_dir + "app").mkdir
      (current_dir + "app/lib").mkdir
      (current_dir + "app/models").mkdir
      (current_dir + "sig").mkdir

      (current_dir + "app/models/person.rb").write <<RUBY
# steep watch won't type check this file.
class Person
end

"hello" + 3
RUBY

      (current_dir + "app/lib/foo.rb").write <<RUBY
# steep will type check this file.
1.__first_error__
RUBY

      skip "Using IO.pipe in spawn is not supported on Windows" if Gem.win_platform?

      r, w = IO.pipe
      pid = spawn(*steep, "watch", "app/lib", out: w, chdir: current_dir.to_s)
      w.close

      output = +""

      begin
        read_thread = Thread.new do
          while line = r.gets()
            output << line
          end
        end

        finally_holds do
          assert_includes output, "app/lib/foo.rb:2:2: [error] Type `::Integer` does not have method `__first_error__`"
          refute_includes output, "app/models/person.rb"
        end

        (current_dir + "app/lib/foo.rb").write <<RUBY
# steep will type check this file.
1.__second_error__
RUBY

        finally_holds do
          assert_includes output, "Type checking updated files..."
          assert_includes output, "app/lib/foo.rb:2:2: [error] Type `::Integer` does not have method `__second_error__`"
          refute_includes output, "app/models/person.rb"
        end
      ensure
        Process.kill(:INT, pid)
        read_thread.join

        Process.waitpid(pid)
        assert_equal 0, $?.exitstatus
      end
    end
  end

  def test_watch_file
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "app"
  signature "sig"
end
      EOF

      (current_dir + "app").mkdir
      (current_dir + "app/lib").mkdir
      (current_dir + "app/models").mkdir
      (current_dir + "sig").mkdir

      (current_dir + "app/models/person.rb").write <<RUBY
class Person
end

"hello" + 3
RUBY

      skip "Using IO.pipe in spawn is not supported on Windows" if Gem.win_platform?

      r, w = IO.pipe
      pid = spawn(*steep.push("watch", "app/models/person.rb"), out: w, chdir: current_dir.to_s)
      w.close

      output = +""

      begin
        read_thread = Thread.new do
          while line = r.gets
            output << line
          end
        end

        (current_dir + "app/models/group.rb").write <<RUBY
1+"2"
RUBY

        finally_holds do
          assert_includes output, "app/models/person.rb"
          refute_includes output, "app/models/group.rb"
        end
      ensure
        Process.kill(:INT, pid)
        read_thread.join
        Process.waitpid(pid)
        assert_equal 0, $?.exitstatus
      end
    end
  end

  def test_stats_default_no_tty
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, _, status = sh3(*steep, "stats")

      assert_predicate status, :success?, stdout
      assert_equal <<CSV, stdout
Target,File,Status,Typed calls,Untyped calls,All calls,Typed %
app,foo.rb,success,1,0,1,100
CSV
    end
  end

  def test_stats_csv
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, _, status = sh3(*steep, "stats", "--format=csv")

      assert_predicate status, :success?, stdout
      assert_equal <<CSV, stdout
Target,File,Status,Typed calls,Untyped calls,All calls,Typed %
app,foo.rb,success,1,0,1,100
CSV
    end
  end

  def test_stats_table
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, _, status = sh3(*steep, "stats", "--format=table")

      assert_predicate status, :success?, stdout
      assert_equal <<CSV, stdout
 Target  File      Status   Typed calls  Untyped calls  All calls  Typed %
---------------------------------------------------------------------------
 app     foo.rb    success            1              0          1     100%
CSV
    end
  end

  def test_stats_error
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh2e(*steep, "stats", "--format=unknown")

      refute_predicate status, :success?, stdout
    end
  end

  def test_binstub_generate
    in_tmpdir do
      (current_dir + "Gemfile").write(<<GEMFILE)
source 'https://rubygems.org'

gem 'steep', path: "#{Bundler.root}"
GEMFILE

      push_env({ "BUNDLE_GEMFILE" => nil }) do
        sh!("bundle", "install") rescue return skip("binstub test requires bundler works")
        stdout = sh!("bundle", "exec", "steep", "binstub")
        assert_equal "Successfully generated executable bin/steep 🎉\n", stdout
        assert_equal <<'EOF', (current_dir + "bin/steep").read
#!/usr/bin/env bash

BINSTUB_DIR=$(cd $(dirname $0); pwd)
GEMFILE=$(readlink -f ${BINSTUB_DIR}/../Gemfile)
ROOT_DIR=$(readlink -f ${BINSTUB_DIR}/..)

STEEP="bundle exec --gemfile=${GEMFILE} steep"

if type "rbenv" > /dev/null 2>&1; then
  STEEP="rbenv exec ${STEEP}"
else
  if type "rvm" > /dev/null 2>&1; then
    if [ -e ${ROOT_DIR}/.ruby-version ]; then
      STEEP="rvm ${ROOT_DIR} do ${STEEP}"
    fi
  fi
fi

exec $STEEP $@
EOF

        assert_equal <<EOM, sh!(RUBY_PATH, "#{__dir__}/../exe/steep", "version")
#{Steep::VERSION}
EOM
      end
    end
  end

  def test_binstub_skip
    in_tmpdir do
      (current_dir + "Gemfile").write(<<GEMFILE)
source 'https://rubygems.org'

gem 'steep', path: "#{Bundler.root}"
GEMFILE

      (current_dir + "bin").mkdir
      (current_dir + "bin/steep").write("# test")

      push_env({ "BUNDLE_GEMFILE" => nil }) do
        sh!("bundle", "install") rescue return skip("binstub test requires bundler works")
        stdout = sh!("bundle", "exec", "steep", "binstub")

        assert_equal "⚠️ bin/steep already exists. Bye! 👋\n", stdout
        assert_equal "# test", (current_dir + "bin/steep").read
      end
    end
  end

  def test_binstub_force
    in_tmpdir do
      (current_dir + "Gemfile").write(<<GEMFILE)
source 'https://rubygems.org'

gem 'steep', path: "#{Bundler.root}"
GEMFILE

      (current_dir + "bin").mkdir
      (current_dir + "bin/steep").write("# test")

      push_env({ "BUNDLE_GEMFILE" => nil }) do
        sh!("bundle", "install") rescue return skip("binstub test requires bundler works")
        stdout = sh!("bundle", "exec", "steep", "binstub", "--force")

        assert_equal "bin/steep already exists. Overwriting...\nSuccessfully generated executable bin/steep 🎉\n", stdout
        refute_equal "# test", (current_dir + "bin/steep").read
      end
    end
  end

  def test_ci_jobs_setup_message
    in_tmpdir do
      (current_dir + "Steepfile").write(<<~RUBY)
        target :app do
          check "foo.rb"
        end
      RUBY

      (current_dir + "foo.rb").write(<<~RUBY)
        1 + 2
      RUBY

      push_env({ "CI" => "true" }) do
        ["check", "checkfile", "stats"].each do |command|
          _, stderr, status = sh3(*steep, command, "foo.rb")
          assert_predicate status, :success?
          assert_match(/CI environment is detected but no `--jobs` option is given./, stderr)
        end

        ["check", "checkfile", "stats"].each do |command|
          _, stderr, status = sh3(*steep, command, "--jobs=1", "foo.rb")

          assert_predicate status, :success?
          refute_match(/CI environment is detected but no `--jobs` option is given./, stderr)
        end
      end
    end
  end

  def test_check_inline_success
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "lib", inline: true
end
      EOF

      (current_dir + "lib").mkdir
      (current_dir + "lib/foo.rb").write(<<-EOF)
1 + 2
      EOF

      stdout, status = sh(*steep, "check")

      assert_predicate status, :success?, stdout
      assert_match(/No type error detected\./, stdout)
    end
  end

  def test_check_inline_failure
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "lib", inline: true
end
      EOF

      (current_dir + "lib").mkdir
      (current_dir + "lib/foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check")

      refute_predicate status, :success?, stdout
      assert_match(/Detected 1 problem from 1 file/, stdout)
    end
  end

  def test_check_inline_with_command_line_pattern
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "lib", inline: true
end
      EOF

      (current_dir + "lib").mkdir
      (current_dir + "lib/foo.rb").write(<<-EOF)
1 + "2"
      EOF

      stdout, status = sh(*steep, "check", "lib/foo.rb")

      refute_predicate status, :success?, stdout
      assert_match(/Detected 1 problem from 1 file/, stdout)
    end
  end

  def test_check_expression_success
    stdout, status = sh(*steep, "check", "-e", "1 + 2")

    assert_predicate status, :success?, stdout
    assert_match(/No type error detected\./, stdout)
  end

  def test_check_expression_failure
    stdout, status = sh(*steep, "check", "-e", '123 + "ABC"')

    refute_predicate status, :success?, stdout
    assert_match(/Ruby::UnresolvedOverloading/, stdout)
    assert_match(/Detected 1 problem from 1 expression/, stdout)
  end

  def test_check_multiple_expressions

    stdout, status = sh(*steep, "check", "-e", '123 + "ABC"', "-e", "1 + 2", "-e", '"hello" + 3')

    refute_predicate status, :success?, stdout
    assert_match(/Detected 2 problems from 3 expressions/, stdout)
  end

  def test_check_expression_with_paths_error
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "."
end
      EOF

      (current_dir + "foo.rb").write("1 + 2")

      _, status = sh(*steep, "check", "-e", "1 + 2", "foo.rb")

      refute_predicate status, :success?
    end
  end

  def test_check_expression_syntax_error
    stdout, status = sh(*steep, "check", "-e", "def foo(")

    refute_predicate status, :success?, stdout
    assert_match(/Syntax error/, stdout)
  end

  def test_query_hover_no_subcommand
    in_tmpdir do
      _, stderr, status = sh3(*steep, "query")
      assert_predicate status, :success?
      assert_match(/Available subcommands:/, stderr)
      assert_match(/hover/, stderr)
    end
  end

  def test_query_hover_help
    in_tmpdir do
      stdout, status = sh(*steep, "query", "hover", "--help")
      assert_predicate status, :success?
      assert_match(/FILE:LINE:COL/, stdout)
    end
  end

  def test_query_hover_missing_argument
    in_tmpdir do
      _, stderr, status = sh3(*steep, "query", "hover")
      refute_predicate status, :success?
      assert_match(/Missing FILE:LINE:COL argument/, stderr)
    end
  end

  def test_query_hover_invalid_format
    in_tmpdir do
      _, stderr, status = sh3(*steep, "query", "hover", "lib/foo.rb:10")
      refute_predicate status, :success?
      assert_match(/Invalid format/, stderr)
    end
  end

  def test_query_hover_unknown_subcommand
    in_tmpdir do
      _, stderr, status = sh3(*steep, "query", "unknown")
      refute_predicate status, :success?
      assert_match(/Unknown query subcommand/, stderr)
    end
  end

  def test_query_hover_returns_result
    skip "fork() is not available on this platform" unless Steep.can_fork?

    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<~RUBY)
        # @type var x: Integer
        x = 1 + 2
      RUBY

      sh!(*steep, "server", "start", err: [:child, :out])

      begin
        finally_holds(timeout: 30) do
          stdout, status = sh(*steep, "query", "hover", "foo.rb:2:1")
          assert_predicate status, :success?

          result = JSON.parse(stdout.lines.first, symbolize_names: true)
          assert_equal "foo.rb", result[:file]
          assert_equal 2, result[:line]
          assert_equal 1, result[:column]
          assert result[:result], "Expected hover result"
        end
      ensure
        sh(*steep, "server", "stop", err: [:child, :out])
      end
    end
  end

  def test_query_hover_multiple_locations
    skip "fork() is not available on this platform" unless Steep.can_fork?

    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
end
      EOF

      (current_dir + "foo.rb").write(<<~RUBY)
        # @type var x: Integer
        x = 1 + 2
      RUBY

      sh!(*steep, "server", "start", err: [:child, :out])

      begin
        finally_holds(timeout: 30) do
          stdout, status = sh(*steep, "query", "hover", "foo.rb:2:1", "foo.rb:2:5")
          assert_predicate status, :success?

          lines = stdout.lines
          assert_equal 2, lines.size

          lines.each do |line|
            result = JSON.parse(line, symbolize_names: true)
            assert_equal "foo.rb", result[:file]
            assert result.key?(:result), "Expected result key in #{line}"
          end
        end
      ensure
        sh(*steep, "server", "stop", err: [:child, :out])
      end
    end
  end

  def test_query_diagnostics_returns_result
    skip "fork() is not available on this platform" unless Steep.can_fork?

    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
  signature "foo.rbs"
end
      EOF

      (current_dir + "foo.rbs").write(<<~RBS)
        class Foo
          def name: () -> String
        end
      RBS

      (current_dir + "foo.rb").write(<<~RUBY)
        class Foo
          def name
            42
          end
        end
      RUBY

      sh!(*steep, "server", "start", err: [:child, :out])

      begin
        # The first response has to wait for the warm-up of the server, which takes long on a loaded machine
        finally_holds(timeout: 60) do
          stdout, status = sh(*steep, "query", "diagnostics", "foo.rb")
          assert_predicate status, :success?

          result = JSON.parse(stdout.lines.first, symbolize_names: true)
          assert_equal "foo.rb", result[:path]
          refute_nil result[:diagnostics]
          assert result[:diagnostics].any? {|d| d[:code] == "Ruby::MethodBodyTypeMismatch" }, result[:diagnostics].inspect
        end

        # Without arguments, every file the server has diagnostics for is printed
        finally_holds(timeout: 30) do
          stdout, status = sh(*steep, "query", "diagnostics")
          assert_predicate status, :success?

          paths = stdout.lines.map {|line| JSON.parse(line, symbolize_names: true).fetch(:path) }
          assert_includes paths, "foo.rb"
        end
      ensure
        sh(*steep, "server", "stop", err: [:child, :out])
      end
    end
  end

  def test_query_definition_missing_argument
    in_tmpdir do
      _, stderr, status = sh3(*steep, "query", "definition")
      refute_predicate status, :success?
      assert_match(/Missing NAME argument/, stderr)
    end
  end

  def test_query_definition_help
    in_tmpdir do
      stdout, status = sh(*steep, "query", "definition", "--help")
      assert_predicate status, :success?
      assert_match(/NAME/, stdout)
    end
  end

  def test_query_definition_returns_result
    skip "fork() is not available on this platform" unless Steep.can_fork?

    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "foo.rb"
  signature "foo.rbs"
end
      EOF

      (current_dir + "foo.rbs").write(<<~RBS)
        class Foo
          def greet: () -> String
        end
      RBS

      (current_dir + "foo.rb").write(<<~RUBY)
        class Foo
          def greet
            "hi"
          end
        end
      RUBY

      sh!(*steep, "server", "start", err: [:child, :out])

      begin
        # Run check first to populate source index for Ruby definitions
        _, status = sh(*steep, "check")
        assert_predicate status, :success?

        stdout, status = sh(*steep, "query", "definition", "Foo")
        assert_predicate status, :success?

        result = JSON.parse(stdout.lines.first, symbolize_names: true)
        assert_equal "Foo", result[:name]
        assert_equal "type_name", result[:result][:kind]

        locations = result[:result][:locations]
        rbs_loc = locations.find { |l| l[:uri].end_with?("foo.rbs") }
        assert rbs_loc, "Expected RBS location for Foo in foo.rbs"
        assert_equal({ start: { line: 0, character: 6 }, end: { line: 0, character: 9 } }, rbs_loc[:targetSelectionRange])
        assert_equal({ start: { line: 0, character: 0 }, end: { line: 2, character: 3 } }, rbs_loc[:targetRange])
        assert_equal "rbs", rbs_loc[:source]

        rb_loc = locations.find { |l| l[:uri].end_with?("foo.rb") }
        assert rb_loc, "Expected Ruby location for Foo in foo.rb"
        assert_equal({ start: { line: 0, character: 6 }, end: { line: 0, character: 9 } }, rb_loc[:targetSelectionRange])
        assert_equal({ start: { line: 0, character: 0 }, end: { line: 4, character: 3 } }, rb_loc[:targetRange])
        assert_equal "ruby", rb_loc[:source]

        stdout, status = sh(*steep, "query", "definition", "Foo#greet")
        assert_predicate status, :success?

        result = JSON.parse(stdout.lines.first, symbolize_names: true)
        assert_equal "Foo#greet", result[:name]
        assert_equal "instance_method", result[:result][:kind]

        locations = result[:result][:locations]
        rbs_loc = locations.find { |l| l[:uri].end_with?("foo.rbs") }
        assert rbs_loc, "Expected RBS location for Foo#greet in foo.rbs"
        assert_equal({ start: { line: 1, character: 6 }, end: { line: 1, character: 11 } }, rbs_loc[:targetSelectionRange])
        assert_equal({ start: { line: 1, character: 2 }, end: { line: 1, character: 25 } }, rbs_loc[:targetRange])
        assert_equal "rbs", rbs_loc[:source]

        rb_loc = locations.find { |l| l[:uri].end_with?("foo.rb") }
        assert rb_loc, "Expected Ruby location for Foo#greet in foo.rb"
        assert_equal({ start: { line: 1, character: 6 }, end: { line: 1, character: 11 } }, rb_loc[:targetSelectionRange])
        assert_equal({ start: { line: 1, character: 2 }, end: { line: 3, character: 5 } }, rb_loc[:targetRange])
        assert_equal "ruby", rb_loc[:source]
      ensure
        sh(*steep, "server", "stop", err: [:child, :out])
      end
    end
  end

  def test_check_library_rbs_error
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "a.rb"
  signature "a.rbs"
  configure_code_diagnostics(Steep::Diagnostic::Ruby.all_error)
end
      EOF

      (current_dir + "a.rbs").write(<<~RBS)
        class Integer < String
        end

        class Float < Rational
        end
      RBS

      (current_dir + "a.rb").write(<<~RUBY)
        1 + 2
      RUBY

      stdout, status = sh(*steep, "check")

      refute_predicate status, :success?, stdout
      assert_match(/Ruby::LibraryRBSError/, stdout)
      assert_match(/Different superclasses are specified for `::Integer`.*core\/integer\.rbs/m, stdout)
      assert_match(/Different superclasses are specified for `::Float`.*core\/float\.rbs/m, stdout)
      assert_match(/Detected 2 problems from 1 file/, stdout)
    end
  end

  def broken_library_project
    (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "a.rb"
  signature "sig"
  repo_path "repo"
  library "broken_lib"
end
    EOF

    (current_dir + "repo/broken_lib/1.0").mkpath
    (current_dir + "repo/broken_lib/1.0/broken_lib.rbs").write(<<~RBS)
      class BrokenLib
        def foo: () -> UndefinedType
      end
    RBS

    (current_dir + "sig").mkpath
    (current_dir + "sig/a.rbs").write(<<~RBS)
      class Foo
      end
    RBS

    (current_dir + "a.rb").write(<<~RUBY)
      1 + 2
    RUBY
  end

  def test_check_with_expectations_library_diagnostics
    in_tmpdir do
      broken_library_project
      (current_dir + "steep_expectations.yml").write("--- []\n")

      stdout, status = sh(*steep, "check", "--validate=library", "--with-expectation")

      refute_predicate status, :success?, stdout
      assert_match(/Diagnostics in files outside of the project \(cannot be expected\):/, stdout)
      assert_match(/repo\/broken_lib\/1\.0\/broken_lib\.rbs:2:17: \[error\] Cannot find type `UndefinedType`/, stdout)
      assert_match(/1 diagnostic outside of the project/, stdout)
      refute_match(/Expectations satisfied/, stdout)
    end
  end

  def test_check_save_expectations_library_diagnostics
    in_tmpdir do
      broken_library_project

      stdout, status = sh(*steep, "check", "--validate=library", "--save-expectation")

      refute_predicate status, :success?, stdout
      assert_match(/Saved expectations in steep_expectations\.yml\.\.\./, stdout)
      assert_match(/Diagnostics in files outside of the project \(cannot be expected\):/, stdout)
      assert_match(/repo\/broken_lib\/1\.0\/broken_lib\.rbs:2:17: \[error\] Cannot find type `UndefinedType`/, stdout)
      assert_equal [], YAML.load((current_dir + "steep_expectations.yml").read)
    end
  end

  def test_check_with_expectations_library_not_validated
    in_tmpdir do
      broken_library_project
      (current_dir + "steep_expectations.yml").write("--- []\n")

      stdout, status = sh(*steep, "check", "--with-expectation")

      assert_predicate status, :success?, stdout
      assert_match(/Expectations satisfied:/, stdout)
    end
  end

  def test_check_with_expectations_two_targets_share_broken_library
    in_tmpdir do
      broken_library_project
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "a.rb"
  signature "sig"
  repo_path "repo"
  library "broken_lib"
end

target :app2 do
  signature "sig2"
  repo_path "repo"
  library "broken_lib"
end
      EOF
      (current_dir + "sig2").mkpath
      (current_dir + "sig2/b.rbs").write("class Bar\nend\n")
      (current_dir + "steep_expectations.yml").write("--- []\n")

      stdout, status = sh(*steep, "check", "--validate=library", "--with-expectation")

      refute_predicate status, :success?, stdout
      assert_equal 1, stdout.scan("Cannot find type `UndefinedType`").size, stdout
      assert_match(/1 diagnostic outside of the project/, stdout)
    end
  end

  def test_check_with_expectations_inline_diagnostics_are_not_outside_of_the_project
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  check "lib", inline: true
end
      EOF
      (current_dir + "lib").mkpath
      (current_dir + "lib/foo.rb").write(<<~RUBY)
        class Foo
          # @rbs () -> String
          def foo = 1
        end
      RUBY
      (current_dir + "steep_expectations.yml").write("--- []\n")

      stdout, _status = sh(*steep, "check", "--with-expectation")

      refute_match(/outside of the project/, stdout)
    end
  end

  def test_check_with_expectations_group_diagnostics_are_not_outside_of_the_project
    in_tmpdir do
      (current_dir + "Steepfile").write(<<-EOF)
target :app do
  group :core do
    check "lib"
  end
end
      EOF
      (current_dir + "lib").mkpath
      (current_dir + "lib/foo.rb").write("1 + ''\n")
      (current_dir + "steep_expectations.yml").write("--- []\n")

      stdout, _status = sh(*steep, "check", "--with-expectation")

      refute_match(/outside of the project/, stdout)
    end
  end
end
