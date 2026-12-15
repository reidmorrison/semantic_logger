require_relative "../test_helper"
require "open3"
require "tempfile"

require "semantic_logger/core_ext/process"

module CoreExt
  class ProcessTest < Minitest::Test
    # Stand-in for `Process` that lets us drive `_fork`'s return value (the child
    # pid in the parent, 0 in the child) without performing a real fork. The
    # prepended module's `super` resolves to the `_fork` defined here.
    class ForkStub
      def initialize(fork_result)
        @fork_result = fork_result
      end

      def _fork
        @fork_result
      end

      def daemon(*)
        :daemonized
      end

      prepend SemanticLogger::CoreExt::Process
    end

    # Records that it was reopened by touching a marker file. Used by the real
    # fork test so the parent can observe what happened in the child.
    class ReopenRecorder < SemanticLogger::Test::CaptureLogEvents
      def initialize(marker)
        super()
        @marker = marker
      end

      def reopen
        File.write(@marker, "reopened")
      end
    end

    describe SemanticLogger::CoreExt::Process do
      # The tests record that this process was forked, or is a daemon, for the real pid or a stubbed one, so
      # the records are put back afterwards: otherwise any later test, such as one that stubs the same pid
      # to stand for a forked child, would see a daemon, or another origin.
      before do
        @saved = %i[@daemon_pid @identity].to_h do |name|
          [name, SemanticLogger::CoreExt::Process.instance_variable_get(name)]
        end
      end
      after { @saved.each { |name, value| SemanticLogger::CoreExt::Process.instance_variable_set(name, value) } }

      describe "#_fork" do
        it "reopens in the child (super returns 0)" do
          calls = 0

          SemanticLogger.stub(:reopen, -> { calls += 1 }) do
            assert_equal 0, ForkStub.new(0)._fork
          end
          assert_equal 1, calls
        end

        it "does not reopen in the parent (super returns the child pid)" do
          calls = 0

          SemanticLogger.stub(:reopen, -> { calls += 1 }) do
            assert_equal 12_345, ForkStub.new(12_345)._fork
          end
          assert_equal 0, calls
        end

        it "does not reopen when reopen_on_fork is disabled" do
          calls                         = 0
          SemanticLogger.reopen_on_fork = false

          SemanticLogger.stub(:reopen, -> { calls += 1 }) do
            assert_equal 0, ForkStub.new(0)._fork
          end
          assert_equal 0, calls
        ensure
          SemanticLogger.reopen_on_fork = nil
        end
      end

      describe ".origin" do
        let(:process) { SemanticLogger::CoreExt::Process }

        it "is another one once the pid differs" do
          origin = process.origin
          ::Process.stub(:pid, ::Process.pid + 1) do
            refute_same origin, process.origin
            assert_same process.origin, process.origin
          end
        end

        it "is another one in the child, not in the parent" do
          origin = process.origin
          SemanticLogger.stub(:reopen, nil) do
            ForkStub.new(12_345)._fork

            assert_same origin, process.origin
            ForkStub.new(0)._fork

            refute_same origin, process.origin
          end
        end

        it "is another one in the child when reopen_on_fork is disabled" do
          SemanticLogger.reopen_on_fork = false
          origin                        = process.origin
          ForkStub.new(0)._fork

          refute_same origin, process.origin
        ensure
          SemanticLogger.reopen_on_fork = nil
        end

        it "stays the one that the child asked for while it was forked" do
          core_ext = process
          pids     = [10]
          asked    = nil
          # As the _fork that another library prepended before Semantic Logger did.
          forked = Class.new do
            define_method(:_fork) do
              pids[0] = 11
              asked   = core_ext.origin
              0
            end
            prepend SemanticLogger::CoreExt::Process
          end.new
          SemanticLogger.stub(:reopen, nil) do
            ::Process.stub(:pid, -> { pids[0] }) do
              origin = process.origin
              forked._fork

              refute_same origin, asked
              assert_same asked, process.origin
            end
          end
        end
      end

      describe "#daemon" do
        it "keeps the origin, however often it is called, but not in a forked child of the daemon" do
          process = SemanticLogger::CoreExt::Process
          pids    = [10]
          started = Class.new do
            define_method(:daemon) { |*| pids[0] += 1 }
            define_method(:_fork) do
              # The pid of the process that called Process.daemon, which has ended.
              pids[0] = 10
              0
            end
            prepend SemanticLogger::CoreExt::Process
          end.new
          SemanticLogger.stub(:reopen, nil) do
            ::Process.stub(:pid, -> { pids[0] }) do
              origin = process.origin

              assert_same origin, process.origin
              2.times do
                started.daemon

                assert_same origin, process.origin
              end
              started._fork
              child = process.origin

              refute_same origin, child
              started.daemon

              assert_same child, process.origin
            end
          end
        end

        it "reopens and returns the result of super" do
          calls = 0

          SemanticLogger.stub(:reopen, -> { calls += 1 }) do
            assert_equal :daemonized, ForkStub.new(0).daemon
          end
          assert_equal 1, calls
        end

        it "records that the process is a daemon, before it reopens" do
          daemon_when_reopened = nil

          SemanticLogger.stub(:reopen, -> { daemon_when_reopened = SemanticLogger::CoreExt::Process.daemon? }) do
            ::Process.stub(:pid, ::Process.pid + 1) do
              refute_predicate SemanticLogger::CoreExt::Process, :daemon?

              ForkStub.new(0).daemon

              assert_predicate SemanticLogger::CoreExt::Process, :daemon?
            end
          end

          assert daemon_when_reopened
          refute_predicate SemanticLogger::CoreExt::Process, :daemon?, "a process forked from the daemon is not one"
        end

        it "records that the process is a daemon even when it does not reopen" do
          SemanticLogger.reopen_on_fork = false
          ::Process.stub(:pid, ::Process.pid + 2) do
            ForkStub.new(0).daemon

            assert_predicate SemanticLogger::CoreExt::Process, :daemon?
          end
        ensure
          SemanticLogger.reopen_on_fork = nil
        end
      end

      # Each of these wraps a method of a stand-in for `Process` without prepending, after the module is
      # installed on it, as an application can wrap `Process._fork` or `Process.daemon` after loading
      # Semantic Logger, so that the module's method is reached again while it passes a call on.
      describe "wrapped afterwards" do
        let(:calls) { [] }

        before { SemanticLogger.reopen_on_fork = false }
        after { SemanticLogger.reopen_on_fork = nil }

        # Returns a stand-in for `Process` with `_fork` and `daemon` of its own, as Ruby defines them,
        # which record their calls, and `before` prepended to it ahead of the module, as another library
        # can. Its `_fork` returns what `fork` does.
        def stand_in(before: nil, fork: -> { 0 })
          calls   = self.calls
          process = Module.new do
            define_singleton_method(:_fork) do
              calls << :_fork
              fork.call
            end
            define_singleton_method(:daemon) do |*args|
              calls << [:daemon, *args]
              :daemonized
            end
          end
          process.singleton_class.prepend(before) if before
          SemanticLogger::CoreExt::Process.prepend_to(process)
        end

        # Wraps the method `name` of `process` with an alias chain that records :app.
        def alias_chain(process, name)
          calls = self.calls
          process.singleton_class.class_eval do
            alias_method :"#{name}_before_app", name
            define_method(name) do |*args|
              calls << :app
              send(:"#{name}_before_app", *args)
            end
          end
        end

        # Returns a module whose `_fork` records :tracker and then forks once more from within the first
        # fork that returns a pid for which `nest` is true, as an after-fork callback of a library can.
        def forks_again(nest)
          calls = self.calls
          Module.new do
            define_method(:_fork) do
              calls << :tracker
              super().tap { |pid| _fork if nest.call(pid) && calls.count(:tracker) == 1 }
            end
          end
        end

        it "forks once through an alias chain" do
          process = stand_in
          alias_chain(process, :_fork)

          assert_equal 0, process._fork
          assert_equal %i[app _fork], calls
        end

        it "forks once after Minitest's stub of _fork is restored" do
          process = stand_in

          process.stub(:_fork, 12_345) do
            assert_equal 12_345, process._fork
          end

          assert_equal 0, process._fork
          assert_equal %i[_fork], calls
        end

        it "forks once through a Method captured and then called by a _fork of its own" do
          process  = stand_in
          original = process.method(:_fork)
          calls    = self.calls
          process.define_singleton_method(:_fork) do
            calls << :app
            original.call
          end

          assert_equal 0, process._fork
          assert_equal %i[app _fork], calls
        end

        it "passes the arguments of daemon on once through an alias chain" do
          process = stand_in
          alias_chain(process, :daemon)

          assert_equal :daemonized, process.daemon(true, false)
          assert_equal [:app, [:daemon, true, false]], calls
        end

        it "runs a module prepended before it was installed once" do
          process = stand_in(before: forks_again(->(_pid) { false }))
          alias_chain(process, :_fork)

          assert_equal 0, process._fork
          assert_equal %i[tracker app _fork], calls
        end

        it "passes a fork made in the child on through every method" do
          pids    = [10]
          # In the child, whose pid is another.
          child   = lambda do
            pids[0] += 1
            0
          end
          process = stand_in(before: forks_again(:zero?.to_proc), fork: child)
          alias_chain(process, :_fork)
          ::Process.stub(:pid, -> { pids[0] }) { process._fork }

          assert_equal({tracker: 2, app: 2, _fork: 2}, calls.tally)
        end

        it "passes a fork made meanwhile on through every method while _fork is not replaced" do
          process = stand_in(before: forks_again(:positive?.to_proc), fork: -> { 12_345 })
          process._fork

          assert_equal({tracker: 2, _fork: 2}, calls.tally)
        end
      end
    end

    describe "SemanticLogger.reopen_on_fork?" do
      it "is enabled by default" do
        assert_predicate SemanticLogger, :reopen_on_fork?
      end

      it "can be disabled" do
        SemanticLogger.reopen_on_fork = false

        refute_predicate SemanticLogger, :reopen_on_fork?
      ensure
        SemanticLogger.reopen_on_fork = nil
      end
    end

    describe "SemanticLogger.reopen" do
      it "reopens once per process and no-ops on a repeat call" do
        calls = 0
        SemanticLogger.instance_variable_set(:@reopened_pid, nil)

        SemanticLogger::Logger.processor.stub(:reopen, -> { calls += 1 }) do
          SemanticLogger.reopen
          SemanticLogger.reopen
        end

        assert_equal 1, calls
      end

      it "reopens again when forced" do
        calls = 0
        SemanticLogger.instance_variable_set(:@reopened_pid, nil)

        SemanticLogger::Logger.processor.stub(:reopen, -> { calls += 1 }) do
          SemanticLogger.reopen
          SemanticLogger.reopen(force: true)
        end

        assert_equal 2, calls
      end
    end

    describe "automatic reopen after a real fork" do
      it "reopens appenders in the child" do
        skip "fork not supported on this platform" unless Process.respond_to?(:fork) && Process.respond_to?(:_fork)

        marker = Tempfile.new("reopen_on_fork").path
        File.delete(marker)

        appender = SemanticLogger.add_appender(appender: ReopenRecorder.new(marker))
        begin
          pid = Process.fork do
            # The _fork hook should have already asked for the appenders to be reopened in this child.
            # In asynchronous mode the thread that writes the entries reopens them, ahead of a flush.
            SemanticLogger.flush
            exit!(0)
          end
          Process.wait(pid)

          assert_path_exists marker, "expected the appender to be reopened in the child"
        ensure
          SemanticLogger.remove_appender(appender)
          FileUtils.rm_f(marker)
        end
      end

      # In another Ruby, since a wrapper stays on Process for the rest of the process. Returns the
      # standard output of forking after `wrap`, its standard error, which can hold Ruby's warnings
      # about the wrapper, and the status of that Ruby.
      def fork_after(wrap)
        script = <<~RUBY
          require "minitest/mock"
          require "semantic_logger"
          $stdout.sync = true
          SemanticLogger.add_appender(appender: Class.new(SemanticLogger::Subscriber) {
            def log(_log) = true
            def reopen = puts("reopened")
          }.new)
          #{wrap}
          Process.wait(fork { SemanticLogger.flush; exit!(0) })
          puts "child exited \#{$?.exitstatus}"
        RUBY
        Open3.capture3(RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", script)
      end

      it "forks and reopens once after an alias chain wraps Process._fork" do
        skip "fork not supported on this platform" unless Process.respond_to?(:_fork)

        output, errors, status = fork_after(<<~RUBY)
          class << Process
            alias_method :_fork_before_app, :_fork
            def _fork = _fork_before_app
          end
        RUBY

        assert_predicate status, :success?, errors
        assert_equal "reopened\nchild exited 0\n", output, errors
      end

      it "forks and reopens once after Minitest's stub of Process._fork is restored" do
        skip "fork not supported on this platform" unless Process.respond_to?(:_fork)

        output, errors, status = fork_after("Process.stub(:_fork, nil) {}")

        assert_predicate status, :success?, errors
        assert_equal "reopened\nchild exited 0\n", output, errors
      end
    end
  end
end
