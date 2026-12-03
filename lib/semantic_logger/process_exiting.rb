module SemanticLogger
  # Tells the appenders and the metrics collector that the process is exiting while a block runs, such
  # as the flush at exit (see SemanticLogger.flush with exiting: true), and tells them again once it
  # has returned, or raised, since a test framework can run its tests in a later at_exit hook.
  #
  # The appenders are told directly, each one, since the thread that writes to every appender can be
  # held up handing a message to the full queue of one that is backing off (see
  # Appenders#process_exiting=). The metrics collector is told so that failing to collect the metrics
  # does not keep the flush from writing the log entries (see Metric::Collector#process_exiting=).
  module ProcessExiting
    def self.during
      appenders = SemanticLogger.appenders
      appenders.process_exiting = true
      Metric.collector.process_exiting = true
      yield
    ensure
      Metric.collector.process_exiting = false
      appenders&.process_exiting = false
    end
  end
end
