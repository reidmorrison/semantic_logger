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
        # Returns a frozen copy of a String that could change, or the value itself when it is anything
        # else, without calling any of its methods, which could raise: a Class compares their classes.
        def self.copy(value)
          case value
          when String
            value.frozen? ? value : value.dup.freeze
          else
            value
          end
        end

        # Keeps copies of what the block could change before the reading is recorded, such as a Hash of
        # dimensions that it uses again: the dimensions as they are recorded, or as they are when
        # reading them raises, which is then reported as they are recorded.
        def initialize(kind:, name:, value:, unit:, dimensions:)
          name = Reading.copy(name)
          unit = Reading.copy(unit)
          begin
            dimensions = Aggregator.normalize_dimensions(dimensions) if Hash === dimensions # rubocop:disable Style/CaseEquality
          rescue StandardError
            # Kept as they are.
          end
          super
        end

        # Returns [true|false] whether it is a running total that is valid, rather than one for the
        # Collector to drop and report (see Validator).
        def running_total?
          kind == :counter && Validator.problem(kind, name, value, dimensions).nil?
        end

        # Returns [Array] what identifies its series among those of its observer, whichever way its name
        # and dimensions are written.
        def series
          [Aggregator.metric_name(name), unit, Aggregator.normalize_dimensions(dimensions || {})]
        end
      end

      # What the block is given, to report the values it reads. Its methods never raise a StandardError,
      # and return true: a value that is not valid is dropped, and reported, once the block returns. One
      # whose name or dimensions are an object without the methods of Object, a BasicObject, is dropped
      # too, but may not be reported, or as a failure of the collector.
      class Readings
        # on_reading: called with each Reading.
        def initialize(&on_reading)
          @on_reading = on_reading
        end

        # Reports the current value of a gauge, whose values must not be added together, such as how
        # much of a pool is in use. See Base#gauge.
        def gauge(name, value, unit: nil, dimensions: nil)
          report(Reading.new(:gauge, name, value, unit, dimensions))
        end

        # Reports the running total of a counter, such as the number of times that a pool was used
        # since it was created: its increase since the previous collection is added to the counter.
        # See Base#increment.
        def counter(name, total, unit: nil, dimensions: nil)
          report(Reading.new(:counter, name, total, unit, dimensions))
        end

        # Reports the current total of an up-down counter, such as the number of connections in a pool,
        # which can be added together, such as those in use and those idle. May be negative.
        def up_down_counter(name, total, unit: nil, dimensions: nil)
          report(Reading.new(:up_down_counter, name, total, unit, dimensions))
        end

        private

        def report(reading)
          @on_reading.call(reading)
          true
        end
      end

      # The running total of each counter series at the previous collection, and at the current one. It
      # keeps no others, so that series that are no longer reported cannot use up the memory.
      class Totals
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

        # Ends a collection: its totals become those of the previous one.
        def completed
          @previous = @current
          @current  = {}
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

      # Calls the block. Returns [Array<Reading>|nil] what it reported, for #record, or nil once removed.
      #
      # When the block raises, reports that once, and returns nil: what it had reported may be only some
      # of what belongs together, such as the values of a total, so none of it is recorded. Its running
      # totals are kept, so that the next collection includes what was counted meanwhile. It is never
      # interrupted: once it has taken longer than SLOW_SECONDS, reports that once. Asked on one thread at
      # a time (see Observers).
      #
      # Raises an exception of any other class than those rescued first, since it can be meant for the code
      # that called it, such as that of a timeout, or Interrupt. Given `any_exception: true`, on the
      # collector's own thread, which it would end, raises only SystemExit, which ends the process, and
      # reports only the class of any other, since its message is not known to be safe to write.
      def observe(any_exception: false)
        block = @block
        return unless block

        start    = monotonic
        readings = []
        begin
          read { |reading| readings << reading }
          readings
        rescue StandardError, ScriptError, SystemStackError, SecurityError, NoMemoryError => e
          report(:failed, :error, block, "raised an exception. Further ones are not reported.", e)
          nil
        rescue SystemExit
          raise
        rescue Exception => e
          raise unless any_exception

          report(:failed, :error, block, "raised #{Utils.exception_name(e)}. Further exceptions are not reported.")
          nil
        ensure
          report_slow(block, monotonic - start)
        end
      end

      # Records what the block reported (see #observe), nothing when nil, with the recorder, the
      # Collector, which drops and reports a value that is not valid, as it does for any metric call.
      #
      # It takes its running totals only now, once its block has returned, so that those forgotten while
      # the block was called (see #forget_totals) are not counted from.
      def record(readings, recorder)
        return unless readings

        totals = @totals
        readings.each { |reading| record_reading(recorder, totals, reading) }
        totals.completed
      end

      # Forgets the running totals, so that the next one of each series is its first (see
      # Totals#increase).
      def forget_totals
        @totals = Totals.new
      end

      private

      # Records one value. A failure, such as for dimensions that raise as they are read, is reported as
      # it is for any metric call.
      def record_reading(recorder, totals, reading)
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
          :slow, :warn, block,
          "took #{seconds.round(1)} seconds. Collecting metrics waits for it, so keep it quick, such as without " \
          "network calls. Further slow calls are not reported."
        )
      end

      # Reports the problem with the block to the internal logger, once. Best effort, so that failing to
      # report it never keeps the other observers from being read.
      def report(problem, level, block, text, exception = nil)
        return if @reported[problem]

        Logger.processor.logger.public_send(level, Utils.join_texts(describe(block), " ", text), exception)
        # Only now, so that it is reported the next time when reporting it raised.
        @reported[problem] = true
      rescue StandardError
        nil
      end

      def describe(block)
        texts = ["The observe_metrics block"]
        texts.push(" of ", scope) if scope
        file, line = block.source_location
        texts.push(" (", file, ":", line.to_s, ")") if file
        Utils.join_texts(*texts)
      end

      def monotonic = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
    end
  end
end
