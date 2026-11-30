# The SDK, since "opentelemetry/logs" alone does not define OpenTelemetry.logger_provider, nor, as of
# opentelemetry-logs-api 0.6, does loading that gem.
begin
  require "opentelemetry-logs-sdk"
rescue LoadError
  raise LoadError,
        "Gem opentelemetry-logs-sdk is required for logging to Open Telemetry. " \
        'Please add the gem "opentelemetry-logs-sdk" to your Gemfile.'
end

# Open Telemetry Appender
#
#   Writes log entries to Open Telemetry, as log records through its Logs API.
#
#   Deprecated: use `appender: :otlp`, which sends log records over OTLP/HTTP without the Open
#   Telemetry gems. To be removed in v7.
#
module SemanticLogger
  module Appender
    class OpenTelemetry < SemanticLogger::Subscriber
      attr_reader :name, :version, :provider

      # Keeps the Open Telemetry context of the thread that logs each entry, which #log emits the record in.
      CAPTURE_CONTEXT = ->(log) { log.capture(:open_telemetry, ::OpenTelemetry::Context.current) }

      # Create a Open Telemetry Logger appender instance.
      #
      # Parameters
      #   name: [String]
      #     Name of the Open Telemetry logger, which is the instrumentation scope of every log record
      #     it emits.
      #     Default: "SemanticLogger"
      #
      #   version: [String]
      #     Version of that instrumentation scope.
      #     Default: SemanticLogger::VERSION
      #
      # The formatter maps each log entry to an Open Telemetry log record, returning the keyword
      # arguments for `Logger#on_emit` other than `context:`.
      # Default: SemanticLogger::Formatters::OpenTelemetry
      #
      # A metric-only entry, a metric without a message or an exception, is left out, since it is
      # meant for the metric subscribers. To send them as log records with no body, their metric in
      # the attributes, set `metrics: true`.
      #
      # Example
      #    SemanticLogger.add_appender(appender: :open_telemetry)
      def initialize(name: "SemanticLogger",
                     version: SemanticLogger::VERSION,
                     formatter: nil,
                     **args,
                     &)
        # Base#initialize (via Subscriber) overwrites @name with the class name,
        # so call super first and then assign our own attributes.
        super(formatter: formatter, **args, &)
        # After super, so that options it refuses raise without the warning as well.
        Deprecation.warn(
          "SemanticLogger::Appender::OpenTelemetry (appender: :open_telemetry) is deprecated and will be removed " \
          "in v7. Use appender: :otlp, which sends log records over OTLP/HTTP without the OpenTelemetry gems."
        )

        @name      = name
        @version   = version
        @provider  = ::OpenTelemetry.logger_provider
        # Not @logger, which holds the internal logger that this appender reports its own problems
        # to, as every appender does (see Subscriber#logger).
        @open_telemetry_logger = @provider.logger(name: @name, version: @version)
        warn_configured_without_logs if configured_without_logs?
      end

      # Returns [Array<#call>] the captures of its formatter, and that of the Open Telemetry context of
      # the thread that logs each entry (see #log).
      def source_captures
        [*super, CAPTURE_CONTEXT]
      end

      # Emits the log record the formatter returns, in the Open Telemetry context captured when the
      # entry was logged, so that the record is correlated with the trace and span active then.
      def log(log)
        context = log.captured(:open_telemetry) || ::OpenTelemetry::Context.current
        @open_telemetry_logger.on_emit(**format_log(log), context: context)
        true
      end

      # Flush all pending logs.
      def flush
        return unless @provider

        @provider.force_flush if @provider.respond_to?(:force_flush)
      rescue StandardError => e
        # Swallow to avoid noisy shutdown exceptions.
        logger.warn("Flush failed", e)
      end

      # Close the appender and release resources.
      def close
        return unless @provider

        @provider.shutdown if @provider.respond_to?(:shutdown)
      rescue StandardError => e
        logger.warn("Shutdown failed", e)
      ensure
        @provider = nil
        super
      end

      private

      # Whether OpenTelemetry has the SDK's tracer provider, but no logger provider, such as when the SDK
      # was configured before this appender loaded the logs SDK. Before the SDK is configured, the API's
      # proxy stands in for both. A logger provider may still be set, which the proxy then passes on to.
      def configured_without_logs?
        provider.instance_of?(::OpenTelemetry::Internal::ProxyLoggerProvider) &&
          ::OpenTelemetry.tracer_provider.is_a?(::OpenTelemetry::SDK::Trace::TracerProvider)
      end

      def warn_configured_without_logs
        logger.warn(
          "OpenTelemetry has a tracer provider but no logger provider, so log entries are discarded unless one " \
          "is set. Require \"opentelemetry-logs-sdk\" before OpenTelemetry::SDK.configure, set " \
          "OpenTelemetry.logger_provider, or use appender: :otlp."
        )
      end

      # Use the Open Telemetry formatter by default: #log emits the log record it returns.
      def default_formatter
        SemanticLogger::Formatters::OpenTelemetry.new
      end
    end
  end
end
