require_relative "../test_helper"
require "opentelemetry-logs-sdk"

module SemanticLogger
  module Formatters
    # The `log_exception_details` option, across the formatters.
    class ExceptionDetailsTest < Minitest::Test
      # Supplies its own detail, the same way on every Ruby version.
      class DetailedError < StandardError
        def detailed_message(highlight: false, **)
          "#{super}\n  order_id: 42"
        end
      end

      describe "log_exception_details" do
        let(:log) do
          log = SemanticLogger::Log.new("ExceptionDetailsTest", :error)
          begin
            raise DetailedError, "Order rejected"
          rescue DetailedError => e
            log.exception = e
          end
          log
        end

        let(:appender) { SemanticLogger::Appender::IO.new(StringIO.new) }

        def format(formatter)
          formatter.call(log, appender)
        end

        describe "Default" do
          it "logs the details on the line after the exception message" do
            output = format(Default.new)

            assert_includes output, "-- Exception: #{DetailedError}: Order rejected\n  order_id: 42\n"
          end

          it "ends with the details for an exception without a backtrace" do
            log.exception = DetailedError.new("Order rejected")

            assert format(Default.new).end_with?("-- Exception: #{DetailedError}: Order rejected\n  order_id: 42")
          end

          it "omits the details when disabled" do
            output = format(Default.new(log_exception_details: false))

            assert_includes output, "-- Exception: #{DetailedError}: Order rejected\n"
            refute_includes output, "order_id"
          end

          it "escapes control characters in the details when escaping is enabled" do
            multi_line_error = Class.new(StandardError) do
              def detailed_message(highlight: false, **)
                "#{super}\n  first\n  second"
              end
            end
            begin
              raise multi_line_error, "boom"
            rescue StandardError => e
              log.exception = e
            end

            assert_includes format(Default.new(escape_control_chars: true)), "boom\n  first\\n  second\n"
          end

          it "omits the source snippet unless requested" do
            user_name = "jack"
            begin
              user_name.upcas
            rescue NoMethodError => e
              log.exception = e
            end

            assert_match(/Did you mean\?  upcase/, format(Default.new))
            skip_unless_error_highlighted(log.exception, "user_name.upcas")

            refute_includes format(Default.new), "user_name.upcas"

            assert_includes format(Default.new(log_exception_details: :with_source)), "user_name.upcas"
          end
        end

        it "Color logs the details" do
          assert_includes format(Color.new), "Order rejected#{AnsiColors::CLEAR}\n  order_id: 42\n"
        end

        it "Color ends with the details for an exception without a backtrace" do
          log.exception = DetailedError.new("Order rejected")

          assert format(Color.new).end_with?("Order rejected#{AnsiColors::CLEAR}\n  order_id: 42")
        end

        it "OneLine does not log the details by default" do
          refute_includes format(OneLine.new), "order_id"
        end

        it "OneLine joins the details onto the same line when enabled" do
          output = format(OneLine.new(log_exception_details: true))

          assert_includes output, "Order rejected -- order_id: 42"
          refute_includes output, "\n"
        end

        describe "Raw" do
          it "does not log the details by default" do
            refute format(Raw.new)[:exception].key?(:details)
          end

          it "logs the details when enabled" do
            exception = format(Raw.new(log_exception_details: true))[:exception]

            assert_equal "Order rejected", exception[:message]
            assert_equal "  order_id: 42", exception[:details]
          end

          it "logs the details of each cause" do
            begin
              begin
                raise DetailedError, "the cause"
              rescue DetailedError
                raise "the effect"
              end
            rescue RuntimeError => e
              log.exception = e
            end
            exception = format(Raw.new(log_exception_details: true))[:exception]

            refute exception.key?(:details)
            assert_equal "  order_id: 42", exception[:cause][:details]
          end
        end

        # The detail is always UTF-8, while the message is in its own encoding.
        describe "with a message and details outside ASCII that are not UTF-8" do
          [Encoding::ISO_8859_1, Encoding::BINARY].each do |encoding|
            describe encoding.name do
              before do
                encode        = ->(text) { encoding == Encoding::BINARY ? text.b : text.encode(encoding) }
                log.exception = RuntimeError.new(encode.call("caf\u00E9"))
                log.exception.define_singleton_method(:detailed_message) do |**options|
                  super(**options) + encode.call("\nd\u00E9tail")
                end
              end

              it "OpenTelemetry logs both" do
                attributes = format(OpenTelemetry.new(log_exception_details: true))[:attributes]

                assert_equal "caf\u00E9\nd\u00E9tail", attributes["exception.message"]
              end

              it "Otlp logs both" do
                attributes = format(Otlp.new(log_exception_details: true))[:attributes]
                message    = attributes.find { |attribute| attribute[:key] == "exception.message" }

                assert_equal "caf\u00E9\nd\u00E9tail", message[:value][:stringValue]
              end
            end
          end
        end

        it "Json logs the details when enabled" do
          json = JSON.parse(format(Json.new(log_exception_details: true)))

          assert_equal "  order_id: 42", json["exception"]["details"]
        end
      end
    end
  end
end
