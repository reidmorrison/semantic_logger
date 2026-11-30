require_relative "test_helper"

class InternalLoggerCopyTest < Minitest::Test
  # Answers the internal logger to write through, which a test replaces.
  Source = Struct.new(:logger)

  describe SemanticLogger::InternalLoggerCopy do
    let(:output) { StringIO.new }
    let(:internal) { SemanticLogger::Appender::IO.new(output, level: :warn) }
    let(:source) { Source.new(internal) }
    let(:copy) { SemanticLogger::InternalLoggerCopy.new("MyAppender", source) }

    it "writes each report through the internal logger, named after whatever reports to it" do
      copy.warn("Could not connect")

      assert_match(/W \[[^\]]+\] MyAppender -- Could not connect/, output.string)
    end

    it "writes the exception given with a report" do
      copy.error("Failed to log to appender", RuntimeError.new("Connection refused"))

      assert_includes output.string, "Failed to log to appender"
      assert_includes output.string, "Connection refused"
    end

    # As Bunny does over TLS, with the severities of Ruby's Logger.
    it "takes the reports of a client library through #add, when its level lets them through" do
      assert copy.add(Logger::WARN) { "Certificate expires soon" }
      refute(copy.add(Logger::DEBUG) { flunk "it should not build a report below its level" })

      assert_match(/W \[[^\]]+\] MyAppender -- Certificate expires soon/, output.string)
    end

    it "does not close the internal logger when a client library closes it" do
      copy.close
      copy.warn("Could not connect")

      assert_includes output.string, "Could not connect"
    end

    it "leaves the name of the internal logger as it is" do
      name = internal.name
      copy.warn("Could not connect")

      assert_equal name, internal.name
    end

    it "writes through the internal logger that replaced it" do
      copy.warn("Before")
      replacement   = StringIO.new
      source.logger = SemanticLogger::Appender::IO.new(replacement)

      copy.warn("Could not connect")

      assert_includes replacement.string, "Could not connect"
      refute_includes output.string, "Could not connect"
    end

    it "takes the level of the internal logger" do
      assert_equal :warn, copy.level
      refute_predicate copy, :info?
      copy.info("Flushed 200 log messages")

      refute_includes output.string, "Flushed 200 log messages"
    end

    it "follows a level set on the internal logger" do
      internal.level = :trace
      copy.trace("Flushing appender")

      assert_equal :trace, copy.level
      assert_includes output.string, "Flushing appender"
    end

    it "takes the level of the internal logger that replaced it" do
      source.logger = SemanticLogger::Appender::IO.new(StringIO.new, level: :error)

      assert_equal :error, copy.level
    end

    it "keeps a level set on it, whatever the internal logger's" do
      copy.level    = :error
      source.logger = SemanticLogger::Appender::IO.new(StringIO.new, level: :trace)

      assert_equal :error, copy.level
    end

    it "does not follow the global default level, nor SemanticLogger.silence" do
      SemanticLogger.silence(:fatal) { copy.error("Failed to log to appender") }

      assert_includes output.string, "Failed to log to appender"
    end

    it "writes the reports that a level set lower on it lets through, such as a client library's debug output" do
      copy.level = :debug

      assert_predicate copy, :debug?
      copy.debug("Sending a command")

      assert_includes output.string, "Sending a command"
    end

    it "asks for the internal logger to write to only while it holds the lock that replacing it takes" do
      held   = []
      mutex  = SemanticLogger::InternalLogger.instance_variable_get(:@mutex)
      logger = internal
      source.define_singleton_method(:logger) do
        held << mutex.owned?
        logger
      end
      copy.level = :warn

      copy.warn("Could not connect")

      assert_equal [true], held
      assert_includes output.string, "Could not connect"
    end

    it "writes the reports of many threads, each on a line of its own" do
      copy # Created now, since each thread could otherwise create its own: `let` takes no lock.
      threads = Array.new(8) { |thread| Thread.new { 50.times { |n| copy.warn("Report #{thread}-#{n}") } } }
      threads.each(&:join)

      lines = output.string.lines

      assert_equal 400, lines.size
      assert(lines.all? { |line| line.match?(/ -- Report \d-\d+\n\z/) })
    end

    it "writes a report in a signal trap" do
      skip "Signal traps are not supported on this platform" unless Signal.list.key?("USR2")

      previous = Signal.trap("USR2") { copy.warn("Reported in a trap") }
      begin
        Process.kill("USR2", Process.pid)
        sleep 0.05

        assert_includes output.string, "Reported in a trap"
      ensure
        Signal.trap("USR2", previous || "DEFAULT")
      end
    end
  end
end
