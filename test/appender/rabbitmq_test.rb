require_relative "../test_helper"
require_relative "fake_bunny"
require_relative "../forked_child_helper"
require_relative "../tls_server"
require_relative "../rabbitmq_server"

module Appender
  class RabbitmqTest < Minitest::Test
    describe SemanticLogger::Appender::Rabbitmq do
      after do
        @appender&.close
      end

      it "does not show the password in #inspect" do
        Bunny.stub(:new, ->(*args) { FakeBunny.new(args) }) do
          @appender = SemanticLogger::Appender::Rabbitmq.new(
            queue_name: "test_queue", rabbitmq_host: "localhost", username: "the-username", password: "the-password",
            metrics:    true
          )
        end

        refute_includes @appender.inspect, "the-password"
        assert_includes @appender.inspect, %( queue_name="test_queue">)
      end

      describe "metrics:" do
        let(:metric_only) do
          log        = SemanticLogger::Log.new("Test", :info)
          log.metric = "users/signup"
          log
        end

        it "leaves metric-only entries out by default, without a warning" do
          Bunny.stub(:new, ->(*args) { FakeBunny.new(args) }) do
            @appender = refute_deprecated do
              SemanticLogger::Appender::Rabbitmq.new(queue_name: "test_queue", rabbitmq_host: "localhost")
            end
          end

          refute @appender.should_log?(metric_only)
        end

        it "sends metric-only entries with metrics: true" do
          Bunny.stub(:new, ->(*args) { FakeBunny.new(args) }) do
            @appender = SemanticLogger::Appender::Rabbitmq.new(queue_name: "test_queue", rabbitmq_host: "localhost",
                                                               metrics: true)
          end

          assert @appender.should_log?(metric_only)
        end
      end

      # Once the TLS handshake succeeds, Bunny writes the server's certificate through Logger#add.
      it "takes Bunny's reports of a TLS connection that it opened" do
        server          = TlsServer.new
        internal_logger = SemanticLogger::Test::CaptureLogEvents.new
        SemanticLogger::Processor.stub(:logger, internal_logger) do
          @appender = SemanticLogger::Appender::Rabbitmq.new(
            rabbitmq_host: "127.0.0.1", port: server.port, tls: true, verify_peer: false,
            tls_silence_warnings: true, read_timeout: 0.5
          )
        rescue Timeout::Error
          # The server does not answer as RabbitMQ does.
          nil
        end

        assert(internal_logger.events.any? { |event| event.message.to_s.include?("Peer's leaf certificate") })
      ensure
        server&.close
      end

      describe "queue_options:" do
        # Returns [Array<Hash>] the options that the queue is declared with as two entries are written, with the
        # connection closed between them, so that it is declared twice.
        def declared_with(**options)
          bunnies = []
          new     = lambda do |*args|
            bunnies << FakeBunny.new(args)
            bunnies.last
          end
          Bunny.stub(:new, new) do
            @appender = SemanticLogger::Appender::Rabbitmq.new(rabbitmq_host: "localhost", **options)
            @appender.info("one")
            @appender.close
            @appender.info("two")
          end

          refute bunnies.any? { |bunny| bunny.args.first.key?(:queue_options) }, "Bunny.new was given queue_options:"
          bunnies.flat_map(&:queue_options)
        end

        it "declares a durable queue by default, which RabbitMQ 4.3 and later require" do
          assert_equal [{durable: true}, {durable: true}], declared_with
        end

        it "declares a queue that is not durable with durable: false" do
          assert_equal [{durable: false}, {durable: false}], declared_with(queue_options: {durable: false})
        end

        it "keeps the queue durable when it is given only other options" do
          options = {arguments: {"x-queue-type" => "quorum"}}

          assert_equal [options.merge(durable: true)] * 2, declared_with(queue_options: options)
        end

        it "takes nil as no options" do
          assert_equal [{durable: true}, {durable: true}], declared_with(queue_options: nil)
        end

        it "keeps its own copy of the options it was given" do
          options   = {arguments: {"x-queue-type" => "quorum"}}
          bunny     = FakeBunny.new({})
          @appender = Bunny.stub(:new, bunny) { SemanticLogger::Appender::Rabbitmq.new(queue_options: options) }
          options[:arguments]["x-max-length"] = 1
          @appender.info("one")

          assert_equal [{durable: true, arguments: {"x-queue-type" => "quorum"}}], bunny.queue_options
        end

        it "raises the same error for each entry while RabbitMQ refuses the queue, then publishes" do
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          bunny           = FakeBunny.new({})
          log             = SemanticLogger::Log.new("Test", :info)
          log.message     = "entry"
          connections     = 0
          SemanticLogger::Processor.stub(:logger, internal_logger) do
            Bunny.stub(:new, ->(*) { (connections += 1) && bunny }) do
              @appender           = SemanticLogger::Appender::Rabbitmq.new
              bunny.refuse_queues = true

              3.times { assert_nil assert_raises(Bunny::PreconditionFailed) { @appender.log(log) }.cause }
              bunny.refuse_queues = false
              @appender.log(log)
            end
          end

          assert_empty internal_logger.events.map(&:message)
          assert_equal 4, bunny.channels.size, "it should open a channel only for each entry after the first"
          assert_equal 1, connections
          assert_equal 1, bunny.published.size
          assert_equal(1, bunny.channels.count { |channel| !channel.closed? })
        end

        it "does not let Bunny change the options it was given" do
          options = {arguments: {"x-queue-type" => "quorum"}.freeze}.freeze
          given   = declared_with(queue_options: options)
          given.first[:arguments]["x-max-length"] = 1

          refute given.last[:arguments].key?("x-max-length")
          assert_equal({"x-queue-type" => "quorum"}, options[:arguments])
        end
      end

      it "sends log messages in JSON format" do
        bunny = nil
        Bunny.stub(:new, ->(*args) { bunny = FakeBunny.new(args) }) do
          @appender = SemanticLogger::Appender::Rabbitmq.new(
            queue_name:    "test_queue",
            rabbitmq_host: "localhost",
            username:      "the-username",
            password:      "the-password",
            metrics:       true
          )

          bunny_args = bunny.args.first

          assert_equal "localhost", bunny_args[:host]
          assert_equal "the-username", bunny_args[:username]
          assert_equal "the-password", bunny_args[:password]

          message = "AppenderRabbitmqTest log message"
          @appender.info(message)
          @appender.flush

          assert_equal "test_queue", bunny.published.first[:queue]
          h = JSON.parse(bunny.published.first[:message])

          assert_equal "info", h["level"]
          assert_equal message, h["message"]
          assert_equal "SemanticLogger::Appender::Rabbitmq", h["name"]
          assert_equal $$, h["pid"]
        end
      end

      describe "#reopen" do
        include ForkedChildHelper

        # The connections that the appender built, in that order.
        let(:bunnies) { [] }
        let(:new_bunny) do
          lambda do |*args|
            bunny = FakeBunny.new(args)
            bunny.refuse_connections if @refused
            bunny.time_out_channels if @channels_time_out
            bunny.drop_on_channel_open if @dropping
            bunny.lose_once_channel_opened if @losing
            bunnies << bunny
            bunny
          end
        end

        # Returns what the block returns, given an appender whose connections, including those it builds while
        # the block runs, are FakeBunny connections added to bunnies.
        def with_appender(**options)
          Bunny.stub(:new, new_bunny) do
            @appender = SemanticLogger::Appender::Rabbitmq.new(
              queue_name: "test_queue", rabbitmq_host: "localhost",
              formatter: ->(log, _logger) { log.message }, **options
            )
            yield(@appender)
          end
        end

        # Runs the block while the appender waits up to the given seconds for the reason a channel was closed.
        def with_close_reason_timeout(seconds)
          klass    = SemanticLogger::Appender::Rabbitmq
          original = klass::CLOSE_REASON_TIMEOUT
          klass.send(:remove_const, :CLOSE_REASON_TIMEOUT)
          klass.const_set(:CLOSE_REASON_TIMEOUT, seconds)
          yield
        ensure
          klass.send(:remove_const, :CLOSE_REASON_TIMEOUT)
          klass.const_set(:CLOSE_REASON_TIMEOUT, original)
        end

        # Runs the block while the connections that the appender builds refuse to connect, as when RabbitMQ cannot
        # be reached.
        def while_refused
          @refused = true
          yield
        ensure
          @refused = false
        end

        # Runs the block while the connections that the appender builds start, but time out creating a channel, as
        # when RabbitMQ is overloaded.
        def while_channels_time_out
          @channels_time_out = true
          yield
        ensure
          @channels_time_out = false
        end

        def log_with(message)
          log         = SemanticLogger::Log.new("Test", :info)
          log.message = message
          log
        end

        # Returns [String] JSON with the messages published on each connection, and whether each one was closed.
        def connections_json
          JSON.generate(
            published: bunnies.map { |bunny| bunny.published.map { |published| published[:message] } },
            closed:    bunnies.map(&:closed?)
          )
        end

        it "publishes on a new channel, and closes the connection it replaced" do
          output = with_appender do |appender|
            appender.log(log_with("one"))
            appender.reopen
            appender.log(log_with("two"))
            connections_json
          end

          assert_equal({"published" => [["one"], ["two"]], "closed" => [true, false]}, JSON.parse(output))
        end

        it "reports an error closing the connection it replaced, rather than raising it" do
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          output          = with_appender do |appender|
            appender.logger = internal_logger
            bunnies.first.stub(:close, -> { raise Bunny::ClientTimeout }) { appender.reopen }
            appender.log(log_with("two"))
            connections_json
          end

          assert_equal({"published" => [[], ["two"]], "closed" => [false, false]}, JSON.parse(output))
          report = internal_logger.events.last

          assert_equal :warn, report.level
          assert_equal "Could not close the RabbitMQ connection that a reopen replaced", report.message
          assert_instance_of Bunny::ClientTimeout, report.exception
        end

        it "closes a connection that started when creating its channel raises, and keeps the one it has" do
          output = with_appender do |appender|
            appender.log(log_with("one"))

            while_channels_time_out do
              assert_raises(Bunny::ClientTimeout) { appender.reopen }
            end
            appender.log(log_with("two"))
            connections_json
          end

          assert_equal({"published" => [%w[one two], []], "closed" => [false, true]}, JSON.parse(output))
        end

        it "raises the error creating the channel when closing that connection raises too" do
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          with_appender do |appender|
            appender.logger = internal_logger
            FakeBunny.stub_any_instance(:close, ->(*) { raise Bunny::ClientTimeout, "closing" }) do
              while_channels_time_out do
                error = assert_raises(Bunny::ClientTimeout) { appender.reopen }

                refute_equal "closing", error.message
              end
            end
          end
          report = internal_logger.events.last

          assert_equal "Could not close the RabbitMQ connection that could not be used", report.message
          assert_equal "closing", report.exception.message
        end

        it "closes its connection, and connects again to publish, once RabbitMQ has closed its channel" do
          output = with_appender do |appender|
            appender.log(log_with("one"))
            bunnies.first.channels.first.close
            appender.close
            appender.log(log_with("two"))
            connections_json
          end

          assert_equal({"published" => [["one"], ["two"]], "closed" => [true, false]}, JSON.parse(output))
        end

        it "raises, without connecting again at once, when connecting to publish fails" do
          with_appender do |appender|
            appender.close
            built     = bunnies.size
            @dropping = true
            assert_raises(Bunny::ConnectionClosedError) { appender.log(log_with("one")) }

            assert_equal built + 1, bunnies.size, "it should connect once, not again at once"
          end
        end

        it "keeps its connection and channel when it cannot connect" do
          output = with_appender do |appender|
            appender.log(log_with("one"))

            while_refused do
              assert_raises(Bunny::TCPConnectionFailedForAllHosts) { appender.reopen }
            end
            appender.log(log_with("two"))
            appender.close
            connections_json
          end

          assert_equal({"published" => [%w[one two], []], "closed" => [true, true]}, JSON.parse(output))
        end

        # What Bunny raises while RabbitMQ is down, or a load balancer has no broker behind it.
        {
          "a refused connection or unknown host" => -> { Bunny::TCPConnectionFailedForAllHosts.new },
          "a connection reset as it is opened"   => -> { Errno::ECONNRESET.new },
          "a connection closed as it is opened"  => -> { EOFError.new },
          "a broker that does not answer"        => -> { Timeout::Error.new("IO timeout when reading 7 bytes") },
          "a network failure without recovery"   => -> { Bunny::NetworkFailure.new("failed", IOError.new) }
        }.each_pair do |description, error|
          it "reports #{description} as it is added, rather than raising it, then connects to publish" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            raised          = error.call
            SemanticLogger::Processor.stub(:logger, internal_logger) do
              FakeBunny.stub_any_instance(:start, -> { raise raised }) { with_appender { nil } }
            end
            report = internal_logger.events.last

            assert_equal :warn, report.level
            assert_equal "Could not connect to RabbitMQ: the next write connects", report.message
            assert_same raised, report.exception

            Bunny.stub(:new, new_bunny) { @appender.log(log_with("after")) }

            assert_equal(["after"], bunnies.last.published.map { |published| published[:message] })
          end
        end

        # A real connection, since with automatic recovery off, Bunny raises another error when it ends.
        [true, false].each do |recover|
          it "reports a server that closes each connection, with automatically_recover: #{recover}" do
            server          = TCPServer.new("127.0.0.1", 0)
            closer          = Thread.new { loop { server.accept.close } }
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            SemanticLogger::Processor.stub(:logger, internal_logger) do
              @appender = SemanticLogger::Appender::Rabbitmq.new(
                rabbitmq_host: "127.0.0.1", port: server.addr[1], automatically_recover: recover
              )
            end

            assert_equal "Could not connect to RabbitMQ: the next write connects", internal_logger.events.last.message
          ensure
            closer&.kill
            closer&.join
            server&.close
          end
        end

        # Bunny otherwise recovers on the calling thread, for as long as RabbitMQ is down.
        [{}, {threaded: false}, {automatically_recover: false}, {write_timeout: 2}].each do |options|
          it "reports, without waiting, a connection reset before Bunny first writes to it, with #{options}" do
            server = TCPServer.new("127.0.0.1", 0)
            reset  = Thread.new do
              loop do
                connection = server.accept
                connection.setsockopt(Socket::SOL_SOCKET, Socket::SO_LINGER, [1, 0].pack("ii"))
                connection.close
              end
            end
            preamble        = Bunny::Session.instance_method(:send_preamble)
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            new             = Bunny.method(:new)
            # Waits for the reset to arrive before Bunny writes.
            late            = lambda do |*args|
              new.call(*args).tap do |session|
                session.define_singleton_method(:send_preamble) do
                  sleep(0.05)
                  preamble.bind_call(self)
                end
              end
            end
            Timeout.timeout(10) do
              SemanticLogger::Processor.stub(:logger, internal_logger) do
                Bunny.stub(:new, late) do
                  @appender = SemanticLogger::Appender::Rabbitmq.new(
                    rabbitmq_host: "127.0.0.1", port: server.addr[1], **options
                  )
                end
              end
            end

            messages = internal_logger.events.map(&:message)

            assert_includes messages, "Could not connect to RabbitMQ: the next write connects"
          ensure
            reset&.kill
            reset&.join
            server&.close
          end
        end

        it "lets Bunny recover the connection from network failures once it has a channel, but not before" do
          during = []
          new    = lambda do |*args|
            new_bunny.call(*args).tap do |bunny|
              bunny.define_singleton_method(:start) { during << recoverable_exceptions }
              bunny.define_singleton_method(:create_channel) { super().tap { during << recoverable_exceptions } }
            end
          end
          Bunny.stub(:new, new) { @appender = SemanticLogger::Appender::Rabbitmq.new }

          assert_equal [[], []], during
          assert_equal [StandardError], bunnies.last.recoverable_exceptions
        end

        # Returns [Array<Thread>] the threads that run Bunny's code, other than those given, once there are none, or
        # after a second: Bunny does not wait for its heartbeat thread to end. That is before that thread's next
        # heartbeat, at which it would end by itself.
        def bunny_threads(except)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
          loop do
            threads = (Thread.list - except).select do |thread|
              thread.backtrace.to_a.any? { |line| line.include?("/bunny/") }
            end
            return threads if threads.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

            sleep(0.01)
          end
        end

        {"does not answer" => nil, "closes the connection" => :close, "resets it" => :reset}.each_pair do |does, drop|
          it "leaves no connection or thread behind when RabbitMQ #{does} as it opens a channel" do
            server          = RabbitmqServer.new(drop: drop, heartbeat: 8)
            sessions        = []
            new             = Bunny.method(:new)
            threads         = Thread.list
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            _out, err       = capture_io do
              SemanticLogger::Processor.stub(:logger, internal_logger) do
                Bunny.stub(:new, ->(*args) { new.call(*args).tap { |session| sessions << session } }) do
                  @appender = SemanticLogger::Appender::Rabbitmq.new(
                    rabbitmq_host: "127.0.0.1", port: server.port, continuation_timeout: 200,
                    network_recovery_interval: 0.1
                  )

                  2.times do
                    assert_raises(Timeout::Error) { @appender.log(log_with("one")) }
                  end
                end
              end
              # Longer than Bunny waits before it connects again.
              sleep(0.5)
            end

            assert_equal 3, sessions.size
            assert_equal 3, server.accepted, "Bunny should not connect again"
            assert(sessions.none? { |session| session.transport.open? })
            assert_empty bunny_threads(threads)
            assert_empty(internal_logger.events.map(&:message).grep(/Could not close/))
            # Ruby reports a thread that ends with an exception there.
            refute_includes err, "ShutdownSignal"
          ensure
            server&.close
          end
        end

        it "does not recover on the calling thread when Bunny cannot write as it opens the first channel" do
          server          = RabbitmqServer.new
          new             = Bunny.method(:new)
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          down            = lambda do |*args|
            new.call(*args).tap do |session|
              session.define_singleton_method(:create_channel) do |*arguments|
                server.stop_accepting
                transport.define_singleton_method(:send_frame) { |_| @session.handle_network_failure(Errno::EPIPE.new) }
                super(*arguments)
              end
            end
          end
          Timeout.timeout(10) do
            SemanticLogger::Processor.stub(:logger, internal_logger) do
              Bunny.stub(:new, down) do
                @appender = SemanticLogger::Appender::Rabbitmq.new(
                  rabbitmq_host: "127.0.0.1", port: server.port, continuation_timeout: 200,
                  network_recovery_interval: 0.1
                )
              end
            end
          end

          assert_includes internal_logger.events.map(&:message),
                          "Could not connect to RabbitMQ: the next write connects"
        ensure
          server&.close
        end

        # RabbitMQ closing the connection leaves Bunny's socket open, and the channel with it, which Bunny would close
        # first, waiting for an answer that its reader thread is no longer there to read.
        it "does not wait for an answer when RabbitMQ closes the connection just after its first channel was opened" do
          server          = RabbitmqServer.new(drop: :opened, heartbeat: 8)
          session         = nil
          new             = Bunny.method(:new)
          threads         = Thread.list
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          # Waits until Bunny has found that the connection was lost.
          lost            = lambda do |*args|
            session = new.call(*args)
            session.define_singleton_method(:create_channel) do |*arguments|
              super(*arguments).tap { Timeout.timeout(5) { sleep(0.01) while open? } }
            end
            session
          end
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          SemanticLogger::Processor.stub(:logger, internal_logger) do
            Bunny.stub(:new, lost) do
              @appender = SemanticLogger::Appender::Rabbitmq.new(
                rabbitmq_host: "127.0.0.1", port: server.port, continuation_timeout: 10_000
              )
            end
          end
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          assert_operator elapsed, :<, 8
          assert_instance_of Bunny::NetworkFailure, internal_logger.events.last.exception
          refute_predicate session.transport, :open?
          assert_empty bunny_threads(threads)
        ensure
          server&.close
        end

        it "raises, and closes the connection, when it is lost just after its first channel was opened" do
          with_appender do |appender|
            @losing = true
            assert_raises(Bunny::NetworkFailure) { appender.reopen }
            appender.log(log_with("one"))
          end

          assert_equal([false, true], bunnies.map { |bunny| bunny.closed? || false })
          assert_equal(["one"], bunnies.first.published.map { |published| published[:message] })
        end

        it "turns off Bunny's recovery of a connection on which it could not open another channel" do
          with_appender do |appender|
            appender.log(log_with("one"))
            bunnies.first.channels.last.close
            bunnies.first.time_out_channels
            assert_raises(Bunny::ClientTimeout) { appender.log(log_with("two")) }
          end

          assert_empty bunnies.first.recoverable_exceptions
          assert_predicate bunnies.first, :closed?
        end

        it "closes the socket, without a report, when the TLS handshake fails" do
          server          = TlsServer.new
          session         = nil
          new             = Bunny.method(:new)
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger::Processor.stub(:logger, internal_logger) do
            Bunny.stub(:new, ->(*args) { session = new.call(*args) }) do
              assert_raises(OpenSSL::SSL::SSLError) do
                SemanticLogger::Appender::Rabbitmq.new(
                  rabbitmq_host: "127.0.0.1", port: server.port, tls: true, tls_silence_warnings: true
                )
              end
            end
          end

          refute_predicate session.transport, :open?
          assert_empty(internal_logger.events.map(&:message).grep(/Could not close/))
        ensure
          server&.close
        end

        it "closes a connection that could not be started" do
          FakeBunny.stub_any_instance(:start, -> { raise Bunny::AuthenticationFailureError.new("user", "/", 6) }) do
            assert_raises(Bunny::AuthenticationFailureError) { with_appender { nil } }
          end

          assert_equal [true], bunnies.map(&:closed?)
        end

        it "reports a broker too busy to open a channel as it is added, closing the connection" do
          internal_logger = SemanticLogger::Test::CaptureLogEvents.new
          SemanticLogger::Processor.stub(:logger, internal_logger) do
            while_channels_time_out { with_appender { nil } }
          end

          assert_instance_of Bunny::ClientTimeout, internal_logger.events.last.exception
          assert_equal [true], bunnies.map(&:closed?)
        end

        # Waiting for the broker cannot fix these.
        {
          "refused credentials"                            => lambda {
            Bunny::AuthenticationFailureError.new("user", "/", 6)
          },
          "a refused vhost"                                => -> { Bunny::NotAllowedError.new("not allowed", nil) },
          "a refused vhost, as Bunny raises it by default" => -> { RuntimeError.new("this connection is not open") },
          "a TLS failure"                                  => lambda {
            OpenSSL::SSL::SSLError.new("certificate verify failed")
          },
          "a file that it cannot read"                     => -> { Errno::EACCES.new }
        }.each_pair do |description, error|
          it "raises #{description} as it is added" do
            raised = error.call

            FakeBunny.stub_any_instance(:start, -> { raise raised }) do
              assert_same raised, assert_raises(raised.class) { with_appender { nil } }
            end
          end
        end

        it "leaves the connection and channel it inherited to the parent process after a fork" do
          output = with_appender do |appender|
            appender.log(log_with("parent"))
            in_forked_child do
              appender.reopen
              appender.log(log_with("child"))
              appender.close
              connections_json
            end
          end

          assert_equal({"published" => [["parent"], ["child"]], "closed" => [false, true]}, JSON.parse(output))
        end

        it "leaves the connection it inherited to the parent when it is closed in a child that has not reopened" do
          output = with_appender do |appender|
            appender.log(log_with("parent"))
            in_forked_child do
              appender.close
              appender.log(log_with("child"))
              connections_json
            end
          end

          assert_equal({"published" => [["parent"], ["child"]], "closed" => [false, false]}, JSON.parse(output))
        end

        it "connects to publish in a child where it could not reopen, rather than publishing on the parent's channel" do
          output = with_appender do |appender|
            appender.log(log_with("parent"))
            in_forked_child do
              while_refused do
                assert_raises(Bunny::TCPConnectionFailedForAllHosts) { appender.reopen }
              end
              appender.log(log_with("child"))
              connections_json
            end
          end

          expected = {"published" => [["parent"], [], ["child"]], "closed" => [false, true, false]}

          assert_equal expected, JSON.parse(output)
        end

        # RabbitMQ closes a channel on its own, such as with PRECONDITION_FAILED for an entry larger than its
        # max_message_size, which the appender has already published.
        describe "once RabbitMQ has closed the channel" do
          it "publishes the next entries on a new channel on the same connection, and reports the refused entry" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_appender do |appender|
              appender.logger = internal_logger
              appender.log(log_with("one"))
              bunnies.first.channels.first.close_for_message_too_large.join
              appender.log(log_with("two"))
              appender.log(log_with("three"))
              connections_json
            end

            assert_equal({"published" => [%w[one two three]], "closed" => [false]}, JSON.parse(output))
            assert_equal [true, false], bunnies.first.channels.map(&:closed?)
            reports = internal_logger.events

            assert_equal 1, reports.size
            assert_equal :warn, reports.first.level
            assert_includes reports.first.message, "RabbitMQ refused an entry and closed the channel"
            assert_includes reports.first.message, FakeBunny::MESSAGE_TOO_LARGE
          end

          it "reports a close without a reason given as a closed channel, without saying that an entry was lost" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_appender do |appender|
              appender.logger = internal_logger
              appender.log(log_with("one"))
              bunnies.first.channels.first.close
              appender.log(log_with("two"))
              connections_json
            end

            assert_equal({"published" => [%w[one two]], "closed" => [false]}, JSON.parse(output))
            assert_equal ["RabbitMQ closed the channel, so the entries are published on a new one. " \
                          "Reason: cannot use a closed channel! Channel id: 1"], internal_logger.events.map(&:message)
          end

          # Bunny calls on_error only for the closes that answer no operation; for the others, it names the reason
          # in Bunny::ChannelAlreadyClosed.
          it "does not wait for a reason when Bunny names it in the error" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            elapsed         = nil
            output          = with_close_reason_timeout(5) do
              with_appender do |appender|
                appender.logger = internal_logger
                appender.log(log_with("one"))
                bunnies.first.channels.first.close_with_reason("ACCESS_REFUSED - access to exchange denied")
                started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
                appender.log(log_with("two"))
                elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
                connections_json
              end
            end

            assert_equal({"published" => [%w[one two]], "closed" => [false]}, JSON.parse(output))
            assert_operator elapsed, :<, 1
            messages = internal_logger.events.map(&:message)

            assert_equal 1, messages.size
            assert_includes messages.first, "RabbitMQ closed the channel"
            assert_includes messages.first, "ACCESS_REFUSED - access to exchange denied"
          end

          # Bunny marks the channel closed before it passes the channel.close to Channel#on_error, on a thread
          # of its own, so the next entry usually finds the channel closed before the reason has arrived.
          # The wait is lengthened here so that the on_error thread is always scheduled within it.
          it "waits briefly for the reason when it arrives after publishing found the channel closed" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_close_reason_timeout(10) do
              with_appender do |appender|
                appender.logger = internal_logger
                appender.log(log_with("one"))
                late = bunnies.first.channels.first.close_for_message_too_large_after_refused_publish
                appender.log(log_with("two"))
                late.join
                connections_json
              end
            end

            assert_equal({"published" => [%w[one two]], "closed" => [false]}, JSON.parse(output))
            messages = internal_logger.events.map(&:message)

            assert_equal 1, messages.size
            assert_includes messages.first, "RabbitMQ refused an entry and closed the channel"
            assert_includes messages.first, FakeBunny::MESSAGE_TOO_LARGE
          end

          it "reports only the close of its own channel when the reason arrives after it stopped waiting" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_appender do |appender|
              appender.logger = internal_logger
              appender.log(log_with("one"))
              gate = Thread::Queue.new
              late = bunnies.first.channels.first.close_for_message_too_large(gate)
              appender.log(log_with("two"))
              gate << true
              late.join
              bunnies.first.channels.last.close
              appender.log(log_with("three"))
              connections_json
            end

            assert_equal({"published" => [%w[one two three]], "closed" => [false]}, JSON.parse(output))
            assert_equal 3, bunnies.first.channels.size
            messages = internal_logger.events.map(&:message)

            assert_equal 2, messages.size
            messages.each do |message|
              assert_includes message, "RabbitMQ closed the channel"
              assert_includes message, "Reason: cannot use a closed channel! Channel id: 1"
              refute_includes message, FakeBunny::MESSAGE_TOO_LARGE
            end
          end

          # Bunny closes every channel of a connection that failed, and opens them again once it has recovered it.
          it "raises while Bunny recovers the connection, without replacing the channel or reporting a close" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_appender do |appender|
              appender.logger = internal_logger
              appender.log(log_with("one"))
              bunnies.first.lose_network
              assert_raises(Bunny::ChannelAlreadyClosed) { appender.log(log_with("two")) }
              bunnies.first.recover_network
              appender.log(log_with("two"))
              connections_json
            end

            assert_equal({"published" => [%w[one two]], "closed" => [false]}, JSON.parse(output))
            assert_equal 1, bunnies.first.channels.size
            assert_empty internal_logger.events
          end

          # Bunny closes the connection once it has run out of recovery attempts, and never opens it again.
          it "publishes on a new connection once Bunny has given up recovering the connection" do
            internal_logger = SemanticLogger::Test::CaptureLogEvents.new
            output          = with_appender do |appender|
              appender.logger = internal_logger
              appender.log(log_with("one"))
              bunnies.first.lose_network
              assert_raises(Bunny::ChannelAlreadyClosed) { appender.log(log_with("two")) }
              bunnies.first.give_up_recovery
              appender.log(log_with("two"))
              appender.log(log_with("three"))
              connections_json
            end

            assert_equal({"published" => [["one"], %w[two three]], "closed" => [true, false]}, JSON.parse(output))
            assert_equal 1, bunnies.first.channels.size
            assert_empty internal_logger.events
          end

          # Without automatic recovery, Bunny leaves a failed connection with status :open, its transport closed,
          # and its channels open, so publishing raises Bunny::ConnectionClosedError.
          it "publishes on a new connection after a network failure when automatic recovery is off" do
            output = with_appender(automatic_recovery: false) do |appender|
              appender.log(log_with("one"))
              bunnies.first.lose_network
              appender.log(log_with("two"))
              appender.log(log_with("three"))
              connections_json
            end

            assert_equal({"published" => [["one"], %w[two three]], "closed" => [true, false]}, JSON.parse(output))
          end

          it "raises when it cannot connect in place of a connection Bunny gave up, and connects for the next" do
            output = with_appender do |appender|
              appender.log(log_with("one"))
              bunnies.first.lose_network.give_up_recovery

              while_refused do
                assert_raises(Bunny::TCPConnectionFailedForAllHosts) { appender.log(log_with("two")) }
              end
              appender.log(log_with("three"))
              connections_json
            end

            expected = {"published" => [["one"], [], ["three"]], "closed" => [true, true, false]}

            assert_equal expected, JSON.parse(output)
          end

          # With automatic recovery on, Bunny passes through that same state for an instant before it recovers,
          # so it cannot be told apart from a connection.close that it does not recover, with
          # recover_from_connection_close: false, which is left to a reopen.
          it "leaves a connection with a closed transport to Bunny while automatic recovery is on" do
            output = with_appender do |appender|
              appender.log(log_with("one"))
              bunnies.first.close_transport
              assert_raises(Bunny::ConnectionClosedError) { appender.log(log_with("two")) }
              connections_json
            end

            assert_equal({"published" => [["one"]], "closed" => [false]}, JSON.parse(output))
          end

          it "closes the connection when it cannot open a new channel, and connects again for the next entry" do
            output = with_appender do |appender|
              appender.logger = SemanticLogger::Test::CaptureLogEvents.new
              appender.log(log_with("one"))
              bunnies.first.channels.first.close_for_message_too_large
              bunnies.first.time_out_channels
              assert_raises(Bunny::ClientTimeout) { appender.log(log_with("two")) }
              appender.log(log_with("three"))
              connections_json
            end

            assert_equal({"published" => [["one"], ["three"]], "closed" => [true, false]}, JSON.parse(output))
          end

          it "connects again in a forked child, rather than opening a channel on the parent's connection" do
            output = with_appender do |appender|
              appender.log(log_with("parent"))
              in_forked_child do
                bunnies.first.channels.first.close_for_message_too_large
                appender.log(log_with("child"))
                JSON.generate(parent_channels: bunnies.first.channels.size, connections: JSON.parse(connections_json))
              end
            end

            expected = {
              "parent_channels" => 1,
              "connections"     => {"published" => [["parent"], ["child"]], "closed" => [false, false]}
            }

            assert_equal expected, JSON.parse(output)
          end
        end

        it "connects again to publish once it was closed" do
          output = with_appender do |appender|
            appender.log(log_with("one"))
            appender.close
            appender.log(log_with("two"))
            connections_json
          end

          assert_equal({"published" => [["one"], ["two"]], "closed" => [true, false]}, JSON.parse(output))
        end
      end
    end
  end
end
