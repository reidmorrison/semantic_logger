require_relative "test_helper"
require_relative "signal_trap_helper"
require_relative "forked_child_helper"

# A named class used as a logger cache key in the ".[]" tests.
class CachedSample
  include SemanticLogger::Loggable
end

class SemanticLoggerTest < Minitest::Test
  describe SemanticLogger do
    let(:logger) { SemanticLogger["TestLogger"] }

    describe ".[]" do
      after do
        SemanticLogger.cache_loggers = false
      end

      it "returns a new instance for a string" do
        refute_same SemanticLogger["MyClass"], SemanticLogger["MyClass"]
      end

      it "returns a new instance for a class when caching is disabled" do
        refute_predicate SemanticLogger, :cache_loggers?
        refute_same SemanticLogger[CachedSample], SemanticLogger[CachedSample]
      end

      describe "with caching enabled" do
        before do
          SemanticLogger.cache_loggers = true
        end

        it "returns the same instance for a class" do
          assert_same SemanticLogger[CachedSample], SemanticLogger[CachedSample]
        end

        it "still returns a new instance for a string" do
          refute_same SemanticLogger["MyClass"], SemanticLogger["MyClass"]
        end

        it "does not cache anonymous classes" do
          anonymous = Class.new

          refute_same SemanticLogger[anonymous], SemanticLogger[anonymous]
        end

        it "shares level changes across holders of the cached logger" do
          one = SemanticLogger[CachedSample]
          two = SemanticLogger[CachedSample]
          one.level = :trace

          assert_equal :trace, two.level
        ensure
          one&.level = nil
        end

        it "builds fresh instances after the cache is cleared" do
          first = SemanticLogger[CachedSample]
          SemanticLogger.clear_logger_cache

          refute_same first, SemanticLogger[CachedSample]
        end

        it "shares the cached logger with the Loggable mixin" do
          CachedSample.instance_variable_set(:@semantic_logger, nil)

          assert_same SemanticLogger[CachedSample], CachedSample.logger
        ensure
          CachedSample.instance_variable_set(:@semantic_logger, nil)
        end

        describe "in a signal trap, where adding to the cache would lock a Mutex" do
          include SignalTrapHelper

          it "returns a logger, which is cached by the time the trap returns" do
            SemanticLogger.clear_logger_cache
            logger = in_signal_trap { SemanticLogger[CachedSample] }

            assert_instance_of SemanticLogger::Logger, logger
            assert_same logger, SemanticLogger[CachedSample]
          end

          it "returns the logger already cached" do
            cached = SemanticLogger[CachedSample]

            in_trap = in_signal_trap { SemanticLogger[CachedSample] }

            assert_same cached, in_trap
          end
        end
      end

      it "clears the cache and returns fresh instances after disabling" do
        SemanticLogger.cache_loggers = true
        cached = SemanticLogger[CachedSample]
        SemanticLogger.cache_loggers = false

        refute_same cached, SemanticLogger[CachedSample]
      end
    end

    describe ".add_appender" do
      before do
        @appender = nil
      end

      after do
        SemanticLogger.remove_appender(@appender)
        FileUtils.rm_f("sample.log")
      end

      it "adds file appender" do
        @appender = SemanticLogger.add_appender(file_name: "sample.log")

        assert_kind_of SemanticLogger::Appender::File, @appender
        assert_includes SemanticLogger.appenders, @appender
        assert_kind_of SemanticLogger::Formatters::Default, @appender.formatter
      end
    end

    describe ".remove_appender" do
      # Records what happens to it, in order, and, once released, finishes writing each log message.
      let(:appender_class) do
        Class.new(SemanticLogger::Subscriber) do
          attr_reader :events, :writing, :release

          def initialize(...)
            super
            @events  = Queue.new
            @writing = Queue.new
            @release = Queue.new
          end

          def log(log)
            writing << log.message
            release.pop(timeout: 5)
            events << :written
          end

          def close
            events << :closed
            :closed
          end

          def recorded = Array.new(events.size) { events.pop }
        end
      end

      # Only the log messages of these tests, not those of the test reporter.
      let(:filter) { /\ARemoveAppenderTest\z/ }
      let(:appender) { appender_class.new(filter: filter) }
      let(:logger) { SemanticLogger["RemoveAppenderTest"] }

      after do
        appender.release << true
        SemanticLogger.remove_appender(appender) if SemanticLogger.appenders.include?(appender)
        SemanticLogger::Logger.clear_subscribers
        # Writes what this test logged, so that it cannot reach the appender of the next test.
        SemanticLogger.flush
      end

      it "waits for the log message being written to the appender before closing it" do
        SemanticLogger.add_appender(appender: appender)
        writer = Thread.new { logger.info("in flight") }

        assert_equal "in flight", appender.writing.pop(timeout: 5)

        remover = Thread.new { SemanticLogger.remove_appender(appender) }
        # Without waiting, it would close the appender before the release below.
        Thread.pass until %w[sleep].include?(remover.status) || !remover.alive?
        sleep 0.1
        appender.release << true

        assert remover.join(5), "remove_appender did not return"
        writer.join(5)

        assert_equal %i[written closed], appender.recorded
        refute_includes SemanticLogger.appenders, appender
      end

      it "returns the result of closing the appender" do
        appender.release << true
        SemanticLogger.add_appender(appender: appender)

        assert_equal :closed, SemanticLogger.remove_appender(appender)
      end

      it "closes an appender that removes itself as it writes, without waiting for itself" do
        remover = Class.new(appender_class) do
          def log(log)
            super
            SemanticLogger.remove_appender(self)
          end
        end.new(filter: filter)
        remover.release << true
        SemanticLogger.add_appender(appender: remover)
        logged = Thread.new do
          logger.info("remove me")
          SemanticLogger.flush
        end

        assert logged.join(5), "the appender waited for its own thread"
        assert_equal %i[written closed], remover.recorded
        refute_includes SemanticLogger.appenders, remover
      end

      it "removes an appender from an on_log subscriber" do
        appender.release << true
        SemanticLogger.add_appender(appender: appender)
        SemanticLogger.on_log { |log| SemanticLogger.remove_appender(appender) if log.message == "remove it" }
        logged = Thread.new { logger.info("remove it") }

        assert logged.join(5), "remove_appender did not return"
        assert_equal [:closed], appender.recorded
        refute_includes SemanticLogger.appenders, appender
      end
    end

    # As an appender added with async: true writes, on its worker thread, which the thread that writes to
    # every appender may be waiting for.
    describe "called on the worker thread of an appender added with async: true" do
      # Runs the block given to #on_write as it writes a log message of these tests.
      let(:caller_class) do
        Class.new(SemanticLogger::Subscriber) do
          def on_write(&block)
            @on_write = block
          end

          def log(_log)
            @on_write&.call
            true
          end
        end
      end

      let(:caller_appender) { caller_class.new(filter: /\AOnAppenderThreadTest\z/) }
      let(:results) { Queue.new }
      let(:internal_logger) { SemanticLogger::Test::CaptureLogEvents.new }

      before do
        SemanticLogger::Logger.processor.appenders.logger = internal_logger
        # Created here, since a let is not thread-safe: the appender's worker thread and the test
        # could otherwise each create a Queue of their own on first use.
        results
      end

      after do
        # Follow the internal logger again.
        SemanticLogger::Logger.processor.appenders.logger = nil
        # Should the call wait forever, its thread is ended, so that the processor's thread no longer
        # waits for it, and the tests that follow do not wait either.
        @caller.processor.instance_variable_get(:@thread)&.kill&.join
        [@caller, @removed].each { |appender| SemanticLogger.remove_appender(appender) }
      end

      it "removes another appender, without waiting forever, and closes it" do
        closed   = Queue.new
        @removed = SemanticLogger.add_appender(io: StringIO.new)
        @removed.define_singleton_method(:close) { closed << true }
        caller_appender.on_write { results << SemanticLogger.remove_appender(@removed) }
        @caller = SemanticLogger.add_appender(appender: caller_appender, async: true)
        SemanticLogger["OnAppenderThreadTest"].info("remove now")

        assert results.pop(timeout: 5), "remove_appender did not return"
        SemanticLogger.flush

        refute_includes SemanticLogger.appenders, @removed
        assert closed.pop(timeout: 5), "the appender was not closed"
      end

      it "removes itself, then flushes, without waiting forever" do
        caller_appender.on_write do
          SemanticLogger.remove_appender(@caller)
          # Gives the processor's thread time to start closing the appender.
          sleep 0.1
          results << [SemanticLogger.flush]
        end
        @caller = SemanticLogger.add_appender(appender: caller_appender, async: true)
        SemanticLogger["OnAppenderThreadTest"].info("remove me")

        refute_nil results.pop(timeout: 5), "SemanticLogger.flush did not return"
        flushing = Thread.new { SemanticLogger.flush }

        assert flushing.join(5), "SemanticLogger.flush no longer returns"
        refute_includes SemanticLogger.appenders, @caller
      end

      it "flushes, returning without waiting forever" do
        caller_appender.on_write { results << [SemanticLogger.flush] }
        @caller = SemanticLogger.add_appender(appender: caller_appender, async: true)
        SemanticLogger["OnAppenderThreadTest"].info("flush now")

        refute_nil results.pop(timeout: 5), "SemanticLogger.flush did not return"
      end
    end

    describe ".remove_appender in a forked child" do
      include ForkedChildHelper

      # Holds a connection built in the process it names, such as a TLS connection. Its #reopen is
      # fork-aware: in a forked child, it forgets the connection the parent built, without closing
      # it, and builds its own. Its #close is not: it closes whatever connection it holds.
      let(:fork_aware_class) do
        Class.new(SemanticLogger::Subscriber) do
          attr_reader :connection, :closed

          def initialize(...)
            super
            @connection = "built by #{Process.pid}"
          end

          def log(_log) = true

          def batch(_logs) = true

          def reopen
            @connection = "built by #{Process.pid}" unless @connection == "built by #{Process.pid}"
          end

          def close
            @closed     = @connection
            @connection = nil
          end
        end
      end

      # In a forked child, its #reopen waits until released, so that the processor's worker thread is
      # still reopening the appenders when the child removes another one.
      let(:gate_class) do
        Class.new(SemanticLogger::Subscriber) do
          attr_reader :gate

          def initialize(...)
            super
            @parent = Process.pid
            @gate   = Queue.new
          end

          def log(_log) = true

          def reopen
            gate.pop(timeout: 5) unless Process.pid == @parent
          end
        end
      end

      # Only a processor with a worker thread reopens on that thread, after the fork, so only it has
      # a reopen pending; the synchronous one reopens in the fork itself, so it needs no gate, and
      # would wait for it there.
      let(:gate) do
        next unless SemanticLogger::Logger.processor.is_a?(SemanticLogger::Processor)

        SemanticLogger.add_appender(appender: gate_class.new)
      end
      let(:fork_aware) { fork_aware_class.new }

      before do
        skip "fork is not supported" unless Process.respond_to?(:fork) && Process.respond_to?(:_fork)
      end

      after do
        [@added, gate].each { |appender| SemanticLogger.remove_appender(appender) }
      end

      # Removes the appender in a forked child, while the processor's worker thread is still reopening
      # the appenders, and returns the connection that its #close closed there.
      def remove_in_child(added)
        gate
        in_forked_child do
          remover = Thread.new { SemanticLogger.remove_appender(added) }
          Thread.pass until %w[sleep].include?(remover.status) || !remover.alive?
          sleep 0.1
          gate&.gate&.push(true)

          assert remover.join(5), "remove_appender did not return"
          refute_includes SemanticLogger.appenders, added
          assert_equal "built by #{Process.pid}", fork_aware.closed, "it should close only what the child built"
          ""
        end
      end

      it "reopens the appender before closing it, so that it closes only what the child built" do
        @added = SemanticLogger.add_appender(appender: fork_aware)
        remove_in_child(@added)

        assert_equal "built by #{Process.pid}", fork_aware.connection, "the parent keeps its connection"
      end

      it "reopens an appender added with async: true before closing it" do
        @added = SemanticLogger.add_appender(appender: fork_aware, async: true)
        remove_in_child(@added)

        assert_equal "built by #{Process.pid}", fork_aware.connection, "the parent keeps its connection"
      end

      it "reopens an appender added in batches before closing it" do
        @added = SemanticLogger.add_appender(appender: fork_aware, batch: true)
        remove_in_child(@added)

        assert_equal "built by #{Process.pid}", fork_aware.connection, "the parent keeps its connection"
      end
    end

    describe ".tagged" do
      it "adds one tag" do
        events = semantic_logger_events do
          SemanticLogger.tagged("12345", "DJHSFK") do
            logger.info("Hello World")
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message: "Hello World",
          tags:    %w[12345 DJHSFK]
        )
      end

      it "add embedded tags" do
        events = semantic_logger_events do
          SemanticLogger.tagged("First Level", "tags") do
            SemanticLogger.tagged("Second Level") do
              logger.info("Hello World")
            end
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message: "Hello World",
          tags:    ["First Level", "tags", "Second Level"]
        )
      end

      it "adds named tags" do
        events = semantic_logger_events do
          SemanticLogger.tagged(level1: 1) do
            assert_equal({level1: 1}, SemanticLogger.named_tags)
            SemanticLogger.tagged(level2: 2, more: "data") do
              assert_equal({level1: 1, level2: 2, more: "data"}, SemanticLogger.named_tags)
              SemanticLogger.tagged(level3: 3) do
                assert_equal({level1: 1, level2: 2, more: "data", level3: 3}, SemanticLogger.named_tags)
                logger.info("Hello World")
              end
            end
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message:    "Hello World",
          named_tags: {level1: 1, level2: 2, more: "data", level3: 3}
        )
      end
    end

    describe ".named_tags" do
      it "named tags in creation order" do
        SemanticLogger.named_tagged(level1: 1) do
          assert_equal({level1: 1}, SemanticLogger.named_tags)
          SemanticLogger.named_tagged(level2: 2, more: "data") do
            assert_equal({level1: 1, level2: 2, more: "data"}, SemanticLogger.named_tags)
            SemanticLogger.named_tagged(level3: 3) do
              assert_equal({level1: 1, level2: 2, more: "data", level3: 3}, SemanticLogger.named_tags)
            end
          end
        end
      end
    end

    describe ".named_tagged" do
      it "logs named tags in creation order" do
        events = semantic_logger_events do
          SemanticLogger.named_tagged(level1: 1) do
            SemanticLogger.named_tagged(level2: 2, more: "data") do
              SemanticLogger.named_tagged(level3: 3) do
                logger.info("Hello World")
              end
            end
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message:    "Hello World",
          named_tags: {level1: 1, level2: 2, more: "data", level3: 3}
        )
      end
    end

    describe ".fast_tag" do
      it "add string tag to log entries" do
        events = semantic_logger_events do
          logger.fast_tag("12345") do
            logger.info("Hello World")
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message: "Hello World",
          tags:    %w[12345]
        )
      end
    end

    describe ".default_level" do
      it "uses global default log level" do
        # Uses global default level since logger does not have one set
        SemanticLogger.stub(:default_level, :warn) do
          assert_equal :warn, logger.level
        end
      end

      it "logger retains explicit log level" do
        # Retains the explicit log level even when global log level is different
        logger.level = :trace

        SemanticLogger.stub(:default_level, :warn) do
          assert_equal :trace, logger.level
        end
      end

      describe "=" do
        before { @default_level = SemanticLogger.default_level }
        after { SemanticLogger.default_level = @default_level }

        it "stores a String or Ruby Logger level as its Symbol" do
          SemanticLogger.default_level = "WARN"

          assert_equal :warn, SemanticLogger.default_level
          assert_equal :warn, logger.level

          SemanticLogger.default_level = ::Logger::ERROR

          assert_equal :error, SemanticLogger.default_level
        end

        it "raises ArgumentError for nil or an unknown level, leaving the default level unchanged" do
          SemanticLogger.default_level = :warn

          assert_raises(ArgumentError) { SemanticLogger.default_level = nil }
          assert_raises(ArgumentError) { SemanticLogger.default_level = :bogus }
          assert_equal :warn, SemanticLogger.default_level
          assert_equal :warn, logger.level
          assert_equal 3, SemanticLogger.default_level_index
        end
      end
    end

    describe ".silence" do
      it "not log at a level below the default silence level" do
        events = semantic_logger_events(silence: false) do
          SemanticLogger.stub(:default_level, :info) do
            SemanticLogger.silence do
              logger.fatal("fatal")
              logger.error("error")
              logger.warn("warn")
              logger.info("info")
              logger.debug("debug")
              logger.trace("trace")
            end
          end
        end

        assert_equal %w[fatal error], events.map(&:message)
      end

      it "not log at a level below a specific silence level" do
        events = semantic_logger_events(silence: false) do
          SemanticLogger.stub(:default_level, :info) do
            SemanticLogger.silence(:info) do
              logger.fatal("fatal")
              logger.error("error")
              logger.warn("warn")
              logger.info("info")
              logger.debug("debug")
              logger.trace("trace")
            end
          end
        end

        assert_equal %w[fatal error warn info], events.map(&:message)
      end

      # it "default silence level is :error, so should log everything else" do
      it "silencer is ignored when logger has an explicit log level" do
        logger.level = :trace
        events       = semantic_logger_events(silence: false) do
          SemanticLogger.silence(:debug) do
            logger.fatal("fatal")
            logger.error("error")
            logger.warn("warn")
            logger.info("info")
            logger.debug("debug")
            logger.trace("trace")
          end
        end

        assert_equal %w[fatal error warn info debug trace], events.map(&:message)
      end

      it "log at a silence level below the default level" do
        events = semantic_logger_events(silence: false) do
          SemanticLogger.stub(:default_level, :info) do
            assert_equal :info, logger.level
            logger.silence(:debug) do
              logger.debug("hello world")
            end
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message: "hello world",
          level:   :debug
        )
      end
    end

    describe ".flush, .close, and .reopen" do
      it "delegate to the processor" do
        mock = Minitest::Mock.new
        mock.expect(:flush, nil)
        mock.expect(:close, nil)
        mock.expect(:reopen, nil)
        # On Ruby 4.0, the flush first asks whether this thread is inside the processor (see
        # RactorReceiver.flush).
        def mock.current_thread_inside? = false

        # Clear the per-process reopen guard so reopen is not skipped.
        SemanticLogger.instance_variable_set(:@reopened_pid, nil)

        SemanticLogger::Logger.stub(:processor, mock) do
          SemanticLogger.flush
          SemanticLogger.close
          SemanticLogger.reopen
        end

        mock.verify
      end

      it "tells the appenders and the metrics collector that the process exits, while it flushes with exiting: true" do
        calls     = []
        appenders = SemanticLogger.appenders
        collector = SemanticLogger::Metric.collector
        appenders.writer.stub(:process_exiting=, ->(exiting) { calls << [:appenders, exiting] }) do
          collector.stub(:process_exiting=, ->(exiting) { calls << [:collector, exiting] }) do
            SemanticLogger::Logger.processor.stub(:flush, -> { calls << :flush }) do
              SemanticLogger.flush(exiting: true)
            end
          end
        end

        assert_equal [[:appenders, true], [:collector, true], :flush, [:collector, false], [:appenders, false]], calls
      end

      describe "overlapping flushes with exiting: true" do
        include SignalTrapHelper
        include ForkedChildHelper

        let(:told) { Queue.new }

        # Runs the block while another thread is inside a flush with exiting: true, which ends once the
        # block has returned, with the appenders' process_exiting= recorded in told.
        def while_another_runs
          started = Queue.new
          finish  = Queue.new
          SemanticLogger.appenders.writer.stub(:process_exiting=, ->(exiting) { told << exiting }) do
            other = Thread.new { SemanticLogger::ProcessExiting.during { started << true and finish.pop } }
            started.pop
            begin
              yield(-> { finish << true and other.join })
            ensure
              finish << true
              other.join
            end
          end
        end

        def told_so_far = Array.new(told.size) { told.pop }

        it "tells the appenders once, whichever ends first" do
          while_another_runs do |end_other|
            SemanticLogger::ProcessExiting.during do
              end_other.call

              assert_equal [true], told_so_far, "the first to end should leave them exiting while another runs"
            end

            assert_equal [false], told_so_far
          end

          while_another_runs do |end_other|
            SemanticLogger::ProcessExiting.during { nil }

            assert_equal [true], told_so_far
            end_other.call

            assert_equal [false], told_so_far
          end
        end

        it "leaves the appenders exiting when a signal trap flushes with exiting: true while another runs" do
          while_another_runs do
            in_signal_trap { SemanticLogger::ProcessExiting.during { nil } }

            assert_equal [true], told_so_far
          end
        end

        it "leaves the appenders exiting when a signal trap flushes with exiting: true while they are told" do
          trapped = false
          tell    = lambda do |exiting|
            told << exiting
            unless trapped
              trapped = true
              in_signal_trap { SemanticLogger::ProcessExiting.during { told << :trap } }
            end
          end
          SemanticLogger.appenders.writer.stub(:process_exiting=, tell) do
            SemanticLogger::ProcessExiting.during { told << :flush }
          end

          assert_equal [true, :trap, :flush, false], told_so_far
        end

        it "counts the flush no longer when telling the appenders raises" do
          SemanticLogger.appenders.writer.stub(:process_exiting=, ->(_exiting) { raise Interrupt }) do
            assert_raises(Interrupt) { SemanticLogger::ProcessExiting.during { flunk "should not run" } }
          end

          assert_equal 0, SemanticLogger::ProcessExiting.send(:running)
        end

        it "leaves an outer flush exiting in the metrics collector when telling the appenders raises" do
          collector = SemanticLogger::Metric.collector
          collector.process_exiting = true

          SemanticLogger.appenders.writer.stub(:process_exiting=, ->(_exiting) { raise Interrupt }) do
            assert_raises(Interrupt) { SemanticLogger::ProcessExiting.during { flunk "should not run" } }
          end

          assert collector.send(:exiting?), "the outer flush should still be exiting"
        ensure
          collector&.process_exiting = false
        end

        it "tells the appenders in a child forked while another runs" do
          while_another_runs do
            told_so_far
            in_forked_child do
              SemanticLogger::ProcessExiting.during { nil }

              assert_equal [true, false], told_so_far
              ""
            end
          end
        end
      end

      it "tells them again that the process no longer exits when the flush with exiting: true raises" do
        calls     = []
        appenders = SemanticLogger.appenders
        collector = SemanticLogger::Metric.collector
        appenders.writer.stub(:process_exiting=, ->(exiting) { calls << [:appenders, exiting] }) do
          collector.stub(:process_exiting=, ->(exiting) { calls << [:collector, exiting] }) do
            # Whichever way the flush goes: through RactorReceiver's receiving thread, once a Ractor
            # has logged, which reports a failed processor flush rather than raising it, or straight
            # to the processor.
            collector.stub(:flushing, ->(&_block) { raise IOError }) do
              assert_raises(IOError) { SemanticLogger.flush(exiting: true) }
            end
          end
        end

        assert_equal [[:collector, false], [:appenders, false]], calls.last(2)
      end
    end

    # Runs the script in another Ruby, with this Semantic Logger, and returns what it printed, or fails
    # once it has not exited within 20 seconds. Its output is read as it is printed, so that it cannot
    # fill the pipe and block.
    def run_ruby(script)
      reader, writer = IO.pipe
      pid            = Process.spawn(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script,
                                     out: writer, err: writer)
      writer.close
      output = Thread.new { reader.read }
      waiter = Process.detach(pid)
      unless waiter.join(20)
        Process.kill("KILL", pid)

        flunk "the process should exit within 20 seconds"
      end

      assert_predicate waiter.value, :success?, output.value
      output.value
    ensure
      # Once the process has exited, the pipe is at its end.
      output&.join(5)
      reader&.close
    end

    # Semantic Logger flushes the appenders in an at_exit hook, so these exit another Ruby.
    describe "the flush at exit" do
      # Logs 30 entries to an appender added with async: true, whose destination is down, and to
      # another, then exits once the worker thread of the first backs off, holding its first entry,
      # its queue is full, and the thread that writes to every appender waits for room on it. Its
      # back-off is 31 seconds, longer than the test waits. Prints what happened at exit, as JSON,
      # from a hook that runs after Semantic Logger's.
      let(:script) do
        <<~RUBY
          require "json"
          state = {}
          at_exit do
            puts JSON.generate(
              seconds:             Process.clock_gettime(Process::CLOCK_MONOTONIC) - state[:exiting_at],
              attempts_after_exit: state[:down].attempts.size - state[:attempts_before_exit],
              failed:              state[:proxy].failed_count,
              written:             state[:healthy].events.size
            )
          end
          require "semantic_logger"
          require "semantic_logger/test/capture_log_events"

          class Down < SemanticLogger::Subscriber
            def attempts = @attempts ||= Queue.new

            def log(_log)
              attempts << true
              raise IOError, "destination unavailable"
            end

            def wrote_nothing?(_exception) = true
          end

          state[:down]        = Down.new
          state[:down].logger = SemanticLogger::Test::CaptureLogEvents.new
          state[:proxy]       = SemanticLogger.add_appender(appender: state[:down], async: true, max_queue_size: 2)
          state[:healthy]     = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger.add_appender(appender: state[:healthy], async: true)
          state[:proxy].processor.instance_variable_get(:@backoff).instance_variable_set(:@retry_count, 30)

          30.times { |i| SemanticLogger["Exit"].info("entry \#{i}") }
          deadline = Time.now + 10
          Thread.pass until (state[:proxy].processor.retry_count == 31 && state[:proxy].queue.num_waiting == 1) ||
                            Time.now > deadline
          raise "the appender should be backing off, with the main worker waiting" unless state[:proxy].queue.num_waiting == 1

          state[:attempts_before_exit] = state[:down].attempts.size
          state[:exiting_at]           = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          exit
        RUBY
      end

      it "writes the queued entries and the metrics when a block of observe_metrics raises or exits" do
        {"raise(Class.new(Exception))" => "#<Class:", "exit(3)" => "SystemExit"}.each_pair do |failure, name|
          output = run_ruby(<<~RUBY)
            require "semantic_logger"
            SemanticLogger.add_appender(io: $stdout, formatter: :json)
            SemanticLogger.add_appender(metric: :summary)
            SemanticLogger["Pool"].observe_metrics { #{failure} }
            SemanticLogger["Pool"].increment("pool.reads")
            500.times { |i| SemanticLogger["Exit"].info("entry \#{i}") }
          RUBY

          assert_equal 500, output.scan(/"message":"entry \d+"/).size, failure
          assert_includes output, '"message":"pool.reads"'
          assert_match(/The observe_metrics block of Pool .* raised #{Regexp.escape(name)}/, output)
        end
      end

      it "is what flush(exiting: true) does, in a process that ends with exit!" do
        output = run_ruby(<<~RUBY)
          require "semantic_logger"
          SemanticLogger.add_appender(io: $stdout, formatter: :json)
          SemanticLogger.add_appender(metric: :summary)
          SemanticLogger["Pool"].observe_metrics { raise(Class.new(Exception)) }
          SemanticLogger["Pool"].increment("pool.reads")
          500.times { |i| SemanticLogger["Exit"].info("entry \#{i}") }
          SemanticLogger.flush(exiting: true)
          exit!(0)
        RUBY

        assert_equal 500, output.scan(/"message":"entry \d+"/).size
        assert_includes output, '"message":"pool.reads"'
        assert_match(/The observe_metrics block of Pool .* raised #<Class:/, output)
      end

      it "exits within seconds during an outage, discarding the queued entries after one more write fails" do
        result = JSON.parse(run_ruby(script).lines.last, symbolize_names: true)

        assert_operator result[:seconds], :<, 5
        assert_equal 1, result[:attempts_after_exit], "only the entry held should be written again"
        assert_equal 30, result[:failed]
        assert_equal 30, result[:written], "the other appender should write every entry"
      end

      # Logs 30 entries to a plain :http appender, without a queue of its own, whose server accepts
      # connections but never answers, and to another appender, then exits once the first request is
      # in flight. Each request would wait out the read_timeout of 1 second, so 30 seconds in all.
      # Prints what happened at exit, as JSON, from a hook that runs after Semantic Logger's.
      let(:synchronous_script) do
        <<~RUBY
          require "json"
          require "socket"
          state = {}
          at_exit do
            puts JSON.generate(
              seconds:  Process.clock_gettime(Process::CLOCK_MONOTONIC) - state[:exiting_at],
              requests: state[:requests].size,
              written:  state[:healthy].events.size,
              reports:  state[:internal].events.map(&:message)
            )
          end
          require "semantic_logger"
          require "semantic_logger/test/capture_log_events"

          # Accepts connections, and reads the requests, without ever answering one.
          server           = TCPServer.new("127.0.0.1", 0)
          state[:requests] = Queue.new
          Thread.new do
            loop do
              client = server.accept
              Thread.new(client) do |socket|
                loop { state[:requests] << true if socket.readpartial(65_536).include?("POST ") }
              rescue IOError, SystemCallError
                nil
              end
            end
          end

          state[:internal]                = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger.appenders.logger = state[:internal]
          SemanticLogger.add_appender(appender: :http, url: "http://127.0.0.1:\#{server.addr[1]}/log", read_timeout: 1)
          state[:healthy] = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger.add_appender(appender: state[:healthy])

          30.times { |i| SemanticLogger["Exit"].info("entry \#{i}") }
          deadline = Time.now + 10
          sleep(0.01) until !state[:requests].empty? || Time.now > deadline
          raise "the first request should be in flight" if state[:requests].empty?

          state[:exiting_at] = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          exit
        RUBY
      end

      it "exits within seconds during an outage of an appender without a queue of its own, skipping it once it fails" do
        result = JSON.parse(run_ruby(synchronous_script).lines.last, symbolize_names: true)

        assert_operator result[:seconds], :<, 5
        assert_equal 1, result[:requests], "no request should be sent after the one that failed"
        assert_equal 30, result[:written], "the other appender should write every entry"
        assert_includes result[:reports],
                        "Discarded 29 log message(s) during the flush at exit, after the destination failed, " \
                        "for appender: SemanticLogger::Appender::Http"
      end
    end

    # The first log call of a process builds the processor, and its internal logger, so these log in
    # another Ruby.
    describe "the first log call of a process, made in a signal trap" do
      # Returns a script that runs the supplied code, then logs for the first time in a signal trap,
      # then adds an appender, and prints what happened, as JSON.
      def script(before_trap = "")
        <<~RUBY
          require "json"
          require "semantic_logger"
          #{before_trap}
          result = nil
          Signal.trap("USR1") do
            SemanticLogger["Trap"].info("First entry")
            result = "logged"
          rescue StandardError => e
            result = "\#{e.class}: \#{e.message}"
          end
          Process.kill("USR1", Process.pid)
          deadline = Time.now + 5
          sleep(0.01) until result || Time.now > deadline
          SemanticLogger.flush
          processed = SemanticLogger.stats[:processed]

          require "semantic_logger/test/capture_log_events"
          events = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger.add_appender(appender: events)
          SemanticLogger["Trap"].info("After the trap")
          SemanticLogger.flush
          puts JSON.generate(result: result, processed: processed, written: events.events.map(&:message))
        RUBY
      end

      it "logs, rather than raise building the processor" do
        result = JSON.parse(run_ruby(script).lines.last, symbolize_names: true)

        assert_equal "logged", result[:result]
        assert_equal 1, result[:processed], "the entry should have reached the processor"
        assert_equal ["After the trap"], result[:written]
      end

      it "reports an on_log subscriber that raises, rather than raise writing the report" do
        output = run_ruby(script('SemanticLogger.on_log { |_log| raise "subscriber failed" }'))
        result = JSON.parse(output.lines.last, symbolize_names: true)

        assert_equal "logged", result[:result]
        assert_includes output, "Exception calling :on_log subscriber"
      end
    end

    describe ".sync! and .sync?" do
      it "switches the global processor to a SyncProcessor" do
        original = SemanticLogger::Logger.instance_variable_get(:@processor)
        begin
          SemanticLogger.sync!

          assert_predicate SemanticLogger, :sync?
          assert_kind_of SemanticLogger::SyncProcessor, SemanticLogger::Logger.processor
          # The appenders are carried over to the synchronous processor.
          assert_same original.appenders, SemanticLogger::Logger.processor.appenders if original
        ensure
          SemanticLogger::Logger.instance_variable_set(:@processor, original)
        end
      end
    end

    describe ".on_log" do
      after do
        # Clear on_log subscribers
        SemanticLogger::Logger.clear_subscribers
      end

      it "registers a log listener" do
        SemanticLogger.on_log do |log|
          log.set_context(:custom_info, "test")
        end

        events = semantic_logger_events do
          SemanticLogger.stub(:default_level, :info) do
            assert_equal :info, logger.level
            SemanticLogger.silence(:debug) do
              logger.debug("hello world")
            end
          end
        end

        assert_equal 1, events.size
        assert_semantic_logger_event(
          events.first,
          message: "hello world",
          context: {custom_info: "test"}
        )
      end

      it "reports an exception raised by a listener in sync mode, and still logs the entry" do
        internal  = InMemoryAppender.new
        appender  = InMemoryAppender.new
        processor = SemanticLogger::SyncProcessor.new(SemanticLogger::Appenders.new(internal).tap { |a| a << appender })
        SemanticLogger.on_log { |_log| raise(ArgumentError, "listener failed") }

        SemanticLogger::Logger.stub(:processor, processor) do
          logger.info("hello world")
        end

        assert_equal "hello world", appender.message.message
        assert_equal "Exception calling :on_log subscriber", internal.message.message
        assert_kind_of ArgumentError, internal.message.exception
      end
    end

    describe ".host=" do
      it "overrides and returns the host" do
        original = SemanticLogger.host
        begin
          SemanticLogger.host = "my-host"

          assert_equal "my-host", SemanticLogger.host
        ensure
          SemanticLogger.host = original
        end
      end
    end

    describe ".application=" do
      it "overrides and returns the application" do
        original = SemanticLogger.application
        begin
          SemanticLogger.application = "My App"

          assert_equal "My App", SemanticLogger.application
        ensure
          SemanticLogger.application = original
        end
      end
    end

    describe ".environment=" do
      it "overrides and returns the environment" do
        original = SemanticLogger.environment
        begin
          SemanticLogger.environment = "staging"

          assert_equal "staging", SemanticLogger.environment
        ensure
          SemanticLogger.environment = original
        end
      end
    end

    describe ".backtrace_cleaner=" do
      after { SemanticLogger.backtrace_cleaner = nil }

      it "is nil by default" do
        assert_nil SemanticLogger.backtrace_cleaner
      end

      it "accepts an object that responds to #clean, or a Proc" do
        cleaner = Object.new
        def cleaner.clean(lines) = lines
        SemanticLogger.backtrace_cleaner = cleaner

        assert_same cleaner, SemanticLogger.backtrace_cleaner

        cleaner = ->(lines) { lines }
        SemanticLogger.backtrace_cleaner = cleaner

        assert_same cleaner, SemanticLogger.backtrace_cleaner
      end

      it "accepts a cleaner that does not define #nil?, such as a mock" do
        cleaner = Minitest::Mock.new.expect(:clean, [], [Array])
        SemanticLogger.backtrace_cleaner = cleaner

        assert_equal cleaner.__id__, SemanticLogger.backtrace_cleaner.__id__
      end

      it "accepts nil to stop cleaning backtraces" do
        SemanticLogger.backtrace_cleaner = ->(lines) { lines }
        SemanticLogger.backtrace_cleaner = nil

        assert_nil SemanticLogger.backtrace_cleaner
      end

      it "rejects a value that cannot clean a backtrace" do
        [true, "rails", :clean].each do |value|
          assert_raises(ArgumentError, value.inspect) { SemanticLogger.backtrace_cleaner = value }
        end
        assert_nil SemanticLogger.backtrace_cleaner
      end
    end

    describe ".safe_dimension_keys=" do
      after { SemanticLogger.safe_dimension_keys = [] }

      it "holds the keys as frozen Strings, once each, always with error.type" do
        assert_equal ["error.type"], SemanticLogger.safe_dimension_keys
        SemanticLogger.safe_dimension_keys |= [:"http.route", "http.route", +"url.scheme"]

        assert_equal %w[error.type http.route url.scheme], SemanticLogger.safe_dimension_keys
        assert_predicate SemanticLogger.safe_dimension_keys, :frozen?
        assert(SemanticLogger.safe_dimension_keys.all?(&:frozen?))
        SemanticLogger.safe_dimension_keys = []

        assert_equal ["error.type"], SemanticLogger.safe_dimension_keys
      end

      it "raises ArgumentError for a key that is not a String or Symbol" do
        error = assert_raises(ArgumentError) { SemanticLogger.safe_dimension_keys = [/route/] }

        assert_includes error.message, "String or Symbol"
      end
    end

    describe ".sensitive_keys=" do
      after { SemanticLogger.sensitive_keys = nil }

      it "is nil by default, with no redactor" do
        assert_nil SemanticLogger.sensitive_keys
        assert_nil SemanticLogger.redactor
      end

      it "returns the sensitive keys as supplied, and builds a redactor for them" do
        keys = %i[password token]
        SemanticLogger.sensitive_keys = keys

        assert_same keys, SemanticLogger.sensitive_keys
        assert_instance_of SemanticLogger::Redactor, SemanticLogger.redactor
        assert_same keys, SemanticLogger.redactor.sensitive_keys
      end

      it "accepts keys that do not define #nil?, such as a mock" do
        keys = Minitest::Mock.new.expect(:filter_param, nil, [String, nil])
        SemanticLogger.sensitive_keys = keys

        assert_equal keys.__id__, SemanticLogger.sensitive_keys.__id__
      end

      it "accepts nil to stop redacting" do
        SemanticLogger.sensitive_keys = [:password]
        SemanticLogger.sensitive_keys = nil

        assert_nil SemanticLogger.sensitive_keys
        assert_nil SemanticLogger.redactor
      end

      it "rejects any other value, keeping the sensitive keys it had" do
        keys = [:password]
        SemanticLogger.sensitive_keys = keys

        [true, "password", :password, [42]].each do |value|
          assert_raises(ArgumentError, value.inspect) { SemanticLogger.sensitive_keys = value }
        end

        assert_same keys, SemanticLogger.sensitive_keys
      end

      describe "when logging" do
        let(:appender) { InMemoryAppender.new }
        let(:mask) { SemanticLogger::Redactor::MASK }

        before do
          SemanticLogger.add_appender(appender: appender)
          SemanticLogger.sensitive_keys = %i[password authorization]
        end

        after do
          SemanticLogger.appenders.each { |appender| SemanticLogger.remove_appender(appender) }
          SemanticLogger::Logger.clear_subscribers
        end

        it "writes the entry with the values of the sensitive keys replaced" do
          payload = {user: "jack", password: "secret"}
          SemanticLogger.named_tagged(authorization: "Bearer abc") { logger.info("Login", payload) }
          SemanticLogger.flush

          assert_equal({user: "jack", password: mask}, appender.message.payload)
          assert_equal({authorization: mask}, appender.message.named_tags)
          assert_equal({user: "jack", password: "secret"}, payload)
        end

        it "redacts the context that an on_log subscriber adds, which receives the entry as logged" do
          seen = nil
          SemanticLogger.on_log do |log|
            seen = log.payload[:password]
            log.set_context(:request, {"Authorization" => "Bearer abc"})
          end
          logger.info("Login", password: "secret")
          SemanticLogger.flush

          assert_equal "secret", seen
          assert_equal({password: mask}, appender.message.payload)
          assert_equal({request: {"Authorization" => mask}}, appender.message.context)
        end

        it "redacts the dimensions of a metric" do
          logger.info(message: "Login", metric: "user/login", dimensions: {password: "x", region: "us"})
          SemanticLogger.flush

          assert_equal({password: mask, region: "us"}, appender.message.dimensions)
        end
      end
    end

    describe ".normalize_level" do
      it "returns the Symbol for every level that Semantic Logger accepts" do
        assert_equal :info, SemanticLogger.normalize_level(:info)
        assert_equal :warn, SemanticLogger.normalize_level("warn")
        assert_equal :warn, SemanticLogger.normalize_level("WARN")
        assert_equal :info, SemanticLogger.normalize_level(::Logger::INFO)
        assert_equal :error, SemanticLogger.normalize_level(::Logger::UNKNOWN)
      end

      it "raises ArgumentError for nil and for a level it does not know" do
        [nil, :inf, "verbose", 99, -1, Object.new].each do |level|
          error = assert_raises(ArgumentError) { SemanticLogger.normalize_level(level) }
          assert_includes error.message, "Invalid level:#{level.inspect}"
        end
      end
    end

    describe ".call_site?" do
      before { @call_site_level = SemanticLogger.call_site_level }
      after { SemanticLogger.call_site_level = @call_site_level }

      it "is true at and above call_site_level" do
        SemanticLogger.call_site_level = :info

        refute SemanticLogger.call_site?(:debug)
        assert SemanticLogger.call_site?(:info)
        assert SemanticLogger.call_site?("ERROR")
        assert SemanticLogger.call_site?(::Logger::WARN)
      end

      it "is false at every level while call sites are not recorded" do
        SemanticLogger.call_site_level = nil

        refute SemanticLogger.call_site?(:fatal)
      end

      it "raises ArgumentError for nil and for a level it does not know" do
        assert_raises(ArgumentError) { SemanticLogger.call_site?(nil) }
        assert_raises(ArgumentError) { SemanticLogger.call_site?(:inf) }
      end
    end

    describe ".backtrace?" do
      before { @backtrace_level = SemanticLogger.backtrace_level }
      after { SemanticLogger.backtrace_level = @backtrace_level }

      it "is true at and above backtrace_level" do
        assert_deprecated(/backtrace_level= is deprecated/) { SemanticLogger.backtrace_level = :warn }

        refute SemanticLogger.backtrace?(:info)
        assert SemanticLogger.backtrace?(:warn)
        assert SemanticLogger.backtrace?("FATAL")
        assert SemanticLogger.backtrace?(::Logger::ERROR)
      end

      it "stores a String or Ruby Logger level as its Symbol" do
        assert_deprecated(/backtrace_level= is deprecated/) { SemanticLogger.backtrace_level = "WARN" }

        assert_equal :warn, SemanticLogger.backtrace_level
      end

      it "is false at every level while backtraces are not captured" do
        SemanticLogger.backtrace_level = nil

        refute SemanticLogger.backtrace?(:fatal)
      end

      it "is false at every level by default, since no backtrace is captured for every appender" do
        assert_nil SemanticLogger.backtrace_level
        refute SemanticLogger.backtrace?(:fatal)
      end

      it "raises ArgumentError for nil and for a level it does not know" do
        assert_raises(ArgumentError) { SemanticLogger.backtrace?(nil) }
        assert_raises(ArgumentError) { SemanticLogger.backtrace?(:inf) }
      end
    end

    describe ".application_backtrace" do
      it "starts at the code that calls it" do
        line      = __LINE__ + 1
        backtrace = SemanticLogger.application_backtrace

        assert_kind_of Array, backtrace
        assert backtrace.all?(String)
        assert_match(/\A#{Regexp.escape(__FILE__)}:#{line}:/, backtrace.first)
      end

      it "leaves out Semantic Logger's own frames" do
        refute(SemanticLogger.application_backtrace.any? { |frame| frame.include?("lib/semantic_logger/") })
      end

      it "leaves out Ruby's internal frames, such as that of Kernel#loop" do
        backtrace = SemanticLogger::Utils.strip_backtrace(
          ["<internal:kernel>:168:in 'Kernel#loop'", "/app/models/user.rb:10:in 'User#save'"]
        )

        assert_equal ["/app/models/user.rb:10:in 'User#save'"], backtrace
      end

      it "is nil when no application code is on the stack" do
        SemanticLogger::Utils.stub(:strip_backtrace, []) do
          assert_nil SemanticLogger.application_backtrace
        end
      end
    end

    describe ".set_internal_logger" do
      before do
        @processor_logger      = SemanticLogger::Processor.logger
        @sync_processor_logger = SemanticLogger::SyncProcessor.logger
      end

      after do
        # Closes a log file that a test had it open, before setting back the one the test replaced.
        SemanticLogger.set_internal_logger
        SemanticLogger::Processor.logger     = @processor_logger
        SemanticLogger::SyncProcessor.logger = @sync_processor_logger
      end

      it "is the internal logger of both processors" do
        SemanticLogger.set_internal_logger(io: StringIO.new)

        assert_kind_of SemanticLogger::Appender::IO, SemanticLogger::Processor.logger
        assert_same SemanticLogger::Processor.logger, SemanticLogger::SyncProcessor.logger
      end

      it "is reported to through SemanticLogger.internal_logger, a logger named SemanticLogger" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_kind_of SemanticLogger::InternalLoggerCopy, SemanticLogger.internal_logger
        assert_match(/ SemanticLogger -- Could not connect/, output.string)
      end

      it "serializes the reports made through SemanticLogger.internal_logger with those of the appenders" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)
        writes   = []
        internal = SemanticLogger::Processor.logger
        internal.define_singleton_method(:log) do |log|
          writes << SemanticLogger::InternalLogger.instance_variable_get(:@mutex).owned?
          super(log)
        end

        SemanticLogger.internal_logger.warn("Directly")
        SemanticLogger::Appender::IO.new(StringIO.new).logger.warn("By an appender")

        assert_equal [true, true], writes
      end

      it "is named SemanticLogger" do
        SemanticLogger.set_internal_logger(io: StringIO.new)

        assert_equal "SemanticLogger", SemanticLogger::Processor.logger.name
      end

      it "writes to a file" do
        Dir.mktmpdir do |dir|
          file_name = File.join(dir, "semantic_logger.log")
          SemanticLogger.set_internal_logger(file_name: file_name)

          SemanticLogger.internal_logger.warn("Could not connect")
          SemanticLogger::Processor.logger.close

          assert_includes File.read(file_name), "Could not connect"
        end
      end

      it "writes :warn and above by default, whatever the global default level" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger.internal_logger.info("Flushed 200 log messages")
        SemanticLogger.internal_logger.warn("Could not connect")

        assert_equal :warn, SemanticLogger.internal_logger.level
        refute_includes output.string, "Flushed 200 log messages"
        assert_includes output.string, "Could not connect"
      end

      it "writes at the level given" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output, level: :trace)

        SemanticLogger.internal_logger.trace("Flushing appender")

        assert_includes output.string, "Flushing appender"
      end

      it "writes its reports within SemanticLogger.silence" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger.silence(:fatal) { SemanticLogger.internal_logger.error("Failed to log to appender") }

        assert_includes output.string, "Failed to log to appender"
      end

      it "formats with the formatter given" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output, formatter: :json)

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_equal "Could not connect", JSON.parse(output.string)["message"]
      end

      it "formats with the block given" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output) { |log| "report: #{log.message}" }

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_equal "report: Could not connect\n", output.string
      end

      it "is what an appender added afterwards reports to" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger::Appender::IO.new(StringIO.new).logger.warn("Could not connect")

        assert_includes output.string, "Could not connect"
      end

      it "takes effect on the running processor" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger::Logger.processor.logger.warn("Failed to log to appender")

        assert_includes output.string, "Failed to log to appender"
      end

      it "takes effect on an appender that has already reported" do
        appender = SemanticLogger::Appender::IO.new(StringIO.new)
        appender.logger.warn("Before")
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        appender.logger.warn("Could not connect")

        assert_includes output.string, "Could not connect"
        assert_equal "SemanticLogger::Appender::IO", appender.logger.name
      end

      it "changes the level of an appender that has already reported, when called again" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)
        appender = SemanticLogger::Appender::IO.new(StringIO.new)
        appender.logger.trace("Before")
        SemanticLogger.set_internal_logger(io: output, level: :trace)

        appender.logger.trace("Flushing appender")

        refute_includes output.string, "Before"
        assert_includes output.string, "Flushing appender"
      end

      it "takes effect on the running processor again once its own logger is set to nil" do
        SemanticLogger::Logger.processor.appenders.logger = SemanticLogger::Test::CaptureLogEvents.new
        SemanticLogger::Logger.processor.appenders.logger = nil
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger::Logger.processor.logger.warn("Failed to log to appender")

        assert_includes output.string, "Failed to log to appender"
      end

      it "is the internal logger of the Ractor, in a Ractor other than the main one" do
        ractor_logger = SemanticLogger::Appender::IO.new(StringIO.new)
        processor     = Struct.new(:logger).new(ractor_logger)

        SemanticLogger::RactorSupport.stub(:other_ractor?, true) do
          SemanticLogger::Logger.stub(:processor, processor) do
            assert_same ractor_logger, SemanticLogger.internal_logger
          end
        end
      end

      it "takes effect on the running processor after its logger was saved and set back" do
        saved = SemanticLogger::Logger.processor.appenders.logger
        SemanticLogger::Logger.processor.appenders.logger = SemanticLogger::Test::CaptureLogEvents.new
        SemanticLogger::Logger.processor.appenders.logger = saved
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger::Logger.processor.logger.warn("Failed to log to appender")

        assert_includes output.string, "Failed to log to appender"
      end

      it "takes effect on an appender after its logger was saved and set back" do
        appender        = SemanticLogger::Appender::IO.new(StringIO.new)
        saved           = appender.logger
        appender.logger = SemanticLogger::Test::CaptureLogEvents.new
        appender.logger = saved
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        appender.logger.warn("Could not connect")

        assert_includes output.string, "Could not connect"
      end

      it "leaves the logger of an appender that was given one of its own" do
        own             = SemanticLogger::Appender::IO.new(StringIO.new)
        appender        = SemanticLogger::Appender::IO.new(StringIO.new)
        appender.logger = own
        SemanticLogger.set_internal_logger(io: StringIO.new)

        assert_same own, appender.logger
      end

      it "takes effect on a synchronous processor started on its own" do
        processor = SemanticLogger::SyncProcessor.new
        output    = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        processor.logger.warn("Failed to log to appender")

        assert_includes output.string, "Failed to log to appender"
      end

      it "wraps a Ruby Logger, at :warn unless another level is given" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(logger: ::Logger.new(output))

        assert_kind_of SemanticLogger::Appender::Wrapper, SemanticLogger::Processor.logger
        SemanticLogger.internal_logger.info("Flushed 200 log messages")
        SemanticLogger.internal_logger.warn("Could not connect")

        refute_includes output.string, "Flushed 200 log messages"
        assert_includes output.string, "Could not connect"
      end

      it "restores the default when given no destination" do
        SemanticLogger.set_internal_logger(io: StringIO.new, level: :trace)
        SemanticLogger.set_internal_logger

        assert_kind_of SemanticLogger::Appender::IO, SemanticLogger::Processor.logger
        assert_equal "SemanticLogger", SemanticLogger::Processor.logger.name
        assert_equal :warn, SemanticLogger::Processor.logger.level
      end

      it "raises ArgumentError for more than one destination, keeping the internal logger" do
        internal = SemanticLogger::Processor.logger

        error = assert_raises(ArgumentError) do
          SemanticLogger.set_internal_logger(file_name: "log/semantic_logger.log", io: StringIO.new)
        end

        assert_includes error.message, "set_internal_logger takes one destination, but was given file_name: and io:"
        assert_same internal, SemanticLogger::Processor.logger
      end

      it "writes :warn and above for a level of nil" do
        SemanticLogger.set_internal_logger(io: StringIO.new, level: nil)

        assert_equal :warn, SemanticLogger::Processor.logger.level
      end

      it "closes the log file that it opened, once it is replaced" do
        Dir.mktmpdir do |dir|
          SemanticLogger.set_internal_logger(file_name: File.join(dir, "semantic_logger.log"))
          file = SemanticLogger::Processor.logger.instance_variable_get(:@file)

          SemanticLogger.set_internal_logger(io: StringIO.new)

          assert_predicate file, :closed?
        end
      end

      it "closes the log file that it opened, once the default is restored" do
        Dir.mktmpdir do |dir|
          SemanticLogger.set_internal_logger(file_name: File.join(dir, "semantic_logger.log"))
          file = SemanticLogger::Processor.logger.instance_variable_get(:@file)

          SemanticLogger.set_internal_logger

          assert_predicate file, :closed?
        end
      end

      it "leaves open the stream it was given, once it is replaced" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger.set_internal_logger(io: StringIO.new)

        refute_predicate output, :closed?
      end

      it "leaves open the Ruby Logger it was given, once it is replaced" do
        output = StringIO.new
        SemanticLogger.set_internal_logger(logger: ::Logger.new(output))

        SemanticLogger.set_internal_logger(io: StringIO.new)

        refute_predicate output, :closed?
      end

      [{level: :trace}, {formatter: :json}].each do |options|
        it "raises ArgumentError for #{options.keys.first}: without a destination, keeping the internal logger" do
          SemanticLogger.set_internal_logger(io: StringIO.new)
          internal = SemanticLogger::Processor.logger

          error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(**options) }

          assert_includes error.message, "without a destination"
          assert_same internal, SemanticLogger::Processor.logger
        end
      end

      it "raises ArgumentError for a block without a destination" do
        assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(&:message) }
      end

      it "raises ArgumentError for a SemanticLogger::Logger" do
        error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(logger: SemanticLogger["Test"]) }

        assert_includes error.message, "A SemanticLogger::Logger cannot be the internal logger"
      end

      it "raises ArgumentError for an appender as logger:, which it would format twice" do
        error = assert_raises(ArgumentError) do
          SemanticLogger.set_internal_logger(logger: SemanticLogger::Appender::IO.new(StringIO.new))
        end

        assert_includes error.message, "not an appender (SemanticLogger::Appender::IO)"
      end

      it "raises ArgumentError for the logger of an appender, which writes through the internal logger" do
        copy = SemanticLogger::Appender::IO.new(StringIO.new).logger

        error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(logger: copy) }
        assert_includes error.message, "The logger of an appender (SemanticLogger::Appender::IO) cannot be"
        assert_raises(ArgumentError) { SemanticLogger::Processor.logger = copy }
      end

      it "wraps a logger given to Processor.logger= that is not an appender, so that reports reach it" do
        output = StringIO.new
        traced = Class.new(::Logger) { def trace(...) = debug(...) }.new(output)
        SemanticLogger::Processor.logger = traced

        SemanticLogger::Appender::IO.new(StringIO.new).logger.warn("Could not connect")

        assert_kind_of SemanticLogger::Appender::Wrapper, SemanticLogger::Processor.logger
        assert_includes output.string, "Could not connect"
      end

      it "raises ArgumentError for an appender, which it does not take" do
        error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(appender: :file) }

        assert_includes error.message, "does not take appender:."
      end

      describe "with file_name:" do
        let(:dir) { Dir.mktmpdir }
        let(:path) { File.join(dir, "semantic_logger.log") }

        after { FileUtils.remove_entry(dir) }

        # Returns [Array<String>] the messages written to the file.
        def messages(file_name)
          File.exist?(file_name) ? File.readlines(file_name).map { |line| line[/ -- (.*)$/, 1] } : []
        end

        it "hands the File options to the log file" do
          SemanticLogger.set_internal_logger(file_name: path, reopen_period: "1d", reopen_count: 1_000,
                                             reopen_size: 1_000_000, retry_count: 3)

          internal = SemanticLogger::Processor.logger

          assert_equal "1d", internal.reopen_period
          assert_equal 1_000, internal.reopen_count
          assert_equal 1_000_000, internal.reopen_size
          assert_equal 3, internal.retry_count
          assert internal.append
        end

        it "hands the permissions and encoding to the log file it creates" do
          SemanticLogger.set_internal_logger(file_name: path, permissions: 0o600, encoding: "UTF-8")

          internal = SemanticLogger::Processor.logger

          assert_equal 0o600, internal.permissions
          assert_equal "UTF-8", internal.encoding
          assert_equal 0o600, File.stat(path).mode & 0o777
        end

        it "reports a log file that it is refused to $stderr, since it cannot report that to itself" do
          skip "Symbolic links are not supported on this platform" unless File.respond_to?(:symlink)

          _, stderr = capture_io do
            SemanticLogger.set_internal_logger(file_name: path, permissions: 0o600)
            File.delete(path)
            File.write("#{path}.other", "")
            File.symlink("#{path}.other", path)
            SemanticLogger.reopen(force: true)
            SemanticLogger.flush
            SemanticLogger.internal_logger.error("Lost report")
          end

          assert_includes stderr,
                          "SemanticLogger::Appender::File -- Not writing to the log file #{path}: it is a symbolic link"
          assert_empty File.read("#{path}.other")
        end

        it "raises ArgumentError for a misspelled option, even when nil" do
          error = assert_raises(ArgumentError) do
            SemanticLogger.set_internal_logger(file_name: path, reopen_perod: nil)
          end

          assert_includes error.message, "does not take reopen_perod:."
        end

        it "names only the misspelled option beside append: of nil" do
          error = assert_raises(ArgumentError) do
            SemanticLogger.set_internal_logger(file_name: path, append: nil, reopen_perod: "1d")
          end

          assert_includes error.message, "does not take reopen_perod:."
          refute_includes error.message, "append:"
        end

        it "takes append: and exclusive_lock: of nil, which leave the File's default" do
          SemanticLogger.set_internal_logger(file_name: path, append: nil, exclusive_lock: nil, reopen_count: 5)

          assert_equal 5, SemanticLogger::Processor.logger.reopen_count
        end

        it "names every option it does not take, in one message" do
          error = assert_raises(ArgumentError) do
            SemanticLogger.set_internal_logger(file_name: path, append: true, reopen_periods: "1d")
          end

          assert_includes error.message, "does not take reopen_periods: and append: (it always appends"
        end

        it "raises ArgumentError for exclusive_lock:, which would wait on a lock that this process holds" do
          error = assert_raises(ArgumentError) do
            SemanticLogger.set_internal_logger(file_name: path, exclusive_lock: true)
          end

          assert_includes error.message, "does not take exclusive_lock:"
        end

        it "raises ArgumentError for an option of every appender, or an unknown one, naming those it takes" do
          %i[filter application reopen_periods].each do |name|
            error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(file_name: path, name => 1) }

            assert_includes error.message, "does not take #{name}:."
            assert_includes error.message,
                            "retry_count:, reopen_period:, reopen_count:, reopen_size:, encoding:, and permissions:"
          end
        end

        it "leaves the File defaults for options of nil" do
          SemanticLogger.set_internal_logger(file_name: path, reopen_count: nil, retry_count: nil)

          assert_equal 0, SemanticLogger::Processor.logger.reopen_count
          assert_equal 1, SemanticLogger::Processor.logger.retry_count
        end

        it "raises ArgumentError for append:, since it always appends" do
          error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(file_name: path, append: false) }

          assert_includes error.message, "does not take append: (it always appends"
        end

        it "raises ArgumentError for a File option without file_name:" do
          error = assert_raises(ArgumentError) do
            SemanticLogger.set_internal_logger(io: StringIO.new, reopen_count: 1_000)
          end

          assert_includes error.message, "takes reopen_count: only with file_name:, not with io:"
        end

        it "raises ArgumentError for a refused File option without file_name:, saying it is only for file_name:" do
          error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(io: StringIO.new, append: true) }

          assert_includes error.message, "takes append: only with file_name:, not with io:"
        end

        it "raises ArgumentError for a File option without a destination" do
          error = assert_raises(ArgumentError) { SemanticLogger.set_internal_logger(retry_count: 3) }

          assert_includes error.message, "without a destination"
        end

        it "writes the reports of every appender to the file reopened after each log rotation" do
          SemanticLogger.set_internal_logger(file_name: path)
          appender = SemanticLogger::Appender::IO.new(StringIO.new)
          appender.logger.warn("Before")

          2.times do |rotation|
            File.rename(path, "#{path}.#{rotation + 1}")
            SemanticLogger.reopen(force: true)
            SemanticLogger.flush
            appender.logger.warn("After rotation #{rotation + 1}")
            SemanticLogger.internal_logger.warn("Directly after rotation #{rotation + 1}")
          end

          assert_equal ["Before"], messages("#{path}.1")
          assert_equal ["After rotation 1", "Directly after rotation 1"], messages("#{path}.2")
          assert_equal ["After rotation 2", "Directly after rotation 2"], messages(path)
        end

        it "reopens the file in a signal trap, on a thread that the trap starts" do
          skip "Signal traps are not supported on this platform" unless Signal.list.key?("USR2")

          SemanticLogger.set_internal_logger(file_name: path)
          File.rename(path, "#{path}.1")
          previous = Signal.trap("USR2") { SemanticLogger.reopen(force: true) }
          begin
            Process.kill("USR2", Process.pid)
            SemanticLogger.flush
            sleep 0.1
            SemanticLogger.internal_logger.warn("After rotation")

            assert_equal ["After rotation"], messages(path)
          ensure
            Signal.trap("USR2", previous || "DEFAULT")
          end
        end

        it "reopens a file named for the process in a forked child" do
          skip "Process.fork is not supported on this platform" unless Process.respond_to?(:fork)

          SemanticLogger.set_internal_logger(file_name: File.join(dir, "semantic_logger-%p.log"))
          pid = fork do
            SemanticLogger.internal_logger.warn("From the child")
            exit!(0)
          end
          Process.wait(pid)

          assert_equal ["From the child"], messages(File.join(dir, "semantic_logger-#{pid}.log"))
        end

        it "leaves a stream given as io: open after SemanticLogger.reopen" do
          output = StringIO.new
          SemanticLogger.set_internal_logger(io: output)

          SemanticLogger.reopen(force: true)
          SemanticLogger.flush

          refute_predicate output, :closed?
        end

        it "leaves its log file as it is once Processor.logger= replaced it" do
          SemanticLogger.set_internal_logger(file_name: path)
          SemanticLogger::Processor.logger = SemanticLogger::Appender::IO.new(StringIO.new)
          File.rename(path, "#{path}.1")

          SemanticLogger.reopen(force: true)
          SemanticLogger.flush

          refute_path_exists path
        end
      end
    end

    describe ".add_appender with internal_logger:" do
      include SignalTrapHelper

      let(:dir) { Dir.mktmpdir }
      let(:path) { File.join(dir, "production.log") }

      before do
        @processor_logger      = SemanticLogger::Processor.logger
        @sync_processor_logger = SemanticLogger::SyncProcessor.logger
        @added                 = []
      end

      after do
        @added.each { |appender| SemanticLogger.remove_appender(appender) }
        SemanticLogger.set_internal_logger
        SemanticLogger::Processor.logger     = @processor_logger
        SemanticLogger::SyncProcessor.logger = @sync_processor_logger
        FileUtils.remove_entry(dir)
      end

      def add(**, &)
        appender = SemanticLogger.add_appender(**, &)
        @added << appender if appender
        appender
      end

      def internal = SemanticLogger::Processor.logger

      def forget(appender)
        SemanticLogger.remove_appender(appender)
        @added.delete(appender)
      end

      it "reports to the appender's file, through a writer of its own" do
        appender = add(file_name: path, internal_logger: true)

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_kind_of SemanticLogger::Appender::File, internal
        refute_same appender, internal
        assert_same internal, SemanticLogger::SyncProcessor.logger
        assert_equal "SemanticLogger", internal.name
        assert_includes File.read(path), "SemanticLogger -- Could not connect"
      end

      it "builds a formatter of its own from the one given" do
        appender = add(file_name: path, formatter: {json: {log_host: false}}, internal_logger: true)

        assert_kind_of SemanticLogger::Formatters::Json, internal.formatter
        refute_same appender.formatter, internal.formatter
        refute internal.formatter.log_host
      end

      it "writes :warn and above, whatever the appender's level and filter" do
        add(file_name: path, level: :fatal, filter: /NoSuchClass/, internal_logger: true)

        SemanticLogger.internal_logger.info("Flushed 200 log messages")
        SemanticLogger.internal_logger.warn("Could not connect")

        assert_equal :warn, internal.level
        assert_nil internal.filter
        refute_includes File.read(path), "Flushed 200 log messages"
        assert_includes File.read(path), "Could not connect"
      end

      it "writes at the level of a Hash" do
        add(file_name: path, internal_logger: {level: :trace})

        assert_equal :trace, internal.level
      end

      it "raises for append: false, whose writes would overwrite its reports, and adds no appender" do
        count = SemanticLogger.appenders.size

        error = assert_raises(ArgumentError) { add(file_name: path, append: false, internal_logger: true) }
        assert_raises(ArgumentError) { add(file_name: path, append: nil, internal_logger: true) }

        assert_match(/not with append: false/, error.message)
        assert_equal count, SemanticLogger.appenders.size
        assert_same @processor_logger, internal
      end

      it "takes the appender's file options, other than append:, and is never asynchronous" do
        add(file_name: path, reopen_period: "1d", retry_count: 3, append: true, async: true, internal_logger: true)

        assert_equal "1d", internal.reopen_period
        assert_equal 3, internal.retry_count
        assert internal.append
        refute_kind_of SemanticLogger::Appender::Async, internal
      end

      it "reports to the appender's stream" do
        output   = StringIO.new
        appender = add(io: output, formatter: :json, internal_logger: true)

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_kind_of SemanticLogger::Appender::IO, internal
        refute_same appender, internal
        assert_includes output.string, '"message":"Could not connect"'
      end

      it "reports to the appender's Ruby Logger" do
        output = StringIO.new
        add(logger: ::Logger.new(output), internal_logger: true)

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_includes output.string, "Could not connect"
      end

      it "restores the default once the appender is removed" do
        forget(add(file_name: path, internal_logger: true))

        assert_kind_of SemanticLogger::Appender::IO, internal
        assert_equal :stderr, internal.console_stream
      end

      it "restores the default once the appenders are closed" do
        appenders = SemanticLogger::Appenders.new
        appenders.add(file_name: path, internal_logger: true)

        appenders.close

        assert_kind_of SemanticLogger::Appender::IO, internal
        assert_equal :stderr, internal.console_stream
      end

      it "restores the default once the appender is removed in a signal trap" do
        appenders = SemanticLogger::Appenders.new
        appender  = appenders.add(file_name: path, internal_logger: true)
        claimed   = internal

        in_signal_trap { appenders.delete(appender) }
        appender.close
        # Restored by a new thread, just after the trap.
        deadline = Time.now + 5
        sleep(0.01) while internal.equal?(claimed) && Time.now < deadline

        assert_equal :stderr, internal.console_stream
      end

      it "is kept when another appender is removed" do
        add(file_name: path, internal_logger: true)

        forget(add(io: StringIO.new))

        assert_equal path, internal.file_name
      end

      it "is replaced by set_internal_logger, after which another appender can have it" do
        add(file_name: path, internal_logger: true)
        SemanticLogger.set_internal_logger(io: StringIO.new)

        add(file_name: File.join(dir, "other.log"), internal_logger: true)

        assert_equal File.join(dir, "other.log"), internal.file_name
      end

      it "is taken by a second appender given it, the last one added" do
        first = add(file_name: path, internal_logger: true)
        other = File.join(dir, "other.log")
        add(file_name: other, internal_logger: true)

        assert_equal other, internal.file_name
        forget(first)

        assert_equal other, internal.file_name
      end

      it "restores the default once the last appender given it is removed, even while an earlier one is added" do
        add(file_name: path, internal_logger: true)

        forget(add(file_name: File.join(dir, "other.log"), internal_logger: true))

        assert_equal :stderr, internal.console_stream
      end

      it "can be given to another appender once the first is removed" do
        forget(add(file_name: path, internal_logger: true))

        add(file_name: File.join(dir, "other.log"), internal_logger: true)

        assert_equal File.join(dir, "other.log"), internal.file_name
      end

      it "raises for appender: and metric:, which are not added" do
        count = SemanticLogger.appenders.size

        assert_raises(ArgumentError) { add(appender: :http, url: "http://localhost:8088", internal_logger: true) }
        error = assert_raises(ArgumentError) { add(metric: :new_relic, internal_logger: true) }

        assert_match(/not with metric:/, error.message)
        assert_equal count, SemanticLogger.appenders.size
        assert_same @processor_logger, internal
      end

      it "raises for a formatter object, Proc, or block, which it cannot build again" do
        output = StringIO.new
        assert_raises(ArgumentError) do
          add(io: output, formatter: SemanticLogger::Formatters::Json.new, internal_logger: true)
        end
        assert_raises(ArgumentError) do
          add(io: output, formatter: ->(log, _logger) { log.message }, internal_logger: true)
        end
        error = assert_raises(ArgumentError) { add(io: output, internal_logger: true) { |log, _logger| log.message } }

        assert_match(/not a block/, error.message)
        assert_same @processor_logger, internal
      end

      it "raises for a value other than true or a Hash of level:" do
        assert_raises(ArgumentError) { add(io: StringIO.new, internal_logger: :yes) }
        error = assert_raises(ArgumentError) { add(io: StringIO.new, internal_logger: {level: :info, name: "x"}) }

        assert_match(/internal_logger: true, or a Hash with level: and formatter:/, error.message)
      end

      it "takes a formatter of its own, in place of the appender's, which can then be an object, Proc, or block" do
        output = StringIO.new
        add(io: output, formatter: ->(log, _logger) { "APP #{log.message}" }, internal_logger: {formatter: :json})

        SemanticLogger.internal_logger.warn("Could not connect")

        assert_kind_of SemanticLogger::Formatters::Json, internal.formatter
        assert_includes output.string, '"message":"Could not connect"'
        add(io: StringIO.new, internal_logger: {formatter: :default}) { |log, _logger| log.message }

        assert_kind_of SemanticLogger::Formatters::Default, internal.formatter
      end

      it "uses its own formatter over the appender's Symbol, with its own level" do
        add(file_name: path, formatter: :json, reopen_period: "1d", internal_logger: {level: :info, formatter: :color})

        assert_kind_of SemanticLogger::Formatters::Color, internal.formatter
        assert_equal :info, internal.level
        assert_equal "1d", internal.reopen_period
      end

      it "raises for a formatter of its own that is not a Symbol or Hash" do
        error = assert_raises(ArgumentError) do
          add(io: StringIO.new, internal_logger: {formatter: SemanticLogger::Formatters::Json.new})
        end

        assert_match(/internal_logger: \{formatter:\} only as a Symbol or Hash/, error.message)
        assert_same @processor_logger, internal
      end

      it "is not given for false or nil" do
        add(io: StringIO.new, internal_logger: false)
        add(io: StringIO.new, internal_logger: nil)

        assert_same @processor_logger, internal
      end

      it "raises as add_appender does for no destination" do
        error = assert_raises(ArgumentError) { add(internal_logger: true) }

        assert_match(/must supply one of the following/, error.message)
      end

      it "raises as add_appender does for more than one destination" do
        error = assert_raises(ArgumentError) { add(file_name: path, io: StringIO.new, internal_logger: true) }

        assert_match(/add_appender adds one destination/, error.message)
      end

      it "leaves the internal logger as it is when the appender cannot be added" do
        assert_raises(ArgumentError) { add(file_name: path, no_such_option: 1, internal_logger: true) }

        assert_same @processor_logger, internal
      end

      it "adds no appender when the internal logger cannot be built" do
        count = SemanticLogger.appenders.size

        assert_raises(IOError) { add(file_name: dir, internal_logger: true) }

        assert_equal count, SemanticLogger.appenders.size
      end

      it "raises for a Semantic Logger logger or an appender as logger:, which is not added" do
        count = SemanticLogger.appenders.size

        error = assert_raises(ArgumentError) { add(logger: SemanticLogger["Example"], internal_logger: true) }
        assert_includes error.message, "A SemanticLogger::Logger cannot be the internal logger"
        error = assert_raises(ArgumentError) do
          add(logger: SemanticLogger::Appender::IO.new(StringIO.new), internal_logger: true)
        end

        assert_includes error.message, "The internal logger takes a Ruby or Rails Logger as logger:"
        assert_equal count, SemanticLogger.appenders.size
      end

      it "is not set, and says so, for a second console appender, which is not added" do
        output    = StringIO.new
        appenders = SemanticLogger::Appenders.new(SemanticLogger::Appender::IO.new(output))
        appenders.add(io: $stderr)

        assert_nil appenders.add(io: $stderr, internal_logger: true)
        assert_includes output.string, "Ignoring internal_logger: too, since that console appender was not added."
        assert_same @processor_logger, internal
      end

      it "leaves the internal logger as it is when the appender was removed before it could claim it" do
        output    = StringIO.new
        appenders = SemanticLogger::Appenders.new
        SemanticLogger.set_internal_logger(io: output)

        SemanticLogger::InternalLogger.claim(appenders, file_name: path) do
          appender = appenders.send(:add_appender, io: StringIO.new)
          appenders.delete(appender)
          appender
        end
        SemanticLogger.internal_logger.warn("Still here")

        assert_includes output.string, "Still here"
        refute_includes File.read(path), "Still here"
      end

      it "restores the default when the appender is removed after it was asked, before it was the owner" do
        appenders = SemanticLogger::Appenders.new
        asked     = false
        appenders.define_singleton_method(:include?) do |appender|
          member = super(appender)
          # The first answer, to .claim, is that it is one; then it is removed before it is the owner.
          unless asked
            asked = true
            delete(appender)
          end
          member
        end

        SemanticLogger::InternalLogger.claim(appenders, io: StringIO.new) do
          appenders.send(:add_appender, io: StringIO.new)
        end

        assert_equal :stderr, internal.console_stream
      end

      it "never asks the appenders whether one is a member while it holds the Mutex" do
        appenders = SemanticLogger::Appenders.new
        mutex     = SemanticLogger::InternalLogger.instance_variable_get(:@mutex)
        held      = []
        appenders.define_singleton_method(:include?) do |appender|
          held << mutex.owned?
          super(appender)
        end

        appender = appenders.add(io: StringIO.new, internal_logger: true)
        appenders.delete(appender)

        refute_empty held
        refute_includes held, true
        assert_equal :stderr, internal.console_stream
      end

      it "raises ThreadError in a signal trap, before it adds the appender" do
        count = SemanticLogger.appenders.size

        result = in_signal_trap do
          SemanticLogger.add_appender(file_name: path, internal_logger: true)
        rescue ThreadError => e
          e
        end

        assert_kind_of ThreadError, result
        assert_equal count, SemanticLogger.appenders.size
        assert_same @processor_logger, internal
      end

      it "restores the default only for the processor that still reports to the claimed one, then closes it" do
        appender = add(file_name: path, internal_logger: true)
        claimed  = internal
        custom   = SemanticLogger::Appender::IO.new(StringIO.new)
        SemanticLogger::Processor.logger = custom

        forget(appender)

        assert_same custom, SemanticLogger::Processor.logger
        assert_equal :stderr, SemanticLogger::SyncProcessor.logger.console_stream
        assert_nil claimed.instance_variable_get(:@file)
      end

      it "leaves a logger set since with Processor.logger= as it is once the appender is removed" do
        appender = add(file_name: path, internal_logger: true)
        custom   = SemanticLogger::Appender::IO.new(StringIO.new)
        SemanticLogger::Processor.logger = custom

        forget(appender)

        assert_same custom, internal
        add(io: StringIO.new, internal_logger: true)

        assert_kind_of SemanticLogger::Appender::IO, internal
        refute_same custom, internal
      end

      it "still claims it, reporting to $stderr, when the internal logger it replaces fails to close" do
        SemanticLogger.set_internal_logger(file_name: File.join(dir, "old.log"))
        old = internal
        old.define_singleton_method(:close) { raise IOError, "No space left on device" }

        appender = nil
        assert_output(nil, /Failed to close the internal log file it replaced: IOError/) do
          appender = add(file_name: path, internal_logger: true)
        end
        forget(appender)

        assert_equal :stderr, internal.console_stream
      ensure
        if old
          old.singleton_class.remove_method(:close)
          old.close
        end
      end
    end

    describe ".call_site_level=" do
      after { SemanticLogger.call_site_level = :error }

      it "is :error by default, so that the entries at :error and above say where they were logged" do
        assert_equal :error, SemanticLogger.call_site_level
        assert_equal SemanticLogger::Levels.index(:error), SemanticLogger.call_site_level_index
      end

      it "sets the level and its index" do
        SemanticLogger.call_site_level = :info

        assert_equal :info, SemanticLogger.call_site_level
        assert_equal SemanticLogger::Levels.index(:info), SemanticLogger.call_site_level_index
      end

      it "stores a level supplied as a String as its Symbol" do
        SemanticLogger.call_site_level = "warn"

        assert_equal :warn, SemanticLogger.call_site_level
      end

      it "accepts nil to stop recording call sites" do
        SemanticLogger.call_site_level = :info
        SemanticLogger.call_site_level = nil

        assert_nil SemanticLogger.call_site_level
        assert_operator SemanticLogger.call_site_level_index, :>, SemanticLogger::Levels.index(:fatal)
      end

      it "rejects an invalid level, keeping the current one" do
        SemanticLogger.call_site_level = :info

        assert_raises(ArgumentError) { SemanticLogger.call_site_level = :verbose }
        assert_equal :info, SemanticLogger.call_site_level
      end
    end

    describe ".call_site_skip_paths=" do
      after { SemanticLogger.call_site_skip_paths = nil }

      it "is empty by default" do
        assert_empty SemanticLogger.call_site_skip_paths
      end

      it "stores frozen copies, leaving the Strings supplied as they are" do
        path = +"app/lib/audit_log.rb"
        SemanticLogger.call_site_skip_paths = [path]

        assert_equal ["app/lib/audit_log.rb"], SemanticLogger.call_site_skip_paths
        assert_predicate SemanticLogger.call_site_skip_paths, :frozen?
        assert_predicate SemanticLogger.call_site_skip_paths.first, :frozen?
        refute_predicate path, :frozen?
      end

      it "accepts nil to skip only Semantic Logger's own frames" do
        SemanticLogger.call_site_skip_paths = ["app/lib/audit_log.rb"]
        SemanticLogger.call_site_skip_paths = nil

        assert_empty SemanticLogger.call_site_skip_paths
      end

      it "rejects a value that is not an Array of non-empty Strings" do
        ["app/lib", [:app], [""], [nil]].each do |value|
          assert_raises(ArgumentError, value.inspect) { SemanticLogger.call_site_skip_paths = value }
        end
        assert_empty SemanticLogger.call_site_skip_paths
      end
    end

    describe ".clear_appenders!" do
      it "closes the processor" do
        mock = Minitest::Mock.new
        mock.expect(:close, nil)

        SemanticLogger::Logger.stub(:processor, mock) do
          SemanticLogger.clear_appenders!
        end

        mock.verify
      end
    end

    describe ".queue_size" do
      include SignalTrapHelper

      it "returns the size of the processor queue" do
        processor = Minitest::Mock.new
        processor.expect(:queue_size, 7)

        SemanticLogger::Logger.stub(:processor, processor) do
          assert_equal 7, SemanticLogger.queue_size
        end

        processor.verify
      end

      it "returns the entries waiting with sync!" do
        processor = SemanticLogger::SyncProcessor.new
        SemanticLogger::Logger.stub(:processor, processor) do
          assert_equal 0, SemanticLogger.queue_size

          # Left by a signal trap, with no thread started to write it.
          processor.stub(:start_runner, nil) do
            in_signal_trap { processor.log(SemanticLogger::Log.new("Test", :info).tap { |log| log.message = "x" }) }
          end

          assert_equal 1, SemanticLogger.queue_size
        end
      end
    end

    describe ".stats" do
      it "delegates to the processor" do
        expected  = {queue_size: 0, processed: 5, dropped: 0, appenders: []}
        processor = Minitest::Mock.new
        processor.expect(:stats, expected)

        SemanticLogger::Logger.stub(:processor, processor) do
          assert_equal expected, SemanticLogger.stats
        end

        processor.verify
      end
    end

    describe ".lag_check_interval" do
      it "reads and writes the value via the processor" do
        processor = Minitest::Mock.new
        processor.expect(:lag_check_interval, 1_000)
        processor.expect(:lag_check_interval=, nil, [2_000])
        processor.expect(:lag_threshold_s, 30)

        SemanticLogger::Logger.stub(:processor, processor) do
          assert_equal 1_000, SemanticLogger.lag_check_interval
          SemanticLogger.lag_check_interval = 2_000

          assert_equal 30, SemanticLogger.lag_threshold_s
        end

        processor.verify
      end
    end

    describe ".non_blocking" do
      it "reads and writes the value via the processor" do
        processor = Minitest::Mock.new
        processor.expect(:non_blocking=, nil, [true])
        processor.expect(:non_blocking?, true)

        SemanticLogger::Logger.stub(:processor, processor) do
          SemanticLogger.non_blocking = true

          assert_predicate SemanticLogger, :non_blocking?
        end

        processor.verify
      end
    end

    describe ".add_signal_handler" do
      # Capture the blocks registered with Signal.trap instead of actually
      # installing handlers, so they can be invoked directly.
      def capture_signal_handlers(*args)
        traps = {}

        Signal.stub(:trap, ->(signal, &block) { traps[signal] = block }) do
          assert_equal true, SemanticLogger.add_signal_handler(*args)
        end
        traps
      end

      it "registers the default log level and thread dump handlers" do
        traps = capture_signal_handlers

        assert traps.key?("USR2"), "Expected a USR2 (log level) handler"
        assert traps.key?("TTIN"), "Expected a TTIN (thread dump) handler"
      end

      it "rotates to a more detailed level on the log level signal" do
        traps    = capture_signal_handlers
        original = SemanticLogger.default_level
        begin
          SemanticLogger.default_level = :info
          semantic_logger_events { traps["USR2"].call }
          # :info rotates one step more detailed to :debug
          assert_equal :debug, SemanticLogger.default_level
        ensure
          SemanticLogger.default_level = original
        end
      end

      it "rotates from a default level given as a String on the log level signal" do
        traps    = capture_signal_handlers
        original = SemanticLogger.default_level
        begin
          # As one set before default_level= turned a String into its Symbol.
          SemanticLogger.instance_variable_set(:@default_level, "warn")
          SemanticLogger.instance_variable_set(:@default_level_index, SemanticLogger::Levels.index("warn"))
          semantic_logger_events { traps["USR2"].call }

          assert_equal :info, SemanticLogger.default_level
        ensure
          SemanticLogger.default_level = original
        end
      end

      it "wraps around to :fatal from :trace on the log level signal" do
        traps    = capture_signal_handlers
        original = SemanticLogger.default_level
        begin
          SemanticLogger.default_level = :trace
          semantic_logger_events { traps["USR2"].call }

          assert_equal :fatal, SemanticLogger.default_level
        ensure
          SemanticLogger.default_level = original
        end
      end

      it "logs a thread dump on the thread dump signal" do
        traps  = capture_signal_handlers
        events = semantic_logger_events do
          traps["TTIN"].call
        end

        assert_operator events.size, :>=, 1, "Expected at least one backtrace log event"
        assert_semantic_logger_event(events.first, name: "Thread Dump")
      end

      it "does not register a handler that is set to nil" do
        traps = capture_signal_handlers(nil, "TTIN")

        refute traps.key?("USR2"), "Did not expect a USR2 handler"
        assert traps.key?("TTIN"), "Expected a TTIN handler"
      end
    end
  end
end
