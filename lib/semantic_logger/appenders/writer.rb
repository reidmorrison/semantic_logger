module SemanticLogger
  class Appenders < Concurrent::Array
    # Writes to a list of appenders, as they were at its last change: log entries, snapshots of
    # metrics, flushes, closes and reopens, and tells them whether the process is exiting. Knows the
    # internal logger that they report to, and, while the process exits, which of them it skips: those
    # without a queue of their own whose destination failed meanwhile, and how many log messages each
    # has not been given since (see #process_exiting=).
    #
    # Held apart from the list, Appenders, which is a Concurrent::Array, whose every method JRuby
    # synchronizes, its own included. So a write, which can wait for room on the full queue of an
    # appender, never holds the list's monitor, which a worker thread would otherwise wait for to ask
    # whether it holds up that write (see #holding_up?), or the flush at exit to tell the appenders
    # that the process is exiting (see #process_exiting=). It goes through a frozen copy of the
    # members, which the list replaces each time it changes (see #members=), so none of these
    # methods takes a lock.
    class Writer
      # An appender skipped while the process exits: the error with which its destination failed, and
      # the number of log messages it has not been given since it was last reported.
      Skipped = Struct.new(:exception, :discarded)
      private_constant :Skipped

      # No appender is skipped while the process is not exiting.
      NONE_SKIPPED = {}.freeze
      private_constant :NONE_SKIPPED

      # Returns [String] the name of the worker thread of the processor that writes through it, as
      # "SL Appenders" (see QueueProcessor::WorkerName).
      def self.semantic_logger_worker_name = "Appenders"

      # Shows only the appenders, each as its own #inspect shows it, never the errors of those skipped at
      # exit, whose messages can hold what an appender keeps out of its #inspect, such as credentials.
      def inspect = "#<#{self.class.name} #{@members.inspect}>"

      # Parameters
      #   appenders: [Appenders]
      #     The list, which the appenders closed by #close are removed from.
      #   logger: [Subscriber|nil]
      #     The internal logger to report to, which is named after the list's class (see #logger=).
      #   source: [#logger]
      #     Answers the internal logger to follow when none is given (see #logger).
      def initialize(appenders, logger, source)
        @appenders = appenders
        @name      = appenders.class.name
        @members   = [].freeze
        @logger    = logger
        @logger.name = @name if logger
        @source    = source
        @exiting   = false
        @skipped   = {}.compare_by_identity
      end

      # The appenders as they were at the last change of the list, frozen: set by the list, to a copy
      # of its appenders, each time they change.
      attr_accessor :members

      # Returns [Writer] a writer for a copy of the list, which reports to the same internal logger.
      def copy_for(appenders) = Writer.new(appenders, @logger, @source)

      # Returns the internal logger that these appenders report to.
      def logger = @logger || (@internal_logger_copy ||= InternalLoggerCopy.new(@name, @source))

      # Sets the internal logger that these appenders report to, in place of the one they follow, or
      # nil to follow it again. So does the copy that #logger returns, such as one saved to be set back.
      def logger=(logger)
        @logger = logger.nil? || logger.equal?(@internal_logger_copy) ? nil : logger
      end

      # Write the log message to every appender that should log it. An appender that fails is
      # reported, and the others still write the message.
      #
      # While the process exits, an appender without a queue of its own is skipped once its
      # destination has failed, and the message counted as not given to it (see #process_exiting=).
      #
      # The values of the sensitive keys are first replaced, once, so that no appender writes them
      # (see SemanticLogger.sensitive_keys=). A message that cannot be redacted is not written (see #redact).
      #
      # A stack overflow is not a failure of the appender but of the thread, which must not overflow
      # again: on macOS a second stack overflow on the same thread crashes Ruby. It is raised to the
      # processor running this thread instead, and the message goes to no further appenders.
      def log(log)
        redactor = SemanticLogger.redactor
        return false if redactor && !redact(log, redactor)

        skipped = skipped_appenders
        @members.each do |appender|
          writing = appender.should_log?(log)
          next unless writing
          next skipped[appender].discarded += 1 if skipped.key?(appender)

          appender.log(log)
        rescue SystemStackError
          raise
        rescue Exception => e
          logger.error "Failed to log to appender: #{appender.name}", e
          skip_while_exiting(appender, e) if writing
        end
      end

      # Give the snapshot of metrics to every metric appender: each one with a metrics interval (see
      # Subscriber#metrics_interval). An appender that fails is reported, and the others are still given
      # it. A stack overflow is raised, as by #log.
      def log_metrics(snapshot)
        @members.each do |appender|
          next unless appender.metrics_interval

          appender.log_metrics(snapshot)
        rescue SystemStackError
          raise
        rescue Exception => e
          logger.error "Failed to write metrics to appender: #{appender.name}", e
        end
        true
      end

      # Flush every appender. An appender that fails is reported, and the others are still flushed.
      # Returns true, as the worker thread of a queue processor replies once a flush has run.
      #
      # While the process exits, an appender that is skipped (see #process_exiting=) is first reported,
      # with the number of log messages it has not been given since it was last reported, then flushed
      # too, so that it delivers the messages it already accepted, such as those that the producer of a
      # :kafka appender holds.
      def flush
        skipped = skipped_appenders
        @members.each do |appender|
          report_skipped(appender, skipped[appender]) if skipped.key?(appender)
          logger.trace "Flushing appender: #{appender.name}"
          appender.flush
        rescue Exception => e
          logger.error "Failed to flush appender: #{appender.name}", e
        end
        logger.trace "All appenders flushed"
        true
      end

      # Flush and close every appender, then remove those closed from the list. An appender that fails
      # is reported, and the others are still closed. Returns true, as for #flush.
      #
      # A stack overflow is raised at once, as #log raises it, since the thread must not carry on: on
      # macOS a second stack overflow on the same thread crashes Ruby. The appenders already closed are
      # still removed. The one that overflowed the stack, and those after it, not yet closed, stay
      # listed, as one whose close fails does.
      def close
        closed_appenders = []
        @members.each do |appender|
          logger.trace "Closing appender: #{appender.name}"
          appender.flush
          appender.close
          closed_appenders << appender
        rescue SystemStackError
          raise
        rescue Exception => e
          logger.error "Failed to close appender: #{appender.name}", e
        end
        logger.trace "All appenders closed and removed from appender list"
        true
      ensure
        closed_appenders&.each { |appender| @appenders.delete(appender) }
      end

      # After a fork, or a log rotation, reopen each appender. Called on the thread that writes to the
      # appenders: the worker thread of the main Processor, or the calling thread with sync!. An
      # appender added with async: true or in batches is asked to reopen, by its own worker thread
      # (see Appender::Async#reopen).
      def reopen
        @members.each do |appender|
          next unless appender.respond_to?(:reopen)

          logger.trace "Reopening appender: #{appender.name}"
          appender.reopen
        rescue Exception => e
          logger.error "Failed to re-open appender: #{appender.name}", e
        end
        logger.trace "All appenders re-opened"
      end

      # Tell each appender added with async: true or in batches whether the process is exiting: true
      # before the flush at exit, and false once it has returned (see QueueProcessor#process_exiting=).
      # Each one's queue processor is told straight away, rather than through the queue of the thread
      # that writes to every appender, which can be held up handing an entry to the full queue of an
      # appender whose worker thread is backing off during an outage. Takes no lock, so that it can be
      # called from any thread, or a signal trap. An appender that raises is reported, as for #flush,
      # and the others are still told, so that the flush at exit still runs.
      #
      # The appenders without a queue of their own are written to here, one log message after another,
      # by the thread that writes to every appender, so that during an outage the flush at exit would
      # wait while each message queued ahead of it failed in turn, up to a timeout each against a
      # server that does not answer. So while the process exits, once the destination of such an
      # appender fails, other than for the content of a message (see Subscriber#message_error?), it is
      # skipped until the process no longer exits: #log gives it no more messages, counting them, and
      # #flush reports them, then still flushes it, so that it delivers what it already accepted. The
      # other appenders are still given every message.
      #
      # It applies only in the process that exits, not in a child process forked meanwhile.
      def process_exiting=(exiting)
        @skipped = {}.compare_by_identity if exiting
        @exiting = exiting && ::Process.pid
        @members.each do |appender|
          appender.process_exiting = exiting if appender.respond_to?(:process_exiting=)
        rescue Exception => e
          logger.error "Failed to tell appender that the process is exiting: #{appender.name}", e
        end
      end

      # After a fork, replace the queue and worker thread of each appender added with async: true or
      # in batches with the child's own, on the calling thread (see QueueProcessor#renew_after_fork).
      # Takes no lock, so that it can be called from a signal trap.
      def renew_after_fork
        @members.each { |appender| appender.renew_after_fork if appender.respond_to?(:renew_after_fork) }
      end

      # Returns [true|false] whether the thread is the worker thread of one of the appenders: one added
      # with async: true or in batches, which writes to it (see QueueProcessor#worker_thread?). The thread
      # that writes to every appender may be waiting for it, so it must not wait for that thread. Takes
      # no lock, so that it can be called from a signal trap.
      def worker_thread?(thread = Thread.current)
        @members.any? { |appender| appender.respond_to?(:worker_thread?) && appender.worker_thread?(thread) }
      end

      # Returns [true|false] whether the thread is the worker thread of one of the appenders while that
      # appender's queue is full, or a flush or close of it is waiting (see QueueProcessor#holding_up?):
      # the thread that writes to every appender may then be waiting for it, to make room or to run that
      # request. Takes no lock, as #worker_thread? takes none.
      def holding_up?(thread = Thread.current)
        @members.any? { |appender| appender.respond_to?(:holding_up?) && appender.holding_up?(thread) }
      end

      private

      # Returns [true|false] whether the message was redacted. A field that raises one of the
      # Redactor::FAILURES as it is redacted was replaced. Any other exception, which would stop the
      # processor and be reported with its message, which could hold the data being redacted, is reported
      # without it, as one that an appender raises is reported, and the message must not be written. A
      # stack overflow is raised (see #log).
      #
      # Also in synchronous mode, on a thread of the application, so an exception meant for its code, such as
      # that of a timeout, does not reach it when raised here: as while an appender writes (see #log).
      def redact(log, redactor)
        log.redact(redactor)
        true
      rescue SystemStackError
        raise
      rescue Exception => e
        redactor.report(e, "the log entry was not written")
        false
      end

      # Whether this process is exiting (see #process_exiting=), rather than a child process forked while
      # it was.
      def exiting? = @exiting && @exiting == ::Process.pid

      # Returns [Hash] the appenders skipped while the process exits, by appender, or none while it does
      # not. The process can stop exiting while the thread that writes to every appender fails to write
      # to one, so one skipped then is left out until the process exits again, which starts afresh.
      def skipped_appenders = exiting? ? @skipped : NONE_SKIPPED

      # While the process exits, skip an appender without a queue of its own once writing to it failed
      # because of its destination (see #process_exiting=). An appender with a queue of its own is told
      # that the process is exiting, and handles it itself.
      def skip_while_exiting(appender, exception)
        return unless exiting?
        return if appender.respond_to?(:process_exiting=)
        return if appender.respond_to?(:message_error?) && appender.message_error?(exception)

        @skipped[appender] = Skipped.new(exception, 0)
      end

      # Report the log messages that a skipped appender has not been given since it was last reported.
      def report_skipped(appender, skipped)
        return if skipped.discarded.zero?

        logger.error "Discarded #{skipped.discarded} log message(s) during the flush at exit, after the " \
                     "destination failed, for appender: #{appender.name}", skipped.exception
        skipped.discarded = 0
      end
    end
  end
end
