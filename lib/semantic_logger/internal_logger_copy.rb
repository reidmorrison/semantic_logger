module SemanticLogger
  # The logger that whatever reports to the internal logger holds, such as an appender: named after it, it writes
  # each report through the internal logger as it is at that moment. So it follows the internal logger once that is
  # replaced (see SemanticLogger.set_internal_logger), and takes its level, unless one was set on it, even when held
  # by a client library that an appender gave it to as it connected, such as MongoDB's. The internal logger alone
  # holds its destination, such as a log file, so that reopening it (see InternalLogger.reopen) reopens the file
  # that every report goes to.
  #
  # Its level, or that of the internal logger without one of its own, decides which reports it writes: one set lower
  # on it, such as for a client library's debug output, lets those reports through. The internal logger's own
  # filter is not applied; the internal logger that SemanticLogger.set_internal_logger builds has none.
  #
  # Has the methods of Concerns::Compatibility for the client libraries that call them, such as Bunny, which calls
  # #add once it has opened a TLS connection. Unlike Ruby's Logger#log, its #log only takes a Log.
  #
  # Safe to use from any thread and from a signal trap: InternalLogger.write serializes its writes where it can
  # lock, and it holds nothing that the internal logger being replaced would change.
  class InternalLoggerCopy < Base
    include Concerns::Compatibility

    # Parameters
    #   name: [String]
    #     The name of its reports, that of whatever reports to it.
    #   source: [#logger]
    #     Answers the internal logger to write through, such as SemanticLogger::Processor.
    def initialize(name, source)
      @source = source
      super(name)
    end

    # Writes the report, which its own level let through, to the internal logger as it is now.
    def log(log)
      InternalLogger.write(@source, log)
    end

    # Without a level of its own, it takes that of the internal logger, which follows neither
    # SemanticLogger.default_level nor SemanticLogger.silence.
    def fallback_level
      @source.logger.level
    end

    def fallback_level_index
      Levels.index(@source.logger.level)
    end
  end
end
