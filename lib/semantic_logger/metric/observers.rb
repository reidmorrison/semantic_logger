module SemanticLogger
  module Metric
    # Internal: the observers registered in this process (see Observer), which the Collector has read at
    # each collection.
    #
    # It knows which observers there are, and whether they are being read. An observer removed is left
    # out once another one is added, since removing it takes no lock, so that it also works in a signal
    # trap, and in a forked child, which has the observers of its parent.
    class Observers
      def initialize
        @observers = [].freeze
        @lock      = Mutex.new
        @reading   = Mutex.new
      end

      # Adds the observer, whose block is called from the next collection. Never calls it itself.
      #
      # Where the lock cannot be locked, in a signal trap, adds it without: one added at the same moment
      # on the thread that the trap interrupted may then replace it.
      def add(observer)
        TrapSafe.try_synchronize(@lock) { append(observer) } || append(observer)
        observer
      end

      # Has each observer call its block, in the order that they were added, then records what they all
      # reported with the recorder (see Observer#observe and Observer#record). Only then, so that a flush
      # while a block is called collects none of it. One made while they are recorded, which takes
      # microseconds, can still collect only some of it, and the next collection the rest.
      #
      # Returns false without calling any in a signal trap, where their blocks may need a lock, or while
      # they are already being read, on another thread, or on this one by a block that flushes. It never
      # waits for another thread: this one may hold a lock that a block needs, such as that of a pool.
      # What they report is then in the next collection.
      #
      # any_exception: whether a block that raises an exception of any class but SystemExit is reported
      # (see Observer#observe).
      def observe(recorder, any_exception: false)
        observers = @observers
        return false if observers.empty? || TrapSafe.in_trap?

        # Kept, since a block that forks returns here in the child too, where it has been replaced.
        reading = @reading
        return false unless reading.try_lock

        begin
          readings = observers.map { |observer| [observer, observer.observe(any_exception: any_exception)] }
          readings.each { |observer, values| observer.record(values, recorder) }
        ensure
          reading.unlock
        end
        true
      end

      # Has each observer forget its running totals, once collecting starts again after it stopped, so
      # that what was counted meanwhile is left out.
      def restart
        @observers.each(&:forget_totals)
      end

      # In a child process: replaces the locks, which a thread of the parent may have held. In a forked
      # child, also has the observers forget their running totals, since the parent records what was
      # counted before the fork; a process started by Process.daemon, given `keep: true`, keeps them.
      # Takes no lock, so that it can be called in a signal trap.
      def renew_after_fork(keep:)
        @lock    = Mutex.new
        @reading = Mutex.new
        restart unless keep
      end

      private

      # Replaces the list, rather than change it, so that it can be read without a lock.
      def append(observer)
        @observers = [*@observers.reject(&:removed?), observer].freeze
      end
    end
  end
end
