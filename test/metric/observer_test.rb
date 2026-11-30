require_relative "../test_helper"
require_relative "../signal_trap_helper"
require_relative "../forked_child_helper"

module Metric
  class ObserverTest < Minitest::Test
    # Not a StandardError, as the exception that some timeouts raise.
    class UnusualError < Exception; end # rubocop:disable Lint/InheritException

    # Records what it is given, as the collector does, and the failures reported to it.
    class FakeRecorder
      attr_reader :records, :failures

      def initialize
        @records  = []
        @failures = []
      end

      def record(kind, name, value, unit: nil, dimensions: nil, scope: nil)
        @records << [kind, name, value, unit, dimensions, scope]
        true
      end

      def report_failure(kind, name, exception)
        @failures << [kind, name, exception.message]
        false
      end

      # Returns [Array] the values recorded since the last call.
      def values = @records.map { |record| record[2] }.tap { @records.clear }
    end

    describe SemanticLogger::Metric::Observer do
      let(:recorder) { FakeRecorder.new }
      let(:capture) { SemanticLogger::Test::CaptureLogEvents.new }

      def observer(scope = "Pool", &)
        SemanticLogger::Metric::Observer.new(scope, &)
      end

      # Has the observer observe, capturing what it reports to the internal logger.
      def observe(observer)
        processor = Struct.new(:logger).new(capture)
        SemanticLogger::Logger.stub(:processor, processor) { observer.record(observer.observe, recorder) }
      end

      it "records every value that the block reports, with its unit, dimensions, and scope" do
        observe(
          observer do |metrics|
            metrics.gauge("pool.utilization", 0.5)
            metrics.gauge("pool.size", 5, unit: "{connection}", dimensions: {pool: "main"})
            metrics.counter("pool.checkouts", 7, unit: "{checkout}")
            metrics.up_down_counter("pool.connections", -3, unit: "{connection}")
          end
        )

        assert_equal(
          [
            [:gauge, "pool.utilization", 0.5, nil, nil, "Pool"],
            [:gauge, "pool.size", 5, "{connection}", {"pool" => "main"}, "Pool"],
            [:counter, "pool.checkouts", 0, "{checkout}", nil, "Pool"],
            [:up_down_counter, "pool.connections", -3, "{connection}", nil, "Pool"]
          ],
          recorder.records
        )
      end

      describe "a counter" do
        it "is recorded as its increase, from zero for its first total, and after it starts again" do
          total    = 100
          counted  = observer { |metrics| metrics.counter("jobs", total) }
          recorded = [100, 107, 107, 2, 5.5].map do |value|
            total = value
            observe(counted)
            recorder.values.first
          end

          assert_equal [0, 7, 0, 2, 3.5], recorded
        end

        it "has a total for each name, unit, and dimensions, however they are written" do
          totals  = [["jobs", nil, {queue: :a}], ["jobs", nil, {queue: "b"}], ["jobs", "By", nil]]
          value   = 1
          counted = observer do |metrics|
            totals.each_with_index do |(name, unit, dimensions), index|
              metrics.counter(name, value * (index + 1), unit: unit, dimensions: dimensions)
            end
          end
          observe(counted)
          recorder.values
          value  = 2
          totals = [[:jobs, nil, {"queue" => "a"}], ["jobs", nil, {"queue" => :b}], [:jobs, "By", {}]]
          observe(counted)

          assert_equal [1, 2, 3], recorder.values
        end

        it "starts again from its next total once a collection left it out" do
          totals  = {"jobs" => 1}
          counted = observer { |metrics| totals.each_pair { |name, total| metrics.counter(name, total) } }
          observe(counted)
          totals = {}
          observe(counted)
          totals = {"jobs" => 50}
          observe(counted)

          assert_equal [0, 0], recorder.values
        end

        it "includes what it went up by while its block raised" do
          fail_now = false
          total    = 1
          counted  = observer do |metrics|
            metrics.counter("first", total)
            raise "boom" if fail_now

            metrics.counter("second", total)
          end
          [[1, false], [5, true], [10, false]].each do |value, fails|
            total    = value
            fail_now = fails
            observe(counted)
          end

          assert_equal [0, 0, 9, 9], recorder.values
        end

        it "starts again from its next total once the totals are forgotten while its block is called" do
          total   = 1
          forget  = false
          counted = observer do |metrics|
            metrics.counter("jobs", total)
            counted.forget_totals if forget
          end
          observe(counted)
          total  = 10_000
          forget = true
          observe(counted)

          assert_equal [0, 0], recorder.values
        end

        it "starts again from its next total once the totals are forgotten" do
          total   = 1
          counted = observer { |metrics| metrics.counter("jobs", total) }
          observe(counted)
          counted.forget_totals
          total = 50
          observe(counted)

          assert_equal [0, 0], recorder.values
        end

        it "gives a total that is not valid to the recorder as it is, to drop and report" do
          observe(
            observer do |metrics|
              [-1, nil, Float::NAN, "1"].each { |total| metrics.counter("jobs", total) }
              metrics.counter("jobs", 1, dimensions: "a")
            end
          )

          assert_equal([-1, nil, "NaN", "1", 1], recorder.values.map { |v| v.is_a?(Float) ? v.to_s : v })
        end
      end

      it "reports a value that cannot be recorded, and records the others" do
        # Raises as its dimensions are read.
        dimensions = Class.new(Hash) { def each_pair = raise("no pairs") }.new
        dimensions[:a] = 1
        observe(
          observer do |metrics|
            assert metrics.counter("jobs", 1, dimensions: dimensions)
            assert metrics.gauge("size", 1)
          end
        )

        assert_equal [[:counter, "jobs", "no pairs"]], recorder.failures
        assert_equal [1], recorder.values
      end

      it "records what each call was given, whatever the block changes afterwards" do
        observe(
          observer do |metrics|
            name       = +"size"
            dimensions = {}
            %w[a b].each do |queue|
              dimensions[:queue] = queue
              metrics.gauge(name, 1, dimensions: dimensions)
            end
            name << "!"
          end
        )

        assert_equal([["size", {"queue" => "a"}], ["size", {"queue" => "b"}]],
                     recorder.records.map { |record| record.values_at(1, 4) })
      end

      it "reports once that its block raised, recording nothing that it had reported" do
        [NotImplementedError, SystemStackError, SecurityError, NoMemoryError, KeyError].each do |error|
          capture.clear
          failing = observer do |metrics|
            metrics.gauge("size", 1)
            raise error, "boom"
          end
          2.times { observe(failing) }

          assert_empty recorder.values
          assert_equal 1, capture.events.size
          event = capture.events.first

          assert_equal :error, event.level
          assert_match(/\AThe observe_metrics block of Pool \(.*observer_test.rb:\d+\) raised an /, event.message)
          assert_equal "boom", event.exception.message
        end
      end

      it "hands over every value when a name, unit, or dimensions is an object that answers nothing" do
        observe(
          observer do |metrics|
            metrics.gauge("size", 1)
            metrics.gauge("size", 2, unit: BasicObject.new, dimensions: BasicObject.new)
            metrics.gauge(BasicObject.new, 3)
          end
        )

        assert_equal [1, 2, 3], recorder.values
      end

      it "raises any other exception, or reports only its class when asked to" do
        [UnusualError, Interrupt].each do |error|
          capture.clear
          failing = observer { raise error, "s3cret" }

          assert_raises(error) { failing.observe }
          assert_empty capture.events
          SemanticLogger::Logger.stub(:processor, Struct.new(:logger).new(capture)) do
            2.times { assert_nil failing.observe(only_raise: SystemExit) }
          end

          assert_equal 1, capture.events.size
          assert_match(/ raised #{error.name}\. Further exceptions are not reported\.\z/, capture.events.first.message)
          assert_nil capture.events.first.exception
        end
      end

      it "raises only the exceptions it is given, of that class or a subclass" do
        ending      = observer { raise SystemExit }
        interrupted = observer { raise Interrupt }

        assert_raises(SystemExit) { ending.observe }
        assert_raises(SystemExit) { ending.observe(only_raise: SystemExit) }
        assert_raises(Interrupt) { interrupted.observe(only_raise: SignalException) }
        SemanticLogger::Logger.stub(:processor, Struct.new(:logger).new(capture)) do
          assert_nil ending.observe(only_raise: SignalException)
        end

        assert_match(/ raised SystemExit\./, capture.events.first.message)
      end

      it "reports that its block raised the next time when reporting it raised" do
        failing = observer { raise "boom" }
        SemanticLogger::Logger.stub(:processor, -> { raise "no processor" }) { failing.observe }
        2.times { observe(failing) }

        assert_equal 1, capture.events.size
      end

      it "does not raise when it cannot report that its block raised" do
        failing = observer { raise "boom" }

        SemanticLogger::Logger.stub(:processor, -> { raise "no processor" }) { assert_nil failing.observe }
      end

      it "reports a block whose scope and file are in different encodings" do
        failing = observer("Caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)) { raise "boom" }
        failing.instance_variable_get(:@block).define_singleton_method(:source_location) { ["/tmp/caf\u00E9.rb", 1] }
        observe(failing)

        assert_equal ["The observe_metrics block of Caf\u00E9 (/tmp/caf\u00E9.rb:1) raised an exception. " \
                      "Further ones are not reported."], capture.events.map(&:message)
      end

      it "reports once that its block was slow, without interrupting it" do
        slow  = observer(nil) { |metrics| metrics.gauge("size", 1) }
        times = [0.0, 3.24, 10.0, 15.0]
        slow.stub(:monotonic, -> { times.shift }) { 2.times { observe(slow) } }

        assert_equal [1, 1], recorder.values
        assert_equal 1, capture.events.size
        assert_equal :warn, capture.events.first.level
        assert_match(/\AThe observe_metrics block \(.*\) took 3.2 seconds/, capture.events.first.message)
      end

      it "does not call its block once removed" do
        calls   = 0
        removed = observer { calls += 1 }

        refute_predicate removed, :removed?
        assert removed.remove
        assert removed.remove
        assert_predicate removed, :removed?
        observe(removed)

        removed.read { flunk }

        assert_equal 0, calls
      end

      it "can remove itself from its block" do
        calls    = 0
        removing = observer do |metrics|
          calls += 1
          removing.remove
          metrics.gauge("size", 1)
        end
        2.times { observe(removing) }

        assert_equal 1, calls
        assert_equal [1], recorder.values
      end
    end

    describe SemanticLogger::Metric::Observers do
      include SignalTrapHelper
      include ForkedChildHelper

      let(:observers) { SemanticLogger::Metric::Observers.new }
      let(:recorder) { FakeRecorder.new }

      def add(&)
        observers.add(SemanticLogger::Metric::Observer.new("Pool", &))
      end

      it "reads each observer, in the order they were added, other than those removed" do
        add { |metrics| metrics.gauge("a", 1) }
        removed = add { |metrics| metrics.gauge("b", 2) }
        add { |metrics| metrics.gauge("c", 3) }
        removed.remove

        assert observers.observe(recorder)
        assert_equal [1, 3], recorder.values
      end

      it "records what they reported only once all of them were read, even if one raised" do
        values = []
        add { |metrics| metrics.gauge("a", 1) }
        add { raise(SystemStackError, "boom") }
        add do |metrics|
          values = recorder.values
          metrics.gauge("c", 3)
        end

        SemanticLogger::Logger.stub(:processor, Struct.new(:logger).new(SemanticLogger::Test::CaptureLogEvents.new)) do
          assert observers.observe(recorder)
        end

        assert_empty values
        assert_equal [1, 3], recorder.values
      end

      it "reads nothing without observers" do
        refute observers.observe(recorder)
      end

      it "lets go of the observers removed once another one is added" do
        removed = add(&:itself)
        removed.remove
        added = add(&:itself)

        assert_equal [added], observers.instance_variable_get(:@observers)
      end

      it "adds every observer added by several threads" do
        observers # Created now, since each thread could otherwise create its own: `let` takes no lock.
        Array.new(10) { Thread.new { 20.times { add(&:itself) } } }.each(&:join)

        assert_equal 200, observers.instance_variable_get(:@observers).size
      end

      it "can be added to in a signal trap, where it reads nothing" do
        calls = 0
        in_signal_trap { add { calls += 1 } }

        refute(in_signal_trap { observers.observe(recorder) })
        assert_equal 0, calls
        assert observers.observe(recorder)
        assert_equal 1, calls
      end

      it "does not wait for another thread that reads them" do
        started  = Queue.new
        continue = Queue.new
        add do
          started << true
          continue.pop
        end
        thread = Thread.new { observers.observe(recorder) }
        started.pop

        refute observers.observe(recorder)
        continue << true

        assert thread.value
      end

      it "does not read them again from a block" do
        result = nil
        add { result = observers.observe(recorder) }

        assert observers.observe(recorder)
        refute result
      end

      it "can read them again after a block raised something other than a StandardError" do
        raises = true
        add { raise(Interrupt) if raises }
        assert_raises(Interrupt) { observers.observe(recorder) }
        raises = false

        assert observers.observe(recorder)
      end

      it "reads them in a child forked by a block, while they are being read" do
        forked = false
        output = nil
        add do
          next if forked

          # Before it forks, so that the child does not fork again.
          forked = true
          output = in_forked_child do
            observers.renew_after_fork(keep: false)
            observers.observe(recorder).inspect
          end
        end

        assert observers.observe(recorder)
        assert_equal "true", output
      end

      it "forgets the running totals in a forked child, but not in a process started by Process.daemon" do
        total = 1
        add { |metrics| metrics.counter("jobs", total) }
        observers.observe(recorder)
        total = 5
        observers.renew_after_fork(keep: true)
        observers.observe(recorder)
        total = 10
        observers.renew_after_fork(keep: false)
        observers.observe(recorder)
        total = 12
        observers.observe(recorder)

        assert_equal [0, 4, 0, 2], recorder.values
      end
    end

    describe "#observe_metrics" do
      include ForkedChildHelper

      let(:logger) { SemanticLogger["MyApp::Pool"] }
      let(:appender) { InMemoryMetricAppender.new }
      let(:registered) { [] }

      # Registers the block, and removes it after the test.
      def register(&)
        logger.observe_metrics(&).tap { |observer| registered << observer }
      end

      after do
        registered.each(&:remove)
        SemanticLogger.remove_appender(appender)
      end

      it "reads the block at each collection, only once a metric appender is added" do
        calls = 0
        register do |metrics|
          calls += 1
          metrics.gauge("pool.size", calls, unit: "{connection}", dimensions: {pool: "main"})
        end
        SemanticLogger.flush

        assert_equal 0, calls
        SemanticLogger.add_appender(metric: appender)

        assert_equal 0, calls
        SemanticLogger.flush
        point = appender.points.first

        assert_equal 1, calls
        assert_equal [:gauge, "pool.size", 1, "{connection}", {"pool" => "main"}],
                     [point.kind, point.name, point.value, point.unit, point.dimensions]
        assert_operator appender.snapshots.first.end_time, :>=, point.time
      end

      it "does not count what was counted while no metric appender was present" do
        total = 1
        register { |metrics| metrics.counter("pool.checkouts", total) }
        SemanticLogger.add_appender(metric: appender)
        SemanticLogger.flush
        SemanticLogger.remove_appender(appender)
        total = 100
        SemanticLogger.add_appender(metric: appender)
        SemanticLogger.flush
        total = 103
        SemanticLogger.flush

        assert_equal 3, appender.points.select { |point| point.name == "pool.checkouts" }.sum(&:value)
      end

      it "stops once removed" do
        calls    = 0
        observer = register { calls += 1 }
        SemanticLogger.add_appender(metric: appender)
        SemanticLogger.flush
        observer.remove
        SemanticLogger.flush

        assert_equal 1, calls
      end

      it "can flush from its block" do
        register do |metrics|
          metrics.gauge("pool.size", 1)
          SemanticLogger.flush
        end
        SemanticLogger.add_appender(metric: appender)
        SemanticLogger.flush

        assert_includes appender.points.map(&:name), "pool.size"
      end

      it "carries on in a forked child, without what its parent counted" do
        total = 1
        register { |metrics| metrics.counter("pool.checkouts", total) }
        SemanticLogger.add_appender(metric: appender)
        SemanticLogger.flush
        total  = 10
        output = in_forked_child do
          appender.snapshots.clear
          SemanticLogger.flush
          total = 12
          SemanticLogger.flush
          appender.points.sum(&:value).to_s
        end

        assert_equal "2", output
      end

      it "needs a block" do
        assert_raises(ArgumentError) { logger.observe_metrics }
        assert_raises(ArgumentError) { SemanticLogger::Test::CaptureLogEvents.new.observe_metrics }
      end

      it "leaves out the block with a stand-in for the processor that does not collect" do
        SemanticLogger::Logger.stub(:processor, Object.new) do
          refute_predicate logger.observe_metrics { flunk }, :removed?
        end
      end
    end
  end
end
