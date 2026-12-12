require_relative "../test_helper"

add_mocks_to_load_path

require "semantic_logger/formatters/new_relic_logs"

require "date"

module SemanticLogger
  module Formatters
    class NewRelicLogsTest < Minitest::Test
      describe NewRelicLogs do
        let(:log_time) do
          Time.utc(2017, 1, 14, 8, 32, 5.375276)
        end

        let(:level) do
          :debug
        end

        let(:appender) do
          SemanticLogger::Appender::NewRelicLogs.new
        end

        let(:log) do
          log      = SemanticLogger::Log.new("NewRelicLogsTest", level)
          log.time = log_time
          log
        end

        let(:formatted_log) do
          formatter = appender.formatter
          formatter.call(log, appender)
        end

        let(:message_hash) do
          JSON.parse(formatted_log[:message]) if formatted_log[:message].is_a?(String)
        end

        describe "#source_captures" do
          it "captures New Relic's linking metadata for any appender that writes with it, such as a file" do
            io_appender = SemanticLogger::Appender::IO.new(StringIO.new, formatter: NewRelicLogs.new)

            assert_equal [NewRelicLogs::CAPTURE_CONTEXT], io_appender.source_captures
            assert_same NewRelicLogs::CAPTURE_CONTEXT, SemanticLogger::Appender::NewRelicLogs::CAPTURE_CONTEXT
          end
        end

        describe "duration" do
          it "logs long duration" do
            log.duration = 1_000_000.34567
            result = formatted_log

            assert_in_delta(1_000_000.34567, result.dig(:duration, :ms))
            assert_equal "16m 40s", result.dig(:duration, :human)
          end

          it "logs short duration" do
            log.duration = 1.34567
            result = formatted_log

            # Expected human-readable duration based on precision
            expected_human_duration = SemanticLogger::Formatters::Base::PRECISION == 3 ? "1.346ms" : "1.346ms"

            # Verify the raw duration in milliseconds
            assert_in_delta(1.34567, result.dig(:duration, :ms))

            # Verify the human-readable duration format
            assert_equal expected_human_duration, result.dig(:duration, :human)
          end

          it "omits duration if not set" do
            result = formatted_log

            refute result.key?(:duration)
          end
        end

        describe "name" do
          it "logs name" do
            result = formatted_log

            assert_equal "NewRelicLogsTest", result.dig(:logger, :name)
          end
        end

        describe "message" do
          it "logs message" do
            log.message = "Hello World"
            result = formatted_log

            assert_equal "Hello World", result[:message]
          end

          it "keeps empty message" do
            log.message = ""
            result = formatted_log

            assert_equal "", result[:message]
          end
        end

        describe "payload" do
          it "logs hash payload" do
            log.payload = {first: 1, second: 2, third: 3}
            result = formatted_log

            assert_equal(
              {first: 1, second: 2, third: 3},
              result[:payload]
            )
          end

          it "skips nil payload" do
            log.payload = nil
            result = formatted_log

            refute result.key?(:payload)
          end

          it "skips empty payload" do
            log.payload = {}
            result = formatted_log

            refute result.key?(:payload)
          end
        end

        describe "metric" do
          it "logs the metric, its amount, and its dimensions" do
            log.metric        = "user/login"
            log.metric_amount = 3
            log.dimensions    = {region: "us"}
            result = formatted_log

            assert_equal "user/login", result[:metric]
            assert_equal 3, result[:metric_amount]
            assert_equal({region: "us"}, result[:dimensions])
          end

          it "omits the dimensions without any" do
            log.metric = "user/login"

            refute formatted_log.key?(:dimensions)
          end
        end

        describe "tags and named_tags" do
          it "logs tags" do
            log.tags = %w[first second third]

            assert_equal %w[first second third], formatted_log[:tags]
          end

          it "logs named tags without conflicts" do
            log.named_tags = {first: 1, second: 2}
            result = formatted_log

            assert_equal 1, result[:first]
            assert_equal 2, result[:second]
            refute result.key?(:named_tag_conflicts)
          end

          it "logs named tag conflicts" do
            log.named_tags = {message: "conflict"}
            result = formatted_log

            assert_includes result[:named_tag_conflicts], :message
          end

          it "logs a conflict whether the named tag's key is a String or a Symbol" do
            log.named_tags = {"message" => "forged", "timestamp" => 1, "logger" => "x"}
            result = formatted_log

            assert_equal %w[message timestamp logger], result[:named_tag_conflicts]
            refute(result.keys.any? { |key| key.is_a?(String) && %w[message timestamp logger].include?(key) })
          end

          it "logs a named tag that another named tag already named, as a String or a Symbol, as a conflict" do
            log.named_tags = {user: 1, "user" => 2}
            result = formatted_log

            assert_equal 1, result[:user]
            assert_equal ["user"], result[:named_tag_conflicts]
          end
        end

        describe "exceptions" do
          it "skips nil exception" do
            refute formatted_log.dig(:error, :message)
            refute formatted_log.dig(:error, :class)
            refute formatted_log.dig(:error, :stack)
          end

          it "logs exception details" do
            begin
              raise "Test Exception"
            rescue StandardError
              log.exception = $!
            end
            result = formatted_log

            assert_equal "Test Exception", result.dig(:error, :message)
            assert_equal "RuntimeError", result.dig(:error, :class)
            assert_kind_of String, result.dig(:error, :stack)
          end

          it "writes a stack trace whose lines are in encodings that cannot be joined" do
            exception = RuntimeError.new("boom")
            exception.set_backtrace(["app/café.rb:1:in 'm'", "lib/x.rb:2".encode(Encoding::UTF_16LE), "\xFFbin.rb:3".b])
            log.exception = exception

            assert_equal "app/café.rb:1:in 'm'\nlib/x.rb:2\nbin.rb:3", formatted_log.dig(:error, :stack)
          end

          it "logs an exception that was never raised, which has no backtrace" do
            log.exception = RuntimeError.new("Never raised")
            result        = formatted_log

            assert_equal "Never raised", result.dig(:error, :message)
            assert_equal "", result.dig(:error, :stack)
          end

          it "writes each cause after the stack trace" do
            cause = RuntimeError.new("connection refused")
            cause.set_backtrace(["lib/db.rb:7:in 'connect'"])
            error = ArgumentError.new("boom")
            error.set_backtrace(["app/order.rb:1:in 'save'"])
            error.define_singleton_method(:cause) { cause }
            log.exception = error

            assert_equal "app/order.rb:1:in 'save'\nCause: RuntimeError: connection refused\nlib/db.rb:7:in 'connect'",
                         formatted_log.dig(:error, :stack)
          end

          it "writes the exception details after the message, with log_exception_details" do
            detailed = Class.new(StandardError) do
              def detailed_message(highlight: false, **)
                "#{super}\n  order_id: 42"
              end
            end
            log.exception = detailed.new("boom")
            formatter     = SemanticLogger::Formatters::NewRelicLogs.new(log_exception_details: true)

            assert_match(/\Aboom.*\n  order_id: 42\z/m, formatter.call(log, appender).dig(:error, :message))
            assert_equal "boom", formatted_log.dig(:error, :message)
          end

          it "omits exception if not set" do
            result = formatted_log

            refute result.key?(:error)
          end
        end

        describe "general structure" do
          it "includes standard fields" do
            log.message = "Hello World"
            result = formatted_log

            assert_equal "Hello World", result[:message]
            assert_equal "NewRelicLogsTest", result.dig(:logger, :name)
            assert_kind_of Integer, result[:timestamp]
          end

          it "omits nil or empty fields" do
            result = formatted_log

            refute result.key?(:payload)
            refute result.key?(:tags)
          end
        end

        describe "file, line, and method" do
          it "includes the file, line, and method of the call site" do
            log.call_site = SemanticLogger::CallSite.new(path: "/app/models/order.rb", line: 42, label: "Order#submit")
            result        = formatted_log

            assert_equal "/app/models/order.rb", result.dig(:file, :name)
            assert_equal "42", result.dig(:line, :number)
            assert_equal "Order#submit", result[:"method.name"]
          end

          it "omits the method without a call site" do
            log.backtrace = ["/app/models/order.rb:42:in 'Order#submit'"]

            refute formatted_log.key?(:"method.name")
          end

          it "keeps a named tag called method" do
            log.call_site  = SemanticLogger::CallSite.new(path: "/app/order.rb", line: 42, label: "Order#submit")
            log.named_tags = {method: "GET"}
            result         = formatted_log

            assert_equal "GET", result[:method]
            assert_equal "Order#submit", result[:"method.name"]
            refute result.key?(:named_tag_conflicts)
          end
        end

        describe "metadata" do
          it "includes trace.id and span.id if present" do
            # Simulate recording a log message within a Rails transaction, where trace.id
            # has been set on the current thread
            log.capture(:new_relic_metadata, {"trace.id" => "trace123", "span.id" => "span456"})
            # ... which is then formatted on the async appender thread
            result = formatted_log

            assert_equal "trace123", result["trace.id"]
            assert_equal "span456", result["span.id"]
          end

          it "omits trace.id and span.id if absent" do
            result = formatted_log

            refute result.key?("trace.id")
            refute result.key?("span.id")
          end
        end
      end
    end
  end
end
