require "json"

begin
  require "newrelic_rpm"
rescue LoadError
  raise LoadError,
        'Gem newrelic_rpm is required for logging to New Relic. Please add the gem "newrelic_rpm" to your Gemfile.'
end

unless NewRelic::Agent.respond_to?(:linking_metadata)
  raise "NewRelic::Agent.linking_metadata is not defined. Please update newrelic_rpm gem version"
end

unless NewRelic::Agent::Tracer.respond_to?(:current_span_id)
  raise "NewRelic::Agent::Tracer.current_span_id is not defined. Please update newrelic_rpm gem version"
end

unless NewRelic::Agent::Tracer.respond_to?(:current_trace_id)
  raise "NewRelic::Agent::Tracer.current_trace_id is not defined. Please update newrelic_rpm gem version"
end

module SemanticLogger
  module Formatters
    # Formatter for reporting to NewRelic's Logger
    #
    # New Relic gracefully handles (and flattens) any JSON-based logs
    # We construct the JSON and pass it to New Relic for further processing.
    #
    # == Reference
    # * Logging specification
    #   * https://github.com/newrelic/newrelic-exporter-specs/tree/master/logging
    #
    # * Metadata APIs
    #   * https://www.rubydoc.info/gems/newrelic_rpm/NewRelic/Agent#linking_metadata-instance_method
    #   * https://www.rubydoc.info/gems/newrelic_rpm/NewRelic/Agent/Tracer#current_trace_id-class_method
    #   * https://www.rubydoc.info/gems/newrelic_rpm/NewRelic/Agent/Tracer#current_span_id-class_method
    #
    class NewRelicLogs < Raw
      # Keeps New Relic's linking metadata of the thread that logs the entry, such as "trace.id" and
      # "entity.name", which are thread-local, for #call to write on the appender's thread.
      # https://rubydoc.info/gems/newrelic_rpm/NewRelic/Agent#linking_metadata-instance_method
      CAPTURE_CONTEXT = lambda do |log|
        meta = ::NewRelic::Agent.linking_metadata
        log.capture(:new_relic_metadata, meta) unless meta.empty?
      end

      # CAPTURE_CONTEXT, as this formatter's source captures (see #source_captures).
      CAPTURES = [CAPTURE_CONTEXT].freeze
      private_constant :CAPTURES

      def initialize(**args)
        args.delete(:time_key)
        args.delete(:time_format)

        super(time_key: :timestamp, time_format: :ms, **args)
      end

      def call(log, logger)
        hash = super

        result = {
          **linking_metadata(log),
          message:       hash[:message].to_s,
          tags:          hash[:tags],
          metric:        hash[:metric],
          metric_amount: hash[:metric_amount],
          dimensions:    hash[:dimensions],
          environment:   hash[:environment],
          application:   hash[:application],
          payload:       hash[:payload],
          timestamp:     hash[:timestamp].to_i,
          logger:        {
            name: log.name
          },
          thread:        {
            name: log.thread_name.to_s
          }
        }.compact

        if hash[:duration_ms] || hash[:duration]
          result[:duration] = {
            ms:    hash[:duration_ms],
            human: hash[:duration]
          }.compact
        end

        # The stack trace is followed by each exception that caused it, as the text formatters write
        # them, and the message by its details, with `log_exception_details`. An exception that was never
        # raised, such as one built to be logged, has no backtrace.
        if hash[:exception]
          result[:error] = {
            message: message_with_details(hash[:exception]),
            class:   hash[:exception][:name],
            stack:   exception_backtrace
          }
        end

        add_location(result, hash)

        # NOTE: Any named tags are merged directly into the result
        # unless there are conflicts with other keys. In that
        # case we clearly log this in the NR log entry so it can
        # be easily alerted on. Keys are compared by name, since
        # :message and "message" are the same key in the JSON.
        if hash[:named_tags].is_a?(Hash)
          result_keys = result.each_key.to_set(&:to_s)
          named_tag_conflicts = []

          hash[:named_tags].each do |key, value|
            if result_keys.include?(key.to_s)
              named_tag_conflicts << key
            else
              result[key] = value
            end
          end

          result[:named_tag_conflicts] = named_tag_conflicts unless named_tag_conflicts.empty?
        end

        result
      end

      # Returns [Array<#call>] the capture of New Relic's linking metadata of the thread that logs each
      # entry, which it writes, whatever the appender, such as a file appender.
      def source_captures
        CAPTURES
      end

      private

      # Where the entry was logged: the file name, line number, and method, when it has them.
      #
      # The method is a flat "method.name" key, which New Relic reads as the same attribute as a nested
      # one, so that it does not replace a named tag called "method", such as a request's HTTP method.
      def add_location(result, hash)
        result[:file]          = {name: hash[:file]} if hash[:file]
        result[:line]          = {number: hash[:line].to_s} if hash[:line]
        result[:"method.name"] = hash[:method] if hash[:method]
      end

      # returns "entity.name", "trace.id" etc from NewRelic::Agent.linking_metadata
      def linking_metadata(log)
        log.captured(:new_relic_metadata) || {}
      end
    end
  end
end
