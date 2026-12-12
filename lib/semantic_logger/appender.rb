module SemanticLogger
  module Appender
    # @formatter:off
    autoload :Async,               "semantic_logger/appender/async"
    autoload :Bugsnag,             "semantic_logger/appender/bugsnag"
    autoload :CloudwatchLogs,      "semantic_logger/appender/cloudwatch_logs"
    autoload :Elasticsearch,       "semantic_logger/appender/elasticsearch"
    autoload :ElasticsearchBase,   "semantic_logger/appender/elasticsearch_base"
    autoload :ElasticsearchHttp,   "semantic_logger/appender/elasticsearch_http"
    autoload :File,                "semantic_logger/appender/file"
    autoload :Graylog,             "semantic_logger/appender/graylog"
    autoload :Honeybadger,         "semantic_logger/appender/honeybadger"
    autoload :HoneybadgerInsights, "semantic_logger/appender/honeybadger_insights"
    autoload :IO,                  "semantic_logger/appender/io"
    autoload :Kafka,               "semantic_logger/appender/kafka"
    autoload :Http,                "semantic_logger/appender/http"
    autoload :MongoDB,             "semantic_logger/appender/mongodb"
    autoload :NewRelicLogs,        "semantic_logger/appender/new_relic_logs"
    autoload :Opensearch,          "semantic_logger/appender/opensearch"
    autoload :OpenTelemetry,       "semantic_logger/appender/open_telemetry"
    autoload :Otlp,                "semantic_logger/appender/otlp"
    autoload :Rabbitmq,            "semantic_logger/appender/rabbitmq"
    autoload :SplunkHttp,          "semantic_logger/appender/splunk_http"
    autoload :Syslog,              "semantic_logger/appender/syslog"
    autoload :Tcp,                 "semantic_logger/appender/tcp"
    autoload :TcpConnection,       "semantic_logger/appender/tcp_connection"
    autoload :TextOutput,          "semantic_logger/appender/text_output"
    autoload :Udp,                 "semantic_logger/appender/udp"
    autoload :Wrapper,             "semantic_logger/appender/wrapper"
    autoload :SentryRuby,          "semantic_logger/appender/sentry_ruby"
    autoload :Loki,                "semantic_logger/appender/loki"
    # @formatter:on

    # Why each appender that v6 removed is gone, and what to use instead, so that adding one, such as from an
    # example written for v5, raises an error that says so, rather than that the Symbol names no appender.
    REMOVED = {
      sentry:    "appender: :sentry, which depended on the end-of-life sentry-raven gem, was removed in v6. " \
                 "Use appender: :sentry_ruby with the sentry-ruby gem instead.",
      new_relic: "appender: :new_relic, which sent error events to New Relic, was removed in v6. " \
                 "Use appender: :new_relic_logs to send log entries to New Relic instead. " \
                 "The metric appender, metric: :new_relic, remains.",
      splunk:    "appender: :splunk, which depended on the splunk-sdk-ruby gem, was removed in v6. " \
                 "Use appender: :splunk_http, which sends to the Splunk HTTP Event Collector, instead."
    }.freeze

    # Returns [SemanticLogger::Subscriber | SemanticLogger::Appender::Async] the appender for the supplied
    # options, wrapped in an Appender::Async when it is asynchronous or batched.
    #
    # Raises ArgumentError when the appender is to be batched, with `batch: true` or by default, see
    # Subscriber#batch_by_default?, and it says why it cannot be, see Subscriber#batch_refusal. When it fails
    # after .build, it first closes the appender when .build says to, the one that it created, see .close_created.
    def self.factory(async: false, batch: nil,
                     max_queue_size: 10_000, lag_check_interval: 1_000, lag_threshold_s: 30,
                     batch_size: 300, batch_seconds: 5,
                     non_blocking: false, dropped_message_report_seconds: 30,
                     async_max_retries: 100,
                     **args,
                     &)
      appender, on_failure = build(**args, &)

      # If appender implements #batch, then it should use the batch proxy by default,
      # unless the appender opts out of batching by default (e.g. the HTTP appender).
      batch    = true if batch.nil? && appender.respond_to?(:batch) && appender.batch_by_default?

      if batch == true
        refusal = appender.batch_refusal
        raise(ArgumentError, "add_appender cannot batch #{appender.class}: #{refusal}") if refusal

        Appender::Async.new(
          appender:                       appender,
          batch:                          true,
          max_queue_size:                 max_queue_size,
          lag_threshold_s:                lag_threshold_s,
          batch_size:                     batch_size,
          batch_seconds:                  batch_seconds,
          non_blocking:                   non_blocking,
          dropped_message_report_seconds: dropped_message_report_seconds,
          async_max_retries:              async_max_retries
        )
      elsif async == true
        Appender::Async.new(
          appender:                       appender,
          max_queue_size:                 max_queue_size,
          lag_check_interval:             lag_check_interval,
          lag_threshold_s:                lag_threshold_s,
          non_blocking:                   non_blocking,
          dropped_message_report_seconds: dropped_message_report_seconds,
          async_max_retries:              async_max_retries
        )
      else
        appender
      end
    rescue Exception
      close_created(appender) if on_failure == :close
      raise
    end

    # Closes the appender that .build created, since .factory failed after creating it, such as when the appender
    # cannot be batched, and nothing else holds it, yet it may have opened its destination, such as a connection.
    # An error from closing it is ignored, so that .factory raises the one that it failed with.
    def self.close_created(appender)
      appender.close
    rescue StandardError
      nil
    end
    private_class_method :close_created

    # Returns [Subscriber, :close | nil] the appender for the supplied options, and what .factory does with it when it
    # fails afterwards:
    #   :close for one that .build created with its destination, so that nothing else holds them (see .close_created):
    #          the appender for `file_name:`, or one named by a Symbol as `appender:` or `metric:`.
    #   nil    for one that .build created for the caller's own `io:` or `logger:`, which it must not close, since
    #          closing the one for `logger:` closes that logger, and the stream it writes to, such as $stdout; and for
    #          a Subscriber instance that the caller supplied as `appender:` or `metric:`, which the caller holds.
    #
    # It adds one destination, one of file_name:, io:, logger:, appender:, and metric:, and raises ArgumentError when
    # given more than one, see .check_one_destination.
    def self.build(io: nil, file_name: nil, appender: nil, metric: nil, logger: nil, **args, &)
      check_one_destination(file_name: file_name, io: io, logger: logger, appender: appender, metric: metric)

      if file_name
        [SemanticLogger::Appender::File.new(file_name, **args, &), :close]
      elsif io
        [SemanticLogger::Appender::IO.new(io, **args, &), nil]
      elsif logger
        [SemanticLogger::Appender::Wrapper.new(logger: logger, **args, &), nil]
      elsif appender
        if appender.is_a?(Symbol)
          [named(appender).new(**args, &), :close]
        elsif appender.is_a?(Subscriber)
          [subscriber_instance(:appender, appender, **args, &), nil]
        else
          raise(ArgumentError,
                "Parameter :appender must be either a Symbol or an object derived from " \
                "SemanticLogger::Subscriber, not: #{appender.inspect}")
        end
      elsif metric
        if metric.is_a?(Symbol)
          [SemanticLogger::Utils.constantize_symbol(metric, "SemanticLogger::Metric").new(**args, &), :close]
        elsif metric.is_a?(Subscriber)
          [subscriber_instance(:metric, metric, **args, &), nil]
        else
          raise(ArgumentError,
                "Parameter :metric must be either a Symbol or an object derived from " \
                "SemanticLogger::Subscriber, not: #{metric.inspect}")
        end
      else
        raise(ArgumentError,
              "To create an appender it must supply one of the following: " \
              ":io, :file_name, :appender, :metric, or :logger")
      end
    end

    private_class_method :build

    # Returns [[Subscriber, :close | nil] | nil] a new internal logger, the one that Semantic Logger reports its own
    # problems to (see SemanticLogger.set_internal_logger), for the one destination given, and whether it opened
    # that destination, as .build says: :close for `file_name:`, which nothing else holds, so it is to be closed once
    # replaced, and nil for the caller's own `io:` or `logger:`. Returns nil for no destination, which restores the
    # default.
    #
    # An internal logger reports problems with logging itself, so it has a level of its own, :warn unless another is
    # given (nil is not one), rather than following SemanticLogger.default_level. It is never asynchronous: its
    # reports are written as they are made, often on the worker thread of the appender that reports a problem with
    # its own queue. It is named "SemanticLogger", as is the default (see Processor.logger).
    #
    # With `file_name:`, the options of Appender::File (see Appender::File.option_names) are handed to it; nil
    # leaves the File's default. Since another appender may write to the same file, it takes neither `append:`, as
    # it always appends, which `append: false` would not, nor `exclusive_lock:`, since a second lock on a file that
    # an appender of the same process holds locked waits for good.
    #
    # It reports its own problems, such as a log file that it is refused (see Appender::File's `permissions:`), to a
    # default internal logger (see .default_internal_logger), since a report to itself would be lost.
    #
    # Raises ArgumentError for more than one destination, for a level, formatter, block, or file option without a
    # destination, which would otherwise restore the default without them, for a file option without `file_name:`,
    # for an option that is not one of Appender::File's or that it refuses, or for a SemanticLogger::Logger or an
    # appender as `logger:`.
    def self.build_internal_logger(file_name: nil, io: nil, logger: nil, level: nil, formatter: nil, **options, &block)
      file_options = options.compact
      destination  = internal_logger_destination(file_name:, io:, logger:)
      # Before the destination is checked, so that a misspelled option, or one of add_appender, is named as such,
      # even when nil.
      check_internal_file_options(options, unknown_only: true)
      unless destination
        return if file_options.empty? && !(level || formatter || block)

        raise(ArgumentError,
              "set_internal_logger was given a level, formatter, block, or file option without a destination. " \
              "Give file_name:, io:, or logger: with them; call it with nothing to restore the default.")
      end
      if !file_options.empty? && destination != :file_name
        raise(ArgumentError,
              "set_internal_logger takes #{word_list(file_options.keys.map { |key| "#{key}:" })} only with " \
              "file_name:, not with #{destination}:.")
      end
      check_internal_file_options(options)

      internal, close = build(file_name:, io:, logger:, level: level || :warn, formatter:, **file_options, &block)
      internal.name = "SemanticLogger"
      # Its own problems, such as a log file that it is refused, cannot be reported to itself. Named after its
      # class, as a report through its own logger would be.
      internal.logger = default_internal_logger(name: internal.class.name)
      [internal, close]
    end

    # Returns [Appender::IO] a new internal logger of the default kind: :warn and above to $stderr, named
    # "SemanticLogger" unless given another name. The internal logger of each processor until another is set, and
    # the one that an internal logger built by .build_internal_logger reports its own problems to.
    def self.default_internal_logger(name: "SemanticLogger")
      internal      = SemanticLogger::Appender::IO.new($stderr, level: :warn)
      internal.name = name
      internal
    end

    # The options of Appender::File that an internal logger does not take, since the file may be one that another
    # appender writes to, and why.
    INTERNAL_FILE_REFUSALS = {
      append:         "it always appends, since another appender may write to the same file",
      exclusive_lock: "a second lock on a file that an appender of this process holds locked would wait for good"
    }.freeze
    private_constant :INTERNAL_FILE_REFUSALS

    # Returns [Array<Symbol>] the names of the options of Appender::File that an internal logger takes with
    # `file_name:` (see InternalLogger.declared_options): all of them apart from those it refuses.
    def self.internal_file_option_names
      SemanticLogger::Appender::File.option_names - INTERNAL_FILE_REFUSALS.keys
    end

    # Raises ArgumentError naming, in one message, each of the options given with `file_name:` that Appender::File
    # does not take, even when nil, and each that an internal logger refuses (see INTERNAL_FILE_REFUSALS), unless
    # nil, which leaves the File's default. With unknown_only, only when one of them is not an option of
    # Appender::File at all.
    def self.check_internal_file_options(options, unknown_only: false)
      unknown = options.keys - SemanticLogger::Appender::File.option_names
      refused = options.compact.keys.select { |name| INTERNAL_FILE_REFUSALS.key?(name) }
      return if unknown.empty? && (unknown_only || refused.empty?)

      accepted = internal_file_option_names
      not_taken = unknown.map { |name| "#{name}:" } +
                  refused.map { |name| "#{name}: (#{INTERNAL_FILE_REFUSALS[name]})" }
      message = "set_internal_logger does not take #{word_list(not_taken)}."
      unless unknown.empty?
        message += " With file_name: it takes level:, formatter:, and the options of the file appender: " \
                   "#{word_list(accepted.map { |name| "#{name}:" })}."
      end
      raise(ArgumentError, message)
    end
    private_class_method :check_internal_file_options

    # Returns [:file_name | :io | :logger | nil] the one destination of an internal logger that is given, or nil for
    # none. Raises ArgumentError for more than one, or for a SemanticLogger::Logger or an appender as `logger:`.
    def self.internal_logger_destination(file_name:, io:, logger:)
      given = {file_name: file_name, io: io, logger: logger}.select { |_name, value| value }.keys
      if given.size > 1
        raise(ArgumentError,
              "set_internal_logger takes one destination, but was given #{word_list(given.map { |key| "#{key}:" })}.")
      end

      refuse_semantic_logger(logger)
      if logger.is_a?(Subscriber)
        # A Wrapper would format each report twice: once for the appender it wraps, which formats it again.
        raise(ArgumentError,
              "The internal logger takes a Ruby or Rails Logger as logger:, not an appender (#{logger.class}). " \
              "Give its destination as file_name: or io: instead.")
      end
      given.first
    end
    private_class_method :internal_logger_destination

    # Raises ArgumentError for a SemanticLogger::Logger: it logs back into the processor, so the report of an
    # appender that fails would go to that appender, fail again, and be reported again. And for the logger of an
    # appender (see InternalLoggerCopy), which writes through the internal logger, so would write to itself.
    def self.refuse_semantic_logger(logger)
      if logger.is_a?(SemanticLogger::Logger)
        raise(ArgumentError,
              "A SemanticLogger::Logger cannot be the internal logger, since its reports of a failing " \
              "appender would be logged to that appender. Use SemanticLogger.set_internal_logger with " \
              "file_name:, io:, or a Ruby Logger as logger:.")
      end
      return unless logger.is_a?(InternalLoggerCopy)

      raise(ArgumentError,
            "The logger of an appender (#{logger.name}) cannot be the internal logger, since it writes through " \
            "the internal logger. Use SemanticLogger.set_internal_logger with file_name:, io:, or a Ruby Logger " \
            "as logger:.")
    end
    private_class_method :refuse_semantic_logger

    # Returns [SemanticLogger::Base] the supplied logger, ready to be an internal logger: the one that
    # Semantic Logger reports its own problems to (see SemanticLogger::Processor.logger=, which
    # SemanticLogger.set_internal_logger supersedes).
    #
    # An internal logger is named after whatever reports to it, logs at :trace, and takes an
    # exception after the message, as every Semantic Logger appender does. So an appender, such as the
    # default IO appender, is returned as it is. Any other logger, such as a Ruby or Rails Logger, does
    # none of that, nor takes a log entry as an appender does, which whatever reports to it writes
    # through it (see InternalLoggerCopy), so it is wrapped in a Wrapper appender, which writes each
    # report to it as text, with the exception. Its own level then decides which reports it writes,
    # apart from the :trace reports, which are below its lowest level, :debug, so are left out.
    #
    # Returns nil for nil or false, which restores the default internal logger.
    #
    # Raises ArgumentError for a SemanticLogger::Logger, or the logger of an appender, which log back
    # into the internal logger (see .refuse_semantic_logger).
    def self.internal_logger(logger)
      return unless logger

      refuse_semantic_logger(logger)
      return logger if logger.is_a?(Subscriber)

      SemanticLogger::Appender::Wrapper.new(logger: logger, level: :debug)
    end

    # Returns [Subscriber] the appender or metric subscriber supplied as an instance, with the `option` that named it,
    # `:appender` or `:metric`, as it is, since it was created with its own options. Raises ArgumentError, naming each
    # one, when it is given any of the options or the block that .build hands to an appender that it creates, since
    # they would not be used. An option whose value is nil, the default of a Subscriber, sets nothing, so it is not
    # refused, so that a caller can pass on its optional settings. Since an option of .factory that is misspelled
    # arrives here too, the error names the options that do apply to an instance.
    def self.subscriber_instance(option, subscriber, **args)
      refused = args.compact.keys.map { |key| "#{key}:" }
      refused.unshift("the formatter block") if block_given?
      return subscriber if refused.empty?

      pronoun = refused.one? ? "it" : "them"
      raise(ArgumentError,
            "add_appender cannot apply #{word_list(refused)} when #{option}: is a Subscriber instance " \
            "(#{subscriber.class}). Set #{pronoun} on the instance itself; " \
            "only async:, batch:, and the queue options of add_appender apply to an instance.")
    end
    private_class_method :subscriber_instance

    # Raises ArgumentError when .build is given more than one of the destinations, naming them. A destination given as
    # nil, or false, is not one, as .build has always taken it, so that a caller can pass on settings of which only one
    # is set, such as `file_name: options[:file_name], io: options[:io]`.
    def self.check_one_destination(**destinations)
      given = destinations.filter_map { |name, value| "#{name}:" if value }
      return if given.size < 2

      raise(ArgumentError,
            "add_appender adds one destination, but was given #{word_list(given)}. " \
            "Call add_appender once for each destination.")
    end
    private_class_method :check_one_destination

    # Returns [String] the words as a list in a sentence, such as "a", "a and b", or "a, b, and c".
    def self.word_list(words)
      words.size < 3 ? words.join(" and ") : "#{words[0..-2].join(', ')}, and #{words.last}"
    end
    private_class_method :word_list

    # Returns [Class] the appender that the Symbol names, such as Appender::File for :file. Raises ArgumentError
    # when it names none: for one that v6 removed, saying what to use instead (see REMOVED), unless the application
    # defined that class itself.
    def self.named(symbol)
      SemanticLogger::Utils.constantize_symbol(symbol)
    rescue ArgumentError
      removed = REMOVED[symbol]
      raise unless removed

      raise(ArgumentError, removed)
    end
    private_class_method :named
  end
end
