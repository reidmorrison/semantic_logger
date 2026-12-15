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
      # Keys of the fiber-local flags set while #_fork and #daemon dispatch, so that a copy of
      # either method reached again meanwhile, such as through an alias chain, a restored Minitest
      # stub, or a captured Method, calls the original method instead of recursing through `super`.
      FORK_DISPATCHING   = :semantic_logger_process_fork_dispatching
      DAEMON_DISPATCHING = :semantic_logger_process_daemon_dispatching

      # The methods that `super` reaches below this module for each class it is prepended to, kept
      # before any wrapper replaces them in the class's own method table.
      @originals = {}.compare_by_identity

      def self.prepended(base)
        %i[_fork daemon].each { |name| capture_original(base, name) }
      end

      # Captures the method below the modules prepended to base, including the module itself when
      # this is called from .prepended.
      def self.capture_original(base, name)
        return unless base.method_defined?(name) || base.private_method_defined?(name)

        method = base.instance_method(name)
        method = method.super_method while method && !method.owner.is_a?(Class)
        (@originals[base] ||= {})[name] = method
      end

      # Returns the method captured below this module for the object it is prepended to.
      def self.original_for(object, name)
        ancestors = object.singleton_class.ancestors
        base      = ancestors[(ancestors.index(self) + 1)..].find { |mod| mod.is_a?(Class) }
        @originals[base]&.[](name)
      end

      %i[_fork daemon].each { |name| capture_original(::Process.singleton_class, name) }

      private_class_method :capture_original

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
      #
      # A copy of this method reached again while it dispatches, made by wrapping `Process._fork`
      # afterwards, calls the original method instead of `super`, and leaves the bookkeeping and
      # reopen to the outer call.
      def _fork
        if Thread.current[FORK_DISPATCHING]
          original = Process.original_for(self, :_fork)
          return original ? original.bind_call(self) : super
        end

        identity = Process.identity
        Thread.current[FORK_DISPATCHING] = true
        begin
          child_pid = Process.pause_for_fork { super }
          Process.forked(identity) if child_pid.zero?
          SemanticLogger.reopen if child_pid.zero? && SemanticLogger.reopen_on_fork?
          child_pid
        ensure
          Thread.current[FORK_DISPATCHING] = nil
        end
      end

      # `Process.daemon` does not route through `_fork`, so reopen explicitly. Once
      # it returns, the caller is running as the daemon (child) process.
      #
      # It first records that the process is a daemon (see .daemon?), so that what it inherited, such
      # as the metrics recorded before it was started, is kept, whether or not it reopens.
      #
      # As in #_fork, a copy reached again while dispatching calls the original method and leaves
      # the bookkeeping and reopen to the outer call.
      def daemon(...)
        if Thread.current[DAEMON_DISPATCHING]
          original = Process.original_for(self, :daemon)
          return original.bind_call(self, ...) if original

          return super
        end

        origin = Process.origin
        Thread.current[DAEMON_DISPATCHING] = true
        begin
          Process.pause_for_fork { super }.tap do
            Process.daemonized(origin)
            SemanticLogger.reopen if SemanticLogger.reopen_on_fork?
          end
        ensure
          Thread.current[DAEMON_DISPATCHING] = nil
        end
      end
    end
  end
end
