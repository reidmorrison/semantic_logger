require "json"

module SemanticLogger
  module Otlp
    # What an OTLP/HTTP appender of any signal does, included in a subclass of Appender::Http that
    # answers #otlp_signal with its Signal, such as Metric::Otlp and Appender::Otlp: it takes the
    # options of OTLP/HTTP and their defaults from the environment (see Environment), keeps the
    # resource (see Resource), posts each request in its protocol (see Protocol), and reports a
    # partial success. The appender builds the request itself, from #request_resource.
    #
    # It knows nothing about the messages of a signal beyond the names that Signal gives it.
    module Exporter
      # Status codes of the responses, besides those of Appender::Http::ResponseError#retry_later?,
      # after which OTLP/HTTP has a request sent again (see #wrote_nothing?).
      RETRYABLE_CODES = [502, 504].freeze

      # Base url of an OTLP/HTTP receiver, when neither `url:` nor `endpoint:` is given, nor set in the
      # environment.
      DEFAULT_URL = "http://localhost:4318".freeze

      # Seconds that each export may take in all, unless `export_timeout:` or the signal's variable says
      # otherwise: 30, the default of the OpenTelemetry SDK for metrics and for logs.
      DEFAULT_EXPORT_TIMEOUT = 30.0

      # The options of `ssl:` that say which certificates to trust, so that the certificate variable
      # neither replaces nor adds to them, such as by loading its file into a shared `cert_store:`.
      TRUST_OPTIONS = %i[ca_file ca_path cert_store].freeze

      # An https url, whose connection the certificate variables apply to.
      HTTPS = /\Ahttps:/i

      # Returns [String] the path that the requests are posted to.
      attr_reader :full_path

      # Returns [Otlp::Protocol] the encoding of the requests, http/protobuf or http/json.
      attr_reader :protocol

      # Parameters, where SIGNAL is the `variable` of the appender's Signal, such as METRICS or LOGS:
      #   url: [String]
      #     Base url of the OTLP/HTTP receiver. The requests are posted to the `path` of the signal,
      #     such as `v1/metrics`, under its path.
      #     Default: ENV["OTEL_EXPORTER_OTLP_ENDPOINT"], or else "http://localhost:4318"
      #
      #   endpoint: [String]
      #     Full url to post the requests to, used as it is, instead of `url:`.
      #     Default: ENV["OTEL_EXPORTER_OTLP_SIGNAL_ENDPOINT"], unless `url:` is given
      #
      #   application: [String]
      #     Name of this application: the `service.name` of the resource.
      #     Default: ENV["OTEL_SERVICE_NAME"], or else SemanticLogger.application
      #
      #   host: [String]
      #     Name of this host: the `host.name` of the resource.
      #     Default: SemanticLogger.host
      #
      #   environment: [String]
      #     Name of this environment: the `deployment.environment.name` of the resource, which has none
      #     when there is no environment.
      #     Default: SemanticLogger.environment
      #
      #   resource_attributes: [Hash]
      #     More attributes of the resource, which replace those above with the same key.
      #     Example: {"service.version" => "1.2.3"}
      #
      #   The resource also holds the attributes of ENV["OTEL_RESOURCE_ATTRIBUTES"], other than
      #   `process.pid` (see below). Highest first:
      #   `resource_attributes:`; `application:`, `host:`, and `environment:` when given, and
      #   ENV["OTEL_SERVICE_NAME"]; ENV["OTEL_RESOURCE_ATTRIBUTES"]; then the defaults of
      #   SemanticLogger.application, .host, and .environment. Each request has the application, host, and
      #   environment as they are when it is built, so a change to one after the appender was created,
      #   such as by a framework as it starts, takes effect (see #resource). The environment variables
      #   are read once, as the appender is created.
      #
      #   protocol: [String]
      #     How to encode each request: "http/protobuf", OTLP's binary Protobuf encoding, or "http/json",
      #     its JSON encoding. Any other raises ArgumentError.
      #     Default: ENV["OTEL_EXPORTER_OTLP_SIGNAL_PROTOCOL"], or else ENV["OTEL_EXPORTER_OTLP_PROTOCOL"],
      #     or else "http/protobuf". The environment's "grpc", which the appender cannot send, is taken as
      #     "http/protobuf", with a warning; any other value it does not know is ignored, with a warning.
      #
      # The other options are those of Appender::Http, such as `header:` for the headers of each request,
      # such as one with credentials, `compress: true` to send the requests compressed with gzip, `ssl:`,
      # `proxy_url:`, and the timeouts. These take defaults from the environment too, each from the
      # variable of the signal, or else from the generic one (see Environment):
      #
      #   header: from OTEL_EXPORTER_OTLP_SIGNAL_HEADERS or OTEL_EXPORTER_OTLP_HEADERS, as `name=value`
      #     pairs separated by commas, percent-decoded. A header given wins over one of the environment
      #     with the same name, in any case. A header of the environment that Appender::Http sets or
      #     relies on itself (see Appender::Http#reserved_header?), such as Content-Type, is left out,
      #     with a warning (see #add_otel_header). The headers of the environment, which often hold
      #     credentials, are sent to whatever url the appender posts to, including a `url:` or
      #     `endpoint:` given, as the OpenTelemetry specification asks; `header: {}` does not stop them,
      #     so to send none, do not set these variables for the process.
      #
      #   compress: true when OTEL_EXPORTER_OTLP_SIGNAL_COMPRESSION or OTEL_EXPORTER_OTLP_COMPRESSION is
      #     "gzip", false when it is "none".
      #
      #   ssl: for an https url only: `ca_file:` from OTEL_EXPORTER_OTLP_SIGNAL_CERTIFICATE or
      #     OTEL_EXPORTER_OTLP_CERTIFICATE, unless `ssl:` has a `ca_file:`, `ca_path:`, or `cert_store:`; and
      #     `cert:` and `key:` from the PEM files of OTEL_EXPORTER_OTLP_SIGNAL_CLIENT_CERTIFICATE and
      #     _CLIENT_KEY, or else OTEL_EXPORTER_OTLP_CLIENT_CERTIFICATE and _CLIENT_KEY, as a pair, unless
      #     `ssl:` has either. A variable whose option is given is not read. ArgumentError is raised for a
      #     file that cannot be read or parsed, for one of the client variables without the other, and for
      #     a key that is public, or not the certificate's. The client certificate file holds the
      #     client's own certificate first; any others in it are not sent. `ssl:` given as nil or false
      #     reads none of them.
      #
      #   open_timeout:, read_timeout: from OTEL_EXPORTER_OTLP_SIGNAL_TIMEOUT or OTEL_EXPORTER_OTLP_TIMEOUT,
      #     in milliseconds, 0 meaning no limit, only when neither option is given, so that one given
      #     keeps the default of Appender::Http for the other (see #otel_timeouts). Each bounds one wait,
      #     connecting or one read of the response, not the whole export. An appender that bounds the
      #     whole export gives #export a deadline (see #export_deadline) or a timeout.
      #
      #   export_timeout: [Numeric]
      #     Seconds that each export may take in all, to the end of the response; 0 for no limit. The
      #     appender decides when the time starts: see Metric::Otlp and Appender::Otlp#batch. Each
      #     wait on the server is bounded by the time left, as well as by its own timeout (see
      #     Appender::Http#post).
      #     Default: the signal's variable, OTEL_METRIC_EXPORT_TIMEOUT or OTEL_BLRP_EXPORT_TIMEOUT, in
      #     milliseconds, 0 meaning no limit, or else 30
      #
      # Every request also holds the `process.pid` and the `service.instance.id` of the process that sends
      # it, so that the data of each process, such as forked workers of the same application on the same
      # host, are kept apart (see Resource#process_attributes), and the `telemetry.sdk` attributes of
      # Semantic Logger (see Resource::SDK).
      def initialize(url: nil, endpoint: nil, application: nil, resource_attributes: nil, protocol: nil,
                     export_timeout: nil, **args, &)
        raise(ArgumentError, "Supply either url: or endpoint:, not both") if url && endpoint

        otel = Environment.new(logger, otlp_signal)
        @export_timeout = export_timeout_option(export_timeout, otel)
        @protocol     = Protocol[protocol || otel.protocol]
        endpoint    ||= otel.endpoint unless url
        url         ||= otel.base_url || DEFAULT_URL
        application ||= otel.service_name
        given_header    = args[:header] || {}
        args[:header]   = @protocol.headers(given_header)
        args[:compress] = otel.compress if !args.key?(:compress) && !otel.compress.nil?
        args[:ssl]      = otel_ssl(otel, args.fetch(:ssl, {})) if HTTPS.match?((endpoint || url).to_s)

        super(url: endpoint || url, application: application, **otel_timeouts(otel, args).merge(args), &)

        add_otel_header(otel.headers, given_header)
        @full_path           = endpoint ? @path : "#{@path.delete_suffix('/')}/#{otlp_signal.path}"
        @resource            = Resource.new(
          otel:       otel,
          **resource_values,
          attributes: resource_attributes,
          logger:     logger
        )
      end

      # Returns [Otlp::Resource] the resource of each request, with the application, host, and environment
      # that the appender has now.
      #
      # It is held in one instance variable, replaced whole, since requests may be built on several
      # threads at once, and in a signal trap.
      def resource
        @resource = @resource.with(**resource_values)
      end

      # Returns [Float|nil] the seconds that each export may take in all, nil for no limit (see
      # `export_timeout:`).
      attr_reader :export_timeout

      # Returns [Hash] the attributes of the resource, other than the process.pid and
      # service.instance.id of the process, which are added as each request is sent (see
      # #request_resource).
      def resource_attributes = resource.attributes

      # Whether the request that raised the exception stored nothing on the server and is worth sending
      # again (see Appender::Http#wrote_nothing?), or the server answered 502 or 504, which OTLP/HTTP
      # retries too (see RETRYABLE_CODES), although a proxy may answer either after the receiver behind
      # it stored the request, whose data is then stored twice.
      def wrote_nothing?(exception)
        super || (exception.is_a?(SemanticLogger::Appender::Http::ResponseError) &&
                  RETRYABLE_CODES.include?(exception.code))
      end

      private

      # Returns [Hash] the application, host, and environment of the appender now, as Resource takes them:
      # its `defaults:`, and those `given:` to the appender itself.
      def resource_values
        {
          defaults: {application: application, host: host, environment: environment},
          given:    {application: @application, host: @host, environment: @environment}
        }
      end

      # Returns [Hash] the attributes of the resource of a request: #resource_attributes, with the
      # `process.pid` and `service.instance.id` of the process that sends it, unless they were given (see
      # Resource#process_attributes).
      def request_resource = resource.process_attributes

      # Returns [Float|nil] the deadline of an export that starts now (see #export), nil for no limit.
      def export_deadline
        export_timeout && (::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + export_timeout)
      end

      # Returns [Float|nil] the export timeout in seconds, nil for no limit: that given, 0 meaning no
      # limit, or else that of the environment (see Otlp::Environment#export_timeout), or else
      # DEFAULT_EXPORT_TIMEOUT. Raises ArgumentError for one given that is not a Numeric of 0 or more.
      def export_timeout_option(given, otel)
        if given.nil?
          return otel.export_timeout? ? otel.export_timeout : DEFAULT_EXPORT_TIMEOUT
        end
        unless given.is_a?(Numeric) && given.real? && given.finite? && !given.negative?
          raise(ArgumentError, "export_timeout: must be a number of seconds, 0 or more: #{given.inspect}")
        end

        given.zero? ? nil : given.to_f
      end

      # Posts the request of the signal, the Hash of its message, in the protocol. Returns true once the
      # server accepted it, and raises when it did not, or could not be reached (see Appender::Http).
      # With a deadline, a time on Process::CLOCK_MONOTONIC, each wait on the server is bounded by the
      # time left before it too (see Appender::Http#post). With a timeout instead, in seconds, the
      # deadline is that long after the request is encoded and compressed, ready to send.
      def export(request, **limit)
        logger.trace { JSON.generate(request) }
        body = protocol.encode(request, otlp_signal.request)
        # Passes no deadline: or timeout: keyword when none is given, so that a subclass whose #post does not
        # take them still works.
        post(body, full_path, **limit.compact)
      end

      # Reports a partial success, where the server stored only some of the request, from the body of a
      # 2xx response, on the internal logger. What it rejected is not sent again. Returns true, whatever
      # the body holds: a count of what it rejected that is not a number counts as 0, and an
      # errorMessage that is not a String is reported as its text.
      def accepted(response)
        partial = partial_success(response)
        return true unless partial

        rejected = rejected_count(partial[otlp_signal.rejected])
        message  = partial["errorMessage"]
        message  = message.nil? ? "" : message.to_s
        return true if rejected.zero? && message.empty?

        logger.warn(
          "#{redacted_url} rejected #{rejected} #{otlp_signal.rejected_noun}: " \
          "#{message[0, SemanticLogger::Appender::Http::MAX_LOGGED_RESPONSE_BODY].inspect}"
        )
        true
      end

      # Returns [Integer] the count of a partialSuccess: an Integer, or a String of decimal digits, as the
      # Protobuf JSON mapping writes an int64; 0 for anything else.
      def rejected_count(value)
        count = value.is_a?(String) ? Integer(value, 10, exception: false) : Integer(value, exception: false)
        count || 0
      end

      # Returns [Hash|nil] the partialSuccess of the response message in the body of the response, nil
      # when it has none, or cannot be read, for any reason (see Protocol#decode).
      def partial_success(response)
        fields  = protocol.decode(response.body, response["Content-Type"], otlp_signal.response)
        partial = fields && fields["partialSuccess"]
        partial if partial.is_a?(Hash)
      end

      # Adds the headers of the environment (from_env) to those that Appender::Http sends, except those
      # whose name, in any case, since HTTP header names are case-insensitive, is that of a header
      # given, which wins, or of one that Appender::Http sets or relies on itself (see
      # Appender::Http#reserved_header?), which is kept; the names of those left out for it are reported
      # in one warning, never their values.
      def add_otel_header(from_env, given)
        given_names = given.keys.map { |name| name.to_s.downcase }
        added       = {}
        refused     = []
        from_env.each do |name, value|
          next if given_names.include?(name.downcase)

          if reserved_header?(name)
            refused << name
          else
            added[name] = value
          end
        end
        unless refused.empty?
          logger.warn(
            "Ignoring the header(s) #{refused.join(', ')} of the OTEL exporter headers variable: " \
            "the appender sets them itself"
          )
        end
        added.each { |name, value| replace_header(name, value) }
      end

      # Returns [Hash|nil|false] the `ssl:` options given, with the TLS options of the environment for
      # those not given: `ca_file:` (see Environment#ca_file), unless `ssl:` says which certificates to
      # trust otherwise (see TRUST_OPTIONS), and `cert:` and `key:` (see Environment#client_identity), as a
      # pair, unless `ssl:` gives either. An `ssl:` given that is not a Hash, such as nil, is returned as it
      # is, without reading any variable. Only asked for an https url.
      def otel_ssl(otel, given)
        return given unless given.is_a?(Hash)

        ssl = {}
        ssl[:ca_file] = otel.ca_file unless TRUST_OPTIONS.any? { |option| given.key?(option) }
        ssl.merge!(otel.client_identity) unless given.key?(:cert) || given.key?(:key)
        ssl.compact.merge(given)
      end

      # Returns [Hash] the open_timeout: and read_timeout: of Appender::Http that the timeout of the
      # environment sets (see Environment#timeout), both to it, only when neither is given (args), so
      # that one given keeps the default of Appender::Http for the other.
      #
      # OTLP's timeout bounds the whole export, but Net::HTTP has no such deadline, so it bounds each
      # wait on the server instead: connecting (open_timeout) and each read of the response
      # (read_timeout). A request can therefore take somewhat longer than the timeout in all. The
      # continue_timeout is left out: it applies only to a request sent with "Expect: 100-continue",
      # which an OTLP appender never sends.
      def otel_timeouts(otel, args)
        return {} if args.key?(:open_timeout) || args.key?(:read_timeout) || !otel.timeout?

        {open_timeout: otel.timeout, read_timeout: otel.timeout}
      end
    end
  end
end
