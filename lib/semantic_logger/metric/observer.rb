module SemanticLogger
  module Metric
    # A block that reports the current values of a component, such as the size of a pool, registered
    # with `logger.observe_metrics`, which returns it, and called once at each collection of the
    # metrics, until it is removed (see #remove). See Collector and Observers.
    #
    # It knows its block, the scope that its metrics are recorded in (the name of the logger), its
    # running totals (see Totals), and which problems it has reported. Internal, apart from #remove and
    # #removed?.
    class Observer
      # Seconds that its block may take before it is reported as slow.
      SLOW_SECONDS = 1

      # A value reported by the block: for a counter, its running total.
      Reading = Data.define(:kind, :name, :value, :unit, :dimensions) do
        # Returns [true|false] whether it is a running total that is valid, rather than one for the
        # Collector to drop and report.
        def running_total?
          kind == :counter && Validator.recordable_value?(:counter, value) && !value.negative? &&
            (dimensions.nil? || dimensions.is_a?(Hash))
        end

        # Returns [Array] what identifies its series among those of its observer, whichever way its name
        # and dimensions are written.
        def series
          [Aggregator.metric_name(name), unit, Aggregator.normalize_dimensions(dimensions || {})]
        end
      end

      # What the block is given, to report the values it reads. Its methods never raise, and return
      # whether the value was recorded.
      class Readings
        # on_reading: called with each Reading.
        def initialize(&on_reading)
          @on_reading = on_reading
        end

        # Reports the current value of a gauge, whose values must not be added together, such as how
        # much of a pool is in use. See Base#gauge.
        def gauge(name, value, unit: nil, dimensions: nil)
          @on_reading.call(Reading.new(:gauge, name, value, unit, dimensions))
        end

        # Reports the running total of a counter, such as the number of times that a pool was used
        # since it was created: its increase since the previous collection is added to the counter.
        # See Base#increment.
        def counter(name, total, unit: nil, dimensions: nil)
          @on_reading.call(Reading.new(:counter, name, total, unit, dimensions))
        end
      end

      # The running total of each counter series at the previous collection, and at the current one.
      #
      # It keeps only those of the previous collection, so that series that are no longer reported cannot
      # use up the memory, unless the collection failed (see #failed).
      class Totals
        # Most running totals that it keeps after a collection that failed (see #failed).
        LIMIT = 10_000

        def initialize
          @previous = {}
          @current  = {}
        end

        # Returns [Numeric] how much the running total went up since the previous collection, and keeps it.
        #
        # 0 for the first one of a series, since what it counted before then, such as since the process
        # started, was not counted in this interval. One lower than the last started again from zero,
        # such as for a pool that was replaced, so it went up by all of it.
        def increase(reading)
          total            = reading.value
          series           = reading.series
          before           = @current.fetch(series) { @previous[series] }
          @current[series] = total
          return 0 if before.nil?

          total < before ? total : total - before
        end

        # Ends a collection: the totals of the current one become those of the previous one.
        def completed
          @previous = @current
          @current  = {}
        end

        # Ends a collection that failed, as #completed does, but also keeps the totals that the block did
        # not come to before it raised, unless there are more than LIMIT in all.
        def failed
          @current = @previous.merge(@current) if @previous.size + @current.size <= LIMIT
          completed
        end
      end

      # Returns [String|nil] the scope that its metrics are recorded in, the name of its logger.
      attr_reader :scope

      def initialize(scope, &block)
        @scope    = scope
        @block    = block
        @totals   = Totals.new
        @reported = {}
      end

      # Stops calling the block from the next collection, and lets go of it. A call under way, such as
      # one on another thread, or the one that removes it, finishes. Takes no lock, so that it can be
      # called in a signal trap, and from the block. Returns true.
      def remove
        @block = nil
        true
      end

      # Returns [true|false] whether it has been removed.
      def removed? = @block.nil?

      # Calls the block, yielding each Reading that it reports. Raises what the block raises. Does
      # nothing once removed.
      def read(&)
        @block&.call(Readings.new(&))
      end

      # Calls the block, and records what it reports with the recorder, the Collector, which drops and
      # reports a value that is not valid, as it does for any metric call.
      #
      # When the block raises, keeps what it had reported, and reports that once. It is never
      # interrupted: once it has taken longer than SLOW_SECONDS, reports that once. Asked on one thread
      # at a time (see Observers).
      def observe(recorder)
        block = @block
        return unless block

        # Those it started with, since they may be forgotten meanwhile (see #forget_totals).
        totals = @totals
        start  = monotonic
        begin
          read { |reading| record(recorder, totals, reading) }
          totals.completed
        rescue StandardError, ScriptError => e
          totals.failed
          report(:failed, :error, "#{describe(block)} raised an exception. Further ones are not reported.", e)
        ensure
          report_slow(block, monotonic - start)
        end
      end

      # Forgets the running totals, so that the next one of each series is its first (see
      # Totals#increase).
      def forget_totals
        @totals = Totals.new
      end

      private

      # Records one value, never raising into the block: a failure, such as for a dimension value whose
      # #hash raises, is reported as it is for any metric call.
      def record(recorder, totals, reading)
        value = reading.running_total? ? totals.increase(reading) : reading.value
        recorder.record(
          reading.kind, reading.name, value, unit: reading.unit, dimensions: reading.dimensions, scope: scope
        )
      rescue StandardError => e
        recorder.report_failure(reading.kind, reading.name, e)
      end

      def report_slow(block, seconds)
        return unless seconds > SLOW_SECONDS

        report(
          :slow, :warn,
          "#{describe(block)} took #{seconds.round(1)} seconds. Collecting metrics waits for it, so keep it quick, " \
          "such as without network calls. Further slow calls are not reported."
        )
      end

      # Reports the problem to the internal logger, once.
      def report(problem, level, message, exception = nil)
        return if @reported[problem]

        @reported[problem] = true
        Logger.processor.logger.public_send(level, message, exception)
      end

      def describe(block)
        where = block.source_location&.join(":")
        "The observe_metrics block#{" of #{scope}" if scope}#{" (#{where})" if where}"
      end

      def monotonic = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
    end
  end
end
