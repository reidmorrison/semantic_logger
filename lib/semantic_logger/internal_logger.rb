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
  module InternalLogger
    # The internal logger whose destination this module opened, while it is set, otherwise nil.
    @opened = nil
    # Held while the internal logger is written, replaced, or reopened, so that one thread at a time writes to it,
    # as an appender expects, a reopen or a close never comes between a write and the file it writes to, and two
    # threads setting it at once each close only the one that they replaced, never the one in use.
    @mutex  = Mutex.new
    # The logger named SemanticLogger, for reports made directly rather than by an appender, such as by code that
    # extends Semantic Logger, which writes through the internal logger with .write, as an appender's does.
    @reporter = InternalLoggerCopy.new("SemanticLogger", Processor)

    # Returns [InternalLoggerCopy] the logger that SemanticLogger.internal_logger returns in the main Ractor.
    def self.reporter = @reporter

    # Sets the internal logger for the options of SemanticLogger.set_internal_logger, built by
    # Appender.build_internal_logger, which raises ArgumentError for options it does not take.
    #
    # Not for a signal trap, where Ruby does not allow the Mutex to be locked: it raises ThreadError there.
    def self.set(**, &)
      @mutex.synchronize do
        internal, close = Appender.build_internal_logger(**, &)
        # Built once, so that both processors report to the same one. nil restores each one's default.
        Processor.logger     = internal
        SyncProcessor.logger = internal

        replaced = @opened
        @opened  = close == :close ? internal : nil
        replaced&.close
      end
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
  end
end
