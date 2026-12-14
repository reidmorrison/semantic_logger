module SemanticLogger
  # Log
  #
  #   Class to hold all log entry information
  #
  # level
  #   Log level of the supplied log call
  #   :trace, :debug, :info, :warn, :error, :fatal
  #
  # thread_name
  #   Name of the thread in which the logging call was called,
  #   or its object id when the thread has no name
  #
  # name
  #   Class name supplied to the logging instance
  #
  # message
  #   Text message to be logged
  #
  # payload
  #   Optional Hash of data to be logged with the message
  #
  # time
  #   The time at which the log entry was created
  #
  # duration
  #   Milliseconds that a measure call took, or the duration: that a log call supplied
  #
  # tags
  #   Any tags active on the thread when the log call was made
  #
  # level_index
  #   Internal index of the log level
  #
  # exception
  #   Ruby Exception object to log
  #
  # metric [Object]
  #   The metric: that the log call supplied, usually a String name
  #
  # backtrace [Array<String>]
  #   The backtrace of the code that made the log call: the one the log call supplied, or the one
  #   captured on the logging thread by an appender that sends it (see #capture_backtrace!), or,
  #   while the deprecated SemanticLogger.backtrace_level is set, for each entry at that level or above.
  #
  # call_site [CallSite]
  #   Where the entry was logged: the path, line, and label (usually the method) of the code that
  #   made the log call. The one the log call supplies as `call_site:`, at any level, or nil for
  #   `call_site: false`. Otherwise, when the log level >= SemanticLogger.call_site_level, the first
  #   line of a backtrace the log call supplies, or else the code that made the log call, and nil
  #   below that level.
  #
  # metric_amount [Numeric]
  #   Used for numeric or counter metrics.
  #   For example, the number of inquiries or, the amount purchased etc.
  #
  # context [Hash]
  #   Named contexts that were captured when the log entry was created.
  #
  # captures [Hash]
  #   Objects that an appender captured on the logging thread for its own use when the log entry
  #   was created, such as the OpenTelemetry context. Only a formatter built for that appender writes
  #   them, as the NewRelicLogs formatter writes the linking metadata its appender captures.
  #
  # The payload, named tags, context, and dimensions have the values of sensitive keys replaced
  # before the entry is written to any appender, when SemanticLogger.sensitive_keys is set (see
  # #redact).
  class Log
    # Keys passed in without a payload that will be extracted and the remainder passed into the payload.
    NON_PAYLOAD_KEYS = %i[message exception backtrace call_site duration min_duration
                          log_exception on_exception_level metric metric_amount dimensions].freeze

    # Values accepted for the :log_exception argument.
    LOG_EXCEPTION_OPTIONS = %i[full partial none].freeze
    private_constant :LOG_EXCEPTION_OPTIONS

    # A finite real number, which #assign can compare with another one.
    REAL_NUMBER = Utils.make_shareable(->(value) { value.is_a?(Numeric) && value.real? && value.finite? })
    private_constant :REAL_NUMBER

    # Checks that a value is valid for its argument, for the arguments that do not accept any value.
    # Any other value would make #assign, or the formatters, raise.
    ARGUMENT_VALIDATORS = Utils.make_shareable(
      {
        backtrace:          ->(value) { value.is_a?(Array) && value.all?(String) },
        call_site:          ->(value) { CallSite.supplied?(value) },
        duration:           REAL_NUMBER,
        min_duration:       REAL_NUMBER,
        metric_amount:      REAL_NUMBER,
        dimensions:         ->(value) { value.is_a?(Hash) },
        log_exception:      ->(value) { LOG_EXCEPTION_OPTIONS.include?(value) },
        on_exception_level: ->(value) { Levels.valid?(value) }
      }.freeze
    )
    private_constant :ARGUMENT_VALIDATORS

    # Hash#key?, which unlike HashWithIndifferentAccess#key? only matches the exact Symbol key.
    HASH_KEY = Utils.make_shareable(Hash.instance_method(:key?))
    private_constant :HASH_KEY

    # The log arguments that make up the metric of a log entry (see .metric_arguments).
    METRIC_KEYS = %i[metric metric_amount duration dimensions].freeze
    private_constant :METRIC_KEYS

    # Returns [String] the name that identifies the thread in a log entry: the thread's own name,
    # or its object id when it has none, which Ruby never reuses within a process.
    def self.thread_name_for(thread) = thread.name || thread.object_id.to_s

    attr_accessor :level, :level_index, :name, :message, :time, :duration,
                  :payload, :exception, :thread_name, :backtrace, :call_site,
                  :tags, :named_tags, :context, :captures,
                  :metric, :metric_amount, :dimensions

    # Parameters
    #   thread: [Thread]
    #     The thread whose name, tags, and named tags the entry has.
    #     Default: Thread.current
    def initialize(name, level, index = nil, thread = Thread.current)
      @level       = level
      @thread_name = Log.thread_name_for(thread)
      @name        = name
      @time        = Time.now
      @tags        = Context.tags(thread)
      @named_tags  = Context.named_tags(thread)
      @level_index = index.nil? ? Levels.index(level) : index
      @without_location = false
    end

    # Assign named arguments to this log entry, supplying defaults where applicable
    #
    # Returns [true|false] whether this log entry should be logged
    #
    # Example:
    #   logger.info(name: 'value')
    def assign(message: nil,
               payload: nil,
               min_duration: 0.0,
               exception: nil,
               metric: nil,
               metric_amount: nil,
               duration: nil,
               backtrace: nil,
               call_site: nil,
               log_exception: :full,
               on_exception_level: nil,
               dimensions: nil)
      self.message       = message
      self.payload       = payload
      self.duration      = duration
      self.metric        = metric
      self.metric_amount = metric_amount
      self.dimensions    = dimensions

      if exception
        unless exception.is_a?(Exception)
          exception = ArgumentError.new("Invalid value for logger exception: #{Utils.safe_inspect(exception)}")
          exception.set_backtrace(Utils.extract_backtrace(caller))
        end

        case log_exception
        when :full
          self.exception = exception
        when :partial
          # The class and message of the exception, then of each exception that caused it: the same
          # exceptions that :full writes (see #backtrace_to_s).
          self.message = with_class(" -- Exception: ", exception, ": ", message_of(exception))
          each_exception(exception) { |ex, depth| self.message = with_cause(ex) unless depth.zero? }
        when nil, :none
          # Log the message without the exception that was raised
          nil
        else
          raise(ArgumentError, "Invalid value:#{log_exception.inspect} for argument :log_exception")
        end
        # On exception change the log level
        if on_exception_level
          # Normalized through the index, so that a level supplied as a String or an Integer is
          # still stored as its Symbol.
          self.level_index = Levels.index(on_exception_level)
          self.level       = Levels.level(level_index)
        end
      end

      # Elastic logging: Log when :duration exceeds :min_duration
      # Except if there is an exception when it will always be logged
      return false if duration && (duration < min_duration) && exception.nil?

      if backtrace
        backtrace = self.backtrace = Utils.extract_backtrace(backtrace)
      elsif level_index >= SemanticLogger.backtrace_level_index
        self.backtrace = Utils.extract_backtrace(caller)
      end

      # A call site supplied by the log call says where the entry is about, such as the application
      # code that ran a query. It is recorded whatever the level, since the code that supplied it
      # decided when the entry needs one. `call_site: false` says it is about no such place, so the
      # entry has no file name and line either (see #file_name_and_line). call_site_level only decides
      # when a call site is found here, from a supplied backtrace, such as that of the thread logged,
      # or the stack.
      @without_location = false.equal?(call_site)
      locate = !call_site.nil? || level_index >= SemanticLogger.call_site_level_index
      self.call_site = CallSite.locate(call_site: call_site, backtrace: backtrace) if locate

      true
    end

    # Log attributes that a Hash returned by a logging block can set (see #assign_hash). Its other
    # keys go to the payload, so that it cannot set fields such as :level, :name, or :time.
    ASSIGNABLE_KEYS = %i[message exception backtrace duration metric metric_amount dimensions].freeze

    # Assign the Hash returned by a logging block, after #assign has applied the log call.
    #
    # A block can return untrusted data, such as a parsed request body, so its keys are classified
    # by #extract_arguments, as for a Hash passed after the message. A log argument is only assigned
    # when this entry does not have it yet (an exception must also be an Exception), and otherwise
    # goes to the payload like any other key. Whatever the key order, the log call's values win,
    # then the block's top-level keys, then those of its :payload. No supplied Hash is modified.
    def assign_hash(hash)
      args           = extract_arguments(hash)
      added          = args.delete(:payload)
      assigned, kept = args.partition { |key, value| block_attribute?(key, value) }
      assigned.each { |key, value| public_send(:"#{key}=", value) }
      # An argument this entry already has wins over the block's :payload, like the block's other keys.
      added        = merge_payload(kept.to_h, added) unless kept.empty?
      self.payload = merge_payload(payload, added)
      self
    end

    # Checks the values of a log call against the log arguments, and reads what the Hash of a log call
    # supplies without building an entry, as #extract_arguments would read it. Log extends it, so
    # that its methods are called on Log, such as Log.argument?.
    module Arguments
      # Returns [true|false] whether the value can be used as the log argument named by the key.
      #
      # Never raises, so it can check values from untrusted data before they are passed to #assign.
      # A nil value is never an argument, since it means the argument was not supplied. Arguments
      # without a validator in ARGUMENT_VALIDATORS (such as :message, :metric, or :exception, which
      # #assign logs as an ArgumentError when it is not an Exception) accept any other value.
      def argument?(key, value)
        return false if value.nil? || !NON_PAYLOAD_KEYS.include?(key)

        validator = ARGUMENT_VALIDATORS[key]
        validator.nil? || validator.call(value)
      end

      # Returns [Array(Object, Numeric, Numeric, Hash)|nil] the metric, metric_amount, duration, and
      # dimensions that the Hash of a log call supplies, each nil when it does not supply it, just as
      # #extract_arguments would extract them, or nil when it supplies no metric.
      #
      # For a log call below the log level, which builds no entry, but whose metric is recorded (see
      # Base#record_log_metric). Never raises, so it can read untrusted data.
      def metric_arguments(hash)
        return unless metric?(hash)

        arguments = METRIC_KEYS.map { |key| hash[key] if HASH_KEY.bind_call(hash, key) && argument?(key, hash[key]) }
        arguments if arguments.first
      end

      # Returns [true|false] whether the Hash of a log call has a :metric key, as .metric_arguments
      # and #extract_arguments read it: the exact Symbol key, by Hash#key? itself, never a subclass's
      # own #key?, so that a HashWithIndifferentAccess with only the String "metric" has none. The
      # cheap check made below the log level before the metric is read (see Base#log_below_level).
      # A plain Hash is asked directly, which is faster than through HASH_KEY.
      def metric?(hash) = hash.instance_of?(Hash) ? hash.key?(:metric) : HASH_KEY.bind_call(hash, :metric)

      # Returns [Integer|nil] the index of the level that #assign raises the entry of a log call with
      # this Hash to: that of its :on_exception_level, when the Hash also has an Exception as its
      # :exception, both read as #extract_arguments reads them. Otherwise nil.
      #
      # For a log call below the log level, which builds no entry unless this level passes (see
      # Base#log_below_level). Never raises, so it can read untrusted data. #assign also raises the
      # level for an :exception that is not an Exception, which it logs as an ArgumentError, but such
      # a value does not make a call below the level log: untrusted data, such as a parsed request
      # body, can hold one, but never an Exception. As in .metric?, a plain Hash is asked directly for
      # its key, which is faster than through HASH_KEY.
      def exception_level_index(hash)
        plain = hash.instance_of?(Hash)
        return unless plain ? hash.key?(:on_exception_level) : HASH_KEY.bind_call(hash, :on_exception_level)
        return unless plain ? hash.key?(:exception) : HASH_KEY.bind_call(hash, :exception)
        return unless hash[:exception].is_a?(Exception)

        level = hash[:on_exception_level]
        Levels.index(level) if argument?(:on_exception_level, level)
      end
    end
    extend Arguments

    # Returns [Array(Symbol, Object, String|nil)] the kind, value, and unit of the metric that a log
    # entry with this duration and metric amount records (see Base#record_log_metric): with a duration,
    # in milliseconds, a :histogram of it in seconds, with the unit "s"; otherwise a :counter of the
    # metric amount, 1 when there is none. The metric amount of an entry with a duration is not recorded.
    def self.metric_measurement(duration, metric_amount)
      return [:counter, metric_amount.nil? ? 1 : metric_amount, nil] if duration.nil?

      [:histogram, duration_seconds(duration), "s"]
    end

    # Returns a duration in milliseconds, the unit of the duration of a log entry and of the
    # `duration:` of Base#time, in seconds, the unit that every duration metric records. Any other
    # value is returned as it is, for the metric's Validator to drop (see Metric::Validator). Raises
    # when the Numeric does: its callers report that as a failure of the metric call.
    def self.duration_seconds(duration)
      duration.is_a?(Numeric) ? duration.fdiv(1000) : duration
    end

    # Extract the arguments from a Hash Payload
    #
    # The hash can hold untrusted data, so this never fails because of its content: keys that are
    # not log attributes, or that hold a value that is not valid for it (see .argument?), are kept
    # in the payload. A log attribute key with a nil value counts as not supplied, so #assign uses
    # its default. When the hash supplies an explicit :payload, any other keys are merged into it,
    # and win over its values of the same name, since the explicit payload is where untrusted data
    # goes (see docs/security.md).
    def extract_arguments(payload, message = nil)
      raise(ArgumentError, "payload must be a Hash") unless payload.is_a?(Hash)

      message     = nil if message == ""
      explicit    = HASH_KEY.bind_call(payload, :payload)
      new_payload = {}
      args        = {}
      payload.each_pair do |key, value|
        if explicit && key == :payload
          args[:payload] = value
        elsif key == :message && !message.nil?
          # Supplied message takes precedence
          new_payload[key] = value unless explicit
        elsif Log.argument?(key, value)
          args[key] = value
        elsif value.nil? && NON_PAYLOAD_KEYS.include?(key)
          # Not supplied, so #assign uses its default
          next
        else
          new_payload[key] = value
        end
      end
      unless new_payload.empty?
        args[:payload] = explicit ? merge_payload(new_payload, args[:payload]) : new_payload
      end
      args[:message] = message if message
      args
    end

    MAX_EXCEPTIONS_TO_UNWRAP = 5
    # Call the block for exception and any nested exception
    #
    # Parameters
    #   first: [Exception|nil]
    #     The exception to start from, for one that this entry does not keep, such as the one that
    #     log_exception: :partial writes into the message.
    #     Default: this entry's exception
    #
    # Yields each exception with its depth: 0 for the first one, 1 for the exception that caused it,
    # and so on.
    def each_exception(first = exception)
      # With thanks to https://github.com/bugsnag/bugsnag-ruby/blob/6348306e44323eee347896843d16c690cd7c4362/lib/bugsnag/notification.rb#L81
      exceptions = []
      ex         = first
      while !ex.nil? && !exceptions.include?(ex) && exceptions.length < MAX_EXCEPTIONS_TO_UNWRAP
        exceptions << ex
        yield(ex, exceptions.length - 1)

        ex =
          if ex.respond_to?(:cause) && ex.cause
            ex.cause
          elsif ex.respond_to?(:continued_exception) && ex.continued_exception
            ex.continued_exception
          elsif ex.respond_to?(:original_exception) && ex.original_exception
            ex.original_exception
          end
      end
    end

    # Returns [String] the detail that Ruby's Exception#detailed_message adds to the message of the
    # supplied exception, without the class name that Ruby also adds. Since Ruby 3.2 this is where
    # did_you_mean suggestions ("Did you mean?  upcase") and the detail an exception class supplies
    # by overriding #detailed_message appear, rather than in #message.
    # Returns nil when there is no detail. The detail is always valid UTF-8, whatever the encoding of the
    # exception's message.
    #
    # Parameters
    #   exception: [Exception]
    #     This entry's exception, or one of its causes (see #each_exception).
    #   source: [true|false]
    #     Whether to include error_highlight's snippet of the failing source line, for example
    #     "user_name.upcas" with "^^^^^^" under the unknown method. It re-parses that source
    #     file on every call, so it is about 100 times slower, and it copies source code into
    #     the log.
    #     Default: false
    #
    # The result is cached on this entry, since every appender's formatter may ask for it.
    def exception_details(exception, source: false)
      cached([:exception_details, exception.__id__, source]) { ExceptionDetails.extract(exception, source: source) }
    end

    # Returns [Array<String>] the backtrace of the supplied exception, or nil when it has none.
    #
    # Parameters
    #   exception: [Exception]
    #     This entry's exception, or one of its causes (see #each_exception).
    #   cleaner: [Object|nil]
    #     A backtrace cleaner, such as `Rails.backtrace_cleaner`, that responds to `#clean` or
    #     `#call`. The backtrace is returned as it cleans it (see BacktraceCleaning.clean), and the
    #     exception's own backtrace is left unchanged. Any other value, such as the `true` of the
    #     formatter option, is reported to the internal logger as a broken cleaner, and the full
    #     backtrace is returned.
    #     Default: nil (the exception's own backtrace)
    #
    # A cleaned backtrace is frozen, as are its lines, and cached on this entry, since every
    # appender's formatter may ask for it. Nothing is cached while the exception has no backtrace:
    # one that was never raised can be given one later, as the Bugsnag appender does.
    def backtrace_of(exception, cleaner: nil)
      return exception.backtrace unless cleaner && exception.backtrace

      cached([:backtrace, exception.__id__, cleaner.__id__]) { BacktraceCleaning.clean(exception.backtrace, cleaner) }
    end

    # Returns [String] the exception backtrace including all of the child / caused by exceptions
    #
    # When a cleaner is supplied, each backtrace is cleaned by it first (see #backtrace_of).
    #
    # When a block is supplied, each cause's message and each backtrace line is passed
    # to it, in the order they are written, and the value it returns is written in its
    # place. This lets a caller, for example a formatter, transform that text while this
    # method keeps the layout.
    #
    # Lines are separated by a line break, with none added before the first or after the
    # last, even when an exception in the chain has no backtrace, so that a caller can put
    # the text on the line after its own.
    #
    # Never raises because of what it writes: each cause is named as Utils.exception_name names it,
    # as Ruby names its class, without asking the class, such as `#<Class:0x000...>` for an anonymous
    # class, which has no name; its message is read as Utils.exception_message reads it, so
    # that a #message that raises, or does not return a String, cannot make it raise, nor pass the
    # block anything but a String; and the lines are joined as Utils.join_lines joins them, whatever
    # their encodings.
    #
    # Example:
    #   log.backtrace_to_s { |text| text.gsub("\n", "\\n") }
    #   log.backtrace_to_s(cleaner: Rails.backtrace_cleaner)
    def backtrace_to_s(cleaner: nil, &block)
      lines = []
      each_exception do |exception, i|
        unless i.zero?
          message = block ? yield(message_of(exception)) : message_of(exception)
          lines << Utils.join_texts("Cause: ", Utils.exception_name(exception), ": ", message)
        end
        backtrace = backtrace_of(exception, cleaner: cleaner) || []
        lines.concat(block ? backtrace.map(&block) : backtrace)
      end
      Utils.join_lines(lines)
    end

    # Returns [String] duration of the log entry as a string
    # Returns nil if their is no duration
    # Java time precision does not include microseconds
    if Formatters::Base::PRECISION == 3
      def duration_to_s
        "#{duration.to_i}ms" if duration
      end
    else
      def duration_to_s
        return unless duration

        duration < 10.0 ? "#{format('%.3f', duration)}ms" : "#{format('%.1f', duration)}ms"
      end
    end

    # Returns [String] the duration in human readable form
    def duration_human
      return nil unless duration

      seconds = duration / 1000
      if seconds >= 86_400.0 # 1 day
        "#{(seconds / 86_400).to_i}d #{Time.at(seconds).utc.strftime('%-Hh %-Mm')}"
      elsif seconds >= 3600.0 # 1 hour
        Time.at(seconds).utc.strftime("%-Hh %-Mm")
      elsif seconds >= 60.0 # 1 minute
        Time.at(seconds).utc.strftime("%-Mm %-Ss")
      elsif seconds >= 1.0 # 1 second
        "#{format('%.3f', seconds)}s"
      else
        duration_to_s
      end
    end

    # Returns [String] single character upper case log level
    def level_to_s = level.to_s[0..0].upcase

    # DEPRECATED
    def process_info(thread_name_length = 30)
      file, line = file_name_and_line(true)
      file_name  = " #{file}:#{line}" if file

      "#{$$}:#{format("%.#{thread_name_length}s", thread_name)}#{file_name}"
    end

    # Extract the file name and line number from the first line of the supplied backtrace.
    def extract_file_and_line(stack, short_name = false) = CallSite.parse(stack&.first)&.file_name_and_line(short_name:)

    # Returns [String, Integer] the file name and line number where the entry was logged: from the call
    # site, or else the first line of the backtrace, or of the exception's backtrace.
    # nil when there are none, or when the entry has no call site because the log call passed
    # `call_site: false`, since it then said that the entry is about no place in the code.
    #
    # Parameters
    #   short_name: [true|false]
    #     Whether to return the file name without its directory.
    #   from_exception: [true|false]
    #     Whether to fall back to the first line of the logged exception's backtrace, which is where it
    #     was raised rather than where the entry was logged.
    #     Default: true
    def file_name_and_line(short_name = false, from_exception: true)
      return call_site.file_name_and_line(short_name: short_name) if call_site

      extract_file_and_line(backtrace || (exception&.backtrace if from_exception), short_name) unless @without_location
    end

    # Strip the standard Rails colorizing from the logged message.
    #
    # Note: This unconditionally *strips* ANSI colorization, and is used to keep
    # terminal escape codes out of structured (JSON/Loki) output. It is distinct
    # from Formatters::Base#escape_control_characters, which instead *escapes*
    # (preserves) control characters and is opt-in for the text formatters.
    #
    # A message tagged UTF-8 can hold invalid bytes, for example a request parameter that Rack
    # decoded from "%FF", or be in another encoding, such as a binary request body. Stripping or
    # matching such a String raises, so it is converted to valid UTF-8 first, dropping the
    # invalid bytes, as the JSON formatters do.
    def cleansed_message
      msg = Utils.encode_utf8_string(message.to_s)
      return msg.strip unless msg.include?("\e")

      msg.gsub(/\e\[[\d;]*[mz]?|\e/, "").strip
    end

    # Return the payload in text form
    # Returns nil if payload is missing or empty
    #
    # Rendered with #inspect, or with the block when given (for example Amazing Print). A payload
    # nested too deeply for either is first cut off at Utils::MAX_JSON_SAFE_DEPTH, rather than
    # raising SystemStackError (see Utils.safe_inspect).
    def payload_to_s(&) = (Utils.safe_inspect(payload, &) if payload?)

    # Returns [true|false] whether the log entry has a payload
    def payload? = !(payload.nil? || (payload.respond_to?(:empty?) && payload.empty?))

    # Returns [true|false] whether the log entry has a metric with dimensions: a Hash that is not empty.
    def dimensions? = metric ? dimensions.is_a?(Hash) && !dimensions.empty? : false

    def to_h(host = SemanticLogger.host, application = SemanticLogger.application,
             environment = SemanticLogger.environment)
      logger = Struct.new(:host, :application, :environment).new(host, application, environment)
      SemanticLogger::Formatters::Raw.new.call(self, logger)
    end

    # Lazy initializes the context hash and assigns a key value pair.
    def set_context(key, value) = (self.context ||= {}).store(key, value)

    # Keeps the value, captured on the logging thread, for the appender that uses it. Unlike the
    # context, formatters do not write it, unless one is built for that appender and reads its key.
    def capture(key, value) = (self.captures ||= {}).store(key, value)

    # Returns the value captured with the key, or nil when there is none.
    def captured(key) = captures&.[](key)

    # Captures the backtrace of the code that made the log call, unless this entry already has one,
    # such as one that the log call supplied, or that another appender's capture took. Returns
    # [Array<String>] the backtrace.
    #
    # Call it on the thread that logged the entry: in a source capture of an appender that sends the
    # backtrace (see Subscriber#source_captures), which decides for which entries, or in an on_log
    # subscriber. The frames of the capture itself and of Semantic Logger are left out (see
    # Utils.logging_backtrace). A backtrace is costly to build, so capture it only for the entries
    # that need one, such as errors.
    def capture_backtrace! = (self.backtrace ||= Utils.logging_backtrace(caller))

    # Replaces this entry's payload, named tags, context, and metric dimensions, the fields that
    # hold keyed data, with copies in which the value of every sensitive key is replaced (see
    # Redactor#redact). Returns self.
    #
    # The values replaced are left as they are, since they can be the application's own, or be
    # shared with other entries, as named tags are. A field with no sensitive key is kept as it is.
    #
    # Called once, before the entry is written to any appender (see SemanticLogger.sensitive_keys=).
    def redact(redactor)
      self.payload    = redactor.redact(payload)
      self.named_tags = redactor.redact(named_tags)
      self.context    = redactor.redact(context)
      self.dimensions = Metric::DimensionRedactor.new(redactor).redact(dimensions) if dimensions
      self
    end

    # A metric only event has a metric but no message or exception.
    def metric_only? = metric && message.nil? && exception.nil?

    # Replaces the values of this entry that cannot be copied to another Ractor, such as a Proc in its
    # payload (see RactorCopy). Returns self. Experimental, Ruby 4.0 and later only.
    def make_copyable
      %i[message payload tags named_tags context captures metric dimensions].each do |field|
        public_send(:"#{field}=", RactorCopy.copyable(public_send(field)))
      end
      self.exception = RactorCopy.copyable_exception(exception) if exception
      @cache = nil
      self
    end

    private

    # Returns the kept payload with the keys of the added one that it does not have, so that a kept
    # value is never replaced. A String and a Symbol key of the same name, such as "account_id" from
    # JSON.parse and :account_id, count as the same key, since the formatters write both under that
    # name. A payload that is not a Hash is kept as its :payload key, but the kept payload is
    # returned unchanged when there is nothing to add. Neither payload is modified.
    def merge_payload(kept, added)
      added = {payload: added} unless added.nil? || added.is_a?(Hash)
      return kept if added.nil? || added.empty?

      kept = {payload: kept} unless kept.nil? || kept.is_a?(Hash)
      return added if kept.nil? || kept.empty?

      merged = kept.merge(added) { |_key, kept_value, _added_value| kept_value }
      # Only the kept keys, usually a few supplied by the application, are checked one at a time.
      kept.each_key do |key|
        next unless key.is_a?(Symbol) || key.is_a?(String)

        other = key.is_a?(Symbol) ? key.name : key.to_sym
        merged.delete(other) unless kept.key?(other)
      end
      merged
    end

    # Returns the value cached on this entry for the key, after caching the value the block returns
    # when there is none yet. Used for values derived from the entry that every appender's formatter
    # may ask for.
    #
    # Keys hold objects by their #__id__, so that no exception's or cleaner's own #eql? or #hash is
    # called: an exception class can define them by value, which would cache two of its exceptions
    # together, and a cleaner, such as a test double, need not define them.
    #
    # The cache is replaced rather than changed, since appenders on other threads may be reading it.
    # Appenders that ask at the same moment can each compute the value, so the block must not rely
    # on being called only once.
    # Once the entry is handed to the appenders the cache only grows, so the entry found by #key? is
    # still there when it is read.
    def cached(key)
      return @cache[key] if @cache&.key?(key)

      # Merged into the cache as it is now: another appender may have added to it meanwhile.
      yield.tap { |value| @cache = (@cache || {}).merge(key => value).freeze }
    end

    # Returns [String] the value as text in valid UTF-8 (see Utils.encode_utf8_string).
    def utf8(value) = Utils.encode_utf8_string(value.to_s)

    # Returns [String] the exception's message, without raising, so that log_exception: :partial
    # never replaces the exception being logged with one that its #message raises (see
    # Utils.exception_message).
    def message_of(exception) = Utils.exception_message(exception)

    # Returns [String] this entry's message, as log_exception: :partial writes it, followed by the
    # label, the class of the exception, named as Utils.exception_name names it, and any more texts,
    # joined once.
    def with_class(label, exception, *more) = Utils.join_texts(message, label, Utils.exception_name(exception), *more)

    # Returns [String] this entry's message, as log_exception: :partial writes it, followed by the
    # class of an exception that caused the logged one, then its message (see #with_cause_message).
    def with_cause(cause) = with_cause_message(with_class(" -- Cause: ", cause), message_of(cause))

    # Returns [String] the text followed by the message of an exception that caused the logged one,
    # or the text alone when it already holds that message: as when the message is empty, is the
    # class name that the text ends with (when the exception was raised without a message), or was
    # copied by the exception that wraps it into its own. Compared as UTF-8, so that it never raises.
    def with_cause_message(text, added) = utf8(text).include?(utf8(added)) ? text : Utils.join_texts(text, ": ", added)

    # Whether a log argument from the Hash returned by a logging block, already checked by
    # .argument?, is assigned to its attribute: only when this entry does not have it yet. As in
    # #extract_arguments, an empty message counts as none.
    def block_attribute?(key, value)
      return message.nil? || message == "" if key == :message
      return exception.nil? && value.is_a?(Exception) if key == :exception

      ASSIGNABLE_KEYS.include?(key) && public_send(key).nil?
    end
  end
end
