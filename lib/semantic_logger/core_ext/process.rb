module SemanticLogger
  module CoreExt
    # Reopen all appenders in the child process after a fork.
    #
    # Prepended onto `Process.singleton_class` when Semantic Logger is loaded (see .prepend_to).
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
    #
    # Ruby defines `_fork` and `daemon` on `Process`'s singleton class itself. An application that
    # wraps either after loading Semantic Logger without prepending, with `alias_method`, Minitest's
    # `stub` once it is restored, or a `Process.method(:_fork)` that a new `Process._fork` calls,
    # replaces Ruby's method there with one that reaches this module's method again. Ruby resolves
    # `super` in a copy of that method from this module's place, which leads back to the application's
    # method, until SystemStackError (https://bugs.ruby-lang.org/issues/22273: Ruby 4.3 changes this
    # for `alias_method`, not for a captured Method). So this module keeps Ruby's methods as it is
    # installed, and calls the kept one when its method is reached again while it passes a call on,
    # after the one on `Process` was replaced (see .pass_on). The method reached again also reopens in
    # the child, which the first one then does not repeat (see SemanticLogger.reopen).
    #
    # Once the method on `Process` is replaced, a fork made on the same fiber in the parent while
    # another is passed on, such as in a signal trap, also calls the kept method: it skips the
    # application's method and the modules prepended to `Process` before Semantic Logger was loaded.
    module Process
      # Key of the fiber-local Hash that holds, for each of #_fork and #daemon that is passing a call on,
      # the pid of the process it was called in (see .pass_on).
      RUNNING = :semantic_logger_process_running

      # The `_fork` and `daemon` that each object this module was installed on defined itself when it was
      # installed, keyed by that object (see .prepend_to).
      @own_methods = {}.compare_by_identity

      # Prepends this module to the singleton class of `process`, which is `Process`, after keeping the
      # `_fork` and `daemon` that `process` defines itself, below any modules prepended to it already
      # (see .pass_on). Returns `process`.
      def self.prepend_to(process)
        klass                 = process.singleton_class
        @own_methods[process] = %i[_fork daemon].to_h { |name| [name, own_method(klass, name)] }.freeze
        klass.prepend(self)
        process
      end

      # Returns [UnboundMethod] the method `name` that `klass` defines itself, where `super` in the
      # modules prepended to it leads. Takes at most one step for each of those modules, so that it
      # returns whatever copies of their methods `klass` holds.
      def self.own_method(klass, name)
        method = klass.instance_method(name)
        klass.ancestors.index(klass).times do
          break if method.owner.equal?(klass) || method.super_method.nil?

          method = method.super_method
        end
        method
      end

      # Runs the block, which calls `super` from the method `name` of `process`, and returns its result.
      #
      # When that method is reached again while the block runs, on the same fiber and in the same
      # process, after the method `name` that `process` defines itself was replaced, calls the one it
      # defined when this module was installed instead (see Process). A fork made in the child, such as
      # by an after-fork callback of a module prepended before this one, is passed on as usual.
      def self.pass_on(process, name, *)
        running = Thread.current[RUNNING] ||= {}
        pid     = ::Process.pid
        if running[name] == pid && (kept = replaced_own_method(process, name))
          return kept.bind_call(process, *)
        end

        previous      = running[name]
        running[name] = pid
        begin
          yield
        ensure
          running[name] = previous
        end
      end

      # Returns [UnboundMethod|nil] the method `name` that `process` defined itself when this module was
      # installed on it, once `process` defines another one; nil while it still defines that one, or
      # when this module was not installed through .prepend_to.
      def self.replaced_own_method(process, name)
        kept = @own_methods.dig(process, name)
        kept unless kept.nil? || own_method(process.singleton_class, name) == kept
      end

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
        child_pid = Process.pause_for_fork { Process.pass_on(self, :_fork) { super } }
        Process.forked(identity) if child_pid.zero?
        SemanticLogger.reopen if child_pid.zero? && SemanticLogger.reopen_on_fork?
        child_pid
      end

      # `Process.daemon` does not route through `_fork`, so reopen explicitly. Once
      # it returns, the caller is running as the daemon (child) process.
      #
      # It first records that the process is a daemon (see .daemon?), so that what it inherited, such
      # as the metrics recorded before it was started, is kept, whether or not it reopens.
      def daemon(*args)
        origin = Process.origin
        Process.pause_for_fork { Process.pass_on(self, :daemon, *args) { super } }.tap do
          Process.daemonized(origin)
          SemanticLogger.reopen if SemanticLogger.reopen_on_fork?
        end
      end
    end
  end
end
