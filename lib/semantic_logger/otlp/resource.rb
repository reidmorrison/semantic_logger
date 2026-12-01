# Loaded now rather than autoloaded, since a request can be written in a signal trap, where Ruby does
# not allow a require.
require "semantic_logger/otlp/instance_id"

module SemanticLogger
  module Otlp
    # The resource of OTLP data: the attributes that say which process sent it, such as its service,
    # host, and environment, from the values given, the OpenTelemetry environment variables, and
    # Semantic Logger's own settings, those that say that Semantic Logger sent it (see SDK), and the
    # `process.pid` and `service.instance.id` of the process that writes each request.
    #
    # It knows which of these wins over which, and which attribute each one is. Whoever writes OTLP data,
    # such as Exporter, or Formatters::OtlpJsonLines, decides which values it was given.
    class Resource
      # The attribute that holds the pid of the process that writes each request.
      PID_ATTRIBUTE = "process.pid".freeze

      # The attribute of each value that may be given or defaulted.
      NAMES = {
        application: "service.name",
        host:        "host.name",
        environment: "deployment.environment.name"
      }.freeze

      # The attributes of the telemetry SDK that records and sends the data, as OpenTelemetry names them.
      # The name "opentelemetry" is reserved for its own SDKs.
      SDK = {
        "telemetry.sdk.name"     => "SemanticLogger",
        "telemetry.sdk.language" => "ruby",
        "telemetry.sdk.version"  => SemanticLogger::VERSION
      }.freeze

      # Returns [Hash<String, Object>] the attributes of the resource, other than the `process.pid` and
      # `service.instance.id` of the process that writes each request, unless they were given (see
      # #process_attributes).
      attr_reader :attributes

      # Parameters:
      #   otel: [Otlp::Environment]
      #     The OpenTelemetry environment variables, of which it reads OTEL_RESOURCE_ATTRIBUTES and
      #     OTEL_SERVICE_NAME.
      #
      #   defaults: [Hash]
      #     The `application:`, `host:`, and `environment:` to use when neither they are given, nor set in
      #     the environment, such as SemanticLogger.application, .host, and .environment.
      #
      #   given: [Hash]
      #     The `application:`, `host:`, and `environment:` given, which win over the environment's.
      #     An `application:` that is nil takes OTEL_SERVICE_NAME.
      #
      #   attributes: [Hash|nil]
      #     More attributes, which replace all of the above with the same key.
      #
      #   logger: [SemanticLogger::Logger]
      #     Warns about a `process.pid` in OTEL_RESOURCE_ATTRIBUTES, which it leaves out, and about a
      #     `service.instance.id` that forked processes share (see #process_attributes).
      #
      #   origin: [Object]
      #     The CoreExt::Process.origin of the process in which `attributes:` was given.
      #     Default: that of this process
      #
      # A `service.instance.id` that is nil or blank counts as not given, such as one taken from a variable
      # that is not set.
      #
      # Highest first: `attributes:`; `given:`, and OTEL_SERVICE_NAME; OTEL_RESOURCE_ATTRIBUTES; then
      # `defaults:`, and SDK. The resource has no deployment environment when none is given or defaulted.
      def initialize(otel:, defaults:, given: {}, attributes: nil, logger: nil,
                     origin: CoreExt::Process.origin)
        @logger        = logger
        @service_name  = otel.service_name
        from_env       = otel.resource_attributes
        if from_env.key?(PID_ATTRIBUTE)
          logger&.warn("Ignoring #{PID_ATTRIBUTE} in OTEL_RESOURCE_ATTRIBUTES: each process sends its own")
        end
        @from_env      = without_blank_id(from_env.except(PID_ATTRIBUTE))
        @extra         = without_blank_id((attributes || {}).transform_keys(&:to_s))
        @id_origin     = @extra.key?(InstanceId::ATTRIBUTE) ? origin : CoreExt::Process.origin
        assign(defaults, given)
      end

      # Returns [Otlp::Resource] this resource with these `defaults:` and `given:` values instead (see
      # #initialize): itself when they are the same, or else a copy. A copy keeps the attributes of the
      # environment, which is not read again, nor warned about again, and the process in which its
      # `service.instance.id` was given or read, so that a forked child still warns that it is shared.
      def with(defaults:, given:)
        return self if defaults == @defaults && given == @given

        dup.tap { |copy| copy.assign(defaults, given) }
      end

      # Returns [Hash<String, Object>] the attributes of the resource of a request: #attributes, with the
      # `process.pid` and `service.instance.id` (see InstanceId) of the process that writes it, so that the
      # data of each process, such as forked workers of the same application on the same host, are kept
      # apart.
      #
      # A `process.pid` in `attributes:` is kept. Since every process of a deployment shares its
      # environment, OTEL_RESOURCE_ATTRIBUTES cannot give one. A `service.instance.id` in either is kept,
      # since a platform may identify each instance that way, such as a container by the name of its pod.
      # A process forked since it was given, or read from the environment, warns about it once (see
      # InstanceId.report_shared).
      def process_attributes
        InstanceId.report_shared(@logger) if attributes[InstanceId::ATTRIBUTE] && forked?
        attributes.merge(PID_ATTRIBUTE => ::Process.pid, InstanceId::ATTRIBUTE => InstanceId.current) do |_, given, _|
          given
        end
      end

      protected

      # Sets the values that may be given or defaulted, and the attributes that result.
      def assign(defaults, given)
        @defaults   = defaults
        @given      = given
        given       = given.merge(application: given[:application] || @service_name)
        @attributes = SDK.merge(named(defaults), @from_env, named(given), @extra).freeze
      end

      private

      # Whether this process was forked since its `service.instance.id` was given in `attributes:`, or read
      # from OTEL_RESOURCE_ATTRIBUTES, when this was created.
      def forked? = !@id_origin.equal?(CoreExt::Process.origin)

      # Returns [Hash] the attributes without a `service.instance.id` that is nil or blank.
      def without_blank_id(attributes)
        attributes.reject do |key, value|
          key == InstanceId::ATTRIBUTE && Utils.encode_utf8_string(value.to_s).strip.empty?
        end
      end

      # Returns [Hash<String, Object>] the attributes of the values that are not nil, by their names.
      def named(values)
        NAMES.each_with_object({}) do |(key, name), named|
          value       = values[key]
          named[name] = value unless value.nil?
        end
      end
    end
  end
end
