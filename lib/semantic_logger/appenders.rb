require "forwardable"
require "semantic_logger/appenders/writer"

module SemanticLogger
  # Manage a collection of appenders.
  #
  # The processors write to them through #writer, held apart from this list, which JRuby
  # synchronizes, as a Concurrent::Array, for every method, so that no write ever holds the list.
  class Appenders < Concurrent::Array
    extend Forwardable

    # The internal logger that these appenders report to, and setting it (see Writer#logger=).
    def_delegators :@writer, :logger, :logger=

    # The writes and queries of the appenders as they were at the last change of the list (see Writer).
    # The processors call them on #writer instead, since on JRuby a call to any method of this list
    # holds it until it returns.
    def_delegators :@writer, :log, :log_metrics, :flush, :close, :reopen, :process_exiting=,
                   :renew_after_fork, :worker_thread?, :holding_up?

    # Parameters
    #   logger: [Subscriber|nil]
    #     The internal logger to report to, which is named after this class.
    #     nil: Report through a copy of the internal logger of the source, which follows it when it is
    #     replaced (see SemanticLogger.set_internal_logger).
    #   source: [#logger]
    #     Answers the internal logger to follow, the processor class.
    #     Default: SemanticLogger::Processor
    def initialize(logger = nil, source: Processor)
      @writer = Writer.new(self, logger, source)
      super()
      @current_captures = SourceCaptures::Current.new(self)
    end

    # A copy has a writer and source captures of its own, rather than those of this list.
    def initialize_copy(other)
      @writer = other.writer.copy_for(self)
      super
      @current_captures = SourceCaptures::Current.new(self)
      refresh_writer
    end

    # Returns [Appenders::Writer] what writes to these appenders, as they were at the last change of
    # the list, without holding it (see Writer).
    attr_reader :writer

    # Returns [SourceCaptures::Current] the source captures of these appenders, which the processor
    # runs for each log entry on the thread that logged it (see Subscriber#source_captures).
    attr_reader :current_captures

    # Adds the appender for the options of SemanticLogger.add_appender, and returns it, or nil when it
    # is not added. With `internal_logger:`, Semantic Logger also reports its own problems to the
    # appender's destination, through a writer of its own (see InternalLogger.declared_options), for
    # as long as the appender is one of these (see InternalLogger.claim).
    def add(internal_logger: nil, **args, &)
      options = InternalLogger.declared_options(internal_logger, **args, &)
      return add_appender(**args, &) unless options

      added = InternalLogger.claim(self, **options) { add_appender(**args, &) }
      logger.warn "Ignoring internal_logger: too, since that console appender was not added." unless added
      added
    end

    # The methods of Array that can change which appenders these are. Each builds the source
    # captures again once it has (see #current_captures), and lets the internal logger know, which
    # follows an appender added with `internal_logger:` only while it is one of these (see
    # InternalLogger.members_changed).
    MEMBERSHIP_CHANGES = %i[
      << push append unshift prepend insert concat []= fill replace
      delete delete_at delete_if reject! select! filter! keep_if slice! pop shift clear
      compact! uniq! flatten! map! collect!
    ].freeze
    private_constant :MEMBERSHIP_CHANGES

    # Those of them that change the appenders only through a block. Without one they return an
    # Enumerator, which calls them again with a block.
    BLOCK_CHANGES = %i[delete_if reject! select! filter! keep_if map! collect!].freeze
    private_constant :BLOCK_CHANGES

    MEMBERSHIP_CHANGES.each do |name|
      through_block = BLOCK_CHANGES.include?(name)
      define_method(name) do |*args, &block|
        return to_enum(name, *args) if through_block && block.nil?

        begin
          super(*args, &block)
        ensure
          # Also when the block raised after Array changed the list, or an interrupt arrived meanwhile.
          refresh_writer
          source_captures_changed
          InternalLogger.members_changed(self)
        end
      end
    end

    # The methods of Array that change only the order of the appenders, which the writer then
    # writes to in their new order.
    ORDER_CHANGES = %i[reverse! rotate! shuffle! sort! sort_by!].freeze
    private_constant :ORDER_CHANGES

    ORDER_CHANGES.each do |name|
      through_block = name == :sort_by!
      define_method(name) do |*args, **kwargs, &block|
        return to_enum(name, *args, **kwargs) if through_block && block.nil?

        begin
          super(*args, **kwargs, &block)
        ensure
          refresh_writer
        end
      end
    end

    # The console streams (:stdout and/or :stderr) already being written to by the existing appenders.
    def console_streams
      filter_map { |appender| appender.console_stream if appender.respond_to?(:console_stream) }
    end

    # Whether any of the existing appenders already output to the console?
    # I.e. Writes to stdout or stderr.
    def console_output?
      console_streams.any?
    end

    # Returns [Array<Hash>] operational statistics for each appender.
    #
    # Appenders that run asynchronously (see SemanticLogger::Appender::Async#stats) report
    # their queue size and processed/dropped/failed counts. Appenders that log inline on the
    # processor thread report only their name with `async: false`.
    def stats
      map do |appender|
        if appender.respond_to?(:stats)
          appender.stats
        else
          {name: appender.name, async: false}
        end
      end
    end

    # Returns [Numeric|nil] the shortest metrics interval of the appenders, or nil when none is a
    # metric appender (see Subscriber#metrics_interval). Takes no lock, other than on JRuby, where it
    # holds the list while it reads it, which no write does (see #writer).
    def shortest_metrics_interval
      filter_map(&:metrics_interval).min
    end

    # Returns [true|false] whether any appender writes Semantic Logger's own metrics (see
    # Subscriber#internal_metrics?), which are then recorded (see Metric::InternalMetrics). Takes no lock,
    # other than on JRuby, as for #shortest_metrics_interval.
    def internal_metrics?
      any?(&:internal_metrics?)
    end

    # Yields each appender with a queue of its own, added with async: true or in batches, with its name
    # and the cumulative counts of its queue (see Subscriber#queue_log_counts). Takes no lock,
    # other than on JRuby, as for #shortest_metrics_interval.
    def each_queue_log_counts
      each do |appender|
        counts = appender.queue_log_counts
        yield appender, appender.name, counts if counts
      end
    end

    private

    # Adds the appender for the options of SemanticLogger.add_appender, other than `internal_logger:`,
    # and returns it, or nil when it would write to a console stream that another already writes to.
    def add_appender(**args, &)
      appender = SemanticLogger::Appender.factory(**args, &)

      stream = appender.respond_to?(:console_stream) && appender.console_stream
      if stream && console_streams.include?(stream)
        logger.warn "Ignoring attempt to add a second #{stream} console appender since it " \
                    "would result in duplicate console output."
        return
      end

      self << appender
      appender
    end

    # Counts the change, then builds the captures at once, so that a Ractor other than the main one
    # captures what the appenders now need before the main Ractor logs again (see
    # SourceCaptures.publish). Not while Array builds the list, before #initialize made them.
    def source_captures_changed
      SourceCaptures.changed
      @current_captures&.rebuild
    end

    # Hands the writer a frozen copy of the appenders as they are now (see Writer#members=). On JRuby
    # this runs holding the list, with the change. Elsewhere another thread can change the list and
    # hand over its copy between this copy and its hand-over, so it copies again until what it
    # handed over is still the list. Takes no lock, so that it can run in a signal trap. Not while
    # Array builds the list, before #initialize made the writer.
    def refresh_writer
      return unless @writer

      # Not interrupted, such as by Thread#raise or Timeout, between the hand-over and its check, which
      # would leave the writer with a copy that another thread had meanwhile replaced.
      Thread.handle_interrupt(Object => :never) do
        loop do
          members = to_a.freeze
          @writer.members = members
          break if same_appenders?(members)
        end
      end
    end

    # Whether the list holds exactly these appenders, in this order, compared by identity.
    def same_appenders?(members)
      current = to_a
      current.size == members.size && current.each_with_index.all? { |appender, i| appender.equal?(members[i]) }
    end
  end
end
