module SemanticLogger
  # The logger that whatever reports to the internal logger holds, such as an appender: named after it, it writes
  # each report through the internal logger as it is at that moment. So it follows the internal logger once that is
  # replaced (see SemanticLogger.set_internal_logger), and takes its level, unless one was set on it, even when held
  # by a client library that an appender gave it to as it connected, such as MongoDB's. The internal logger alone
  # holds its destination, such as a log file, so that reopening it (see InternalLogger.reopen) reopens the file
  # that every report goes to.
  #
  # Safe to use from any thread and from a signal trap: it takes no lock, and holds nothing that the internal
  # logger being replaced would change.
  class InternalLoggerCopy < Base
    # Parameters
    #   name: [String]
    #     The name of its reports, that of whatever reports to it.
    #   source: [#logger]
    #     Answers the internal logger to write through, such as SemanticLogger::Processor.
    def initialize(name, source)
      @source = source
      super(name)
    end

    # Writes the report through the internal logger, unless it would leave it out, such as for its filter.
    def log(log)
      internal = @source.logger
      internal.should_log?(log) ? internal.log(log) : false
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
