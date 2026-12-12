module SemanticLogger
  # Tells the appenders and the metrics collector that the process is exiting while a block runs, such
  # as the flush at exit (see SemanticLogger.flush with exiting: true), and tells them again once it
  # has returned, or raised, since a test framework can run its tests in a later at_exit hook.
  #
  # The appenders are told directly, each one, since the thread that writes to every appender can be
  # held up handing a message to the full queue of one that is backing off (see
  # Appenders::Writer#process_exiting=). The metrics collector is told so that failing to collect the metrics
  # does not keep the flush from writing the log entries (see Metric::Collector#process_exiting=).
  #
  # The appenders are told for the whole process, so it counts the blocks running in this process:
  # the first to start tells them that the process is exiting, and the last to end that it no longer
  # is, so that a block that overlaps another, such as on another thread during the flush at exit,
  # neither forgets the appenders already skipped nor tells them that the process no longer exits
  # while the other one still runs. A child process forked meanwhile starts counting from none. In a
  # signal trap, where Ruby refuses to lock the count, it tells them at the start and at the end of
  # its block only when no other block runs then, since telling them again would forget the appenders
  # skipped meanwhile; a trap that runs while another block is still telling them flushes before they
  # all know. The metrics collector is told for the calling thread only, and that the process no
  # longer exits only once it was told that it does, as it counts, for each thread, how often it was
  # told.
  #
  # It notes that it counted a block as soon as it has, so that an exception raised on its thread from
  # another, such as by Timeout, leaves the count behind only when it arrives just between the two.
  # Deferring such exceptions instead, with Thread.handle_interrupt, keeps Ruby from ending the process
  # once the flush at exit has run.
  module ProcessExiting
    @lock    = Mutex.new
    @running = 0
    @pid     = nil

    def self.during
      collector = Metric.collector
      counted   = false
      exiting   = false
      locked    = TrapSafe.try_synchronize(@lock) do
        started
        counted = true
      end
      told      = !locked && running.zero? && tell(true)
      exiting   = collector.process_exiting = true
      yield
    ensure
      collector.process_exiting = false if exiting
      if counted
        @lock.synchronize { ended }
      elsif told && running.zero?
        tell(false)
      end
    end

    # Returns [Integer] how many blocks run in this process.
    def self.running = @pid == ::Process.pid ? @running : 0

    # Counts a block that starts, telling the appenders that the process is exiting when no other runs.
    # It counts it first, so that a signal trap that flushes while the appenders are being told finds it
    # running, and leaves them exiting. It counts it no longer when telling them raises.
    def self.started
      @running = running
      @pid     = ::Process.pid
      @running += 1
      counted  = true
      told     = @running > 1 || tell(true)
    ensure
      @running -= 1 if counted && !told
    end

    # Counts a block that ends, telling the appenders that the process no longer exits when it was the
    # last one. Not one that started before this process was forked.
    def self.ended
      return unless @pid == ::Process.pid

      @running -= 1
      tell(false) if @running.zero?
    end

    def self.tell(exiting)
      Logger.processor.appenders_exiting = exiting
      true
    end

    private_class_method :running, :started, :ended, :tell
  end
end
