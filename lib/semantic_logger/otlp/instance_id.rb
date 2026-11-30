require "securerandom"

module SemanticLogger
  module Otlp
    # The `service.instance.id` of this process: a random UUID, the same in every signal and appender, so
    # that the logs and the metrics of a process are those of one instance of its service.
    #
    # It knows the id, the process that it is the id of, and whether that process has reported that it
    # sends one that other processes may send too. A forked child gets an id of its own, as it records
    # metrics of its own, whether or not it was reopened. A process started by Process.daemon keeps the
    # id, as it keeps the metrics recorded so far (see CoreExt::Process.origin).
    module InstanceId
      # The attribute that holds the id.
      ATTRIBUTE = "service.instance.id".freeze

      # An id, and the origin of the process that it is the id of.
      Instance = Struct.new(:origin, :id)
      private_constant :Instance

      @instance = Instance.new(CoreExt::Process.origin, SecureRandom.uuid.freeze).freeze
      @lock     = Mutex.new
      @reported = nil

      # Returns [String] the id of this process.
      #
      # Takes its lock only in a forked child that has no id yet, so that its threads agree on one. Not in
      # a signal trap, where it cannot be taken: should the trap interrupt the thread that makes the id,
      # that thread replaces the id that the trap made. That tiny race, only as a child first uses its id,
      # is accepted.
      def self.current
        renew unless @instance.origin.equal?(CoreExt::Process.origin)
        @instance.id
      end

      # Warns, once in each process, that this process, forked from the one that was given its id, sends
      # an id that the other processes may send too. Without a logger, a later call can still warn.
      def self.report_shared(logger)
        origin = CoreExt::Process.origin
        return if logger.nil? || origin.equal?(@reported)

        # Before it warns, so that writing the warning as OTLP does not warn again.
        @reported = origin
        logger.warn(
          "This process sends the #{ATTRIBUTE} that was set before it was forked, which the other processes may " \
          "send too. Some receivers then mix up their metrics. Set a different one in each process, after the " \
          "fork, or leave it out, so that Semantic Logger gives each process its own."
        )
      end

      def self.renew
        TrapSafe.try_synchronize(@lock) { renew_instance } || renew_instance
      end

      # Replaces the id and its process together, so that another thread sees both or neither.
      def self.renew_instance
        origin = CoreExt::Process.origin
        return if @instance.origin.equal?(origin)

        @instance = Instance.new(origin, SecureRandom.uuid.freeze).freeze
      end

      private_class_method :renew, :renew_instance
    end
  end
end
