---
layout: default
title: Testing
description: >-
  Assert that your code logged the expected message, level, payload or metric,
  using the capture helpers for Minitest, RSpec, and other test frameworks.
---


**Contents**

* TOC
{:toc}

When testing application code, you often want to assert that it logged the right thing: the expected
message, level, payload, or metric. Semantic Logger logs through a global, asynchronous pipeline, so
you cannot simply read it back from a normal appender. Instead it ships a test helper that **captures
log events in memory** during a block, so you can make assertions on them.

The events are captured as raw `SemanticLogger::Log` objects, before any appender or formatter runs,
so your assertions are not affected by how logging happens to be configured.

Helpers are provided for both Minitest and RSpec. Other frameworks are covered further down.

## Minitest

### Step 1: install the helpers

Add the helper methods to your tests, once, in `test_helper.rb`:

~~~ruby
Minitest::Test.include SemanticLogger::Test::Minitest
~~~

### Step 2: capture events

Wrap the code under test in `semantic_logger_events`. It returns every log event created during the
block:

~~~ruby
messages = semantic_logger_events do
  User.new.enable!
end
~~~

The events are captured in place of the appenders, so the captures of the appenders (see
[Capturing what the logging thread knows](config.html#capturing-what-the-logging-thread-knows)), such
as the current trace, or the Sentry scope, are not taken. Each event at `:error` and above has the
backtrace of the code that logged it.

By default it captures events from every class. To capture only the events from one class, pass that
class as `klass:`:

~~~ruby
messages = semantic_logger_events(klass: ApiClient) do
  # Only ApiClient log events created during this block are captured.
end
~~~

Passing a class replaces that class's `logger` while the block runs, so it captures only the log calls
made through that logger. Capture without a class instead when:

- the code under test logs through a logger it got some other way, such as `SemanticLogger["Name"]`
  or a logger handed to it by a framework;
- an instance of the class called `logger` before the block, since each instance keeps the first
  logger it is given; or
- you need to assert on `name`: events captured through a class are named
  `SemanticLogger::Test::CaptureLogEvents`, not after the class.

### Step 3: assert on the events

Check how many events were produced, then assert on each one with `assert_semantic_logger_event`:

~~~ruby
require_relative "test_helper"

class UserTest < ActiveSupport::TestCase
  describe User do
    it "logs message" do
      messages = semantic_logger_events do
        User.new.enable!
      end

      # How many events were logged
      assert_equal 2, messages.count, messages

      # The first event
      assert_semantic_logger_event(
        messages[0],
        level:   :info,
        message: "User enabled"
      )

      # The second event
      assert_semantic_logger_event(
        messages[1],
        level:   :debug,
        message: "Completed"
      )
    end
  end
end
~~~

Every argument other than the event itself is optional, so you assert only on what matters to the
test. The available checks are:

| Argument | Checks |
|----------|--------|
| `message` | Exact match of the text message. |
| `message_includes` | Partial (substring) match of the message. |
| `level` | Log level: `:trace`, `:debug`, `:info`, `:warn`, `:error`, `:fatal`. |
| `level_index` | Numeric form of the level. |
| `payload` | Exact match of the payload Hash. |
| `payload_includes` | Partial match: the given keys/values, ignoring any others. |
| `tags` | Tags active on the thread when logged. |
| `named_tags` | Named tags active on the thread when logged. |
| `name` | Class name of the logger. |
| `exception` | The Ruby exception that was logged. |
| `exception_includes` | Partial match of the exception's attributes, such as `{message: "timeout"}`. |
| `metric` | The metric name. |
| `metric_amount` | The metric amount. |
| `dimensions` | The metric dimensions. |
| `context` | Named contexts captured with the entry. |
| `time` | When the entry was created. |
| `duration` | Duration of a measure call, in milliseconds. |
| `backtrace` | The backtrace, if any: the one the log call supplied, or the one captured for each entry at `:error` and above. |
| `call_site` | Where the entry was logged, a `SemanticLogger::CallSite`, when the level is at or above `SemanticLogger.call_site_level`, or the log call supplied one. |
| `thread_name` | Name of the thread that logged the entry, or its object id when the thread has no name. |

An expected value that is a Class matches by type, and `:nil` asserts the attribute is `nil`, for
example `time: Time, exception: :nil`.

### Match part of a message or payload

For assertions that should not break on incidental detail, match partially.

Use `message_includes` for a substring of the message:

~~~ruby
assert_semantic_logger_event(
  messages[0],
  level:            :info,
  message_includes: "enabled"
)
~~~

Use `payload_includes` to assert specific payload keys while ignoring any extras. Compare with
`payload`, which must match the whole Hash exactly:

~~~ruby
# Exact: the payload must be exactly these keys and values
assert_semantic_logger_event(
  messages[0],
  level:   :info,
  message: "User enabled",
  payload: {first_name: "Jack", last_name: "Jones"}
)

# Partial: first_name must be present, other keys are ignored
assert_semantic_logger_event(
  messages[0],
  level:            :info,
  message:          "User enabled",
  payload_includes: {first_name: "Jack"}
)
~~~

For more examples, see the
[Rails Semantic Logger tests](https://github.com/reidmorrison/rails_semantic_logger/blob/main/test/active_record_test.rb).

## RSpec

The RSpec helpers mirror the Minitest ones: a capture helper plus matchers for asserting on the
captured events.

### Step 1: install the helpers

Require the helpers and include them, once, in `spec_helper.rb`:

~~~ruby
require "semantic_logger/test/rspec"

RSpec.configure do |config|
  config.include SemanticLogger::Test::RSpec
end
~~~

### Step 2: capture events

Wrap the code under test in `capture_semantic_logger_events`. It returns every log event created
during the block, regardless of the global default log level:

~~~ruby
events = capture_semantic_logger_events do
  User.new.enable!
end
~~~

By default it captures events from every class. To capture only the events from one class, pass that
class:

~~~ruby
events = capture_semantic_logger_events(ApiClient) do
  # Only ApiClient log events created during this block are captured.
end
~~~

Passing a class replaces that class's `logger` until the end of the example, not just the block, so
it captures only the log calls made through that logger. Log calls made after the block are added to
the same returned array, so check the event count before running more code that logs. Capture without
a class instead when:

- the code under test logs through a logger it got some other way, such as `SemanticLogger["Name"]`
  or a logger handed to it by a framework;
- an instance of the class called `logger` before the block, since each instance keeps the first
  logger it is given; or
- you need to assert on `name`: events captured through a class are named
  `SemanticLogger::Test::CaptureLogEvents`, not after the class.

### Step 3: assert on the events

Use `be_a_semantic_logger_event` to assert on a single captured event:

~~~ruby
RSpec.describe User do
  it "logs message" do
    events = capture_semantic_logger_events do
      User.new.enable!
    end

    expect(events.count).to eq(2)

    expect(events[0]).to be_a_semantic_logger_event(
      level:   :info,
      message: "User enabled"
    )

    expect(events[1]).to be_a_semantic_logger_event(
      level:   :debug,
      message: "Completed"
    )
  end
end
~~~

Every argument is optional, so you assert only on what matters to the test. The available checks are
the same as the [Minitest table above](#step-3-assert-on-the-events):

~~~ruby
expect(events[0]).to be_a_semantic_logger_event(
  level:            :info,
  message_includes: "enabled",
  payload_includes: {first_name: "Jack"}
)
~~~

As in Minitest, an expected value that is a Class matches by type, and `:nil` asserts the attribute is `nil`:

~~~ruby
expect(events[0]).to be_a_semantic_logger_event(time: Time, exception: :nil)
~~~

### Match against a list of events

`a_semantic_logger_event` is a composable alias, so it works inside `include` and other matchers:

~~~ruby
expect(events).to include(
  a_semantic_logger_event(message: "User enabled")
)
~~~

### Assert directly on a block

`log_semantic_logger_event` captures the events for you and passes if any of them match. Pass `on:`
to capture only one class's events:

~~~ruby
expect { User.new.enable! }.to(
  log_semantic_logger_event(level: :info, message: "User enabled")
)

expect { ApiClient.new.call }.to(
  log_semantic_logger_event(on: ApiClient, metric: "ApiClient/call")
)
~~~

## Metrics

The same helpers capture the metric calls (`increment`, `time`, `record`, `gauge`, and the `metric:` of log
and `measure_*` calls) as they are made, whether or not a metric appender is present, and whatever
the log level. While they capture, `collecting_metrics?` answers `true` on the logger they capture
from: every logger, or the one of the class given as `klass:`.
The blocks registered meanwhile with `observe_metrics` are called once, at the end, and what they
report is captured too.
`semantic_logger_metrics` and `assert_metric` for Minitest:

~~~ruby
metrics = semantic_logger_metrics { Signup.new.call(user) }
assert_metric(metrics, name: "users.signup", kind: :counter, value: 1)
assert_metric(metrics, name: "supplier.add_user", kind: :histogram, unit: "s", value: Float)
~~~

`capture_semantic_logger_metrics`, `a_semantic_logger_metric`, `be_a_semantic_logger_metric`, and
`record_semantic_logger_metric` for RSpec:

~~~ruby
expect { Signup.new.call(user) }.to(
  record_semantic_logger_metric(name: "users.signup", kind: :counter, value: 1)
)
~~~

See [Test metrics](metrics.html#test-metrics) for the details.

## Other test frameworks

The same approach works anywhere: replace the logger with a
`SemanticLogger::Test::CaptureLogEvents` instance. It looks and behaves like a normal logger, but
keeps the raw log events in memory instead of writing them, so your assertions are unaffected by the
configured appenders or their formats.

~~~ruby
logger = SemanticLogger::Test::CaptureLogEvents.new
~~~

The examples below stub with Minitest's `stub`, which Minitest 6 and later only define with the
`minitest-mock` gem: add it to your Gemfile and `require "minitest/mock"`. (The
`SemanticLogger::Test::Minitest` helpers do not need it.) Other frameworks use their own stubbing, for example
RSpec's `allow(SemanticLogger::Logger).to receive(:processor).and_return(logger)`.

Stub it onto a single class to capture just that class's logging:

~~~ruby
User.stub(:logger, logger) do
  # Capture all logging calls to the User logger.
end
~~~

Or stub the global processor to capture logging from every class:

~~~ruby
SemanticLogger::Logger.stub(:processor, logger) do
  # Capture all log events during the block.
end
~~~

Either way, the captured events are available as `logger.events`, and the metric calls as
`logger.metric_events`.

If you add helper methods for another framework like the Minitest ones, a pull request would be
welcome.
