require "securerandom"

module SemanticLogger
  module Otlp
    # The `service.instance.id` of this process: a random UUID, the same in every signal and appender, so
    # that the logs and the metrics of a process are those of one instance of its service.
    #
    # It knows the id, the process that it is the id of, and whether that process has reported that it
    # sends one that other processes may send too. A forked child gets an id of its own, as it records
    # metrics of its own, whether or not it was reopened. A process started by Process.daemon keeps the
    # id, as it keeps the metrics recorded so far (see CoreExt::Process.daemon?).
    module InstanceId
      # The attribute that holds the id.
      ATTRIBUTE = "service.instance.id".freeze

      # An id, and the process that it is the id of.
      Instance = Struct.new(:pid, :id)
      private_constant :Instance

      @instance     = Instance.new(::Process.pid, SecureRandom.uuid.freeze).freeze
      @lock         = Mutex.new
      @reported_pid = nil

      # Returns [String] the id of this process.
      #
      # Takes its lock only in a forked child that has no id yet, so that its threads agree on one. Not in
      # a signal trap, where it cannot be taken.
      def self.current
        renew unless @instance.pid == ::Process.pid
        @instance.id
      end

      # Warns, once in each process, that this process, forked from the one that was given its id, sends
      # an id that the other processes may send too.
      def self.report_shared(logger)
        return if @reported_pid == ::Process.pid

        @reported_pid = ::Process.pid
        logger&.warn(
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
        pid = ::Process.pid
        return if @instance.pid == pid

        id        = CoreExt::Process.daemon? ? @instance.id : SecureRandom.uuid.freeze
        @instance = Instance.new(pid, id).freeze
      end

      private_class_method :renew, :renew_instance
    end
  end
end
