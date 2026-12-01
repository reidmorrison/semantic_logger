require_relative "../test_helper"

module Appender
  class OtlpTest < Minitest::Test
    # The ENV variables that the appender reads, cleared around each test.
    OTEL_ENV = %w[
      OTEL_EXPORTER_OTLP_ENDPOINT OTEL_EXPORTER_OTLP_LOGS_ENDPOINT OTEL_EXPORTER_OTLP_METRICS_ENDPOINT
      OTEL_SERVICE_NAME OTEL_RESOURCE_ATTRIBUTES
      OTEL_EXPORTER_OTLP_HEADERS OTEL_EXPORTER_OTLP_LOGS_HEADERS OTEL_EXPORTER_OTLP_METRICS_HEADERS
      OTEL_EXPORTER_OTLP_TIMEOUT OTEL_EXPORTER_OTLP_LOGS_TIMEOUT
      OTEL_BLRP_EXPORT_TIMEOUT OTEL_METRIC_EXPORT_TIMEOUT
      OTEL_EXPORTER_OTLP_COMPRESSION OTEL_EXPORTER_OTLP_LOGS_COMPRESSION
      OTEL_EXPORTER_OTLP_PROTOCOL OTEL_EXPORTER_OTLP_LOGS_PROTOCOL OTEL_EXPORTER_OTLP_METRICS_PROTOCOL
      OTEL_EXPORTER_OTLP_CERTIFICATE OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE
    ].freeze

    describe SemanticLogger::Appender::Otlp do
      let(:capture_logger) { SemanticLogger::Test::CaptureLogEvents.new }
      let(:appender) { new_appender(protocol: "http/json") }

      before do
        @saved_env = OTEL_ENV.to_h { |name| [name, ENV.delete(name)] }
      end

      after do
        @saved_env.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
        # Close the appenders that the test made, so that each unregisters the trace capture.
        @made&.each(&:close)
      end

      def new_appender(**args, &)
        appender = stub_http_start do
          SemanticLogger::Appender::Otlp.stub_any_instance(:logger, capture_logger) do
            SemanticLogger::Appender::Otlp.new(**args, &)
          end
        end
        (@made ||= []) << appender
        appender
      end

      def warnings
        capture_logger.events.select { |event| event.level == :warn }.map(&:message)
      end

      def entry(name, level, message, **args)
        log = SemanticLogger::Log.new(name, level)
        log.time = Time.at(1_700_000_000)
        log.assign(message: message, **args)
        log
      end

      def success(body = "", content_type: nil)
        response = Net::HTTPOK.new("1.1", "200", "OK")
        response.define_singleton_method(:body) { body }
        response["Content-Type"] = content_type if content_type
        response
      end

      # Posts the log entries in one batch, the server answering with the response. Returns the requests.
      def post(logs, on: appender, response: success)
        requests = []
        on.http.stub(:request, lambda { |request|
          requests << request
          response
        }) do
          on.stub(:logger, capture_logger) { on.batch(logs) }
        end
        requests
      end

      def body(logs, on: appender)
        requests = post(logs, on: on)

        assert_equal 1, requests.size
        JSON.parse(requests.first.body)
      end

      it "is added with appender: :otlp, batched" do
        stub_http_start do
          appender = SemanticLogger.add_appender(appender: :otlp)

          assert_instance_of SemanticLogger::Appender::Async, appender
          assert_predicate appender, :batch?
          assert_instance_of SemanticLogger::Appender::Otlp, appender.appender
        ensure
          SemanticLogger.remove_appender(appender)
        end
      end

      it "sends the application and environment as they are when it sends each batch" do
        appender

        SemanticLogger.stub(:application, "late_app") do
          SemanticLogger.stub(:environment, "late_env") do
            resource   = body([entry("Orders", :info, "Hello")]).dig("resourceLogs", 0, "resource", "attributes")
            attributes = resource.to_h { |attribute| [attribute["key"], attribute["value"]["stringValue"]] }

            assert_equal "late_app", attributes["service.name"]
            assert_equal "late_env", attributes["deployment.environment.name"]
          end
        end
      end

      it "has the current span captured once per entry, however many :otlp appenders there are" do
        first  = new_appender
        second = new_appender
        plan   = SemanticLogger::SourceCaptures.new([first, second], SemanticLogger::SourceCaptures.generation)

        assert_equal [SemanticLogger::Otlp::TraceContext::CAPTURE], plan.captures
      ensure
        first&.close
        second&.close
      end

      it "makes the capture of the current span shareable, for entries logged in other Ractors" do
        skip "Ractors are not supported" unless defined?(Ractor.shareable?)

        assert Ractor.shareable?(SemanticLogger::Otlp::TraceContext::CAPTURE)
      end

      describe "request" do
        it "posts to http://localhost:4318/v1/logs by default" do
          request = post([entry("A", :info, "hello")]).first

          assert_equal "http://localhost:4318", appender.url
          assert_equal "/v1/logs", request.path
          assert_equal "application/json", request["Content-Type"]
        end

        it "posts http/protobuf by default" do
          protobuf = new_appender
          logs     = [entry("A", :info, "hello")]
          request  = post(logs, on: protobuf).first
          json     = JSON.parse(post(logs).first.body, symbolize_names: true)

          assert_equal "application/x-protobuf", request["Content-Type"]
          assert_equal SemanticLogger::Otlp::Protobuf.encode(json, :ExportLogsServiceRequest), request.body
        end

        it "has the resource of the process" do
          resource = body([entry("A", :info, "hello")]).dig("resourceLogs", 0, "resource", "attributes")
          keys     = resource.map { |attribute| attribute["key"] }

          assert_equal(
            ["telemetry.sdk.name", "telemetry.sdk.language", "telemetry.sdk.version", "service.name", "host.name",
             "process.pid", "service.instance.id"],
            keys - ["deployment.environment.name"]
          )
          assert_includes resource, {"key" => "process.pid", "value" => {"intValue" => Process.pid.to_s}}
          assert_includes resource, {"key"   => "service.instance.id",
                                     "value" => {"stringValue" => SemanticLogger::Otlp::InstanceId.current}}
        end

        it "has one ScopeLogs for each logger name, in the order of the batch" do
          logs = [
            entry("MyApp::Orders", :info, "one"),
            entry("Rails", :warn, "two"),
            entry("MyApp::Orders", :error, "three")
          ]
          scopes = body(logs).dig("resourceLogs", 0, "scopeLogs")

          assert_equal(%w[MyApp::Orders Rails], scopes.map { |scope| scope.dig("scope", "name") })
          assert_equal(%w[one three], scopes[0]["logRecords"].map { |record| record.dig("body", "stringValue") })
          assert_equal([13], scopes[1]["logRecords"].map { |record| record["severityNumber"] })
        end

        it "posts a single entry as a batch of one" do
          requests = []

          appender.http.stub(:request, lambda { |request|
            requests << request
            success
          }) do
            assert appender.log(entry("A", :info, "hello"))
          end

          assert_equal 1, JSON.parse(requests.first.body).dig("resourceLogs", 0, "scopeLogs").size
        end
      end

      describe "formatter" do
        it "is Formatters::Otlp by default" do
          assert_instance_of SemanticLogger::Formatters::Otlp, appender.formatter
        end

        it "takes a subclass of Formatters::Otlp" do
          subclass = Class.new(SemanticLogger::Formatters::Otlp)

          assert_instance_of subclass, new_appender(formatter: subclass.new).formatter
        end

        it "refuses any other formatter, or a formatter block" do
          error = assert_raises(ArgumentError) { new_appender(formatter: :json) }

          assert_match(/needs a formatter that returns an OTLP LogRecord/, error.message)
          block = ->(log, _appender) { log.message }

          assert_raises(ArgumentError) { new_appender(&block) }
        end

        it "keeps its formatter when a refused one is set" do
          formatter = appender.formatter

          assert_raises(ArgumentError) { appender.formatter = :json }
          assert_same formatter, appender.formatter
        end
      end

      describe "responses" do
        it "reports a JSON partial success" do
          body = {partialSuccess: {rejectedLogRecords: "2", errorMessage: "too big"}}.to_json
          post([entry("A", :info, "hello")], response: success(body, content_type: "application/json"))

          assert_equal 1, warnings.size
          assert_includes warnings.first, "rejected 2 log record(s): \"too big\""
        end

        it "reports a protobuf partial success" do
          body = SemanticLogger::Otlp::Protobuf.encode({partialSuccess: {rejectedLogRecords: 3}},
                                                       :ExportLogsServiceResponse)
          post([entry("A", :info, "hello")], on:       new_appender,
                                             response: success(body, content_type: "application/x-protobuf"))

          assert_includes warnings.first, "rejected 3 log record(s)"
        end

        it "sends a batch again after a 502 or 504, as OTLP/HTTP asks" do
          [502, 504].each do |code|
            assert appender.wrote_nothing?(SemanticLogger::Appender::Http::ResponseError.new("x", code: code))
          end
          refute appender.wrote_nothing?(SemanticLogger::Appender::Http::ResponseError.new("x", code: 500))
        end

        it "takes a record that the binary encoding cannot write as a message error" do
          error = SemanticLogger::Otlp::Protobuf::Error.new("Bad")

          assert appender.message_error?(error)
          refute appender.message_error?(Errno::ECONNREFUSED.new)
        end

        it "discards an entry whose record the binary encoding cannot write" do
          formatter = Class.new(SemanticLogger::Formatters::Otlp) do
            def call(log, logger) = super.merge(color: "red")
          end
          protobuf = new_appender(formatter: formatter.new)

          error = assert_raises(SemanticLogger::Otlp::Protobuf::Error) { post([entry("A", :info, "x")], on: protobuf) }

          assert protobuf.message_error?(error)
        end
      end

      describe "export_timeout:" do
        let(:logs) { [entry("Orders", :info, "Shipped")] }

        # Returns the timeout that the appender gives the export of the log entries.
        def timeout_of_export(on)
          given = :not_called
          on.stub(:export, ->(_request, timeout:) { given = timeout }) { on.batch(logs) }
          given
        end

        it "is 30 seconds by default, as in the OpenTelemetry logs SDK" do
          assert_in_delta 30.0, appender.export_timeout
        end

        it "raises ArgumentError for a negative one" do
          error = assert_raises(ArgumentError) { new_appender(export_timeout: -1) }

          assert_match(/export_timeout:/, error.message)
        end

        it "gives the export that timeout" do
          assert_in_delta 2.0, timeout_of_export(new_appender(export_timeout: 2))
        end

        it "gives the export no timeout for 0" do
          assert_nil timeout_of_export(new_appender(export_timeout: 0))
        end

        it "sends a batch that takes longer than it to format, encode, and compress" do
          on       = new_appender(export_timeout: 0.5, compress: true)
          slow     = lambda { |_data|
            sleep(0.6)
            "compressed"
          }
          requests = on.stub(:compress_data, slow) { post(logs, on: on) }

          assert_equal(["compressed"], requests.map(&:body))
        end

        it "bounds the waits of the request by it" do
          on       = new_appender(export_timeout: 0.5)
          timeouts = nil
          on.http.stub(:request, lambda { |_request|
            timeouts = [on.http.read_timeout, on.http.write_timeout]
            success
          }) { on.batch(logs) }

          assert_operator timeouts.max, :<=, 0.5
        end

        it "sends again a batch whose time ran out before it was sent" do
          exception = SemanticLogger::Appender::Http::DeadlinePassed.new("passed")

          assert appender.wrote_nothing?(exception)
          assert appender.not_sent?(exception)
        end

        it "is set from OTEL_BLRP_EXPORT_TIMEOUT, in milliseconds, and not from the one for metrics" do
          ENV["OTEL_METRIC_EXPORT_TIMEOUT"] = "7000"

          assert_in_delta 30.0, new_appender.export_timeout

          ENV["OTEL_BLRP_EXPORT_TIMEOUT"] = "5000"

          assert_in_delta 5.0, new_appender.export_timeout
          assert_in_delta 2.0, new_appender(export_timeout: 2).export_timeout

          ENV["OTEL_BLRP_EXPORT_TIMEOUT"] = "0"

          assert_nil new_appender.export_timeout
        end

        it "ignores and reports a value of the variable that is not a whole number" do
          ENV["OTEL_BLRP_EXPORT_TIMEOUT"] = "soon"

          assert_in_delta 30.0, new_appender.export_timeout
          assert(warnings.any? { |message| message.start_with?("Ignoring OTEL_BLRP_EXPORT_TIMEOUT") })
        end
      end

      describe "environment variables" do
        it "takes the endpoint from OTEL_EXPORTER_OTLP_LOGS_ENDPOINT, not the metrics one" do
          ENV["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"] = "http://metrics:4318/v1/metrics"
          ENV["OTEL_EXPORTER_OTLP_LOGS_ENDPOINT"]    = "http://logs:4318/custom/logs"
          appender = new_appender

          assert_equal "http://logs:4318/custom/logs", appender.url
          assert_equal "/custom/logs", appender.full_path
        end

        it "takes the headers of OTEL_EXPORTER_OTLP_LOGS_HEADERS instead of OTEL_EXPORTER_OTLP_HEADERS" do
          ENV["OTEL_EXPORTER_OTLP_HEADERS"]         = "x-team=core"
          ENV["OTEL_EXPORTER_OTLP_LOGS_HEADERS"]    = "x-logs=yes"
          ENV["OTEL_EXPORTER_OTLP_METRICS_HEADERS"] = "x-metrics=yes"

          assert_equal "yes", appender.header["x-logs"]
          refute appender.header.key?("x-team")
          refute appender.header.key?("x-metrics")
        end

        it "takes the protocol from OTEL_EXPORTER_OTLP_LOGS_PROTOCOL" do
          ENV["OTEL_EXPORTER_OTLP_PROTOCOL"]      = "http/protobuf"
          ENV["OTEL_EXPORTER_OTLP_LOGS_PROTOCOL"] = "http/json"

          assert_equal "http/json", new_appender.protocol.name
        end

        it "warns for grpc, naming the log appender" do
          ENV["OTEL_EXPORTER_OTLP_LOGS_PROTOCOL"] = "grpc"

          assert_equal "http/protobuf", new_appender.protocol.name
          assert_match(%r{OTEL_EXPORTER_OTLP_LOGS_PROTOCOL=grpc: the :otlp log appender sends OTLP/HTTP only},
                       warnings.first)
        end

        it "takes the service name from OTEL_SERVICE_NAME" do
          ENV["OTEL_SERVICE_NAME"] = "checkout"

          assert_equal "checkout", appender.resource_attributes["service.name"]
        end

        it "raises for a certificate file that cannot be read, naming the variable" do
          ENV["OTEL_EXPORTER_OTLP_LOGS_CERTIFICATE"] = "/no/such/file.pem"

          assert_raises(ArgumentError) { new_appender(url: "https://otlp.example.com") }
        end
      end
    end
  end
end
