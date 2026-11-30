require "socket"

# A server on 127.0.0.1 that opens each AMQP connection as RabbitMQ does, for the tests of what the RabbitMQ appender
# does when a connection is lost, or is not answered, around its first channel. It opens no channel: it leaves the
# client's channel.open without an answer, or closes the connection when it receives it with drop: :close, or resets
# it with drop: :reset. With drop: :opened, it opens the channel, and then closes the connection. With a heartbeat:
# in seconds, it asks the client for heartbeats, which it does not read.
class RabbitmqServer
  attr_reader :port

  def initialize(drop: nil, heartbeat: 0)
    @drop      = drop
    @heartbeat = heartbeat
    @server   = TCPServer.new("127.0.0.1", 0)
    @port     = @server.addr[1]
    @accepted = Thread::Queue.new
    @threads  = Thread::Queue.new
    @thread   = Thread.new { accept_connections }
  end

  # Accepts no more connections, as when RabbitMQ goes down.
  def stop_accepting
    @thread.kill.join
    @server.close
  end

  # Returns [Integer] the number of connections accepted so far.
  def accepted = @accepted.size

  def close
    stop_accepting
    @threads.pop.kill.join until @threads.empty?
    @accepted.pop.close until @accepted.empty?
  end

  private

  def accept_connections
    loop do
      socket = @server.accept
      @accepted << socket
      @threads << Thread.new(socket) { |accepted| serve(accepted) }
    end
  end

  def serve(socket)
    socket.read(8) # The protocol header.
    write(socket, [10, 10, 0, 9, 0, 5, "PLAIN", 5, "en_US"].pack("nnCCNNa*Na*")) # connection.start
    read(socket) # connection.start-ok
    write(socket, [10, 30, 2047, 131_072, @heartbeat].pack("nnnNn")) # connection.tune
    2.times { read(socket) } # connection.tune-ok and connection.open
    write(socket, [10, 41, 0].pack("nnC")) # connection.open-ok
    read(socket) # channel.open
    write(socket, [20, 11, 0].pack("nnN"), channel: 1) if @drop == :opened # channel.open-ok
    # Closes it with a reset, rather than once what was sent has arrived.
    socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii")) if @drop == :reset
    socket.close if @drop
  rescue IOError, SystemCallError, NoMethodError
    # The client ended the connection, so that #read found no frame.
    nil
  end

  # Writes a method frame, on the given channel.
  def write(socket, payload, channel: 0)
    socket.write([1, channel, payload.bytesize, payload, 0xCE].pack("CnNa*C"))
  end

  # Reads a frame, with its end marker.
  def read(socket)
    _type, _channel, size = socket.read(7).unpack("CnN")
    socket.read(size + 1)
  end
end
