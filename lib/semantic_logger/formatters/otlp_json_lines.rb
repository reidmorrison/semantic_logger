require "json"

module SemanticLogger
  module Formatters
    # Writes each log entry as one line of OTLP JSON Lines: a LogsData in the OTLP/JSON encoding, holding
    # the resource of the process, the instrumentation scope of the entry's logger, and its LogRecord, as
    # the `:otlp` appender sends it (see Formatters::Otlp). The OpenTelemetry Collector's `otlpjsonfile`
    # receiver reads such a file, as the OTLP File Exporter specification describes:
    #
    #   SemanticLogger.add_appender(file_name: "log/otlp.jsonl", formatter: :otlp_json_lines)
    #
    # Rotating the file is left to the file appender, such as with `reopen_period:` or `reopen_size:`.
    #
    # Each line holds at most `max_bytes:`, 1 MiB by default, the most that the receiver reads of one line
    # unless told otherwise. A longer line is cut to fit, the largest part of its record first, until it
    # does: the text of its body or of an attribute, such as the stack trace of its exception or a large
    # payload value, is cut, ending with TRUNCATED, and an attribute whose value is not text, or whose text
    # is too short to cut, is dropped, counted in the record's droppedAttributesCount. A line that still
    # does not fit once its record has nothing left to cut or drop, such as when `max_bytes:` is smaller
    # than the resource, is written as it is.
    #
    # The resource is built as the `:otlp` appender's is (see Otlp::Resource): `application:`, `host:`, and
    # `environment:` given win over OTEL_SERVICE_NAME and OTEL_RESOURCE_ATTRIBUTES, which win over those of
    # the appender, such as SemanticLogger.application. Each line holds the `process.pid` and the
    # `service.instance.id` of the process that writes it.
    class OtlpJsonLines
      # The most bytes of one line, when `max_bytes:` is not given: the default `max_log_size` of the
      # Collector's file receivers.
      DEFAULT_MAX_BYTES = 1024 * 1024

      # Ends the text of a value that was cut to fit the line.
      TRUNCATED = "...[truncated]".freeze

      # The fewest bytes of text that is cut to fit the line: shorter text would save too few to be worth
      # losing.
      CUTTABLE_BYTES = 2 * TRUNCATED.bytesize

      # The most bytes that the droppedAttributesCount field adds to a line.
      DROPPED_COUNT_BYTES = %(,"droppedAttributesCount":4294967295).bytesize

      # Returns [Integer] the most bytes of one line.
      attr_reader :max_bytes

      # Returns [SemanticLogger::Formatters::Otlp] the formatter that maps each entry to its LogRecord.
      attr_reader :record_formatter

      # Parameters:
      #   max_bytes: [Integer]
      #     The most bytes of one line, without its newline.
      #     Default: DEFAULT_MAX_BYTES (1 MiB)
      #
      #   application: [String]
      #     The `service.name` of the resource.
      #     Default: ENV["OTEL_SERVICE_NAME"], or else the appender's application
      #
      #   host: [String]
      #     The `host.name` of the resource.
      #     Default: the appender's host
      #
      #   environment: [String]
      #     The `deployment.environment.name` of the resource.
      #     Default: the appender's environment, if any
      #
      #   resource_attributes: [Hash]
      #     More attributes of the resource, which replace those above with the same key.
      #
      #   record_formatter: [SemanticLogger::Formatters::Otlp]
      #     Maps each entry to its LogRecord.
      #     Default: SemanticLogger::Formatters::Otlp.new(**options)
      #
      # The other options, such as `flatten:` and `log_exception_details:`, are those of the
      # Formatters::Otlp that it builds when no `record_formatter:` is given.
      def initialize(max_bytes: DEFAULT_MAX_BYTES, application: nil, host: nil, environment: nil,
                     resource_attributes: nil, record_formatter: nil, **record_options)
        unless max_bytes.is_a?(Integer) && max_bytes.positive?
          raise(ArgumentError, "max_bytes: must be a positive Integer, not: #{max_bytes.inspect}")
        end
        if record_formatter && !record_options.empty?
          raise(ArgumentError, "Give either record_formatter: or its options, not both: #{record_options.keys.inspect}")
        end

        if record_formatter && !record_formatter.is_a?(Formatters::Otlp)
          raise(ArgumentError,
                "record_formatter: must be a SemanticLogger::Formatters::Otlp, not: #{record_formatter.class}")
        end

        @max_bytes           = max_bytes
        @given               = {application: application, host: host, environment: environment}.freeze
        @resource_attributes = resource_attributes
        @origin              = CoreExt::Process.origin
        @record_formatter    = record_formatter || Formatters::Otlp.new(**record_options)
        @latest_resource     = nil
      end

      # Returns [String] the line of the log entry, without a newline.
      def call(log, logger)
        record   = record_formatter.call(log, logger)
        resource = resource_for(logger).process_attributes
        line     = line(resource, log.name, record)
        line.bytesize <= max_bytes ? line : fit(resource, log.name, record, line)
      end

      # Returns [Array<#call>] the captures of its record formatter, such as that of the trace that each
      # record carries.
      def source_captures
        record_formatter.source_captures
      end

      private

      # Returns [Otlp::Resource] the resource for lines written through the appender. The last resource
      # built is reused while it was built for the same appender (compared by object_id, so that a removed
      # appender can still be collected) and its application, host, and environment are unchanged;
      # otherwise a new one is built, so that a value set after the first line, such as by a framework as
      # it starts, takes effect. A formatter usually serves one appender, so only the last one is kept, in
      # one instance variable replaced whole, which is safe in a signal trap.
      def resource_for(appender)
        source   = appender || SemanticLogger
        defaults = {application: source.application, host: source.host, environment: source.environment}
        owner    = appender&.object_id
        latest   = @latest_resource
        return latest[2] if latest && latest[0] == owner && latest[1] == defaults

        resource         = build_resource(appender, defaults)
        @latest_resource = [owner, defaults, resource].freeze
        resource
      end

      def build_resource(appender, defaults)
        internal = appender.respond_to?(:logger) ? appender.logger : SemanticLogger.internal_logger
        SemanticLogger::Otlp::Resource.new(
          otel:       SemanticLogger::Otlp::Environment.new(internal, SemanticLogger::Otlp::Signal::LOGS),
          defaults:   defaults,
          given:      @given,
          attributes: @resource_attributes,
          logger:     internal,
          origin:     @origin
        )
      end

      def line(resource, name, record)
        JSON.generate(SemanticLogger::Otlp::LogsData.request(resource, {name => [record]}))
      end

      # Returns [String] the line, with the record cut until it fits, as the class describes. A line that
      # still does not fit once nothing is left to cut or drop is returned as it is.
      #
      # Each pass goes through the parts of the record, the largest first, cutting or dropping each until
      # what it removed covers the excess, then writes the line again to check.
      def fit(resource, name, record, line)
        dropped = 0
        loop do
          excess = line.bytesize - max_bytes
          parts  = parts(record)
          return line if !excess.positive? || parts.empty?

          parts.each do |size, value, attribute|
            break unless excess.positive?

            if value
              excess -= cut(value, excess)
            else
              drop(record, attribute)
              excess -= size
              excess += DROPPED_COUNT_BYTES if dropped.zero?
              dropped += 1
            end
          end
          record[:droppedAttributesCount] = dropped if dropped.positive?
          line = line(resource, name, record)
        end
      end

      # Returns [Array<Array>] the parts of the record that can be made smaller, the largest first, each
      # as [bytes, AnyValue to cut, attribute to drop]: the body, and each attribute whose value is text,
      # while that text is at least CUTTABLE_BYTES long, cut; the other attributes dropped.
      def parts(record)
        parts = []
        body  = record[:body]
        parts << [text_bytes(body[:stringValue]), body, nil] if cuttable?(body)
        record[:attributes]&.each do |attribute|
          value = attribute[:value]
          parts <<
            if cuttable?(value)
              [text_bytes(value[:stringValue]), value, nil]
            else
              [JSON.generate(attribute).bytesize + 1, nil, attribute]
            end
        end
        parts.sort_by! { |size, _| -size }
      end

      # Whether the AnyValue is text long enough to be cut.
      def cuttable?(value)
        text = value && value[:stringValue]
        text.is_a?(String) && text_bytes(text) >= CUTTABLE_BYTES
      end

      # Returns [Integer] the bytes of the text in the JSON line, without its quotes, which escaping, such
      # as of a quote or a control character, makes longer than the text.
      def text_bytes(text) = JSON.generate(text).bytesize - 2

      # Cuts the text of the AnyValue so that its JSON is at least `excess` bytes shorter, ending it with
      # TRUNCATED, and keeping as much of its start as fits. Returns [Integer] the bytes it removed from
      # the line.
      #
      # A byte of text is at least one byte of JSON, so the start is first cut to the bytes it may take,
      # then by the share of them that escaping takes, until its JSON fits.
      def cut(value, excess)
        text   = value[:stringValue]
        before = text_bytes(text)
        budget = before - excess - TRUNCATED.bytesize
        kept   = ""
        if budget.positive?
          length = [budget, text.bytesize].min
          loop do
            kept = text.byteslice(0, length).scrub("")
            size = text_bytes(kept)
            break if size <= budget

            length = [length - 1, length * budget / size].min
          end
        end
        value[:stringValue] = "#{kept}#{TRUNCATED}"
        before - text_bytes(value[:stringValue])
      end

      # Drops the attribute from the record, and the record's attributes once none is left.
      def drop(record, attribute)
        attributes = record[:attributes]
        attributes.delete_at(attributes.index { |kept| kept.equal?(attribute) })
        record.delete(:attributes) if attributes.empty?
      end
    end
  end
end
