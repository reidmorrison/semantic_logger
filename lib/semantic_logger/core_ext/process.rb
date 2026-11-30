module SemanticLogger
  module CoreExt
    # Reopen all appenders in the child process after a fork.
    #
    # Prepended onto `Process.singleton_class` when Semantic Logger is loaded.
    # Enabled by default; opt out with `SemanticLogger.reopen_on_fork = false`.
    #
    # `Process._fork` (Ruby 3.1+) is the method that every fork of the Ruby process
    # routes through (`Kernel#fork`, `Process.fork`, and `IO.popen("-")`), so
    # overriding it covers them all with one hook. `Kernel#system`, backticks,
    # `spawn`, and `IO.popen` with a command do not call it: they run another
    # program, which does not inherit Semantic Logger.
    #
    # It can also run in a signal trap, such as one that forks, where Ruby does
    # not allow a Mutex to be locked: pausing the thread that receives the entries
    # of other Ractors locks none, and neither does reopening in the child. In
    # synchronous mode, a thread that the trap starts reopens the appenders that
    # have no thread of their own (see SyncProcessor#reopen).
    #
    # Note: both `_fork` and `daemon` must be overridden to reliably restart the
    # appender thread, since `Process.daemon` does not route through `_fork`
    # (https://bugs.ruby-lang.org/issues/18911). Do not collapse this down to only
    # `_fork`.
    module Process
      # Runs the block, which forks, with Semantic Logger ready for the fork: on Ruby 4.0 and later,
      # while the thread that receives log entries from other Ractors is paused (see
      # RactorReceiver.pause).
      def self.pause_for_fork(&)
        SemanticLogger::RactorSupport.enabled? ? SemanticLogger::RactorReceiver.pause(&) : yield
      end

      # Returns [true|false] whether this process was started by Process.daemon. Unlike a forked child,
      # whose parent carries on and reports what it holds, such as the metrics recorded so far, a
      # daemon keeps what it inherited, since the process that started it exits without at_exit.
      # Asked by those that hold such state (see Metric::Collector#reopen and Metric::Snapshots#reopen).
      # False in a process forked from the daemon. Takes no lock.
      def self.daemon? = @daemon_pid == ::Process.pid

      # The origin of a process (see .origin), and the pid of that process.
      Identity = Struct.new(:pid, :origin)
      private_constant :Identity

      # Returns [Object] what tells this process apart from those it was forked from, and those forked
      # from it, but not from the process that started it with Process.daemon, which it carries on from:
      # compare it with equal?. An object rather than a pid, since the system can give the pid of a
      # process that has ended, such as the one that called Process.daemon, to another process.
      #
      # A forked child gets its own as it is forked (see #_fork), or as it first asks, when that is
      # earlier, or when it was forked without _fork, such as by a C extension. That needs Process.pid to
      # return the pid of the child, which Ruby may not do after such a fork: it keeps the pid it last
      # read. Takes no lock, so that it can be called in a signal trap.
      def self.origin
        identity = @identity
        identity = renew_origin unless identity.pid == ::Process.pid
        identity.origin
      end

      # Gives this process an origin of its own. Returns its Identity.
      def self.renew_origin = @identity = Identity.new(::Process.pid, Object.new.freeze).freeze

      renew_origin

      # Returns [Identity] the one held now, which is that of the parent in a forked child that has no
      # origin of its own yet (see .forked).
      def self.identity = @identity

      # Called in a forked child (see #_fork) with the identity held before the fork: gives the child an
      # origin of its own, unless it has one already, since it asked for it as it was forked, such as in
      # a _fork that another library prepended before Semantic Logger did, or in a signal trap. One that a
      # trap asks for between this check and the assignment, or those of .origin, can still be replaced:
      # an accepted race, since closing it takes a lock, which a trap cannot have, or code that depends on
      # when Ruby runs a trap.
      def self.forked(inherited)
        renew_origin if @identity.equal?(inherited)
        nil
      end

      # Called in the process that Process.daemon started, before it reopens (see #daemon), with the
      # origin of the process that called it.
      def self.daemonized(origin)
        @identity   = Identity.new(::Process.pid, origin).freeze
        @daemon_pid = ::Process.pid
        nil
      end

      # `_fork` runs in both the parent and the child. It returns 0 in the child
      # and the child's pid in the parent, so only reopen in the child. Reopening
      # in the parent would needlessly recreate its queue and worker thread,
      # risking the loss of messages still on the queue.
      #
      # The child has an origin of its own first (see .origin), whether or not it reopens.
      def _fork
        identity  = Process.identity
        child_pid = Process.pause_for_fork { super }
        Process.forked(identity) if child_pid.zero?
        SemanticLogger.reopen if child_pid.zero? && SemanticLogger.reopen_on_fork?
        child_pid
      end

      # `Process.daemon` does not route through `_fork`, so reopen explicitly. Once
      # it returns, the caller is running as the daemon (child) process.
      #
      # It first records that the process is a daemon (see .daemon?), so that what it inherited, such
      # as the metrics recorded before it was started, is kept, whether or not it reopens.
      def daemon(...)
        origin = Process.origin
        Process.pause_for_fork { super }.tap do
          Process.daemonized(origin)
          SemanticLogger.reopen if SemanticLogger.reopen_on_fork?
        end
      end
    end
  end
end
