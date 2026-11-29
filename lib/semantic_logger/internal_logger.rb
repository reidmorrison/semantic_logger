module SemanticLogger
  # Sets the internal logger of both processors (see SemanticLogger.set_internal_logger), and closes the one it
  # replaces when this module opened its destination, a log file that nothing else holds, so that setting it again,
  # such as to change its level, does not leave a file open each time. It never closes the caller's own stream or
  # Ruby Logger, nor the default.
  #
  # Each appender's copy of the internal logger follows the new one at its next report (see InternalLoggerCopy). A
  # copy that a client library was given as it connected, such as MongoDB's, keeps the replaced one until the
  # appender reconnects: a write to it opens the closed file again, and that copy then holds the file open, as the
  # replaced logger would have without being closed. So does an appender's copy that was taken just before the
  # replacement and writes just after it, until it is garbage collected.
  #
  # Not for a signal trap, where Ruby does not allow the Mutex to be locked.
  module InternalLogger
    # The internal logger whose destination this module opened, while it is set, otherwise nil.
    @opened = nil
    # Held while the internal logger is replaced, so that two threads setting it at once each close only the one
    # that they replaced, never the one in use.
    @mutex  = Mutex.new

    # Sets the internal logger for the options of SemanticLogger.set_internal_logger, built by
    # Appender.build_internal_logger, which raises ArgumentError for options it does not take.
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
  end
end
