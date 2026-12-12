# Start code coverage before any application code is loaded.
if ENV["COVERAGE"]
  require "simplecov"
  SimpleCov.start do
    command_name(ENV["LOGGER_SYNC"] ? "Minitest-sync" : "Minitest")
    add_filter "/test/"
    track_files "lib/**/*.rb"

    add_group "Appenders", "lib/semantic_logger/appender"
    add_group "Formatters", "lib/semantic_logger/formatters"
    add_group "Metrics", "lib/semantic_logger/metric"
    add_group "Reporters", "lib/semantic_logger/reporters"
    add_group "Test Support", "lib/semantic_logger/test"
  end
end

# Allow test to be run in-place without requiring a gem install
$LOAD_PATH.unshift "#{File.dirname(__FILE__)}/../lib"

# Configure Rails Environment
ENV["RAILS_ENV"] = "test"

require "minitest/autorun"
require "minitest/mock"
require "minitest/reporters"
require "minitest/stub_any_instance"
if ENV["LOGGER_SYNC"]
  require "semantic_logger/sync"
else
  require "semantic_logger"
end
require_relative "in_memory_appender"
require_relative "in_memory_batch_appender"
require_relative "in_memory_metrics_appender"
require_relative "in_memory_metric_appender"
require_relative "in_memory_appender_helper"
require_relative "backtrace_cleaner_fixtures"
require_relative "exception_fixtures"
require_relative "deprecation_check"
require_relative "metrics_thread_check"
require "amazing_print"

# Add Semantic Logger helpers for Minitest
Minitest::Test.include SemanticLogger::Test::Minitest

# Minitest::Reporters.use! Minitest::Reporters::SpecReporter.new
module Minitest
  class Test
    # Use AwesomePrint to display diffs
    define_method :mu_pp, &:awesome_inspect

    # Use AwesomePrint to display messages
    def message(msg = nil, ending = nil)
      proc {
        msg            = msg.call.chomp(".") if msg.is_a?(Proc)
        custom_message = "#{msg.ai}.\n" unless msg.nil? || msg.to_s.empty?
        "#{custom_message}#{yield}#{ending || '.'}"
      }
    end

    # Stubs Net::HTTP#start while the block runs, so that an HTTP appender created in it does not
    # connect to its server, yet its connection is started, as Net::HTTP#started? reports, so that
    # it sends its requests on that connection, to a stubbed Net::HTTP#request, without starting it.
    def stub_http_start(&)
      Net::HTTP.stub_any_instance(:start, -> { @started = true }, &)
    end

    # Skips the test unless error_highlight can find the failing call that raised the exception, so
    # that it adds its source snippet. It cannot when Ruby compiled the code with a parser whose node
    # ids differ from those of the Prism gem in the bundle, such as Ruby 3.4.13 or 4.0.10 with Prism
    # 2.3.0, and then it leaves the snippet out of every exception. Also skips when error_highlight
    # raises, or finds a snippet that does not hold the expected source.
    def skip_unless_error_highlighted(exception, source)
      spot =
        begin
          defined?(ErrorHighlight) && ErrorHighlight.spot(exception)
        rescue StandardError => e
          skip "error_highlight raised #{e.class}, on Ruby #{RUBY_VERSION}"
        end
      return if spot.is_a?(Hash) && spot[:snippet].to_s.include?(source)

      prism = defined?(Prism::VERSION) ? Prism::VERSION : "not loaded"
      skip "error_highlight cannot find the failing call, on Ruby #{RUBY_VERSION} with Prism #{prism}"
    end

    # Yields a logger named after the appender, whose entries are written on this thread to the
    # appender alone while the block runs, after its source captures ran, as when it is added (see
    # SemanticLogger::Subscriber#source_captures). Returns the result of the block.
    def through(appender)
      appenders = SemanticLogger::Appenders.new
      appenders << appender
      processor = SemanticLogger::SyncProcessor.new(appenders)
      SemanticLogger::Logger.stub(:processor, processor) { yield SemanticLogger::Logger.new(appender.name) }
    end
  end
end

SemanticLogger.default_level = :trace
SemanticLogger.add_appender(file_name: "test.log", formatter: :color)

reporters = [
  Minitest::Reporters::DefaultReporter.new,
  SemanticLogger::Reporters::Minitest.new
]
Minitest::Reporters.use!(reporters)

def add_mocks_to_load_path
  $LOAD_PATH.unshift File.join(File.dirname(__FILE__), "mocks")
end
