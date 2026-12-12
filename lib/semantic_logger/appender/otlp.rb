# Send log entries to an OpenTelemetry collector, or any other server that receives OTLP/HTTP, as OTLP
# log records, in the binary Protobuf encoding of OTLP (http/protobuf) by default, or as OTLP/JSON
# (http/json). Needs no OpenTelemetry gems, nor the google-protobuf gem.
#
# Example:
#   SemanticLogger.add_appender(appender: :otlp)
#
#   SemanticLogger.add_appender(
#     appender: :otlp,
#     url:      "https://otlp.example.com",
#     header:   {"Authorization" => "Bearer TOKEN"}
#   )
#
# It is batched by default: each batch of log entries is posted as one ExportLogsServiceRequest to
# `<url>/v1/logs`, with the resource of the process, and one ScopeLogs for each logger name in the
# batch, its instrumentation scope named after it, such as "MyApp::Orders". Each entry is a LogRecord,
# from Formatters::Otlp.
#
# Each record is linked to the trace it was logged in, from the span that was current on the thread
# that logged it, when the opentelemetry-api gem is loaded, or else from the named tags `trace_id`
# and `span_id`, when the application sets them (see Otlp::TraceContext).
#
# Responses: as for Appender::Http, except that a 502 or 504 is sent again too, as OTLP/HTTP asks (see
# Otlp::Exporter#wrote_nothing?). A partial success, where the server stored only some of the
# records, is reported on the internal logger, and the rest are not sent again.
#
# Options:
#   formatter: [SemanticLogger::Formatters::Otlp]
#     Maps each log entry to a LogRecord: Formatters::Otlp, or a subclass of it. Any other
#     formatter, or a formatter block, raises ArgumentError, since what it returns is not a
#     LogRecord.
#     Default: SemanticLogger::Formatters::Otlp
#
# The other options, and the environment variables that they take their defaults from, are those
# of SemanticLogger::Otlp::Exporter, with LOGS for SIGNAL, such as OTEL_EXPORTER_OTLP_LOGS_ENDPOINT,
# and of Appender::Http, such as `level:` and `filter:`. A metric-only entry, a metric without a
# message or an exception, is left out, unless `metrics: true` is given, since it is meant for the
# metric appenders.
#
# While the appender is added, the trace context of each log call is captured on the thread that
# logged it, for its formatter to write (see Subscriber#source_captures).
module SemanticLogger
  module Appender
    class Otlp < SemanticLogger::Appender::Http
      include SemanticLogger::Otlp::Exporter

      # Returns [SemanticLogger::Otlp::Signal] the logs signal.
      def otlp_signal = SemanticLogger::Otlp::Signal::LOGS

      # Sets the formatter, as Subscriber#formatter= does, raising ArgumentError, and keeping the one it
      # had, for one that is not a Formatters::Otlp, since the appender sends what it returns as a
      # LogRecord.
      def formatter=(formatter)
        previous = @formatter
        super
        return if @formatter.is_a?(SemanticLogger::Formatters::Otlp)

        refused        = @formatter
        self.formatter = previous
        raise(
          ArgumentError,
          "The :otlp appender needs a formatter that returns an OTLP LogRecord: " \
          "SemanticLogger::Formatters::Otlp, or a subclass of it, not: #{refused.class}"
        )
      end

      # Posts the log entry in one request.
      def log(log)
        batch([log])
      end

      # Posts the log entries in one request, with one ScopeLogs for each logger name. Returns true once
      # the server accepted it, and raises when it did not, or could not be reached. The export timeout
      # starts once the request is ready to send: a batch that runs out of time before it is sent is
      # sent again, so one that takes longer than that to format, encode, and compress would otherwise
      # run out of time each time, and hold up the entries behind it until the worker thread stops.
      def batch(logs)
        scopes = Hash.new { |hash, name| hash[name] = [] }
        logs.each { |log| scopes[log.name] << format_log(log) }
        export(request(scopes), timeout: export_timeout)
      end

      # Batched by default, since OTLP sends log records in batches.
      def batch_by_default?
        true
      end

      # Its #batch formats each entry with #format_log, so any Formatters::Otlp can be batched.
      def batch_refusal
        nil
      end

      # Whether the exception was caused by the entries sent (see Appender::Http#message_error?),
      # including a record that the binary encoding cannot write, such as one from a subclass of
      # Formatters::Otlp with a field that a LogRecord does not have.
      def message_error?(exception)
        exception.is_a?(SemanticLogger::Otlp::Protobuf::Error) || super
      end

      private

      # Returns [Hash] the ExportLogsServiceRequest of the records, by the name of their logger.
      def request(scopes)
        SemanticLogger::Otlp::LogsData.request(request_resource, scopes)
      end

      def default_formatter
        SemanticLogger::Formatters::Otlp.new
      end
    end
  end
end
