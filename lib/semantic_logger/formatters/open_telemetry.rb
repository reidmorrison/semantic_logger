module SemanticLogger
  module Formatters
    # Maps a log entry to an OpenTelemetry log record.
    #
    # Returns the keyword arguments for the OpenTelemetry Logs API's `Logger#on_emit`, other than
    # the context, which the appender captures:
    #   severity_text:   the level, such as "info"
    #   severity_number: the OpenTelemetry severity number of the level
    #   timestamp:       the time the entry was logged
    #   body:            the message, or nil when the entry has none
    #   attributes:      the named tags and the payload, then the entry's own fields
    #
    # Each named tag and payload key is an attribute of its own, the payload taking precedence
    # over a named tag of the same name. The entry's own fields use the attribute names of the
    # OpenTelemetry semantic conventions where there is one, and are otherwise prefixed with
    # "semantic_logger.", so that they do not collide with the application's keys:
    #   exception.type, exception.message, exception.stacktrace (with each exception that caused it)
    #   code.file.path, code.line.number (where the entry was logged, when it has a call site or
    #   captured a backtrace), code.function.name (when it has a call site)
    #   thread.name, process.pid
    #   semantic_logger.name, semantic_logger.tags, semantic_logger.duration_ms,
    #   semantic_logger.metric, semantic_logger.metric_amount
    #   semantic_logger.dimensions.<key>, one for each dimension of a metric
    # A named tag or payload key named like one of these is prefixed with its source, as in
    # "payload.exception.type", so that logged data cannot replace or forge the entry's own fields.
    #
    # The host, application, and environment are not attributes: they describe the process, which
    # OpenTelemetry reports in the resource of every export. The process id is, since the resource
    # holds the id of the process that configured OpenTelemetry, not of a forked child.
    #
    # An attribute value is a String, Integer, Float, true, or false, or an Array of them of one
    # type, since the OpenTelemetry SDK reports any other value as an error, which, when that error
    # is logged to this appender with the same named tags, repeats until the stack overflows. See
    # #coerce_value.
    class OpenTelemetry < Base
      # The entry's own attributes.
      EXCEPTION_TYPE       = "exception.type".freeze
      EXCEPTION_MESSAGE    = "exception.message".freeze
      EXCEPTION_STACKTRACE = "exception.stacktrace".freeze
      CODE_FILE_PATH       = "code.file.path".freeze
      CODE_LINE_NUMBER     = "code.line.number".freeze
      CODE_FUNCTION_NAME   = "code.function.name".freeze
      THREAD_NAME          = "thread.name".freeze
      PROCESS_PID          = "process.pid".freeze
      NAME                 = "semantic_logger.name".freeze
      TAGS                 = "semantic_logger.tags".freeze
      DURATION_MS          = "semantic_logger.duration_ms".freeze
      METRIC               = "semantic_logger.metric".freeze
      METRIC_AMOUNT        = "semantic_logger.metric_amount".freeze
      DIMENSIONS_PREFIX    = "semantic_logger.dimensions.".freeze

      ENTRY_ATTRIBUTES = [
        EXCEPTION_TYPE, EXCEPTION_MESSAGE, EXCEPTION_STACKTRACE, CODE_FILE_PATH, CODE_LINE_NUMBER,
        CODE_FUNCTION_NAME, THREAD_NAME, PROCESS_PID, NAME, TAGS, DURATION_MS, METRIC, METRIC_AMOUNT
      ].to_h { |name| [name, true] }.freeze

      # Prefixes for a named tag or payload key named like one of the entry's own attributes.
      NAMED_TAGS_PREFIX = "named_tags.".freeze
      PAYLOAD_PREFIX    = "payload.".freeze

      # Returns [Hash] the keyword arguments for `Logger#on_emit`.
      #
      # Unlike the JSON formatters there is no single `.to_json` boundary here:
      # the record is handed to the OTLP exporter, which requires valid UTF-8. Cleanse
      # the whole structure so binary / non UTF-8 strings cannot break the export.
      def call(log, logger)
        self.log    = log
        self.logger = logger

        Utils.encode_utf8(
          {
            severity_text:   log.level.to_s,
            severity_number: severity_number(log.level),
            timestamp:       log.time,
            body:            body,
            attributes:      attributes
          }
        )
      end

      # Returns [String] the message, or nil when the entry has none, such as a metric only entry,
      # or an exception logged without a message.
      def body
        log.cleansed_message if log.message
      end

      # Returns [Hash] the named tags and the payload, then the entry's own fields.
      #
      # A payload that is not a Hash, such as a String parsed from a request body, is submitted as a
      # single "payload" attribute.
      def attributes
        attributes = {}
        add_logged(attributes, NAMED_TAGS_PREFIX, log.named_tags) if log.named_tags.is_a?(Hash)
        if log.payload?
          add_logged(attributes, PAYLOAD_PREFIX, log.payload.is_a?(Hash) ? log.payload : {payload: log.payload})
        end
        add_entry(attributes)
        add_exception(attributes)
        attributes
      end

      private

      # Adds each key and value of a named tags or payload Hash, prefixing a key named like one of
      # the entry's own attributes with its source.
      def add_logged(attributes, prefix, hash)
        hash.each_pair do |key, value|
          add(attributes, logged_name(prefix, Utils.encode_utf8_string(key.to_s)), value)
        end
      end

      # Returns [String] the attribute name of a named tags or payload key, prefixed with its source when it
      # is named like one of the entry's own attributes, so that it never replaces one.
      def logged_name(prefix, name)
        entry_attribute?(name) || name.start_with?(DIMENSIONS_PREFIX) ? prefix + name : name
      end

      # Whether the formatter writes an attribute of the entry itself of that name (see ENTRY_ATTRIBUTES),
      # so that a payload or named tag key of that name is prefixed with its source.
      def entry_attribute?(name)
        ENTRY_ATTRIBUTES.key?(name)
      end

      def add_entry(attributes)
        add(attributes, NAME, log.name) if entry_attribute?(NAME)
        add(attributes, THREAD_NAME, log.thread_name)
        add(attributes, PROCESS_PID, pid) if entry_attribute?(PROCESS_PID)

        add_code(attributes)

        add(attributes, TAGS, log.tags) if log.tags && !log.tags.empty?
        add(attributes, DURATION_MS, log.duration)
        add(attributes, METRIC, log.metric)
        add(attributes, METRIC_AMOUNT, log.metric_amount)
        add_dimensions(attributes)
      end

      # Each dimension of a metric is an attribute of its own, so that it can be queried.
      def add_dimensions(attributes)
        return unless log.dimensions?

        log.dimensions.each_pair do |key, value|
          add(attributes, DIMENSIONS_PREFIX + Utils.encode_utf8_string(key.to_s), value)
        end
      end

      # Where the entry was logged (see Log#file_name_and_line). Not the logged exception's backtrace,
      # whose location is in its stacktrace.
      def add_code(attributes)
        file, line = log.file_name_and_line(from_exception: false)
        return unless file

        add(attributes, CODE_FILE_PATH, file)
        add(attributes, CODE_LINE_NUMBER, line)
        add(attributes, CODE_FUNCTION_NAME, log.call_site&.label)
      end

      # The logged exception, with the backtrace of each exception that caused it in its stacktrace.
      # With `log_exception_details`, the message is followed by the detail Ruby adds to it, on a
      # line of its own, as in Exception#detailed_message. They are joined whatever the encoding of
      # the message, such as ISO-8859-1, since the detail is always UTF-8.
      #
      # The type is the class as Utils.exception_name names it, as every formatter does: as Ruby names
      # it, without asking the class, such as `#<Class:0x000...>` for an anonymous class. The
      # message is read with Utils.exception_message, so that a #message that raises, or does not
      # return a String, cannot lose the entry.
      def add_exception(attributes)
        exception = log.exception
        return unless exception

        add(attributes, EXCEPTION_TYPE, Utils.exception_name(exception))
        message = Utils.exception_message(exception)
        details = exception_details_for(exception)
        add(attributes, EXCEPTION_MESSAGE, details ? Utils.join_texts(message, "\n", details) : message)
        stacktrace = exception_backtrace
        add(attributes, EXCEPTION_STACKTRACE, stacktrace) unless stacktrace.empty?
      end

      # Adds the value as an attribute, unless it is nil.
      def add(attributes, name, value)
        attributes[name] = coerce_value(value) unless value.nil?
      end

      # An attribute value: a primitive, or an Array of primitives of one type. The elements of an
      # Array that mixes types, such as [1, "two"], are all written as Strings.
      def coerce_value(v)
        return coerce_element(v) unless v.is_a?(Array)

        values = v.map { |e| coerce_element(e) }.compact
        one_type?(values) ? values : values.map(&:to_s)
      end

      # Whether the coerced values are all Strings, all booleans, or all numbers.
      def one_type?(values)
        case values.first
        when String
          values.all?(String)
        when true, false
          values.all? { |e| [true, false].include?(e) }
        else
          values.all?(Numeric)
        end
      end

      # A primitive as-is, and anything else as a String: a structure (such as a Hash, Struct, or
      # Set) as JSON, depth-limited and repaired by Utils.to_json, rather than its #to_s, which is
      # its #inspect and would expose the instance variables of any object it holds. A subclass of
      # String, such as ActiveSupport::SafeBuffer, is copied to a String, which is all the SDK accepts.
      def coerce_element(v)
        case v
        when Integer, Float, true, false, nil
          v
        when String
          plain_string(v)
        else
          plain_string(Utils.structure?(v) ? Utils.to_json(v) : v.to_s)
        end
      end

      def plain_string(string)
        string.instance_of?(String) ? string : String.new(string)
      end

      def severity_number(severity)
        case severity
        when :trace
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_TRACE
        when :debug
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_DEBUG
        when :info
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_INFO
        when :warn
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_WARN
        when :error
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_ERROR
        when :fatal
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_FATAL
        else
          ::OpenTelemetry::Logs::SeverityNumber::SEVERITY_NUMBER_UNSPECIFIED
        end
      end
    end
  end
end
