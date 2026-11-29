module SemanticLogger
  # Sets the internal logger of both processors (see SemanticLogger.set_internal_logger), and looks after the log
  # file of one whose destination it opened, a file that nothing else holds: it reopens it with the appenders (see
  # .reopen), such as after a log rotation or in a forked child, and closes it once the internal logger is replaced,
  # so that setting it again, such as to change its level, does not leave a file open each time. It never reopens
  # or closes the caller's own stream or Ruby Logger, nor the default.
  #
  # Whatever reports to the internal logger writes through it as it is at that moment (see InternalLoggerCopy), so
  # every report goes to the file that this module holds open. A report written just as the internal logger is
  # replaced can open the closed file again, which then stays open until the replaced logger is garbage collected.
  module InternalLogger
    # The internal logger whose destination this module opened, while it is set, otherwise nil.
    @opened = nil
    # Held while the internal logger is replaced or reopened, so that two threads setting it at once each close only
    # the one that they replaced, never the one in use, and a reopen never opens a file that was just closed.
    @mutex  = Mutex.new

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

    # Reopens the log file of the internal logger, when this module opened it (see .set), so that its reports go to
    # the file now at its file_name, such as after a log rotation, or to a file of its own in a forked child. Called
    # by SemanticLogger.reopen, which can run in a signal trap, where the Mutex cannot be locked: a new thread then
    # reopens it, just after the trap. Does nothing in a Ractor other than the main one, which has an internal logger
    # of its own.
    #
    # Reports a failure to reopen it to $stderr, since the internal logger is the one that failed, rather than
    # raising it.
    def self.reopen
      return if RactorSupport.other_ractor?
      return if TrapSafe.try_synchronize(@mutex) { reopen_opened }

      TrapSafe.hand_off(0) { @mutex.synchronize { reopen_opened } }
      nil
    end

    # Reopens the internal logger that this module opened, if any, holding the Mutex.
    def self.reopen_opened
      @opened&.reopen
    rescue StandardError => e
      $stderr.write("SemanticLogger: Failed to reopen the internal log file: #{e.class}: #{e.message}\n")
    end
    private_class_method :reopen_opened
  end
end
