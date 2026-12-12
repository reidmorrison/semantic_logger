begin
  require "bugsnag"
rescue LoadError
  raise LoadError, 'Gem bugsnag is required for logging purposes. Please add the gem "bugsnag" to your Gemfile.'
end

# Send log messages to Bugsnag
#
# Example:
#   SemanticLogger.add_appender(appender: :bugsnag)
#
module SemanticLogger
  module Appender
    class Bugsnag < SemanticLogger::Subscriber
      # Create Bugsnag Error / Exception Appender
      #
      # Parameters
      #   level: [:trace | :debug | :info | :warn | :error | :fatal]
      #     Override the log level for this appender.
      #     Default: :error
      #
      #   formatter: [Object|Proc]
      #     An instance of a class that implements #call, or a Proc to be used to format
      #     the output from this appender
      #     Default: Use the built-in formatter (See: #call)
      #
      #   filter: [Regexp|Proc]
      #     RegExp: Only include log messages where the class name matches the supplied.
      #     regular expression. All other messages will be ignored.
      #     Proc: Only include log messages where the supplied Proc returns true
      #           The Proc must return true or false.
      def initialize(level: :error, **args, &block)
        unless %i[info warn error fatal].include?(level)
          raise(ArgumentError, "Bugsnag only supports the :info, :warn, :error, or :fatal levels")
        end

        # Replace the Bugsnag logger so that we can identify its log messages and not forward them to Bugsnag.
        # Named with a String, since the bare constant here is this appender class.
        ::Bugsnag.configure { |config| config.logger = SemanticLogger["Bugsnag"] }

        super
      end

      # Captures the backtrace of the code that logged an entry without an exception, or with one that
      # was never raised, which has none, since Bugsnag groups errors by their stack trace (see
      # Log#capture_backtrace!). Not for the entries of Bugsnag's own logger, which are never sent.
      # Shareable, so that it runs for the entries logged in a Ractor other than the main one too.
      CAPTURE_BACKTRACE = Utils.make_shareable(lambda do |log|
        next if log.name == "Bugsnag" || log.exception&.backtrace

        log.capture_backtrace!
      end)

      # Returns [Array<#call>] the captures of its formatter, and that of the backtrace of the thread
      # that logs each entry that it sends (see CAPTURE_BACKTRACE).
      def source_captures
        [*super, CAPTURE_BACKTRACE]
      end

      # Returns [Hash] of parameters to send to Bugsnag.
      def call(log, logger)
        hash = SemanticLogger::Formatters::Raw.new.call(log, logger)
        hash.delete(:message) if hash[:exception] && (hash[:message] == hash[:exception][:message])
        hash.delete(:time)
        hash.delete(:level_index)
        hash.delete(:exception)
        hash[:file] = "#{hash[:file]}:#{hash.delete(:line)}" if hash.key?(:file)
        hash
      end

      def log(log)
        # Ignore logs coming from Bugsnag itself
        return false if log.name == "Bugsnag"

        # Send error messages as Runtime exceptions
        exception = extract_exception(log)
        # Bugsnag replaces each byte of text that is not valid UTF-8 with U+FFFD, including binary
        # text that holds UTF-8, such as a response body, so the data is sent as a copy with its
        # text converted to valid UTF-8, as the JSON formatters write it, and a Hash or Array nested
        # too deeply, or that holds itself, cut off there as they cut it off (see
        # Utils.encode_utf8). Any other object is sent as it is, for Bugsnag to clean.
        hash      = format_log(log) { |data| Utils.encode_utf8(data) }
        bugsnag_notify(exception, hash, log_level(log.level))
        true
      end

      private

      def bugsnag_notify(exception, hash, level)
        if ::Bugsnag::VERSION.to_i >= 6
          ::Bugsnag.notify(exception) do |report|
            report.severity = level
            hash.each_pair { |key, value| report.add_tab(key, value) }
          end
        else
          hash[:severity] = level
          ::Bugsnag.notify(exception, hash)
        end
      end

      def extract_exception(log)
        if log.exception
          # Manually constructed Exception, without a backtrace.
          log.exception.set_backtrace(log.backtrace) if !log.exception.backtrace && log.backtrace
          return log.exception
        end

        error = RuntimeError.new(log.message && Utils.encode_utf8_string(log.message.to_s))
        error.set_backtrace(log.backtrace) if log.backtrace
        error
      end

      # Bugsnag supports: error, warning or info
      def log_level(level)
        case level
        when :error, :fatal
          "error"
        when :warn
          "warning"
        else
          "info"
        end
      end
    end
  end
end
