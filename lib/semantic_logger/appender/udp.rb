require "socket"
require "semantic_logger/appender/udp_endpoint"
module SemanticLogger
  module Appender
    # UDP log appender.
    #
    # Write log messages to UDP.
    # By default messages are in JSON format.
    #
    # Example:
    #   SemanticLogger.add_appender(
    #     appender: :udp,
    #     server:   'server:3300'
    #   )
    class Udp < SemanticLogger::Subscriber
      attr_accessor :server, :udp_flags
      attr_reader :socket

      # Create UDP log appender.
      #
      # When it cannot connect, such as while the server's host name does not resolve, reports that to the
      # internal logger rather than raising, and the next write connects. Raises ArgumentError for a
      # server that is not "host:port".
      #
      #   server: [String]
      #     The server to write UDP messages to, as "host:port", such as "localhost:8088", with an IPv6
      #     address in brackets, as a URL writes it, such as "[::1]:8088". A host name is sent to over
      #     IPv4 when it has an IPv4 address, and otherwise, or when it cannot connect over IPv4, over IPv6.
      #
      #   udp_flags: [Integer]
      #     Should be a bitwise OR of Socket::MSG_* constants.
      #     Default: 0
      #
      # Common Appender Parameters:
      #   application: [String]
      #     Name of this application to appear in log messages.
      #     Default: SemanticLogger.application
      #
      #   host: [String]
      #     Name of this host to appear in log messages.
      #     Default: SemanticLogger.host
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
      #   metrics: [Boolean]
      #     Also send metric-only entries over udp.
      #     Default: false
      #
      # Limitations:
      # * UDP packet size is limited by the connected network and any routers etc
      #   that the message has to traverse. See https://en.wikipedia.org/wiki/Maximum_transmission_unit
      #
      # Example:
      #   SemanticLogger.add_appender(
      #     appender: :udp,
      #     server:   'server:3300'
      #   )
      def initialize(server:, udp_flags: 0, **args, &)
        @server    = server
        @udp_flags = udp_flags

        super(**args, &)
        begin
          reopen
        rescue SocketError, SystemCallError => e
          logger.warn("Could not connect to #{server.inspect}: the next write connects", e)
        end
      end

      # Reopens the handles to its resources, such as after a fork (which SemanticLogger.reopen does automatically) or
      # a log rotation.
      #
      # Connects a new socket to the server before closing the one it replaces. When it cannot, it
      # raises, keeping the socket it has: ArgumentError for a server that is not "host:port", or
      # the error from resolving or connecting, such as SocketError for a host name that does not resolve.
      # An error closing the socket it replaced is reported to the internal logger as a warning, since the
      # reopen itself worked.
      def reopen
        socket     = connected_socket
        old_socket = @socket
        @socket    = socket
        close_socket(old_socket, replaced: true)
      end

      # Write the log using the specified protocol and server. Opens a new socket, connected to the server, first
      # when the appender has none, after #close, or when it could not connect as it was added.
      def log(log)
        (@socket ||= connected_socket).send(format_log(log), udp_flags)
        true
      end

      # Flush is called by the semantic_logger during shutdown. Does nothing after #close, which left no socket.
      def flush
        @socket&.flush
      end

      # Closes the socket, such as when the appender is removed, and forgets it, so that the next write opens a new
      # one. An error closing it is reported to the internal logger as a warning, rather than raised.
      #
      # In a forked child, the socket is the child's own copy of the parent's, so closing it leaves the parent's open.
      def close
        socket  = @socket
        @socket = nil
        close_socket(socket)
      ensure
        super
      end

      # A log message too large for a datagram (Errno::EMSGSIZE) cannot be sent by retrying.
      def message_error?(exception)
        exception.is_a?(Errno::EMSGSIZE) || super
      end

      # See Subscriber#inspect.
      def inspect_details
        "server=#{server.inspect}"
      end

      private

      # Closes the given socket, if any: the one that a reopen replaced, when replaced: is true. An error closing
      # it is reported to the internal logger as a warning, rather than raised.
      def close_socket(socket, replaced: false)
        socket&.close
      rescue StandardError => e
        logger.warn("Could not close the socket to the UDP server#{' that a reopen replaced' if replaced}", e)
      end

      # Returns [UDPSocket] a new socket, connected to the server (see UdpEndpoint#connect). Raises ArgumentError for a
      # server that is not "host:port", or the error from resolving or connecting.
      def connected_socket
        UdpEndpoint.new(server).connect
      end

      # Returns [SemanticLogger::Formatters::Json] formatter default for this Appender
      def default_formatter
        SemanticLogger::Formatters::Json.new
      end
    end
  end
end
