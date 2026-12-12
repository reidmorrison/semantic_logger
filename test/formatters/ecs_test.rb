require_relative "../test_helper"

module SemanticLogger
  module Formatters
    class EcsTest < Minitest::Test
      describe Ecs do
        let(:log_time) do
          Time.utc(2017, 1, 14, 8, 32, 5.375276)
        end

        let(:level) do
          :debug
        end

        let(:log) do
          log      = SemanticLogger::Log.new("EcsTest", level)
          log.time = log_time
          log
        end

        # Stand-in for the appender / subscriber that owns host/application/environment.
        let(:appender) do
          Struct.new(:host, :application, :environment).new("test_host", "test_app", "test_env")
        end

        let(:formatter) do
          SemanticLogger::Formatters::Ecs.new
        end

        let(:result) do
          JSON.parse(formatter.call(log, appender), symbolize_names: true)
        end

        describe "core fields" do
          it "writes @timestamp whatever the time_key:" do
            formatter = SemanticLogger::Formatters::Ecs.new(time_key: :time)

            assert_equal "2017-01-14T08:32:05.375276Z", JSON.parse(formatter.call(log, appender))["@timestamp"]
          end

          it "emits an ISO-8601 @timestamp" do
            assert_equal "2017-01-14T08:32:05.375276Z", result[:@timestamp]
          end

          it "emits the ecs version" do
            assert_equal SemanticLogger::Formatters::Ecs::ECS_VERSION, result.dig(:ecs, :version)
          end

          it "emits the level and logger name" do
            assert_equal "debug", result.dig(:log, :level)
            assert_equal "EcsTest", result.dig(:log, :logger)
          end

          it "emits the message" do
            log.message = "Hello World"

            assert_equal "Hello World", result[:message]
          end
        end

        describe "process, host, service" do
          it "maps pid and thread name under process" do
            assert_kind_of Integer, result.dig(:process, :pid)
            assert_equal log.thread_name, result.dig(:process, :thread, :name)
          end

          it "maps host to host.hostname" do
            assert_equal "test_host", result.dig(:host, :hostname)
          end

          it "maps application and environment to service" do
            assert_equal "test_app", result.dig(:service, :name)
            assert_equal "test_env", result.dig(:service, :environment)
          end
        end

        describe "origin" do
          it "maps the file, line, and method to log.origin" do
            log.call_site = SemanticLogger::CallSite.new(path: "/app/models/order.rb", line: 42, label: "Order#submit")

            expected = {file: {name: "/app/models/order.rb", line: 42}, function: "Order#submit"}

            assert_equal expected, result.dig(:log, :origin)
          end

          it "omits the function without a call site" do
            log.backtrace = ["/app/models/order.rb:42:in 'Order#submit'"]

            assert_equal({file: {name: "/app/models/order.rb", line: 42}}, result.dig(:log, :origin))
          end
        end

        describe "duration" do
          it "converts milliseconds to event.duration in nanoseconds" do
            log.duration = 1.5

            assert_equal 1_500_000, result.dig(:event, :duration)
          end

          it "omits event.duration when not set" do
            refute result.key?(:event)
          end
        end

        describe "tags and named_tags" do
          it "emits tags as a top-level array" do
            log.tags = %w[first second]

            assert_equal %w[first second], result[:tags]
          end

          it "maps named_tags to labels" do
            log.named_tags = {user_id: 5, account: "acme"}

            assert_equal({user_id: 5, account: "acme"}, result[:labels])
          end

          it "omits labels when empty" do
            refute result.key?(:labels)
          end
        end

        describe "exception" do
          it "maps to error.type / error.message / error.stack_trace" do
            begin
              raise "Oh no"
            rescue StandardError => e
              log.exception = e
            end

            assert_equal "RuntimeError", result.dig(:error, :type)
            assert_equal "Oh no", result.dig(:error, :message)
            assert_kind_of String, result.dig(:error, :stack_trace)
          end

          it "writes a stack trace whose lines are in encodings that cannot be joined" do
            exception = RuntimeError.new("Oh no")
            exception.set_backtrace(["app/café.rb:1:in 'm'", "lib/x.rb:2:in 'n'".encode(Encoding::UTF_16LE)])
            log.exception = exception

            assert_equal "app/café.rb:1:in 'm'\nlib/x.rb:2:in 'n'", result.dig(:error, :stack_trace)
          end

          it "omits error when not set" do
            refute result.key?(:error)
          end

          it "writes each cause after the stack trace" do
            cause = RuntimeError.new("connection refused")
            cause.set_backtrace(["lib/db.rb:7:in 'connect'"])
            error = ArgumentError.new("Oh no")
            error.set_backtrace(["app/order.rb:1:in 'save'"])
            error.define_singleton_method(:cause) { cause }
            log.exception = error

            assert_equal "app/order.rb:1:in 'save'\nCause: RuntimeError: connection refused\nlib/db.rb:7:in 'connect'",
                         result.dig(:error, :stack_trace)
          end

          it "writes the exception details after the message, with log_exception_details" do
            detailed = Class.new(StandardError) do
              def detailed_message(highlight: false, **)
                "#{super}\n  order_id: 42"
              end
            end
            log.exception = detailed.new("Oh no")
            formatter     = SemanticLogger::Formatters::Ecs.new(log_exception_details: true)
            error         = JSON.parse(formatter.call(log, appender))["error"]

            assert_match(/\AOh no.*\n  order_id: 42\z/m, error["message"])
            assert_equal "Oh no", result.dig(:error, :message)
          end
        end

        describe "namespace for non-ECS data" do
          it "nests payload, metric, and metric_amount under the default namespace" do
            log.payload       = {first: 1, second: 2}
            log.metric        = "users/registered"
            log.metric_amount = 3

            assert_equal({first: 1, second: 2}, result.dig(:semantic_logger, :payload))
            assert_equal "users/registered", result.dig(:semantic_logger, :metric)
            assert_equal 3, result.dig(:semantic_logger, :metric_amount)
          end

          it "nests the metric's dimensions under the namespace" do
            log.metric     = "users/registered"
            log.dimensions = {region: "us"}

            assert_equal({region: "us"}, result.dig(:semantic_logger, :dimensions))
          end

          it "uses a custom namespace" do
            formatter = SemanticLogger::Formatters::Ecs.new(namespace: "my_app")
            log.payload = {first: 1}
            parsed = JSON.parse(formatter.call(log, appender), symbolize_names: true)

            assert_equal({first: 1}, parsed.dig(:my_app, :payload))
          end

          it "merges payload into labels when namespace is nil" do
            formatter = SemanticLogger::Formatters::Ecs.new(namespace: nil)
            log.payload    = {first: 1}
            log.named_tags = {user_id: 5}
            parsed = JSON.parse(formatter.call(log, appender), symbolize_names: true)

            assert_equal 1, parsed.dig(:labels, :payload, :first)
            assert_equal 5, parsed.dig(:labels, :user_id)
            refute parsed.key?(:semantic_logger)
          end

          it "replaces a named tag with the payload when namespace is nil, whatever the class of its key" do
            formatter = SemanticLogger::Formatters::Ecs.new(namespace: nil)
            log.payload    = {first: 1}
            log.named_tags = {"payload" => "tag", user_id: 5}
            json = formatter.call(log, appender)

            assert_equal 1, json.scan('"payload"').size
            assert_equal 1, JSON.parse(json, symbolize_names: true).dig(:labels, :payload, :first)
          end

          it "omits the namespace when there is no extra data" do
            refute result.key?(:semantic_logger)
          end
        end

        describe "JSON encoding" do
          it "returns a single line of valid JSON" do
            log.message    = "Hello World"
            log.payload    = {first: 1}
            log.named_tags = {user_id: 5}

            json = formatter.call(log, appender)

            assert_kind_of String, json
            refute_includes json, "\n"

            parsed = JSON.parse(json)

            assert_equal "Hello World", parsed["message"]
            assert_equal SemanticLogger::Formatters::Ecs::ECS_VERSION, parsed.dig("ecs", "version")
            assert_equal 1, parsed.dig("semantic_logger", "payload", "first")
            assert_equal 5, parsed.dig("labels", "user_id")
          end

          it "batches events into a JSON array" do
            json = formatter.batch([log, log], appender)
            parsed = JSON.parse(json)

            assert_equal 2, parsed.size
            assert_equal "debug", parsed.first.dig("log", "level")
          end
        end
      end
    end
  end
end
