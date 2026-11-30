require "socket"

# A server on 127.0.0.1 that opens each AMQP connection as RabbitMQ does, and then opens no channel on it, for the
# tests of what the RabbitMQ appender leaves open once it could not open a channel. It leaves the client's
# channel.open without an answer, or with drop: true closes the connection when it receives it.
class RabbitmqServer
  attr_reader :port

  def initialize(drop: false)
    @drop     = drop
    @server   = TCPServer.new("127.0.0.1", 0)
    @port     = @server.addr[1]
    @accepted = Thread::Queue.new
    @threads  = Thread::Queue.new
    @thread   = Thread.new { accept_connections }
  end

  # Returns [Integer] the number of connections accepted so far.
  def accepted = @accepted.size

  def close
    @thread.kill.join
    @server.close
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
    write(socket, [10, 30, 2047, 131_072, 0].pack("nnnNn")) # connection.tune, without heartbeats
    2.times { read(socket) } # connection.tune-ok and connection.open
    write(socket, [10, 41, 0].pack("nnC")) # connection.open-ok
    read(socket) # channel.open
    socket.close if @drop
  rescue IOError, SystemCallError, NoMethodError
    # The client ended the connection, so that #read found no frame.
    nil
  end

  # Writes a method frame, on channel 0.
  def write(socket, payload)
    socket.write([1, 0, payload.bytesize, payload, 0xCE].pack("CnNa*C"))
  end

  # Reads a frame, with its end marker.
  def read(socket)
    _type, _channel, size = socket.read(7).unpack("CnN")
    socket.read(size + 1)
  end
end
