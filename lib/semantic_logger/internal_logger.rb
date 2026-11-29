module SemanticLogger
  # Sets the internal logger of both processors (see SemanticLogger.set_internal_logger), and looks after the log
  # file of one whose destination it opened, a file that nothing else holds: it reopens it with the appenders (see
  # .reopen), such as after a log rotation or in a forked child, and closes it once the internal logger is replaced,
  # so that setting it again, such as to change its level, does not leave a file open each time. It never reopens
  # or closes the caller's own stream or Ruby Logger, nor the default.
  #
  # Whatever reports to the internal logger writes through it as it is at that moment (see InternalLoggerCopy), with
  # .write, so every report goes to the file that this module holds open. An appender writes from one thread at a
  # time, and the internal logger is written from many, so .write serializes the writes, and the reopens and
  # replacements, holding one Mutex.
  #
  # It also knows the appender, if any, that was added with `internal_logger:` (see .claim), whose destination the
  # internal logger writes to while that appender is one of the appenders, and restores the default once it is not.
  module InternalLogger
    # The internal logger whose destination this module opened, while it is set, otherwise nil.
    @opened = nil
    # The appender last added with `internal_logger:`, and the Appenders it was added to, while the internal logger
    # is the one set for it (see .claim), otherwise nil.
    @owner   = nil
    @members = nil
    # The internal logger set for the owner, so that releasing it leaves one set since in another way as it is.
    @claimed = nil
    # Held while the internal logger is written, replaced, or reopened, so that one thread at a time writes to it,
    # as an appender expects, a reopen or a close never comes between a write and the file it writes to, and two
    # threads setting it at once each close only the one that they replaced, never the one in use.
    @mutex = Mutex.new
    # The logger named SemanticLogger, for reports made directly rather than by an appender, such as by code that
    # extends Semantic Logger, which writes through the internal logger with .write, as an appender's does.
    @reporter = InternalLoggerCopy.new("SemanticLogger", Processor)

    # Returns [InternalLoggerCopy] the logger that SemanticLogger.internal_logger returns in the main Ractor.
    def self.reporter = @reporter

    # Sets the internal logger for the options of SemanticLogger.set_internal_logger, built by
    # Appender.build_internal_logger, which raises ArgumentError for options it does not take.
    #
    # Not for a signal trap, where Ruby does not allow the Mutex to be locked: it raises ThreadError there.
    #
    # Replaces the internal logger of an appender added with `internal_logger:` too, which then no longer has it.
    def self.set(**, &)
      @mutex.synchronize do
        internal, close = Appender.build_internal_logger(**, &)
        install(internal, close)
      end
    end

    # Returns the appender that the block adds to the appenders, for SemanticLogger.add_appender with
    # `internal_logger:` (see Appenders#add), once it has set the internal logger for the options of that appender's
    # destination (see .declared_options): a writer of its own, built before the block runs, so that an internal
    # logger that cannot be built adds no appender. The block returns nil when it adds no appender.
    #
    # It stays the internal logger while the appender is one of the appenders (see .members_changed), or until it is
    # replaced: by .set, or by the next appender added with `internal_logger:`, since the last one set wins, as
    # .set does. The appender it replaced can then be removed without restoring the default.
    #
    # Sets nothing, and leaves the internal logger as it is, when the appender is already no longer one of the
    # appenders, such as when another thread closed them meanwhile. The appenders are asked before the Mutex is held,
    # never while: on JRuby a Concurrent::Array holds its monitor for each of its methods, such as while the
    # appenders are written, and a report of one that fails meanwhile waits for the Mutex (see .write). Once it is
    # set, it asks again (see .members_changed), since an appender removed in between was not yet the owner.
    #
    # Raises ThreadError in a signal trap, where the Mutex cannot be locked, before it builds or adds anything.
    def self.claim(appenders, **)
      if TrapSafe.in_trap?
        raise(ThreadError,
              "add_appender cannot take internal_logger: in a signal trap, where Ruby does not allow a Mutex to be " \
              "locked. Add the appender outside the trap.")
      end

      internal, close = Appender.build_internal_logger(**)
      added           = nil
      begin
        added = yield
      ensure
        close_quietly(internal) if close == :close && !added
      end
      return unless added

      if appenders.include?(added)
        @mutex.synchronize { install(internal, close, owner: added, members: appenders) }
        members_changed(appenders)
      elsif close == :close
        close_quietly(internal)
      end
      added
    end

    # Returns [Hash | nil] the options of Appender.build_internal_logger for an internal logger that writes to the
    # destination of the appender that add_appender is given with `internal_logger:`, its other options, and its
    # formatter block (see Appenders#add): a writer of its own, since the internal logger is written from many
    # threads, and an appender, and its formatter, from one at a time. So it takes the destination, the formatter,
    # which it builds again, and with `file_name:` the file options that an internal logger takes (see
    # Appender.internal_file_option_names), but none of the appender's other options, such as `level:` and
    # `filter:`, which are for the log entries that the appender writes, nor `async:`, since an internal logger is
    # never asynchronous.
    #
    # `internal_logger:` is true, for :warn and above, or a Hash of `level:` and `formatter:`. A formatter given
    # there, a Symbol or Hash, is the internal logger's in place of the appender's, which can then be anything, such
    # as an object, Proc, or block. Returns nil for nil or false, and for no destination or more than one, which
    # add_appender refuses as it does without `internal_logger:`.
    #
    # Raises ArgumentError for any other value of `internal_logger:`, for `appender:` or `metric:`, which may be the
    # very destination that fails, for `append: false`, whose writes would overwrite the internal logger's, which
    # always appends, and for a formatter that is not a Symbol or Hash, such as an object, Proc, or
    # block, which the appender and the internal logger would share, unless `internal_logger:` gives one of its own.
    # Appender.build_internal_logger, which .claim
    # asks to build it, refuses the loggers that cannot be an internal logger, such as a SemanticLogger::Logger.
    def self.declared_options(internal_logger, file_name: nil, io: nil, logger: nil, appender: nil, metric: nil,
                              formatter: nil, **args, &block)
      return unless internal_logger

      level, own   = declared_settings(internal_logger)
      destinations = {file_name: file_name, io: io, logger: logger, appender: appender, metric: metric}.compact
      return unless destinations.size == 1

      if appender || metric
        raise(ArgumentError,
              "add_appender takes internal_logger: only with file_name:, io:, or logger:, not with " \
              "#{destinations.keys.first}:, since Semantic Logger reports to it the problems of the appenders, " \
              "such as this one. Use SemanticLogger.set_internal_logger to send them elsewhere.")
      end
      # The File appender leaves out O_APPEND for any value that is not true, nil included.
      if file_name && args.key?(:append) && !args[:append]
        raise(ArgumentError,
              "add_appender takes internal_logger: only with a file that is appended to, not with append: false, " \
              "since the appender would then write at its own place in the file, over the internal logger's " \
              "reports. Give the internal logger a file of its own with SemanticLogger.set_internal_logger.")
      end
      if own.nil? && (block || !buildable_formatter?(formatter))
        raise(ArgumentError,
              "add_appender takes internal_logger: only with a formatter given as a Symbol or Hash, not " \
              "#{block ? 'a block' : formatter.class}, since the internal logger writes from other threads, so " \
              "it builds a formatter of its own, which it cannot from an object, Proc, or block. Give the " \
              "formatter as a Symbol or Hash, or give the internal logger one of its own, such as " \
              "internal_logger: {formatter: :default}.")
      end

      options = destinations.merge(level: level, formatter: own || formatter).compact
      file_name ? options.merge(args.slice(*Appender.internal_file_option_names)) : options
    end

    # Restores the default internal logger once the appender added with `internal_logger:` is no longer one of the
    # appenders that it was added to, such as once removed or closed. Called by Appenders whenever its appenders
    # change, which can be in a signal trap, where the Mutex cannot be locked: a new thread then restores it, just
    # after the trap.
    #
    # Asks the appenders whether the owner is one of them before it holds the Mutex, never while (see .claim), so
    # the answer can be out of date by then. Accepted, since it takes changes on two threads at once: an owner that
    # another thread adds again just after it was removed, a closed appender, can lose the internal logger, and a
    # claim whose appender is removed while another appender is added with `internal_logger:` can leave the default
    # in place of that other appender's.
    def self.members_changed(appenders)
      return if RactorSupport.other_ractor?

      owner = @owner
      return unless owner && @members.equal?(appenders)
      return if appenders.include?(owner)
      return if TrapSafe.try_synchronize(@mutex) { release(owner) }

      TrapSafe.hand_off(0) { @mutex.synchronize { release(owner) } }
      nil
    end

    # Returns the result of writing the log entry to the internal logger that the source answers, such as
    # SemanticLogger::Processor, holding the Mutex, and asking the source only once it holds it, so that a report
    # never goes to an internal logger that .set has just replaced and closed. Writes without it where it cannot be
    # locked: in a signal trap; on a thread that already holds it, such as one that reports a problem closing the
    # internal logger that it replaces; and in a Ractor other than the main one, which has an internal logger of
    # its own.
    def self.write(source, log)
      return source.logger.log(log) if RactorSupport.other_ractor?

      written = nil
      return written if TrapSafe.try_synchronize(@mutex) { written = source.logger.log(log) }

      source.logger.log(log)
    end

    # Reopens the log file of the internal logger, when this module opened it (see .set) and it is still the
    # internal logger, so that its reports go to the file now at its file_name, such as after a log rotation, or to
    # a file of its own in a forked child. Called by SemanticLogger.reopen, which can run in a signal trap, where the
    # Mutex cannot be locked: a new thread then reopens it, just after the trap. Does nothing in a Ractor other than
    # the main one, which has an internal logger of its own.
    #
    # Reports a failure to reopen it to $stderr, since the internal logger is the one that failed, rather than
    # raising it.
    def self.reopen
      return if RactorSupport.other_ractor?
      return if TrapSafe.try_synchronize(@mutex) { reopen_opened }

      TrapSafe.hand_off(0) { @mutex.synchronize { reopen_opened } }
      nil
    end

    # Reopens the internal logger that this module opened, if it is still the internal logger, holding the Mutex.
    # One replaced with SemanticLogger::Processor.logger= is left as it is, until .set closes it.
    def self.reopen_opened
      @opened.reopen if @opened.equal?(Processor.logger)
    rescue StandardError => e
      $stderr.write("SemanticLogger: Failed to reopen the internal log file: #{e.class}: #{e.message}\n")
    end
    private_class_method :reopen_opened

    # Returns [[level, formatter]] the level and the formatter that `internal_logger:` gives the internal logger,
    # each nil when it gives none (see .declared_options). Raises ArgumentError for a value that is neither true nor
    # a Hash of `level:` and `formatter:`, and for a formatter that is not a Symbol or Hash.
    def self.declared_settings(internal_logger)
      return [nil, nil] if internal_logger == true

      unless internal_logger.is_a?(Hash) && (internal_logger.keys - %i[level formatter]).empty?
        raise(ArgumentError,
              "add_appender takes internal_logger: true, or a Hash with level: and formatter:, such as " \
              "internal_logger: {level: :info, formatter: :json}, not #{internal_logger.inspect}.")
      end
      formatter = internal_logger[:formatter]
      unless buildable_formatter?(formatter)
        raise(ArgumentError,
              "add_appender takes internal_logger: {formatter:} only as a Symbol or Hash, not #{formatter.class}, " \
              "since an object or Proc would be shared with whatever else holds it.")
      end
      [internal_logger[:level], formatter]
    end
    private_class_method :declared_settings

    # Returns [true | false] whether the formatter is nil, or a Symbol or Hash from which the internal logger builds
    # one of its own (see Formatters.factory), rather than an object or Proc that something else may hold.
    def self.buildable_formatter?(formatter)
      formatter.nil? || formatter.is_a?(Symbol) || formatter.is_a?(Hash)
    end
    private_class_method :buildable_formatter?

    # Restores the default internal logger of each processor that still reports to the one set for the appender
    # added with `internal_logger:` that is no longer one of the appenders, holding the Mutex, if it is still the
    # owner, then closes that internal logger when this module opened it. A processor given another since, with
    # SemanticLogger::Processor.logger= or SyncProcessor.logger=, keeps it.
    def self.release(owner)
      return unless @owner.equal?(owner)

      claimed  = @claimed
      @owner   = nil
      @members = nil
      @claimed = nil
      Processor.logger     = nil if Processor.logger.equal?(claimed)
      SyncProcessor.logger = nil if SyncProcessor.logger.equal?(claimed)
      return unless @opened.equal?(claimed)

      @opened = nil
      begin
        claimed.close
      rescue StandardError => e
        $stderr.write("SemanticLogger: Failed to close the internal log file it replaced: #{e.class}: #{e.message}\n")
      end
    end
    private_class_method :release

    # Makes the internal logger, nil for the default, that of both processors, and of the appender added with
    # `internal_logger:` that is given as the owner, with the Appenders it was added to, holding the Mutex. Closes the
    # one it replaces when this module opened it, once all of that is set, reporting a failure to close it to $stderr,
    # since that internal logger is the one that failed, rather than raising it, as for .reopen.
    def self.install(internal, close, owner: nil, members: nil)
      # Built once, so that both processors report to the same one. nil restores each one's default.
      Processor.logger     = internal
      SyncProcessor.logger = internal
      @owner               = owner
      @members             = members
      @claimed             = owner ? internal : nil

      replaced = @opened
      @opened  = close == :close ? internal : nil
      begin
        replaced&.close
      rescue StandardError => e
        $stderr.write("SemanticLogger: Failed to close the internal log file it replaced: #{e.class}: #{e.message}\n")
      end
    end
    private_class_method :install

    # Closes an internal logger that was built for an appender that was not added, ignoring an error, so that the
    # one that the appender failed with is raised.
    def self.close_quietly(internal)
      internal.close
    rescue StandardError
      nil
    end
    private_class_method :close_quietly
  end
end
