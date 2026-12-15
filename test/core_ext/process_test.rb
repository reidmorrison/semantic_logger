require_relative "../test_helper"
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

    # Stand-in for a process whose singleton class has the module prepended, as `Process`'s does,
    # so that wrapping `_fork` or `daemon` afterwards can be tested without forking or daemonizing.
    class ProcessStub
      def initialize(fork_result: 0)
        @fork_result = fork_result
      end

      def _fork = @fork_result

      def daemon(...) = :daemonized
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

      describe "when wrapped afterwards" do
        let(:extension) { SemanticLogger::CoreExt::Process }

        def process_stub(fork_result: 0)
          ProcessStub.new(fork_result: fork_result).tap do |process|
            process.singleton_class.prepend(extension)
          end
        end

        def wrap(process, name, wrapper)
          case wrapper
          when :alias_chain
            process.singleton_class.class_eval do
              alias_method :"#{name}_before_app", name
              define_method(name) do |*args, **kwargs, &block|
                __send__(:"#{name}_before_app", *args, **kwargs, &block)
              end
            end
          when :stub
            process.stub(name, nil) { nil }
          when :captured_method
            original = process.method(name)
            process.define_singleton_method(name) do |*args, **kwargs, &block|
              original.call(*args, **kwargs, &block)
            end
          end
        end

        %i[alias_chain stub captured_method].each do |wrapper|
          describe "with #{wrapper}" do
            it "does not recurse and reopens once in the child when _fork returns 0" do
              process = process_stub(fork_result: 0)
              wrap(process, :_fork, wrapper)
              calls = 0

              SemanticLogger.stub(:reopen, -> { calls += 1 }) do
                assert_equal 0, process._fork
              end

              assert_equal 1, calls
              assert_nil Thread.current[extension::FORK_DISPATCHING]
            end

            it "does not recurse and does not reopen in the parent when _fork returns the child pid" do
              process = process_stub(fork_result: 12_345)
              wrap(process, :_fork, wrapper)
              calls = 0

              SemanticLogger.stub(:reopen, -> { calls += 1 }) do
                assert_equal 12_345, process._fork
              end

              assert_equal 0, calls
              assert_nil Thread.current[extension::FORK_DISPATCHING]
            end

            it "does not recurse and reopens once when daemon runs" do
              process = process_stub(fork_result: 0)
              wrap(process, :daemon, wrapper)
              calls = 0

              SemanticLogger.stub(:reopen, -> { calls += 1 }) do
                assert_equal :daemonized, process.daemon
              end

              assert_equal 1, calls
              assert_nil Thread.current[extension::DAEMON_DISPATCHING]
            end
          end
        end

        def recording_hook
          Module.new do
            attr_reader :hook_calls

            def _fork
              (@hook_calls ||= []) << :_fork
              super
            end

            def daemon(...)
              (@hook_calls ||= []) << :daemon
              super
            end
          end
        end

        it "calls super into a module prepended before or after the module" do
          [true, false].each do |before|
            hook    = recording_hook
            process = ProcessStub.new
            process.singleton_class.prepend(hook) if before
            process.singleton_class.prepend(extension)
            process.singleton_class.prepend(hook) unless before

            SemanticLogger.stub(:reopen, nil) do
              assert_equal 0, process._fork
              assert_equal :daemonized, process.daemon
            end

            assert_equal %i[_fork daemon], process.hook_calls
          end
        end

        it "calls a module prepended before the module once through an alias chain" do
          hook    = recording_hook
          process = ProcessStub.new
          process.singleton_class.prepend(hook)
          process.singleton_class.prepend(extension)
          wrap(process, :_fork, :alias_chain)
          wrap(process, :daemon, :alias_chain)

          SemanticLogger.stub(:reopen, nil) do
            assert_equal 0, process._fork
            assert_equal :daemonized, process.daemon
          end

          assert_equal %i[_fork daemon], process.hook_calls
        end

        it "clears the dispatch flag when the method raises" do
          process = process_stub
          wrap(process, :_fork, :alias_chain)
          process.singleton_class.class_eval do
            alias_method :_fork_before_raise, :_fork_before_app
            define_method(:_fork_before_app) { raise "failed" }
          end

          assert_raises(RuntimeError) { process._fork }
          assert_nil Thread.current[extension::FORK_DISPATCHING]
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
    end
  end
end
