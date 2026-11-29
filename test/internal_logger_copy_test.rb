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

    it "leaves out a report that the internal logger's filter leaves out" do
      source.logger = SemanticLogger::Appender::IO.new(output, filter: ->(log) { log.message != "Noise" })

      copy.warn("Noise")

      refute_includes output.string, "Noise"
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
