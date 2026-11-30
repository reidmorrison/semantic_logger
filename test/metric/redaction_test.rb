require_relative "../test_helper"

module Metric
  # SemanticLogger.sensitive_keys= redacts the dimensions of the metrics given to the metric appenders,
  # once per interval as each snapshot is collected.
  class RedactionTest < Minitest::Test
    Snapshot = SemanticLogger::Metric::Snapshot
    Point    = SemanticLogger::Metric::Snapshot::Point

    def self.histogram(*values)
      histogram = SemanticLogger::Metric::ExponentialHistogram.new
      values.each { |value| histogram.record(value) }
      histogram
    end

    describe "Snapshot#redact" do
      let(:redactor) { SemanticLogger::Redactor.new([:password, /\Aapi[._]key\z/]) }

      def snapshot(*points)
        Snapshot.new(start_time: Time.at(0), end_time: Time.at(60), points: points)
      end

      def counter(amount, dimensions, name: "users.signup")
        Point.new(kind: :counter, name: name, value: amount, dimensions: dimensions)
      end

      def histogram(dimensions, *values)
        Point.new(kind: :histogram, name: "supplier.call", unit: "s", value: RedactionTest.histogram(*values),
                  dimensions: dimensions)
      end

      it "replaces the value of a sensitive dimension of a counter and a histogram" do
        redacted = snapshot(
          counter(2, {"password" => "secret", "plan" => "free"}),
          histogram({"api_key" => "abc"}, 0.5)
        ).redact(redactor)

        assert_equal [{"password" => "[FILTERED]", "plan" => "free"}, {"api_key" => "[FILTERED]"}],
                     redacted.points.map(&:dimensions)
        assert_equal [2, 1], [redacted.points[0].value, redacted.points[1].value.count]
        assert_predicate redacted, :frozen?
        assert(redacted.points.all? { |point| point.dimensions.frozen? })
      end

      it "merges the series that become the same, adding sums and merging histograms" do
        redacted = snapshot(
          counter(2, {"password" => "a", "plan" => "free"}),
          counter(3, {"password" => "b", "plan" => "free"}),
          counter(7, {"password" => "c", "plan" => "paid"}),
          histogram({"password" => "a"}, 1, 2),
          histogram({"password" => "b"}, 4)
        ).redact(redactor)

        assert_equal 3, redacted.size
        counters = redacted.select(&:counter?).to_h { |point| [point.dimensions["plan"], point.value] }

        assert_equal({"free" => 5, "paid" => 7}, counters)
        merged = redacted.find(&:histogram?)

        assert_equal({"password" => "[FILTERED]"}, merged.dimensions)
        assert_equal 3, merged.value.count
        assert_in_delta 7.0, merged.value.sum
      end

      it "keeps the interval and the counts of records dropped" do
        original = Snapshot.new(start_time: Time.at(0), end_time: Time.at(60), dropped_by_name_limit: 2,
                                first_name_dropped: "x", points: [counter(1, {"password" => "a"})])
        redacted = original.redact(redactor)

        assert_equal [Time.at(0), Time.at(60), 2, "x"],
                     [redacted.start_time, redacted.end_time, redacted.dropped_by_name_limit,
                      redacted.first_name_dropped]
      end

      it "returns itself, and its points, when no dimension is sensitive" do
        point    = counter(1, {"plan" => "free", "region" => "eu"})
        original = snapshot(point, counter(1, {}))

        assert_same original, original.redact(redactor)
        assert_same point, point.redact(redactor)
      end

      it "leaves the overflow series alone" do
        original = snapshot(counter(1, Point::OVERFLOW_DIMENSIONS))

        assert_same original, original.redact(redactor)
        assert_predicate original.points.first, :overflow?
      end

      it "leaves Semantic Logger's own metrics alone" do
        point    = Point.new(kind: :counter, name: "semantic_logger.log.processed", value: 1,
                             dimensions: {"password" => "a"}, internal: true)
        original = snapshot(point)

        assert_same original, original.redact(redactor)
      end

      it "raises what the sensitive keys raise without a block, rather than return a value in their place" do
        failing = SemanticLogger::Redactor.new(->(_name) { raise ArgumentError, "boom" })

        assert_raises(ArgumentError) { snapshot(counter(1, {"password" => "a"})).redact(failing) }
      end

      it "leaves out only the points that cannot be redacted, yielding what each raised" do
        failing  = SemanticLogger::Redactor.new(->(name) { name == "password" || raise(ArgumentError, "boom") })
        internal = Point.new(kind: :counter, name: "semantic_logger.log.processed", value: 1,
                             dimensions: {"region" => "eu"}, internal: true)
        errors   = []
        redacted = snapshot(
          counter(1, {"plan" => "free"}),
          counter(2, {"password" => "a"}),
          counter(3, {"password" => "b"}),
          histogram({"region" => "eu"}, 1),
          internal
        ).redact(failing) { |error| errors << error }

        assert_equal [ArgumentError, ArgumentError], errors.map(&:class)
        assert_equal([[{"password" => "[FILTERED]"}, 5], [internal.dimensions, 1]],
                     redacted.points.map { |point| [point.dimensions, point.value] })
        assert_includes redacted.points, internal
      end

      it "normalizes a replacement as the Aggregator normalizes a dimension value" do
        filter = Object.new
        def filter.filter_param(name, _value) = (name == "password" ? :filtered : nil)
        original = snapshot(counter(1, {"password" => "a"}), counter(2, {"password" => "b"}))
        redacted = original.redact(SemanticLogger::Redactor.new(filter))
        point    = redacted.points.first

        assert_equal 1, redacted.size
        assert_equal({"password" => "filtered"}, point.dimensions)
        assert_predicate point.dimensions["password"], :frozen?
        assert_equal 3, point.value
      end

      it "keeps the order of the dimensions" do
        redacted = snapshot(counter(1, {"plan" => "free", "password" => "a", "region" => "eu"})).redact(redactor)

        assert_equal %w[plan password region], redacted.points.first.dimensions.keys
      end

      it "sees the redacted dimensions in merged_by and merge" do
        first  = snapshot(counter(2, {"password" => "a"})).redact(redactor)
        second = snapshot(counter(3, {"password" => "b"})).redact(redactor)

        assert_equal({{"password" => "[FILTERED]"} => [:counter, nil, 5]},
                     first.merge(second).merged_by(&:dimensions))
        assert_equal 1, first.merge(second).size
      end
    end

    describe "metrics delivered to a metric appender" do
      let(:logger) do
        logger       = SemanticLogger["Metric::RedactionTest"]
        logger.level = :info
        logger
      end
      let(:metric_appender) { InMemoryMetricAppender.new }

      before do
        SemanticLogger.sensitive_keys = %i[password token]
        SemanticLogger.add_appender(metric: metric_appender)
      end

      after do
        SemanticLogger.sensitive_keys = nil
        SemanticLogger.appenders.dup.each do |added|
          SemanticLogger.remove_appender(added) if added.metrics_interval
        end
      end

      # Returns [Array<SemanticLogger::Metric::Snapshot::Point>] the points written once flushed, but
      # those of the test reporter and Semantic Logger's own.
      def points(appender = metric_appender)
        SemanticLogger.flush
        appender.points.reject { |point| point.name.start_with?("minitest/") || point.internal? }
      end

      it "redacts and merges the series of increment" do
        logger.increment("users.signup", 2, dimensions: {password: "a", plan: "free"})
        logger.increment("users.signup", 3, dimensions: {password: "b", plan: "free"})
        logger.increment("users.signup", dimensions: {plan: "free"})

        result = points.to_h { |point| [point.dimensions, point.value] }

        assert_equal({{"password" => "[FILTERED]", "plan" => "free"} => 5, {"plan" => "free"} => 1}, result)
      end

      it "redacts and merges the series of time and record" do
        logger.time("supplier.call", duration: 1000, dimensions: {access_token: "a"})
        logger.time("supplier.call", duration: 3000, dimensions: {access_token: "b"})
        logger.record("order.items", 4, dimensions: {"userPassword" => "c", "plan" => "free"})

        timed, recorded = points.partition { |point| point.name == "supplier.call" }

        assert_equal 1, timed.size
        assert_equal({"access_token" => "[FILTERED]"}, timed.first.dimensions)
        assert_equal 2, timed.first.value.count
        assert_in_delta 4.0, timed.first.value.sum
        assert_equal [{"userPassword" => "[FILTERED]", "plan" => "free"}], recorded.map(&:dimensions)
      end

      it "never redacts a dimension key declared safe, matched exactly" do
        SemanticLogger.sensitive_keys = %i[name type]
        SemanticLogger.safe_dimension_keys |= ["messaging.destination.name", :"error.type"]
        logger.increment("jobs", dimensions: {"messaging.destination.name" => "default", "error.type" => "Oops",
                                              "user.name" => "jack"})

        assert_equal [{"messaging.destination.name" => "default", "error.type" => "Oops", "user.name" => "[FILTERED]"}],
                     points.map(&:dimensions)
      ensure
        SemanticLogger.safe_dimension_keys = []
      end

      it "keeps the safe keys of a log entry's dimensions too, redacting the others" do
        SemanticLogger.sensitive_keys = %i[name type]
        SemanticLogger.safe_dimension_keys |= ["messaging.destination.name"]
        log = SemanticLogger::Log.new("Test", :info)
        log.dimensions = {"messaging.destination.name": "default", "error.type" => "Oops", "user.name" => "jack"}
        log.redact(SemanticLogger.redactor)

        assert_equal [[:"messaging.destination.name", "default"], %w[error.type Oops], ["user.name", "[FILTERED]"]],
                     log.dimensions.to_a
      ensure
        SemanticLogger.safe_dimension_keys = []
      end

      it "keeps a log entry's dimensions when nothing is redacted, and its safe keys beside a Hash key" do
        SemanticLogger.sensitive_keys = %i[password]
        unchanged = {"error.type" => "Oops", "plan" => "free"}
        log       = SemanticLogger::Log.new("Test", :info)
        log.dimensions = unchanged
        log.redact(SemanticLogger.redactor)

        assert_same unchanged, log.dimensions
        log.dimensions = {"error.type" => "Oops", {password: "x"} => 1}
        log.redact(SemanticLogger.redactor)

        assert_equal({"error.type" => "Oops", {password: "[FILTERED]"} => 1}, log.dimensions)
      end

      it "still redacts a structure that a safe key of a log entry's dimensions holds" do
        SemanticLogger.sensitive_keys = %i[password]
        log = SemanticLogger::Log.new("Test", :info)
        log.dimensions = {"error.type" => {password: "secret"}}
        log.redact(SemanticLogger.redactor)

        assert_equal({"error.type" => {password: "[FILTERED]"}}, log.dimensions)
      ensure
        SemanticLogger.safe_dimension_keys = []
      end

      it "redacts the metric: of a log call, at any level" do
        logger.info("Signed up", metric: "users.signup", dimensions: {password: "a"})
        logger.debug("Signed up", metric: "users.signup", dimensions: {password: "b"})

        assert_equal([[{"password" => "[FILTERED]"}, 2]], points.map { |point| [point.dimensions, point.value] })
      end

      it "leaves Semantic Logger's own metrics as they are, while redacting the application's" do
        internal = SemanticLogger.add_appender(metric: InMemoryMetricAppender.new(internal_metrics: true))
        logger.info("Counted", metric: "users.signup", dimensions: {password: "a"})
        # The entry is counted once the processor has written it, which the first flush waits for.
        SemanticLogger.flush
        logger.info("Counted")
        SemanticLogger.flush
        own = internal.points.select(&:internal?)

        refute_empty own
        assert_includes own.map(&:dimensions), {"appender" => "main"}
        assert_equal [{"password" => "[FILTERED]"}], points(internal).map(&:dimensions).uniq
      end

      it "redacts again when the sensitive keys change" do
        logger.increment("users.signup", dimensions: {password: "a"})

        assert_equal [{"password" => "[FILTERED]"}], points.map(&:dimensions)

        SemanticLogger.sensitive_keys = nil
        logger.increment("users.signup", dimensions: {password: "a"})

        assert_equal [{"password" => "a"}], points.last(1).map(&:dimensions)
      end

      it "delivers the snapshot itself without sensitive keys" do
        SemanticLogger.sensitive_keys = nil
        snapshot = Snapshot.new(start_time: Time.at(0), end_time: Time.at(60),
                                points: [Point.new(kind: :counter, name: "a", value: 1,
                                                   dimensions: {"password" => "a"})])

        assert_same snapshot, SemanticLogger::Metric.collector.send(:redact, snapshot)
      end

      it "reports once, and delivers only the points it could redact, when the sensitive keys raise" do
        SemanticLogger.sensitive_keys = lambda do |name|
          %w[password plan].include?(name) ? name == "password" : raise(ArgumentError, "boom #{name}")
        end
        logger.increment("users.signup", dimensions: {password: "a"})
        logger.increment("users.signup", dimensions: {plan: "free"})
        logger.increment("users.signup", dimensions: {region: "eu"})
        logger.increment("users.signup", dimensions: {region: "us"})
        errors    = []
        report    = ->(message, _exception = nil) { errors << message }
        delivered = SemanticLogger::Logger.processor.logger.stub(:error, report) do
          SemanticLogger::Metric.collector.deliver
        end

        assert delivered
        assert_equal [{"password" => "[FILTERED]"}, {"plan" => "free"}], points.map(&:dimensions)
        assert_equal 1, errors.size
        assert_match(/\ARedacting the dimensions of metrics raised ArgumentError .*, so 2 of the \d+ metric series /,
                     errors.first)
        refute_match(/boom/, errors.first)
      end

      it "leaves out only the points that it could not redact for an error other than a StandardError" do
        SemanticLogger.sensitive_keys = ->(name) { name == "plan" && raise(NotImplementedError, "s3cret") }
        logger.increment("users.signup", dimensions: {plan: "free"})
        logger.increment("users.signup", dimensions: {region: "eu"})
        errors = []

        SemanticLogger::Logger.processor.logger.stub(:error, ->(*args) { errors << args }) do
          assert SemanticLogger::Metric.collector.deliver
        end

        assert_equal([{"region" => "eu"}], points.map(&:dimensions))
        assert_equal 1, errors.size
        assert_match(/Redacting the dimensions of metrics raised NotImplementedError /, errors.first.join)
        refute_match(/s3cret/, errors.first.join)
      end

      it "never reports the message of an error about a key nested in a dimension that a block reports" do
        SemanticLogger.sensitive_keys = ->(name) { name == "password" && raise(NotImplementedError, "s3cret") }
        observer = logger.observe_metrics { |metrics| metrics.gauge("pool", 1, dimensions: {user: {password: "x"}}) }
        reported = []
        internal = SemanticLogger::Logger.processor.logger
        report   = ->(*args) { reported << args }
        internal.stub(:warn, report) { internal.stub(:error, report) { SemanticLogger::Metric.collector.deliver } }

        assert_match(/Redacting sensitive keys raised NotImplementedError /, reported.inspect)
        refute_match(/s3cret/, reported.inspect)
        assert_equal(["pool"], points.map(&:name))
        refute_match(/password.*x/, points.first.dimensions.inspect)
      ensure
        observer&.remove
      end

      it "redacts a sensitive key nested in a dimension value before it becomes text" do
        logger.increment("users.signup", dimensions: {user: {password: "s3cret", name: "jo"}, token: "abc"})
        logger.increment("users.signup", dimensions: {user: {password: "other", name: "jo"}, token: "def"})

        result = points.map { |point| [point.dimensions, point.value] }

        assert_equal [[{"user" => {password: "[FILTERED]", name: "jo"}.inspect, "token" => "[FILTERED]"}, 2]], result
        refute_match(/s3cret|other/, result.inspect)
      end

      it "redacts a nested dimension value with the sensitive keys at the time it is recorded" do
        SemanticLogger.sensitive_keys = nil
        logger.increment("users.signup", dimensions: {user: {password: "a"}})
        SemanticLogger.sensitive_keys = %i[password]
        logger.increment("users.signup", dimensions: {user: {password: "a"}})

        assert_equal [{"user" => {password: "a"}.inspect}, {"user" => {password: "[FILTERED]"}.inspect}],
                     points.map(&:dimensions)
      end

      it "does not ask the sensitive keys about scalar dimensions as they are recorded" do
        asked = []
        SemanticLogger.sensitive_keys = lambda do |name|
          asked << name
          false
        end
        logger.increment("users.signup", dimensions: {plan: "free", count: 1})
        logger.increment("users.signup", dimensions: {plan: "free", count: 1})

        assert_empty asked
        assert_equal [{"plan" => "free", "count" => 1}], points.map(&:dimensions)
        refute_empty asked
      end

      it "still gives the interval, the records dropped, and its own metrics when redacting fails itself" do
        internal = Point.new(kind: :counter, name: "semantic_logger.log.processed", value: 1, internal: true)
        snapshot = Snapshot.new(start_time: Time.at(0), end_time: Time.at(60), dropped_by_name_limit: 2,
                                first_name_dropped: "x",
                                points: [Point.new(kind: :counter, name: "a", value: 1,
                                                   dimensions: {"password" => "a"}), internal])
        errors   = []
        report   = ->(message, _exception = nil) { errors << message }
        # A Snapshot is frozen, so it cannot be stubbed: a stand-in whose #redact raises instead.
        failing  = Class.new(SimpleDelegator) { def redact(_redactor) = raise(ArgumentError, "boom") }.new(snapshot)
        result   = SemanticLogger::Logger.processor.logger.stub(:error, report) do
          SemanticLogger::Metric.collector.send(:redact, failing)
        end

        assert_equal [internal], result.points
        assert_equal [Time.at(0), Time.at(60), 2, "x"],
                     [result.start_time, result.end_time, result.dropped_by_name_limit, result.first_name_dropped]
        assert_match(/so 2 of the 2 metric series/, errors.first)
      end
    end
  end
end
