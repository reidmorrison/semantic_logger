begin
  require "bunny"
rescue LoadError
  raise LoadError, 'Gem bunny is required for logging to RabbitMQ. Please add the gem "bunny" to your Gemfile.'
end

# Forward all log messages to RabbitMQ.
#
# Example:
#
#   SemanticLogger.add_appender(
#     appender: :rabbitmq,
#
#     # Name of the queue in RabbitMQ where to publish the logs, through the default exchange.
#     queue_name: 'semantic_logger',
#
#     # This host will be used for RabbitMQ connection.
#     # NOTE this is different than :host option which is used by the logger directly.
#     rabbitmq_host: '127.0.0.1',
#
#     # RabbitMQ credentials
#     username: 'my-username',
#     password: 'my-secret-pass',
#
#     # All other options accepted by Bunny.new call
#     vhost: 'production'
#   )
module SemanticLogger
  module Appender
    class Rabbitmq < SemanticLogger::Subscriber
      # Seconds to wait for the channel.close that Bunny passes to Channel#on_error, once publishing found the
      # channel closed without a reason: Bunny marks the channel closed before it calls on_error, on a thread
      # of its own.
      CLOSE_REASON_TIMEOUT = 0.1

      # How Bunny::ChannelAlreadyClosed names the channel error that RabbitMQ closed the channel with. Bunny
      # names it for every channel.close but those it passes to Channel#on_error instead.
      CLOSE_REASON_GIVEN = "closed due to a server-reported channel error".freeze

      # The errors raised when Bunny cannot connect to RabbitMQ, or open a channel, while RabbitMQ is down or too
      # busy to answer, which the appender reports as it is added, rather than raising. Bunny raises
      # TCPConnectionFailed when it cannot open the connection, whatever the reason, such as a name that does
      # not resolve. Once open, such as to a load balancer with no broker behind it, it raises the others when the
      # connection ends, or no answer arrives in time (Bunny::ClientTimeout is a Timeout::Error). With automatic
      # recovery off, a connection that ends raises EmptyResponseError or NetworkFailure, and with threaded: false,
      # NetworkErrorWrapper, which Bunny marks as private, though it raises it to its caller. A broker that is
      # shutting down can raise ConnectionForced.
      #
      # Any other error is raised, such as refused credentials, a vhost that does not exist, a TLS failure, or a file
      # that cannot be read. By default, Bunny keeps the NotAllowedError of a refused vhost to itself, and opening the
      # channel then raises a RuntimeError, since the connection is not open. RabbitMQ 3.1 and earlier only close
      # the connection when they refuse the credentials, which Bunny raises as a TCPConnectionFailed too.
      CONNECT_ERRORS = [
        Bunny::TCPConnectionFailed, Bunny::NetworkFailure, Bunny::ConnectionClosedError,
        Bunny::NetworkErrorWrapper, Bunny::ConnectionForced,
        AMQ::Protocol::EmptyResponseError, Timeout::Error, IOError,
        Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EPIPE, Errno::ETIMEDOUT
      ].freeze

      # Create RabbitMQ appender using Bunny gem
      #
      # Parameters:
      #
      #   queue_name: [String]
      #     Name of RabbitMQ queue where to stream logs to.
      #     This will be a queue bound to AMQP Default exchange
      #     Default: semantic_logger
      #
      #   queue_options: [Hash]
      #     Options to declare the queue with, as Bunny::Channel#queue takes them, such as
      #     `{arguments: {"x-queue-type" => "quorum"}}`. They must match those of a queue that exists, or
      #     RabbitMQ refuses every entry with PRECONDITION_FAILED. `passive: true` does not replace them, since Bunny
      #     leaves it out when it declares the queue again, once it has recovered the connection.
      #     The queue is durable unless they include `durable: false`, which RabbitMQ 4.3 and later refuse by default.
      #     Default: {durable: true}
      #
      #   level: [:trace | :debug | :info | :warn | :error | :fatal]
      #     Override the log level for this appender.
      #     Default: none (:trace), so it writes every entry that a logger emits; each logger
      #     filters by its own level.
      #
      #   formatter: [Object|Proc|Symbol|Hash]
      #     An instance of a class that implements #call, or a Proc to be used to format
      #     the output from this appender
      #     Default: :json
      #
      #   filter: [Regexp|Proc]
      #     RegExp: Only include log messages where the class name matches the supplied.
      #     regular expression. All other messages will be ignored.
      #     Proc: Only include log messages where the supplied Proc returns true
      #           The Proc must return true or false.
      #
      #   host: [String]
      #     Name of this host to appear in log messages.
      #     Default: SemanticLogger.host
      #
      #   application: [String]
      #     Name of this application to appear in log messages.
      #     Default: SemanticLogger.application
      #
      #   metrics: [Boolean]
      #     Also send metric-only entries to rabbitmq.
      #     Default: false
      #
      # RabbitMQ Parameters:
      #
      #   rabbitmq_host: [String]
      #     Host for AMQP connection. in Bunny this is called :host but here it has
      #     been remapped to avoid conflicting with SemanticLogger's :host param.
      #     Default: Bunny's default, 127.0.0.1
      #
      #   username: [String]
      #     Username for AMQP connection
      #     Default: Bunny's default, guest
      #
      #   password: [String]
      #     Password for AMQP connection
      #     Default: Bunny's default, guest
      #
      #   more parameters supported by Bunny: http://rubybunny.info/articles/connecting.html
      def initialize(queue_name: "semantic_logger", queue_options: nil, rabbitmq_host: nil,
                     level: nil, formatter: nil, filter: nil, application: nil, environment: nil,
                     host: nil, metrics: false, **args, &)
        @queue_name             = queue_name
        @queue_options          = {durable: true, **copy_options(queue_options || {})}
        @rabbitmq_args          = args.dup
        @rabbitmq_args[:host]   = rabbitmq_host
        @rabbitmq_args[:logger] = logger

        super(level: level, formatter: formatter, filter: filter, application: application,
              environment: environment, host: host, metrics: metrics, &)
        begin
          reopen
        rescue *CONNECT_ERRORS => e
          # Bunny itself reports each host and port that it cannot connect to, to the same logger.
          logger.warn("Could not connect to RabbitMQ: the next write connects", e)
        end
      end

      # Connects to RabbitMQ again, with a new channel, and then closes the connection it replaces, with
      # its channel, such as after a log rotation. The next entry is published on the new channel. When
      # connecting fails, it raises, and the appender keeps the connection and channel it has.
      #
      # After a fork, the child first forgets the connection and channel it inherited, without closing
      # them: they belong to the parent. Closing them would send RabbitMQ a channel.close and a
      # connection.close on the parent's connection, which ends it for the parent too, and publishing on
      # the parent's channel would put the child's frames on it, between the parent's. Ruby closes the
      # child's copy of the socket when it collects it, which leaves the parent's open. When connecting
      # fails in the child, the appender has no channel, and connects before it publishes the next entry
      # (see #queue).
      def reopen
        forget_inherited
        replaced = @connection
        connect
        close_unused(replaced, "that a reopen replaced")
      end

      # Closes the connection, which closes its channel, and forgets them, and the queue on that channel,
      # even when closing raises, so that the next entry connects again (see #queue). Only the connection
      # is closed: Bunny's Session#close closes each channel that is still open, while Channel#close
      # raises Bunny::ChannelAlreadyClosed for one that RabbitMQ closed, such as after it restarted.
      #
      # In a forked child that has not reopened, such as one that removes the appender before its reopen
      # has run, it forgets the connection and channel it inherited instead, without closing them, since
      # they belong to the parent (see #reopen).
      def close
        forget_inherited
        @connection&.close
      ensure
        @queue      = nil
        @channel    = nil
        @connection = nil
        super
      end

      # Publishes the formatted entry. Bunny raises Bunny::ChannelAlreadyClosed or Bunny::ConnectionClosedError
      # before it sends anything, so the entry can be published once more, without publishing it twice, when
      # #restore_publishing can restore what it needs: a new channel, when RabbitMQ has closed the appender's
      # channel while the connection is still open, or a new connection, when Bunny will not recover the one it
      # has. Otherwise, such as while Bunny recovers the connection from a network failure, it raises, and the
      # entry is written again after a back-off.
      def log(log)
        message = format_log(log)
        begin
          had_channel = @channel
          return queue.publish(message)
        rescue Bunny::ChannelAlreadyClosed, Bunny::ConnectionClosedError => e
          # Raised while connecting, when the appender had no channel: raised as it is, without connecting
          # again at once, so that the next entry, after any back-off, connects again.
          raise unless had_channel && restore_publishing(e)
        end

        # Outside the rescue, so that an error it raises does not have the error that was recovered from as its cause.
        queue.publish(message)
      end

      def flush
        # NOOP
      end

      # Use JSON Formatter by default.
      def default_formatter
        SemanticLogger::Formatters::Json.new
      end

      # Returns [Bunny::Queue] the queue to publish to, on the appender's channel. Connects first when the
      # appender has no channel: after #close, when connecting failed as it was added, or reopened after a fork,
      # or once it forgot a connection that Bunny will not recover (see #restore_publishing).
      def queue
        @queue ||= declare_queue(@channel || connect)
      end

      # Only the queue name: the connection options hold the password. See Subscriber#inspect.
      def inspect_details
        "queue_name=#{@queue_name.inspect}"
      end

      private

      # Returns [Bunny::Queue] the queue, after declaring it on the given channel, which is the appender's.
      #
      # RabbitMQ closes the channel when it refuses to declare the queue, such as one that exists with other
      # options. Forgets the queue that receives that channel's close, so that when the next entry replaces the
      # channel, its close is not reported as though the entries were then published (see #restore_publishing).
      #
      # Does not replace the channel here: Bunny raises the error before its reader thread has finished closing
      # the channel, for which it needs the lock that Session#create_channel holds while it waits for that thread
      # to read RabbitMQ's answer.
      def declare_queue(channel)
        channel.queue(@queue_name, copy_options(@queue_options))
      rescue Bunny::ChannelLevelException
        @channel_closes = nil
        raise
      end

      # Returns [Bunny::Channel] a new channel, on a new connection to RabbitMQ, after making them the
      # appender's, in place of the connection, channel, and queue it had. Records the process that built
      # them, which owns their connection (see #reopen). When connecting raises, the appender keeps what
      # it had.
      def connect
        connection      = Bunny.new(@rabbitmq_args)
        channel, closes = start_connection(connection)
        @connection     = connection
        @channel        = channel
        @channel_closes = closes
        @queue          = nil
        @pid            = ::Process.pid
        channel
      end

      # Starts the given new connection, and returns its first channel, as #create_channel does, with Bunny's
      # recovery from network failures off until that channel is open. When Bunny fails to write before then, such
      # as to a load balancer with no broker behind it that resets the connection, it otherwise recovers on the
      # calling thread, where it tries again for as long as RabbitMQ is down (with no recovery_attempts), so that
      # the application could not start. It now raises instead. With several hosts, Bunny then does not try the next
      # one, as it still does for one that it cannot connect to. The next write builds a new connection, for which
      # Bunny puts the hosts in a random order by default.
      #
      # Bunny never recovers a connection that was lost meanwhile, so raises a NetworkFailure when it is not open
      # once its recovery is on again. Closes its socket first, which Bunny leaves open when RabbitMQ closed the
      # connection: closing the connection would otherwise first close its channel, and wait for an answer that
      # nothing reads any more.
      #
      # When it raises, such as when RabbitMQ refuses the credentials, closes the connection first (see #abandon).
      def start_connection(connection)
        recoverable                       = connection.recoverable_exceptions
        connection.recoverable_exceptions = []
        connection.start
        opened                            = create_channel(connection)
        connection.recoverable_exceptions = recoverable
        return opened if connection.open?

        connection.transport.close
        raise(Bunny::NetworkFailure.new("The connection was lost as it was opened", nil))
      rescue StandardError
        abandon(connection)
        raise
      end

      # Closes a connection that could not be started, or on which a channel could not be opened, since its reader
      # and heartbeat threads would otherwise keep it open, and recovering, unused:
      # - Turns off Bunny's recovery first. A connection that was lost would otherwise connect again, since Bunny
      #   also recovers from the ShutdownSignal with which it stops the thread that recovers it.
      # - Does not wait for RabbitMQ to answer connection.close. When no answer arrives, Bunny raises before it
      #   stops its threads and closes the socket. While the socket is open, it still waits for each channel that is
      #   open to close.
      # - When closing it raises all the same, such as after a failed TLS handshake, closes its socket, and then
      #   closes it again, which now only stops its threads.
      #
      # An established connection that was lost as the channel was opened can still leave a heartbeat thread, which
      # ends at its next write, and Ruby can report on $stderr that its reader thread ended with ShutdownSignal. With
      # several hosts, Bunny can also be recovering it on two threads, and only stops one, so that it can connect
      # again. Bunny has no public API to prevent these.
      #
      # Reports an error closing it, rather than raising it, since the caller raises the error that it could not be
      # used for.
      def abandon(connection)
        connection.recoverable_exceptions = []
        begin
          connection.close(false)
        rescue StandardError
          connection.transport.close
          connection.close(false)
        end
      rescue StandardError => e
        logger.warn("Could not close the RabbitMQ connection that could not be used", e)
      end

      # Returns [Array(Bunny::Channel, Thread::Queue)] a new channel on the given connection, which has
      # started, and the queue that receives the channel.close with which RabbitMQ closes that channel, when
      # Bunny passes it to Channel#on_error, such as for a message larger than its max_message_size. Bunny calls
      # on_error on a thread of its own, after it has marked the channel closed, so the close can arrive after
      # the channel was replaced: each channel has its own queue, so that it is never reported for another.
      #
      # When it raises, such as Bunny::ClientTimeout from a broker too busy to answer, the caller closes the
      # connection (see #abandon).
      def create_channel(connection)
        channel = connection.create_channel
        closes  = Thread::Queue.new
        channel.on_error { |_channel, close| closes << close }
        [channel, closes]
      end

      # Closes a connection that the appender does not publish on, which closes its channel. Reports an
      # error to the internal logger, with the given description of the connection, rather than raising it:
      # after a reopen, the appender already publishes on the new connection.
      def close_unused(connection, description)
        connection&.close
      rescue StandardError => e
        logger.warn("Could not close the RabbitMQ connection #{description}", e)
      end

      # Returns [true|false] whether the entry that raised the given Bunny::ChannelAlreadyClosed or
      # Bunny::ConnectionClosedError can be published again, on a new channel, or on a new connection.
      #
      # When RabbitMQ has closed the appender's channel while the connection is still open, such as for an
      # entry larger than its max_message_size, which RabbitMQ refuses with PRECONDITION_FAILED by closing the
      # channel, opens a new channel on that connection, and reports the close to the internal logger, except when
      # RabbitMQ closed it as it refused to declare the queue, which #declare_queue has already raised.
      # RabbitMQ closes the channel after Bunny has published the entry that it refuses, without answering the
      # publish, so that entry was not raised, and cannot be told apart from the others: it is lost (see
      # #report_closed_channel). The entry being published is not at fault, and is published on the new
      # channel.
      #
      # While the connection is not open, leaves it to Bunny, and returns false, when Bunny can still recover
      # it: Bunny closes every channel while it recovers the connection from a network failure, and opens them
      # again once it has reconnected. Otherwise forgets it, so that the entry is published on a new
      # connection (see #forget_abandoned_connection).
      #
      # Bunny marks the connection open again before it reopens its channels, and a closed channel looks the
      # same through Bunny's public API whether RabbitMQ closed it or the network failed, so an entry published
      # in that short gap replaces a channel that Bunny is about to reopen: the appender then reports a close,
      # and the channel it replaced stays open, unused, until the connection is closed. That is left as it is,
      # rather than reaching into Bunny's private channel registry.
      #
      # When opening the channel raises, the connection was closed (see #open_channel), and is forgotten,
      # so that the next entry connects again (see #queue).
      #
      # In a forked child, it forgets the connection and channel it inherited instead, without opening a channel
      # on the parent's connection, and the caller connects again (see #reopen).
      def restore_publishing(error)
        forget_inherited
        return true unless @channel
        return forget_abandoned_connection unless @connection.open?
        # The connection was recovered after publishing raised: the entry is written again after a back-off.
        return false unless error.is_a?(Bunny::ChannelAlreadyClosed)

        closes   = @channel_closes
        @queue   = nil
        @channel = nil
        # Without it, declaring the queue already raised why RabbitMQ closed the channel (see #declare_queue).
        report_closed_channel(channel_close(closes, error), error) if closes
        open_channel
        true
      end

      # Returns [AMQ::Protocol::Channel::Close|nil] the channel.close that Bunny passed to Channel#on_error for
      # the closed channel whose queue is given, when it is there. Waits up to CLOSE_REASON_TIMEOUT for it only
      # when the given Bunny::ChannelAlreadyClosed does not name a reason: for the closes that Bunny passes to
      # on_error (message_too_large, unknown_delivery_tag, delivery_ack_timeout). For every other channel.close,
      # Bunny names the reason in the error, and calls no on_error. So that wait costs up to 0.1 seconds, on
      # the thread that logs, once per such close, and when the channel was closed without a reason, such as
      # by Channel#close. Bunny marks the channel closed, answers RabbitMQ, and only then records the reason
      # it names in the error, so an entry published during that one write gets an error without the reason:
      # the appender then waits the 0.1 seconds, and reports the close without the reason.
      def channel_close(closes, error)
        return closes.pop(timeout: 0) if error.message.include?(CLOSE_REASON_GIVEN)

        closes.pop(timeout: CLOSE_REASON_TIMEOUT)
      end

      # Reports to the internal logger that RabbitMQ closed the channel, with the channel.close that Bunny
      # passed on (see #create_channel), when it arrived, and otherwise the Bunny::ChannelAlreadyClosed that
      # publishing raised. Only a close for a message larger than RabbitMQ's max_message_size says that an
      # entry was refused.
      def report_closed_channel(close, error)
        if close.respond_to?(:message_too_large?) && close.message_too_large?
          logger.warn("RabbitMQ refused an entry and closed the channel, so that entry was not written, and " \
                      "the next entries are published on a new channel. Reason: #{close.reply_text}")
        else
          logger.warn("RabbitMQ closed the channel, so the entries are published on a new one. " \
                      "Reason: #{close ? close.reply_text : error.message}")
        end
      end

      # Returns [true|false] whether it closed and forgot the appender's connection, which is not open, with
      # its channel and queue, so that the entry is published on a new connection (see #queue). It does so
      # once Bunny will not recover the connection (see #abandoned?), and leaves it to Bunny otherwise.
      def forget_abandoned_connection
        return false unless abandoned?(@connection)

        close_unused(@connection, "that Bunny will not recover")
        @connection = nil
        @channel    = nil
        @queue      = nil
        true
      end

      # Returns [true|false] whether Bunny will not recover the given connection, which is not open, as told
      # through Bunny's public API:
      # - It is closed (Bunny::Session#closed?), such as once Bunny ran out of recovery attempts.
      # - Its status is still :open, its transport being closed (Session#open? is false), and automatic
      #   recovery is off (Session#automatically_recover?): after a network failure, Bunny leaves it so.
      #   A connection.close from RabbitMQ is recovered all the same, unless recover_from_connection_close is
      #   false; Bunny then leaves it so too. When it does recover one, it passes through that state for an
      #   instant first: an entry published in that instant closes the connection, which then stays unused.
      #
      # While Bunny recovers a connection, its status is :disconnected. With automatic recovery on, Bunny only
      # passes through status :open with a closed transport, for an instant before it starts recovering, so
      # that state is not taken as abandoned. The connections that Bunny does not recover in that case, with
      # recover_from_connection_close: false, are left as they are, as are those that keep status
      # :disconnected after an exception that Bunny is configured not to recover from (recoverable_exceptions);
      # the appender connects again once it is reopened (SemanticLogger.reopen). Bunny's flag for
      # recover_from_connection_close is private.
      def abandoned?(connection)
        connection.closed? || (connection.status == :open && !connection.automatically_recover?)
      end

      # Opens a new channel on the appender's connection, which it publishes on next. When that raises, closes the
      # connection (see #abandon), and forgets it. Leaves Bunny's recovery on until then, since it may already be
      # recovering the connection.
      def open_channel
        @channel, @channel_closes = create_channel(@connection)
      rescue StandardError
        abandon(@connection)
        @connection = nil
        raise
      end

      # In a child process, forgets the connection and channel built in the parent before a fork, and the
      # queue on that channel. See #reopen.
      def forget_inherited
        return if @pid == ::Process.pid

        @connection = nil
        @channel    = nil
        @queue      = nil
      end
    end
  end
end
