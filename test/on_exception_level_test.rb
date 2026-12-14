require_relative "test_helper"

# A failure whose on_exception_level passes the level is logged even when the level of its log or
# measure call does not, as when the call is silenced, or below the logger's own level.
class OnExceptionLevelTest < Minitest::Test
  describe "on_exception_level below the level" do
    let(:appender) { SemanticLogger::Test::CaptureLogEvents.new(level: :warn) }
    let(:exception) { RuntimeError.new("Oh no") }

    describe "measure" do
      it "logs a failure at its on_exception_level, and raises it again" do
        assert_raises(RuntimeError) do
          appender.measure_info("Called supplier", on_exception_level: :error, payload: {supplier: "acme"}) do
            raise "Oh no"
          end
        end

        assert_equal 1, appender.events.size
        log = appender.events.first

        assert_equal :error, log.level
        assert_equal "Called supplier -- Exception: RuntimeError: Oh no", log.message
        assert_equal({supplier: "acme"}, log.payload)
        assert_kind_of Float, log.duration
      end

      it "logs a failure of #measure with a level" do
        assert_raises(RuntimeError) do
          appender.measure(:debug, "Called supplier", on_exception_level: :warn) { raise "Oh no" }
        end

        assert_equal [:warn], appender.events.map(&:level)
      end

      it "logs a failure with its options in the single Hash" do
        assert_raises(RuntimeError) do
          appender.measure_info(message: "Called supplier", on_exception_level: :error) { raise "Oh no" }
        end

        assert_equal ["Called supplier -- Exception: RuntimeError: Oh no"], appender.events.map(&:message)
      end

      it "logs the exception in full with log_exception: :full" do
        assert_raises(RuntimeError) do
          appender.measure_info("Called supplier", on_exception_level: :error, log_exception: :full) do
            raise exception
          end
        end

        assert_equal "Called supplier", appender.events.first.message
        assert_same exception, appender.events.first.exception
      end

      it "logs an exception given with a duration, and raises it" do
        assert_raises(RuntimeError) do
          appender.measure_info("Called supplier", exception: exception, duration: 12.5, on_exception_level: :error)
        end

        assert_equal 1, appender.events.size
        assert_equal :error, appender.events.first.level
        assert_in_delta 12.5, appender.events.first.duration
      end

      it "returns, logging nothing, for an exception given without a duration or a block" do
        assert_nil appender.measure_info("Called supplier", exception: exception, on_exception_level: :error)
        assert_empty appender.events
      end

      it "returns the result of a block that succeeds, logging nothing" do
        assert_equal :added, appender.measure_info("Called supplier", on_exception_level: :error) { :added }
        assert_empty appender.events
      end

      it "lets a throw out of the block through, logging nothing" do
        thrown = catch(:done) do
          appender.measure_info("Called supplier", on_exception_level: :error) { throw :done, :thrown }
        end

        assert_equal :thrown, thrown
        assert_empty appender.events
      end

      it "logs nothing when its on_exception_level does not pass the level" do
        assert_raises(RuntimeError) do
          appender.measure_info("Called supplier", on_exception_level: :info) { raise "Oh no" }
        end
        assert_raises(RuntimeError) do
          appender.measure_info("Called supplier", on_exception_level: "bogus") { raise "Oh no" }
        end

        assert_empty appender.events
      end

      it "logs a failure inside SemanticLogger.silence" do
        appender = SemanticLogger::Test::CaptureLogEvents.new(level: nil)

        SemanticLogger.silence(:error) do
          appender.info("Silenced")
          assert_raises(RuntimeError) do
            appender.measure_info("Called supplier", on_exception_level: :error) { raise "Oh no" }
          end
        end

        assert_equal [:error], appender.events.map(&:level)
      end
    end

    describe "log calls" do
      it "logs an entry whose exception raises it to a level that passes" do
        assert appender.info("Failed", exception: exception, on_exception_level: :error)

        assert_equal 1, appender.events.size
        log = appender.events.first

        assert_equal :error, log.level
        assert_equal "Failed", log.message
        assert_same exception, log.exception
      end

      it "logs an entry with its arguments in the single Hash" do
        assert appender.info(message: "Failed", exception: exception, on_exception_level: :error)
        assert_equal [:error], appender.events.map(&:level)
      end

      it "calls the logging block of an entry it logs" do
        assert(appender.info("Failed", exception: exception, on_exception_level: :error) { "while charging" })
        assert_equal ["Failed -- while charging"], appender.events.map(&:message)
      end

      it "logs nothing without an exception" do
        refute appender.info("Failed", on_exception_level: :error)
        refute appender.info("Failed", exception: nil, on_exception_level: :error)
        refute appender.info("Failed", exception: false, on_exception_level: :error)
        assert_empty appender.events
      end

      it "logs nothing when its on_exception_level does not pass the level" do
        refute appender.info("Failed", exception: exception, on_exception_level: :info)
        refute appender.info("Failed", exception: exception, on_exception_level: "bogus")
        refute appender.info("Failed", exception: exception, on_exception_level: 2**70)
        assert_empty appender.events
      end

      it "logs nothing for an exception that is not an Exception, as untrusted data can hold" do
        refute appender.debug("Webhook received", {exception: "x", on_exception_level: "fatal"})
        assert_empty appender.events
      end

      it "logs nothing when the Hash is the payload of an exception given apart, as at the level" do
        refute appender.info("Failed", {on_exception_level: :error}, exception)
        assert_empty appender.events
      end

      it "reads only Symbol keys, as #extract_arguments does" do
        refute appender.info("Failed", "exception" => exception, "on_exception_level" => :error)
        assert_empty appender.events
      end

      it "reads a Hash subclass by Hash#key?, never by its own #key?" do
        subclass = Class.new(Hash) { def key?(*) = raise("key?") }

        assert appender.info("Failed", subclass[exception: exception, on_exception_level: :error])
        refute appender.info("Failed", subclass[exception: exception])
        assert_equal [:error], appender.events.map(&:level)
      end

      describe "of a logger" do
        let(:logger) do
          logger       = SemanticLogger["OnExceptionLevelTest"]
          logger.level = :warn
          logger
        end

        # Returns [Array<SemanticLogger::Log>] the entries that the block logged.
        def logged(&)
          logs = []
          SemanticLogger::Logger.processor.stub(:log, ->(log) { logs << log }, &)
          logs
        end

        it "logs an entry with #add" do
          logs = logged do
            assert logger.add(Logger::INFO, {message: "Failed", exception: exception, on_exception_level: :error})
            assert logger.add(:info, "Failed", {exception: exception, on_exception_level: :error})
            refute logger.add(:info, "Failed", {exception: exception})
          end

          assert_equal %i[error error], logs.map(&:level)
          assert_equal ["Failed"] * 2, logs.map(&:message)
        end

        it "logs an entry inside SemanticLogger.silence" do
          logger.level = nil
          logs         = logged do
            SemanticLogger.silence(:error) do
              refute logger.warn("Silenced")
              assert logger.info("Failed", exception: exception, on_exception_level: :error)
            end
          end

          assert_equal [:error], logs.map(&:level)
        end
      end
    end
  end
end
