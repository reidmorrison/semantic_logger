module SemanticLogger
  module Test
    # Replaces a singleton method of an object, such as a class's `logger`, with one that returns the given
    # value, for the duration of a block, and puts back the method that was there before, even when the
    # block raises. So the Minitest helpers need no mocking library (`Object#stub` is in the separate
    # minitest-mock gem since Minitest 6). Not thread-safe, like `Object#stub`.
    class SingletonMethodStub
      # Yields the object to the block while its method `method_name` returns `value`, and returns the
      # block's value.
      def self.with(object, method_name, value, &)
        new(object, method_name).with(value, &)
      end

      def initialize(object, method_name)
        @singleton   = object.singleton_class
        @object      = object
        @method_name = method_name
      end

      def with(value)
        unless @object.respond_to?(@method_name, true)
          raise(NameError, "undefined method '#{@method_name}' for #{@object.inspect}, which cannot be stubbed")
        end

        original   = own_method
        visibility = own_visibility if original
        # Defined over the original, rather than after removing it, so that another thread calling the
        # method meanwhile, such as a server thread that logs, never finds it missing.
        redefine { |*_args, **_kwargs, &_block| value }
        begin
          yield(@object)
        ensure
          restore(original, visibility)
        end
      end

      private

      # The method the singleton class defines itself, not one it inherits, which needs no putting back.
      def own_method
        return unless @singleton.method_defined?(@method_name, false) ||
                      @singleton.private_method_defined?(@method_name, false)

        @singleton.instance_method(@method_name)
      end

      # Defines the method, as the block or the given method, over the one there, without Ruby's warning that it
      # was redefined, which aliasing the method to itself first leaves out, as ActiveSupport does.
      def redefine(method = nil, &)
        if @singleton.method_defined?(@method_name, false) || @singleton.private_method_defined?(@method_name, false)
          @singleton.send(:alias_method, @method_name, @method_name)
        end
        if method
          @singleton.send(:define_method, @method_name, method)
        else
          @singleton.send(:define_method, @method_name, &)
        end
      end

      def own_visibility
        if @singleton.private_method_defined?(@method_name, false)
          :private
        elsif @singleton.protected_method_defined?(@method_name, false)
          :protected
        else
          :public
        end
      end

      # Puts back the original over the stub, or removes the stub when there was none, so that the
      # inherited method is called again.
      def restore(original, visibility)
        if original
          redefine(original)
          @singleton.send(visibility, @method_name)
        elsif @singleton.method_defined?(@method_name, false) || @singleton.private_method_defined?(@method_name, false)
          @singleton.send(:remove_method, @method_name)
        end
      end
    end

    module Minitest
      # Returns [Array<SemanticLogger::Log>] the log events from Semantic Logger
      # captured whilst executing the supplied block.
      #
      # Pass `klass:` to capture only the log events of that class's logger.
      #
      # Notes:
      # - All log messages are returned regardless of the global default log level.
      # - Needs no mocking library: the logger or the processor is replaced for the duration of the block
      #   (see SingletonMethodStub), and put back when it returns or raises.
      def semantic_logger_events(klass: nil, silence: :trace, &block)
        logger = SemanticLogger::Test::CaptureLogEvents.new
        if klass
          SingletonMethodStub.with(klass, :logger, logger, &block)
        elsif silence
          SemanticLogger.silence(silence) do
            SingletonMethodStub.with(SemanticLogger::Logger, :processor, logger, &block)
          end
        else
          SingletonMethodStub.with(SemanticLogger::Logger, :processor, logger, &block)
        end
        logger.events
      end

      # Returns [Array<SemanticLogger::Test::MetricEvent>] the metric calls (`increment`, `time`,
      # `record`, and `gauge`) captured whilst executing the supplied block, as they were made, before they are
      # aggregated, whether or not a metric appender is present.
      #
      #   metrics = semantic_logger_metrics { Signup.new.call(user) }
      #   assert_metric(metrics, name: "users.signup", kind: :counter, value: 1)
      #
      # Each `observe_metrics` block registered meanwhile is called once, after the supplied block, and the
      # values it reports are captured too (see CaptureLogEvents#read_observers).
      #
      # Pass `klass:` to capture only the metric calls made through that class's logger. Their scope is
      # then nil, since the capture stands in for the logger and is not told its name. Without `klass:`,
      # each captured call has the name of the logger that made it as its scope (see
      # SemanticLogger::Test::MetricEvent).
      def semantic_logger_metrics(klass: nil)
        logger = SemanticLogger::Test::CaptureLogEvents.new
        target = klass ? [klass, :logger] : [SemanticLogger::Logger, :processor]
        SingletonMethodStub.with(*target, logger) do |stubbed|
          yield(stubbed)
          # Still stubbed, so that what the blocks record or log otherwise is captured too.
          logger.read_observers
        end
        logger.metric_events
      end

      # Verify that one of the captured metric calls has all the given attributes, and return it.
      #
      #   metrics = semantic_logger_metrics { Signup.new.call(user) }
      #   assert_metric(metrics, name: "users.signup", kind: :counter, value: 1)
      #   assert_metric(metrics, name: "supplier.add_user", kind: :histogram, unit: "s", value: Float)
      #   assert_metric(metrics, name: "users.signup", scope: "Signup")
      #
      # `scope:` is the name of the logger that made the call (see SemanticLogger::Test::MetricEvent). It is
      # nil for the metric calls captured with `klass:`, since the capture stands in for the logger and is
      # not told its name.
      #
      # metrics: [Array<SemanticLogger::Test::MetricEvent>|SemanticLogger::Test::MetricEvent]
      #   The metric calls captured, such as by #semantic_logger_metrics, or one of them.
      #
      # An expected value may be :nil, a Class, a Range, a Regexp, or any value to compare with (see
      # SemanticLogger::Test::MetricEvent#matches?). An attribute that is not given is not checked.
      def assert_metric(metrics, name:, kind: nil, value: nil, unit: nil, dimensions: nil, scope: nil)
        metrics  = Array(metrics)
        expected = {name: name, kind: kind, value: value, unit: unit, dimensions: dimensions, scope: scope}.compact
        metric   = metrics.find { |captured| captured.matches?(**expected) }

        failure = lambda do
          captured = metrics.map { |captured_metric| "  #{captured_metric.to_h.inspect}" }
          "No metric matching #{expected.inspect} was captured. Captured #{metrics.size} metric(s):\n" \
            "#{captured.join("\n")}"
        end

        assert metric, failure # rubocop:disable Minitest/AssertWithExpectedArgument -- the message, as a Proc
        metric
      end

      # Verify a single log event has all the required attributes.
      def assert_semantic_logger_event(event, level: nil, name: nil, message: nil, message_includes: nil,
                                       payload: nil, payload_includes: nil,
                                       exception: nil, exception_includes: nil, backtrace: nil, call_site: nil,
                                       thread_name: nil, tags: nil, named_tags: nil, context: nil,
                                       level_index: nil, duration: nil, time: nil,
                                       metric: nil, metric_amount: nil, dimensions: nil)
        assert event, "No log event occurred"

        assert_semantic_logger_entry(event, :message, message)
        assert_semantic_logger_entry(event, :name, name)
        assert_semantic_logger_entry(event, :level, level)
        assert_semantic_logger_entry(event, :thread_name, thread_name)
        assert_semantic_logger_entry(event, :tags, tags)
        assert_semantic_logger_entry(event, :named_tags, named_tags)
        assert_semantic_logger_entry(event, :context, context)
        assert_semantic_logger_entry(event, :metric, metric)
        assert_semantic_logger_entry(event, :metric_amount, metric_amount)
        assert_semantic_logger_entry(event, :dimensions, dimensions)
        assert_semantic_logger_entry(event, :level_index, level_index)
        assert_semantic_logger_entry(event, :duration, duration)
        assert_semantic_logger_entry(event, :time, time)
        assert_semantic_logger_entry(event, :exception, exception)
        assert_semantic_logger_entry(event, :backtrace, backtrace)
        assert_semantic_logger_entry(event, :call_site, call_site)
        assert_semantic_logger_entry(event, :payload, payload)

        if message_includes
          assert_includes(
            event.message,
            message_includes,
            -> { "Expected message to include '#{message_includes}' in log event #{event.inspect}" }
          )
        end

        if payload_includes
          payload_includes.each_pair do |key, expected|
            actual = event.payload[key]

            assert_semantic_logger_entry(event, "payload #{key}", expected, actual)
          end
        end

        return unless exception_includes

        exception_includes.each_pair do |key, expected|
          actual = event.exception.send(key)

          assert_semantic_logger_entry(event, "exception #{key}", expected, actual)
        end
      end

      private

      def assert_semantic_logger_entry(event, name, expected, actual = event.send(name))
        return if expected.nil?

        case expected
        when :nil

          assert_nil actual, "Expected nil #{name} for log event: #{event.to_h.inspect}"
        when Class

          assert_kind_of expected, actual, lambda {
            "Type #{expected} expected for #{name} in log event: #{event.to_h.inspect}"
          }
        else
          assert_equal expected, actual, "Mismatched #{name} for log event: #{event.to_h.inspect}"
        end
      end
    end
  end
end
