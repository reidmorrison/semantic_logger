---
layout: default
title: Appenders
description: >-
  Every destination Semantic Logger writes to and how to configure it: files
  and streams, structured formats, network protocols, log aggregators, and
  error monitors.
---


**Contents**

* TOC
{:toc}

An **appender** is a destination that log entries are written to: a file, the screen, a database, or
a remote service. Semantic Logger can write to several appenders at the same time, each with its own
log level and format, all from the same log call. For example you might log colorized text to the
screen, JSON to a file, and errors to an external service simultaneously.

## Step 1: Add a destination

Every destination is added through one method, `SemanticLogger.add_appender`, usually once at startup.
The keyword you pass selects the kind of destination:

~~~ruby
# A text file
SemanticLogger.add_appender(file_name: "development.log")

# An IO stream, such as the screen
SemanticLogger.add_appender(io: $stdout)

# A built-in appender, selected by name
SemanticLogger.add_appender(appender: :elasticsearch, url: "http://localhost:9200")

# An existing Ruby or Rails logger
SemanticLogger.add_appender(logger: Logger.new($stdout))

# A metrics destination (see the Metrics guide)
SemanticLogger.add_appender(metric: :otlp, url: "http://localhost:4318")
~~~

Pass one of these keywords to each call, and call `add_appender` once for each destination, see
[Logging to several destinations at once](#logging-to-several-destinations-at-once). Given more than
one of `file_name:`, `io:`, `logger:`, `appender:`, and `metric:`, it raises an `ArgumentError`.

In a Rails app using [rails_semantic_logger](rails.html), declare them in its appenders block
instead, in `config/application.rb` or an environment file, as `appenders.add(...)` with the same
arguments. Declaring any appender there replaces the default log file and screen output, so declare
those too (see [Configuring where logs go](rails.html#configuring-where-logs-go-the-appenders-block)).
Otherwise add them wherever you configure Semantic Logger when the application boots.

## Step 2: Set the level, format, and filter

In addition to its own settings, almost every appender accepts these common options, so each
destination can keep a different subset of the logs in a different format:

| Option | Description |
|--------|-------------|
| `level` | Only write entries at this level or higher to this appender; for what it defaults to, and how it works with each logger's own level, see [Per-appender settings](config.html#per-appender-settings). |
| `formatter` | How to format the output, for example `:default`, `:color`, or `:json`. A [block given to `add_appender`](config.html#formatter-as-a-block-or-proc) takes its place. See [Custom formatters](config.html#custom-formatters). |
| `filter` | A `Regexp` or `Proc` selecting which entries this appender accepts. See [Filtering](config.html#filtering). |
| `application`, `environment`, `host` | Override the global values for this appender only. |
| `metrics` | Whether to also write metric-only entries, which have a metric but no message and no exception. Defaults to `false`. See [Metrics in log appenders](metrics.html#metrics-in-log-appenders). |

For example, write only warnings and above to a file, formatted as JSON:

~~~ruby
SemanticLogger.add_appender(file_name: "errors.log", level: :warn, formatter: :json)
~~~

## Step 3: Pick your destinations

The tables below list every built-in destination. Pick the ones you need and jump to their section
for a full example.

Appenders for third-party services need their backing gem (shown in the "Gem" column). Add it to your
`Gemfile` and run `bundle install`, or `gem install` it directly. The gem is loaded lazily the first
time the appender is used, and is never a hard dependency of Semantic Logger itself.

**Files and streams**

| Destination | `add_appender` argument | Gem |
|-------------|-------------------------|-----|
| [Text file](#text-file) | `file_name:` | |
| [IO stream](#io-streams) (`$stdout`, `$stderr`, ...) | `io:` | |
| [Another Ruby or Rails logger](#logger-log4r-etc) | `logger:` | |

**Network protocols**

| Destination | `add_appender` argument | Gem |
|-------------|-------------------------|-----|
| [HTTP(S)](#https) | `appender: :http` | |
| [TCP (+SSL)](#tcp-appender-ssl) | `appender: :tcp` | |
| [UDP](#udp-appender) | `appender: :udp` | |
| [Syslog](#syslog) | `appender: :syslog` | `syslog` (local, Ruby 3.4+), `syslog_protocol` (remote) |

**Centralized logging and log aggregators**

| Destination | `add_appender` argument | Gem |
|-------------|-------------------------|-----|
| [Elasticsearch](#elasticsearch) | `appender: :elasticsearch` | `elasticsearch` |
| [OpenSearch](#opensearch) | `appender: :opensearch` | `opensearch-ruby` |
| [Graylog](#graylog) | `appender: :graylog` | `gelf` |
| [Splunk over HTTP](#splunk-http) | `appender: :splunk_http` | |
| [Grafana Loki](#grafana-loki) | `appender: :loki` | |
| [CloudWatch Logs](#cloudwatch-logs) | `appender: :cloudwatch_logs` | `aws-sdk-cloudwatchlogs` |
| [New Relic Logs](#new-relic-logs) | `appender: :new_relic_logs` | `newrelic_rpm` |
| [OpenTelemetry over OTLP/HTTP](#otlp) | `appender: :otlp` | |
| [Logstash](#logstash) | `logger:` | `logstash-logger` |
| [logentries.com](#logentriescom) | `appender: :tcp` | |
| [loggly.com](#logglycom) | `appender: :http` | |
| [Papertrail](#papertrail) | `appender: :syslog` | `syslog_protocol` |

**Error and exception monitoring**

| Destination | `add_appender` argument | Gem |
|-------------|-------------------------|-----|
| [Bugsnag](#bugsnag) | `appender: :bugsnag` | `bugsnag` |
| [Sentry](#sentry) | `appender: :sentry_ruby` | `sentry-ruby` |
| [Honeybadger](#honeybadger-and-honeybadger-insights) | `appender: :honeybadger` | `honeybadger` |
| [Honeybadger Insights](#honeybadger-and-honeybadger-insights) | `appender: :honeybadger_insights` | `honeybadger` |
| [Rollbar](#rollbar) | via `SemanticLogger.on_log` | `rollbar` |

**Databases and message queues**

| Destination | `add_appender` argument | Gem |
|-------------|-------------------------|-----|
| [MongoDB](#mongodb) | `appender: :mongodb` | `mongo` |
| [Apache Kafka](#apache-kafka) | `appender: :kafka` | `ruby-kafka` |
| [RabbitMQ](#rabbitmq-amqp) | `appender: :rabbitmq` | `bunny` |

For metrics destinations such as OpenTelemetry (OTLP), StatsD, SignalFx, and New Relic, see
[Metrics](metrics.html#metric-appenders).

> **Tip:** To ensure no log messages are lost, prefer TCP over UDP. Because of Semantic Logger's
> asynchronous design, the performance difference between the two will not impact your application.

## Files and streams

### Text File

Log to a file, choosing a formatter to suit the reader:

~~~ruby
# Standard text:
SemanticLogger.add_appender(file_name: "development.log")

# Colorized text, for a terminal:
SemanticLogger.add_appender(file_name: "development.log", formatter: :color)

# JSON, for a machine:
SemanticLogger.add_appender(file_name: "development.log", formatter: :json)
~~~

The file is opened when the appender is added, so a bad path or insufficient permissions raise
immediately from `add_appender` instead of failing later on the logging thread.

A missing directory is created, along with any missing above it, each time the file is opened, once
the directives in the file name, such as `%Y` for the year or `%p` for the process id, are replaced.
So `file_name: "log/%Y/app.log"` writes to `log/2026/app.log`, and to `log/2027/app.log` once the
file is reopened in 2027, for example with `reopen_period: "1d"`. (`reopen_period:` takes a number
followed by `m`, `h`, or `d`, or a word for the unit, such as `"30m"`, `"1.5h"`, which is 90 minutes,
`"1d"`, or `"24hours"`.) New directories get the
permissions of the process umask, unless `permissions:` is given: then only the owner may write to
them, and those whom `permissions:` lets read the log file may read and search them, so `0o640`
creates them with `0o750`. The umask can restrict new directories further, though not the log file
itself: with a umask of `027` and `permissions: 0o644`, others may read the file but not reach it,
so create the directory beforehand when they must.

For performance the log file is not re-opened on every call, so rotate it with a copy-truncate
operation rather than deleting the file. See [Log rotation](operations.html#log-rotation).

Log files frequently contain sensitive information. By default the file is created using the process
umask (the standard Ruby behavior). To restrict access, supply `permissions:`, applied both when the
file is created and to an existing log file:

~~~ruby
# Owner read/write, group read, no access for others:
SemanticLogger.add_appender(file_name: "production.log", permissions: 0o640)
~~~

With `permissions:`, the log file must be a regular file owned by the process, with a single hard
link, that the file name names directly rather than through a symbolic link. Nothing is written to
any other file, such as a log file linked to `/dev/stdout`, nor when the file cannot be opened:
`add_appender` raises `IOError` giving the reason, and a file that fails the check when it is
reopened later, for example on a rotation, is reported and not written to until it is fixed. To log
to standard output, use `io: $stdout` instead. See
[Log file permissions](security.html#log-file-permissions).

### IO Streams

Log to any IO stream instance, such as `$stdout` or `$stderr`:

~~~ruby
# Log errors and above to standard error:
SemanticLogger.add_appender(io: $stderr, level: :error)
~~~

#### Splitting output across stdout and stderr

A common pattern routes lower severity entries to `$stdout` and warnings and errors to `$stderr`.
Semantic Logger allows one appender per console stream, so add one for each and use `level:` and/or
`filter:` to control what each writes:

~~~ruby
stdout_filter = ->(log) { %i[trace debug info].include?(log.level) }

# Informational messages to stdout:
SemanticLogger.add_appender(io: $stdout, formatter: :color, level: :trace, filter: stdout_filter)

# Warnings and above to stderr:
SemanticLogger.add_appender(io: $stderr, formatter: :color, level: :warn)
~~~

Adding a second appender for a console stream that already has one is ignored (to avoid duplicate
console output), but `$stdout` and `$stderr` are tracked separately.

### Logger, log4r, etc.

Semantic Logger can write to another logging library, either to gain the Semantic Logger interface
while still writing to an existing destination, or to reach a destination it does not support natively:

~~~ruby
ruby_logger = Logger.new($stdout)

# Log to an existing Ruby Logger instance
SemanticLogger.add_appender(logger: ruby_logger)
~~~

Note: `:trace` level messages are mapped to `:debug`.

## Structured output formats

The file, IO, and HTTP appenders can emit machine-readable output by choosing a structured
`formatter`. Each format below produces a single line per entry.

### JSON

`formatter: :json` produces output with this layout:

~~~json
{
  "timestamp": "ISO-8601",
  "level": "trace|debug|info|warn|error|fatal",
  "level_index": "0|1|2|3|4|5",
  "message": "The message text without any colorization",
  "name": "Name of the class that generated the log message. Including namespace, if any.",

  "host": "Host name",
  "application": "Application name",
  "environment": "Custom Environment name",
  "pid": "Process Id",
  "thread": "Thread name or id",
  "file": "filename",
  "line": "line number",
  "method": "Method that logged it, such as Order#submit",

  "duration_ms": "Duration in milliseconds",
  "duration": "Human readable duration",
  "tags": ["tag_name 1", "tag_name 2"],
  "named_tags": {
    "tag1": "any named tags will be inside this named_tags tag",
    "tag2": "any named tags will be inside this named_tags tag"
  },

  "payload": {
    "field1": "any custom payload fields will be inside this payload tag",
    "field2": "any custom payload fields will be inside this payload tag"
  },

  "exception": {
    "name": "Exception class name",
    "message": "Exception message",
    "stack_trace": ["line 1", "line 2"],
    "cause": {
      "name": "Exception class name",
      "message": "Exception message",
      "stack_trace": ["line 1", "line 2"]
    }
  },

  "metric": "Name of the metric",
  "metric_amount": "Size of the metric, usually 1",
  "dimensions": {"region": "The metric's dimensions, when it has any"},

  "trace_id": "32 hex digits of the trace the entry was logged in",
  "span_id": "16 hex digits of its span",
  "trace_flags": "01 when the span is sampled, 00 when not"
}
~~~

Notes:

* The layout above is formatted for readability. The real output is a single line terminated by one
  newline, with no embedded newlines.
* A field with a `nil` value is excluded from the output.
* An exception, and each exception that caused it, is named as Ruby names its class in
  `Exception#inspect`, as every formatter names it: by the constant the class was assigned to, even
  when the class overrides `self.name`, or for an anonymous class by the class as Ruby writes it,
  such as `#<Class:0x000...>`. Its `message` is always a String: when the exception's `#message`
  raises, such as one that reads a record that is nil, the message it was raised with is written
  instead.
* `trace_id`, `span_id`, and `trace_flags` link the entry to the trace it was logged in, so that a log
  agent that reads the file, such as the OpenTelemetry Collector's `filelog` receiver, can link it to
  its trace. When the `opentelemetry-api` gem is loaded, as it is by any OpenTelemetry instrumentation,
  they are those of the span that was current on the thread that logged the entry. Without it, or
  outside a span, they are taken from the `trace_id` and `span_id` named tags, when they hold valid
  hex ids, and `trace_flags` is left out; the named tags are still written as they are. An entry
  logged outside a trace has none of them. The appenders that write `:json` by default, `:http`, `:tcp`,
  `:udp`, `:kafka`, `:rabbitmq`, and `:cloudwatch_logs`, write them too.
* To also log the detail Ruby adds to an exception's message, such as did_you_mean suggestions, as
  `exception.details`, enable `log_exception_details`: `formatter: {json: {log_exception_details: true}}`.
  See [Exception details](config.html#exception-details).

#### Reading the file with an OpenTelemetry agent {#json-filelog}

In production, write the `:json` file on the host and let a local agent read it and send it on: the
agent then owns the network, its retries, and a buffer on disk, so that a backend that is down never
slows the application. [examples/filelog/filelog.yaml](https://github.com/reidmorrison/semantic_logger/blob/main/examples/filelog/filelog.yaml)
is a `filelog` receiver for the file, the same for each agent below, and
[filelog.alloy](https://github.com/reidmorrison/semantic_logger/blob/main/examples/filelog/filelog.alloy)
is the same in Grafana Alloy's syntax. Each line becomes one OpenTelemetry log record: its `message` the
body, its `timestamp` and `level` the record's time and severity, `trace_id`, `span_id`, and
`trace_flags` the record's trace, the logger `name` its instrumentation scope, `application`, `host`,
`environment`, and `pid` its resource (`service.name`, `host.name`, `deployment.environment.name`, and
`process.pid`), and `thread` the attribute `thread.name`. The other fields, such as `payload` and
`named_tags`, stay attributes. An entry without a message has no body, unless it has an exception,
which then is its body, as `ArgumentError: the message`, as `:otlp` writes it. A line that is not JSON,
such as a crash dump, is sent on with its text as the body. So is a JSON line without a `level`, which
another process wrote, unless it has a `message`, with its fields as attributes too.

~~~ruby
SemanticLogger.add_appender(file_name: "/var/log/app/production.log", formatter: :json)
~~~

Add the receiver to the agent's own configuration, with its exporter, list its storage extension,
`file_storage/semantic_logger`, under `service.extensions`, and point `SEMANTIC_LOGGER_LOGS`
at the files (default `/var/log/app/*.log`) and `FILELOG_STORAGE_DIR` at a persistent directory, where
it keeps how far it has read each file.

| Agent | Configuration | Tested with |
|-------|---------------|-------------|
| OpenTelemetry Collector (contrib) | `filelog.yaml` | `otel/opentelemetry-collector-contrib:0.166.0` |
| Datadog Agent's DDOT Collector | `filelog.yaml`, in `otel-config.yaml` | `datadog/agent:7.86.0-full` |
| Elastic EDOT Collector | `filelog.yaml` | `elastic-otel-collector:9.5.7` |
| Grafana Alloy | `filelog.alloy`, run with `--stability.level=public-preview` | `grafana/alloy:v1.22.0` |

[examples/filelog/test.rb](https://github.com/reidmorrison/semantic_logger/blob/main/examples/filelog/test.rb)
runs each agent in Docker against a file that Semantic Logger wrote, and checks every record it sends.
Recent Collectors log that `filelog` is a deprecated name for `file_log`: the old name is kept, since
it works in every agent tested.

### Fluentd

`formatter: :fluentd` is the same as `:json`, except it renames the log level fields to `severity` and
`severity_index` so they are recognized by the Kubernetes Fluentd log collector:

~~~ruby
SemanticLogger.add_appender(io: $stdout, formatter: :fluentd)
~~~

Differences from `:json`:

* `level` / `level_index` become `severity` / `severity_index`.
* `host` is excluded by default (under Fluentd it is usually the not-very-useful container id). Pass
  `log_host: true` to include it.
* The process fields `pid`, `thread`, `file`, `line`, and `method` are excluded by default. Pass
  `need_process_info: true` to include them.

Construct the formatter explicitly to override these defaults:

~~~ruby
formatter = SemanticLogger::Formatters::Fluentd.new(log_host: true, need_process_info: true)
SemanticLogger.add_appender(io: $stdout, formatter: formatter)
~~~

### ECS (Elastic Common Schema)

`formatter: :ecs` emits each entry using the nested field names of the
[Elastic Common Schema](https://www.elastic.co/docs/reference/ecs) (targeting ECS 8.x), so logs
integrate cleanly with Filebeat and the Elastic stack without an ingest pipeline to rename fields. The
typical deployment writes ECS JSON to stdout or a file and lets Filebeat or Elastic Agent ship it to
Elasticsearch:

~~~ruby
SemanticLogger.add_appender(io: $stdout, formatter: :ecs)
SemanticLogger.add_appender(file_name: "production.log", formatter: :ecs)
~~~

Semantic Logger fields map to ECS as follows:

| Semantic Logger | ECS |
| :--- | :--- |
| `time` | `@timestamp` |
| `level` | `log.level` |
| `name` | `log.logger` |
| `file` / `line` | `log.origin.file.name` / `log.origin.file.line` |
| `method` | `log.origin.function` |
| `message` | `message` |
| `thread` | `process.thread.name` |
| `pid` | `process.pid` |
| `host` | `host.hostname` |
| `application` | `service.name` |
| `environment` | `service.environment` |
| `exception` | `error.type` / `error.message` / `error.stack_trace` (the stack trace followed by each cause; with `log_exception_details`, the message followed by the exception's details) |
| `duration` | `event.duration` (nanoseconds) |
| `tags` | `tags` |
| `named_tags` | `labels.*` |
| `payload`, `metric`, `metric_amount`, `dimensions` | `<namespace>.payload.*`, `<namespace>.metric`, `<namespace>.metric_amount`, `<namespace>.dimensions` (see below) |

ECS reserves the top-level field names it defines, so Semantic Logger data with no native ECS home
(`payload`, `metric`, `metric_amount`, and `dimensions`) is nested under a custom top-level namespace,
`semantic_logger` by default. A proper-noun namespace is
[the approach ECS recommends](https://www.elastic.co/docs/reference/ecs/ecs-custom-fields-in-ecs) for
custom fields, since it never collides with a current or future ECS field. So a payload field
`order_id` is written as `semantic_logger.payload.order_id`. Rename the namespace with `namespace:`:

~~~ruby
formatter = SemanticLogger::Formatters::Ecs.new(namespace: "my_app")
SemanticLogger.add_appender(io: $stdout, formatter: formatter)
~~~

Or set `namespace: nil` to put them in ECS `labels` instead, alongside the named tags, as
`labels.payload.*`, `labels.metric`, `labels.metric_amount`, and `labels.dimensions`:

~~~ruby
formatter = SemanticLogger::Formatters::Ecs.new(namespace: nil)
SemanticLogger.add_appender(io: $stdout, formatter: formatter)
~~~

### Logfmt

`formatter: :logfmt` emits each entry as a single line of `key=value` pairs in
[logfmt](https://brandur.org/logfmt) format, common with Heroku and Grafana Loki tooling:

~~~ruby
SemanticLogger.add_appender(io: $stdout, formatter: :logfmt)
~~~

~~~
timestamp="2024-07-20T08:32:05.375276Z" level="info" name="MyClass" message="Hello World" tag="success"
~~~

Notes:

* The timestamp is ISO 8601, under the key `timestamp` unless the formatter's `time_key` is set
  (`formatter: {logfmt: {time_key: :ts}}`). All values are quoted and escaped, so a newline in the
  data cannot forge or split a record.
* Keys (from tags, named tags, and the payload) cannot be quoted in logfmt, so spaces, control
  characters (including the Unicode line and paragraph separators), invisible format characters
  (such as a zero width space), `=`, and `"` in a key are replaced with `_`, and invalid UTF-8 is
  dropped. For example the tag `second breakfast` is emitted as `second_breakfast=true`.
* Named tags and payload fields are merged into the top-level `key=value` pairs. A key named like
  one of the entry's own fields (the time key, `level`, `name`, `message`, `duration`,
  `duration_ms`, `tag`, or an exception field) is emitted with its source as a prefix, so that
  logged data cannot replace those fields: `payload.level="fatal"`, `named_tags.message="..."`, or
  `tags.message=true`. A key that starts with `tags.`, `named_tags.`, or `payload.` is prefixed
  too, as in `payload.named_tags.level`, so that it cannot pass for another source's field.
* Other keys that are the same once encoded, including keys that only differ by type (such as
  `:user` and `"user"`), are emitted once, with the value from the later source: the payload wins
  over named tags, and named tags over tags.
* Unnamed tags are emitted as keys with a `true` value.
* A nested value, such as a Hash or an Array in the payload, is emitted as its JSON text, quoted:
  `user="{\"id\":7}"`.
* `tag="success"` is emitted on every entry, becoming `tag="exception"` when the entry carries an
  exception, which is then included as the fields `exception_name`, `exception_message`,
  `stack_trace`, and, when the exception has a cause, `cause`. With `log_exception_details: true`
  (off by default), the detail Ruby adds to the exception's message is included as
  `exception_details`; see [Exception details](config.html#exception-details).

### OTLP JSON Lines {#otlp-json-lines}

`formatter: :otlp_json_lines` writes each entry as one line of OTLP JSON: a `LogsData` holding the
resource of the process, the instrumentation scope named after the entry's logger, and its OTLP log
record, as the [`:otlp` appender](#otlp) sends it, trace included. The OpenTelemetry Collector's
[`otlpjsonfile` receiver](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/receiver/otlpjsonfilereceiver)
reads such a file as it is, with no parsing to configure. That receiver is in the Collector's contrib
build, but not in Grafana Alloy, Datadog's DDOT, or Elastic's EDOT, which read the [`:json`](#json)
format with their `filelog` receiver instead.

~~~ruby
SemanticLogger.add_appender(file_name: "log/otlp.jsonl", formatter: :otlp_json_lines)
~~~

Notes:

* [examples/filelog/otlp_json_file.yaml](https://github.com/reidmorrison/semantic_logger/blob/main/examples/filelog/otlp_json_file.yaml)
  is the Collector's receiver for these files, tested with `otel/opentelemetry-collector-contrib:0.166.0`
  by `examples/filelog/test.rb`. Point `SEMANTIC_LOGGER_OTLP_LOGS` at them (default
  `/var/log/app/*.jsonl`).
* Rotating the file is left to the file appender, with `reopen_period:`, `reopen_size:`, or an external
  tool followed by `SemanticLogger.reopen`.
* Each line holds at most `max_bytes:`, 1 MiB by default, the most that the receiver reads of one line
  unless its `max_log_size` is raised. A longer line is cut until it fits, the largest part of its
  record first: the text of the body or of an attribute, such as the exception's stack trace or a
  large payload value, is cut, ending with `...[truncated]`, and an attribute that is not text, or
  whose text is too short to cut, is dropped, counted in the record's `droppedAttributesCount`. A line
  that still does not fit, such as when `max_bytes:` is smaller than the resource, is written as it is.
* The resource takes `application:`, `host:`, `environment:`, and `resource_attributes:` given to the
  formatter over `OTEL_SERVICE_NAME` and `OTEL_RESOURCE_ATTRIBUTES`, which win over the appender's own
  application, host, and environment. Each line holds the `process.pid` and the
  `service.instance.id` of the process that wrote it.
* The resource follows the appender's application, host, and environment as they change, such as
  when a framework sets `SemanticLogger.application` after the first line.
* Hashes in the payload and named tags are flattened into dotted attribute names, as for `:otlp`;
  `flatten: false` writes them as maps, and the other options of the `:otlp` formatter, such as
  `log_exception_details:`, apply too:
  `formatter: {otlp_json_lines: {flatten: false, max_bytes: 4 * 1024 * 1024}}`.

## Network protocols

### HTTP(S)

The HTTP appender sends JSON to most services that accept log messages over HTTP or HTTPS:

~~~ruby
SemanticLogger.add_appender(appender: :http, url: "http://localhost:8088/path")

# For HTTPS, just change the scheme:
SemanticLogger.add_appender(appender: :http, url: "https://localhost:8088/path")
~~~

The JSON being sent can be customized with a formatter:

~~~ruby
formatter = Proc.new do |log, logger|
  h = log.to_h(logger.host, logger.application)

  # Change time from iso8601 to seconds since epoch
  h[:timestamp] = log.time.utc.to_f

  # Render to JSON
  h.to_json
end

SemanticLogger.add_appender(appender: :http, url: "https://localhost:8088/path", formatter: formatter)
~~~

#### Query parameters

Some log servers are configured through the query string of the ingestion url rather than through
headers or the body. A query string on `url:` is kept and sent with every request that submits log
data, for example when pointing at
[VictoriaLogs](https://docs.victoriametrics.com/victorialogs/data-ingestion/):

~~~ruby
SemanticLogger.add_appender(
  appender: :http,
  url:      "http://localhost:9428/insert/jsonline?_msg_field=message&_time_field=timestamp"
)
~~~

The query is applied after the request path, so it also works for the appenders built on top of the
HTTP appender (`:elasticsearch_http`, `:splunk_http`, `:loki`, `appender: :otlp`, and the `:otlp` and
`:signalfx` metric appenders), each of which appends its own path to the url. (The `:otlp` appenders
append `/v1/logs` or `/v1/metrics` only to `url:`; they post to an `endpoint:` as it is.) For example:

~~~ruby
SemanticLogger.add_appender(
  appender: :elasticsearch_http,
  url:      "http://localhost:9428/insert/elasticsearch?_msg_field=message&_time_field=timestamp"
)
~~~

#### Batching

By default each entry is sent in its own HTTP request. To send multiple entries in one request as a
JSON array, enable batching with `batch: true`. This suits endpoints that accept an array and create
one document per element, such as the
[Filebeat http_endpoint input](https://www.elastic.co/guide/en/beats/filebeat/current/filebeat-input-http_endpoint.html):

~~~ruby
SemanticLogger.add_appender(appender: :http, url: "http://localhost:8088/path", batch: true)
~~~

The formatter formats the whole batch with its `#batch(logs, logger)`, as the default `:json`
formatter does. `add_appender` raises an `ArgumentError` for a formatter that cannot, such as a
[formatter block](config.html#formatter-as-a-block-or-proc), given with `batch: true`.

`:elasticsearch_http` cannot be batched, since Elasticsearch indexes a batch of entries only through
its bulk API, and rejects a JSON array: `add_appender` raises an `ArgumentError` for it with
`batch: true`. To send the entries in batches, use the [Elasticsearch appender](#elasticsearch),
which sends them in bulk requests.

With batching the appender runs on its own thread and flushes once `batch_size` entries have
accumulated (default 300) or `batch_seconds` have elapsed (default 5), whichever comes first:

~~~ruby
SemanticLogger.add_appender(
  appender:      :http,
  url:           "http://localhost:8088/path",
  batch:         true,
  batch_size:    100,
  batch_seconds: 10
)
~~~

#### When the server cannot be reached

The HTTP appender, and every appender built on it (`:elasticsearch_http`, `:splunk_http`, `:loki`,
`:otlp`, and the `:otlp` and `:signalfx` metric appenders), connects to the server when it is added,
and again when it is reopened, such as after a fork. When it cannot connect, it reports that to the
internal logger as `Could not connect`, rather than raising, and the next request connects. That is
when the host name does not resolve, the server cannot be reached, or it refuses the connection, does
not accept it within `open_timeout`, or resets it during the TLS handshake, such as while a collector
is not listening yet as the application starts. It is also when the host name is misspelled, which
then fails every request: check the internal logger when entries do not arrive. Any other failure,
such as a server certificate that does not verify, or a server that closes the connection during the
TLS handshake, still raises from `add_appender`.

With `async: true` or `batch: true`, a request that could not connect is written again later, as
described below. An appender added without either is written to by the thread that writes every
appender's entries, or by the application's thread in sync mode, which discards the entry once it
fails, and while its server cannot be reached, that thread waits up to `open_timeout` for each entry.
Pass `async: true` or `batch: true` when the server may be down.

#### When the server does not accept a request

An entry is written once the server answers its request with a 2xx status. The HTTP appender, and
the log appenders built on it (`:elasticsearch_http`, `:splunk_http`, and `:loki`), handle any other
answer by its status, as below. The `:otlp` and `:signalfx` metric appenders send each interval's
metrics in one request, and keep a request that the server asked to send again, or could not be
reached for, to send with the next interval instead; see
[Intervals, flushes, and outages](metrics.html#intervals-flushes-and-outages).

* A 4xx other than 408 and 429, such as `400 Bad Request` or `401 Unauthorized`, rejects the request
  itself, so sending it again cannot succeed. With `async: true` or `batch: true`, its entries are
  discarded straight away. When the server rejects a batch, which is sent in one request, for the
  entries it holds, with `400 Bad Request`, `413 Content Too Large`, or `422 Unprocessable Content`,
  the batch is first split up and sent again in parts, so that only the entries in the parts the
  server rejects are discarded. Any other such 4xx, such as `401 Unauthorized`, `403 Forbidden`, or
  `404 Not Found`, rejects the request whatever it holds, so the whole batch is discarded at once.
* `408 Request Timeout`, `429 Too Many Requests`, or `503 Service Unavailable` asks to send the
  request again later, and the server did not store the entries. With `async: true` or
  `batch: true`, the worker thread [backs off](operations.html#retry-a-failing-appender), then sends
  the same entry or batch again, so that it is written once the server is back, ahead of the entries
  logged meanwhile, which wait on the queue. Once the server has answered it in this way after it
  was sent again 3 times, it is discarded, and the worker thread carries on with the next one once
  it has backed off, so that a request the server keeps turning away, such as one it answers with a
  `429` that never clears, does not hold up the others.
* Any other status, such as `500 Internal Server Error`, `502 Bad Gateway`, `504 Gateway Timeout`,
  or a redirect, is a problem with the destination too, but the entry or batch is not sent again: a
  `500` often comes again for the same request, and a proxy can answer a `502` or `504` once the
  server behind it has stored it. With `async: true` or `batch: true`, it is discarded straight
  away, and the worker thread backs off before sending the next one.

A request that the appender could not send, since it could not connect to the server (the name does
not resolve, the server cannot be reached, or it refuses the connection or does not accept it within
`open_timeout`, or, when the request starts the connection, the operating system timed out the
connect, or the server reset it during the TLS handshake), is sent again in the same way as a `503`, but without counting towards the 3 times:
the server has not answered it, so an outage loses no entries until the worker thread gives up. A
request that failed once it was sent, such as one whose answer did not come within `read_timeout`,
or whose connection was reset, is discarded instead, after the same back-off, since the server may
have stored its entries. While a flush is waiting, such as the one at exit, a request that fails is
discarded rather than sent again, and so are the entries queued after it, ahead of the flush,
without being sent; see [Retry a failing appender](operations.html#retry-a-failing-appender).

The worker thread stops for good after `async_max_retries` (default `100`) failures in a row,
discarding the entry or batch it was sending; pass `async_max_retries: -1` to keep trying through a
long outage.

The discarded entries are counted as `failed` in `SemanticLogger.stats`, and reported to the internal
logger with the status code, the url without its credentials, and the start of the response body.
Without `async:` or `batch:`, each request that fails is reported in the same way, and while the
process exits, once a request fails other than by the server rejecting it (a 4xx status other than
408 and 429), the appender is given no more entries for the rest of the flush at exit, rather than
have the flush at exit wait for each one to fail in turn; see
[Retry a failing appender](operations.html#retry-a-failing-appender).

While the worker thread backs off, the entries logged meanwhile wait on the appender's own queue, as
they already did while the server could not be reached. Once that queue is full (`max_queue_size`,
default `10,000`), the thread that writes to every appender waits for room in it, so the other
appenders stop receiving entries as well, and once the main queue is full too, so does every logging
call, until the server accepts requests again. To keep logging while the server is unavailable, add
the appender with `non_blocking: true` as well, so that once its queue is full, its entries are
dropped and counted instead (see
[Drop messages instead of blocking](operations.html#drop-messages-instead-of-blocking)):

~~~ruby
SemanticLogger.add_appender(
  appender:     :http,
  url:          "http://localhost:8088/path",
  batch:        true,
  non_blocking: true
)
~~~

When the server rejects every request with a `401`, `403`, or `404`, for example because the
password or the path is wrong, each batch is discarded with its first request, and reported once. A
server that answers `400` for a problem with its own configuration rejects every part of each batch
too, which takes about two requests for each entry in the batch. The `:splunk_http` appender tells
those apart for Splunk's HTTP Event Collector, see [Splunk HTTP](#splunk-http).

### TCP Appender (+SSL)

The TCP appender sends JSON or other formatted messages to services that accept log messages over TCP,
optionally with SSL:

~~~ruby
# Plain TCP:
SemanticLogger.add_appender(appender: :tcp, server: "localhost:8088")

# TCP with SSL:
SemanticLogger.add_appender(appender: :tcp, server: "localhost:8088", ssl: true)

# With a self-signed certificate, or one from a private certificate authority, trust that
# certificate instead of disabling verification:
SemanticLogger.add_appender(
  appender: :tcp,
  server:   "localhost:8088",
  ssl:      {ca_file: "/path/to/ca.pem"}
)
~~~

Customize the message with a formatter:

~~~ruby
formatter = Proc.new do |log, logger|
  h = log.to_h(logger.host, logger.application)
  h[:timestamp] = log.time.utc.to_f # seconds since epoch
  h.to_json
end

SemanticLogger.add_appender(appender: :tcp, server: "localhost:8088", formatter: formatter)
~~~

The `server:` is `"host:port"`, with an IPv6 address in brackets, such as `"[::1]:8088"`. A host name
is connected to at any of its addresses, IPv4 or IPv6. Pass several servers as `servers:` to try
the next when one cannot be connected to, in the order given, or shuffled for each connection with
`policy: :random`.

| Option | Description |
|--------|-------------|
| `server:`, `servers:` | The server, or the servers to try in turn. |
| `policy:` | `:ordered` (the default) or `:random`. |
| `connect_timeout:` | Seconds to wait for a server's host name to be looked up, and then for it to accept the connection; a negative value waits as long as it takes. Default: 10. |
| `write_timeout:` | Seconds to wait for a write to complete; a negative value waits as long as it takes, which can hold up the flush at exit while the server does not read. Default: 60. |
| `keepalive:` | Whether to turn on TCP keepalive. Default: true. |
| `ssl:` | `true`, or the parameters of an `OpenSSL::SSL::SSLContext`, such as `ca_file:`, plus `handshake_timeout:`, the seconds to wait for the TLS handshake (default `connect_timeout:`). The server's certificate and host name are verified unless the parameters say otherwise. |

The appender connects when it is added. When it cannot, such as when the server is down as the
application starts, it reports that to the internal logger rather than raising, and connects at the
next write. When it is reopened, such as after a log rotation, and cannot connect, it reports that
too, and keeps the connection it has, if any.

The appender connects to each server once. When it cannot connect to any of them, or the TLS
handshake fails, such as for a certificate that does not verify, it writes nothing, and writes the
entry again after its back-off, without counting it as failed, so that an outage loses no entries
until `async_max_retries` (see [Operations](operations.html)). A write to a connection that the
server reset or closed before any of it was sent, such as one that was idle, is written once more at
once, on a new connection, as is one to a connection that failed, such as a host that became
unreachable. One that otherwise fails before any of it was sent, such as by timing out, is written
again after the back-off instead, so that the worker thread does not wait twice at once. One that fails after part of
it was sent is not written again, so that the server never gets an entry twice, and is counted as
failed.

Before each write, the appender discards anything that the server sent, such as a banner or an error
message, to find out whether the server has since closed the connection. Each write discards at most
16 MiB, for up to about half a second, which is not part of `write_timeout:`, and then takes the
connection as open. So a server that never stops sending can delay every entry by that long.

The TCP and UDP appenders separate records with a newline, so they default to the JSON formatter,
which escapes embedded newlines and is safe with untrusted data. If you switch to a text formatter
such as `:default` or `:color`, enable `escape_control_chars` so a newline in the logged data cannot
forge a record. Those formatters still write an entry with an exception over several lines (the
exception, then its backtrace), so a receiver that frames records by newline splits such an entry;
use the JSON formatter or the `:syslog` formatter when every record must be a single line:

~~~ruby
SemanticLogger.add_appender(
  appender:  :tcp,
  server:    "localhost:8088",
  formatter: {default: {escape_control_chars: true}}
)
~~~

### UDP Appender

The UDP appender sends JSON or other formatted messages over UDP:

~~~ruby
SemanticLogger.add_appender(appender: :udp, server: "localhost:8088")
~~~

The `server:` is `"host:port"`. Write an IPv6 address in brackets, as a URL does, such as
`server: "[::1]:8088"`. A host name with an IPv4 address is sent to over IPv4, even when the
resolver returns its IPv6 address first, as it does for `localhost` on macOS. It is sent to over
IPv6 when it has only IPv6 addresses, or when the socket cannot connect over IPv4, such as on a
machine with no IPv4 route. Its IPv6 addresses are looked up only when the resolver answers that it
has no IPv4 address, or when the socket cannot connect to any of them. When looking up its IPv4
addresses fails for another reason, such as a resolver that does not answer in time, it does not
connect. On Linux with glibc, that includes a name whose
only addresses are IPv6 ones in `/etc/hosts`, while DNS cannot be reached: its IPv4 lookup then
fails, rather than finding no address. On Ruby 3.2 and JRuby, whose `SocketError` does not say why
a lookup failed, the IPv6 addresses are looked up after any failure.

When the appender cannot connect as it is added, such as while the host name does not resolve, it
reports `Could not connect` to the internal logger rather than raising, and the next write connects.
That includes a misspelled host name, which fails every write: check the internal logger when entries
do not arrive. An entry is discarded when its write cannot connect. Until one can, each write looks
the host name up again, which can hold up the thread that writes every appender's entries when the
resolver is slow to answer: pass `async: true` to give the appender a thread of its own, and
`non_blocking: true` so that its entries are dropped once its queue is full, rather than holding up
logging to every appender (see
[Drop messages instead of blocking](operations.html#drop-messages-instead-of-blocking)). That thread
stops for good after `async_max_retries` (default `100`) failures in a row, such as writes that
cannot connect. To keep trying through a long outage, pass `async_max_retries: -1`, always with
`non_blocking: true`: without it, a server that never becomes available, such as one whose name is
misspelled, blocks logging for good once the queues are full.

When the appender cannot connect as it is reopened, it keeps the socket it has, if any. Its own
`reopen` raises the error, unless it was added with `async: true`, when its thread reports the error
to the internal logger. `SemanticLogger.reopen`, and the reopen after a fork, report it too. A `server:` that is not `"host:port"` still raises `ArgumentError` as the
appender is added.

Pass `metrics: true` to also send metric-only entries, which have a metric but no message and no
exception.

Customize the message with a formatter:

~~~ruby
formatter = Proc.new do |log, logger|
  h = log.to_h(logger.host, logger.application)
  h[:timestamp] = log.time.utc.to_f # seconds since epoch
  h.to_json
end

SemanticLogger.add_appender(appender: :udp, server: "localhost:8088", formatter: formatter)
~~~

### Syslog

Log to a local Syslog daemon. Since Ruby 3.4 `syslog` is a bundled gem, so add `gem "syslog"` to the
Gemfile:

~~~ruby
SemanticLogger.add_appender(appender: :syslog)
~~~

Log to a remote Syslog server over TCP (the `syslog_protocol` gem is required).
The default packet size is 1024 bytes:

~~~ruby
SemanticLogger.add_appender(appender: :syslog, url: "tcp://myloghost:514", max_size: 2048)
~~~

As with the [TCP appender](#tcp-appender-ssl), a server that cannot be connected to as the appender is added is
reported to the internal logger rather than raised, and the next write connects.

`max_size` also applies when `formatter:` names the `:syslog` or `:syslog_cee` formatter. A
formatter passed as an instance uses its own `max_size`, which also defaults to 1024 bytes:

~~~ruby
SemanticLogger.add_appender(appender: :syslog, url: "udp://myloghost:514", formatter: :syslog_cee, max_size: 2048)
~~~

Or over UDP (the `syslog_protocol` gem is required):

~~~ruby
SemanticLogger.add_appender(appender: :syslog, url: "udp://myloghost:514")
~~~

An IPv6 address is written in brackets, such as `udp://[::1]:514`. The host is looked up when the
appender is added or reopened, rather than for each entry. As UDP does not wait for the server, an
entry sent while no server listens is lost, without an error.

Set the facility with one of Ruby's `::Syslog::LOG_*` facility constants (the default is
`::Syslog::LOG_USER`). For remote syslog without the `syslog` gem, the same constants are available
from `SemanticLogger::Formatters::Syslog`, for example `SemanticLogger::Formatters::Syslog::LOG_LOCAL0`:

~~~ruby
SemanticLogger.add_appender(appender: :syslog, url: "udp://myloghost:514", facility: ::Syslog::LOG_LOCAL0)
~~~

The `facility:`, `level_map:`, and `max_size:` options also apply when `formatter:` names the `:syslog` or
`:syslog_cee` formatter, for example `formatter: :syslog_cee`. Options given to the formatter itself,
as in `formatter: {syslog: {facility: ::Syslog::LOG_LOCAL1}}`, take precedence. A formatter passed
as an instance keeps its own settings.

Over TCP or UDP, each record's header holds the host name and the application name, as its tag. The
`syslog_protocol` gem that builds the record allows only printable ASCII characters other than the
space in either, and up to 32 in the tag, so any other character is left out, and the application
name is cut to 32 characters:
an application named `"Café Orders"` is written as `CafOrders`. A name with no character left is
written as `localhost` or `SemanticLogger`.

Add a filter to exclude noisy entries such as health checks:

~~~ruby
SemanticLogger.add_appender(
  appender: :syslog,
  url:      "udp://myloghost:514",
  filter:   Proc.new { |log| log.message !~ /(health_check|Not logged in)/ }
)
~~~

Syslog frames each record, so embedded newlines or other control characters in untrusted data could
forge or split records. The syslog formatters therefore escape control characters by default. The
`:syslog` formatter also escapes the newlines between an exception and its backtrace lines (written
as `\n`), so that an entry with an exception is a single line. To pass control characters through
unchanged, which also restores the multi-line exception layout:

~~~ruby
SemanticLogger.add_appender(
  appender:  :syslog,
  url:       "tcp://myloghost:514",
  formatter: {syslog: {escape_control_chars: false}}
)
~~~

Note: `:trace` level messages are mapped to `:debug`.

## Centralized logging and aggregators

### Elasticsearch

Forward all log entries to Elasticsearch (requires the `elasticsearch` gem). By default entries are
written to a daily index named `semantic_logger-YYYY.MM.DD`, so search them in Kibana with a data view
of `semantic_logger-*` and the time field `timestamp`. `index:` sets the name before the date, and
`date_pattern:` the date, such as `"%Y.%m"` for a monthly index:

~~~ruby
SemanticLogger.add_appender(
  appender: :elasticsearch,
  url:      "http://localhost:9200",
  index:    "my-index"
)
~~~

With `data_stream: true`, entries are written to the data stream that `index:` names, without a
date, and the default formatter writes the time under `@timestamp`, which a data stream requires.
Elasticsearch creates the data stream with the first entry when an index template that enables data
streams matches its name; otherwise it creates an ordinary index of that name:

~~~ruby
SemanticLogger.add_appender(
  appender:    :elasticsearch,
  url:         "http://localhost:9200",
  index:       "my-logs",
  data_stream: true
)
~~~

The appender sends its entries in bulk requests, a batch at a time by default. When Elasticsearch
indexes only some of the entries of a request, the entries it indexed are not sent again. It rejects
an entry with status 429 when its write queue is full, so those entries alone are sent again, up to 3
times, after waiting 0.2, 0.4, then 0.8 seconds. That holds up the thread that writes the entries for
waits of at most 1.4 seconds for a request, plus up to 3 more bulk requests. It is the appender's own
thread when it writes in batches, as it does by default, or with `async: true`. With `batch: false`,
and without `async: true`, it is the thread that writes to every appender, so the other appenders
wait too; with `SemanticLogger.sync!`, that is the thread that logged, and every other thread that
logs waits for it. The entries still not indexed are discarded, and reported to the internal logger.

### OpenSearch

Forward all log entries to OpenSearch, for example AWS OpenSearch (requires the `opensearch-ruby`
gem). OpenSearch is a fork of Elasticsearch and uses the same bulk indexing API, so this appender
accepts the same options as [Elasticsearch](#elasticsearch), and sends again the entries rejected
with status 429 in the same way. Use it instead of the Elasticsearch appender when talking to an
OpenSearch server, since recent `elasticsearch` gems reject non-Elasticsearch servers with an
`Elasticsearch::UnsupportedProductError`:

~~~ruby
SemanticLogger.add_appender(
  appender:    :opensearch,
  url:         "http://localhost:9200",
  index:       "my-index",
  data_stream: true
)
~~~

### Graylog

Send log entries to a [Graylog](https://www.graylog.org) server (requires the `gelf` gem). Data is
sent as JSON, so all of the semantic structure is retained rather than being flattened into text.

Over TCP:

~~~ruby
SemanticLogger.add_appender(appender: :graylog, url: "tcp://localhost:12201")
~~~

Or over UDP:

~~~ruby
SemanticLogger.add_appender(appender: :graylog, url: "udp://localhost:12201")
~~~

The GELF `facility` is the application name; set another with `gelf_options: {facility: "my_app"}`.
Note: `:trace` level messages are mapped to `:debug`.

When the appender cannot connect over TCP as it is added, such as while the server is down or its
name does not resolve, it reports `Could not connect` to the internal logger rather than raising, and
the next write connects. That includes a misspelled host name: check the internal logger when entries
do not arrive. An entry is discarded when its write cannot connect. Until one can, each write tries
again, which can hold up the thread that writes every appender's entries: pass `async: true` and
`non_blocking: true` when the server may be down, as for [UDP](#udp-appender), which also describes the retry
limit. A TLS failure, such as a certificate that does not verify, or a server that closes the
connection during the TLS handshake, still raises as it is added. So does a url without a port from 1
to 65535, over TCP, whether the url or the `protocol:` of `gelf_options:` chooses it.

### Splunk HTTP

To write to the Splunk HTTP Collector, follow the Splunk instructions to enable the
[HTTP Event Collector](http://dev.splunk.com/view/event-collector/SP-CAAAE7F) and generate a token:

~~~ruby
SemanticLogger.add_appender(
  appender: :splunk_http,
  url:      "http://localhost:8088/services/collector/event",
  token:    "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
)
~~~

For HTTPS, change the URL scheme to `https`. Once entries have been sent, open the Splunk web
interface, select Search, limit to the new host (`host=hostname`), switch to table view, and select
the interesting columns: `host`, `duration`, `name`, `level`, `message`.

To send many entries in each request, add it with `batch: true`. Each request then holds the entries
of a batch as event objects stacked one after the other, each one what the appender sends for that
entry on its own, the batch format of Splunk's
[Format events for HTTP Event Collector](https://help.splunk.com/en/splunk-enterprise/get-started/get-data-in/10.6/get-data-with-http-event-collector/format-events-for-http-event-collector):

~~~ruby
SemanticLogger.add_appender(
  appender: :splunk_http,
  url:      "http://localhost:8088/services/collector/event",
  token:    "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx",
  batch:    true
)
~~~

A batch needs a formatter that formats each entry as exactly one event object, with its `event`
field, as the default formatter does. The collector names an event it rejects by its position in the
request, which the appender takes as the position of the entry in the batch. So do not add it with
`batch: true` and a formatter such as `:json`, whose objects the collector rejects, or one that
formats an entry as more than one event.

The HTTP Event Collector answers `400` both for the entries a request holds and for its own
configuration, and says which with the `code` and `text` in its response. When it rejects a request
for its configuration (an incorrect index, a missing or invalid data channel, acknowledgement
disabled, query string authorization not enabled, or an invalid or disabled token), a batch is
discarded at once and reported once to the internal logger with that text, such as
`"Incorrect index"`, rather than split up to find the entries at fault. When it rejects a batch at
one of its entries, such as with `"Invalid data format"`, it says which one, and has already indexed
those before it: that entry is discarded, and only the entries after it are sent again, so that none
is indexed twice. A `400` that does not say which entry, such as one from a proxy, has the batch split
up, as for any [request rejected for its entries](#when-the-server-does-not-accept-a-request). See
Splunk's
[HTTP Event Collector error codes](https://help.splunk.com/en/splunk-enterprise/get-started/get-data-in/10.4/get-data-with-http-event-collector/troubleshoot-http-event-collector).

**Performance:** against a local Splunk instance, the HTTP collector handled only about 30 entries per
second, one entry for each request. To send more, add it with `batch: true`, or write to Splunk with
the [TCP appender](#tcp-appender-ssl) instead, which reached about 1,400 entries per second (1,200
with SSL).

### Grafana Loki

Send log entries to [Grafana Loki](https://grafana.com/docs/loki) via its
[HTTP push API](https://grafana.com/docs/loki/latest/reference/loki-http-api/#ingest-logs):

~~~ruby
SemanticLogger.add_appender(
  appender:  :loki,
  url:       "https://logs-prod-001.grafana.net",
  username:  "grafana_username",
  password:  "grafana_token_here",
  compress:  true
)
~~~

Set the URL, username, and password to match your Loki instance. Set `compress: true` to compress the
log messages. The ingestion path is appended to the url, so a query string on the url is kept and sent
with every push. It writes the process id and the thread name as structured metadata rather than as
labels, which needs a Loki that accepts it, see
[pid and thread as structured metadata](#pid-and-thread-as-structured-metadata).

Each entry is a stream whose labels are `host`, `application`, `environment`, `level`, `tags` (as
JSON), each named tag, and each value an `on_log` subscriber adds to the context, and `pid` and
`thread` when they are kept as labels. Its line is the message. Its
structured metadata holds each payload key, and these fields when the entry has the value:

| Field | Value |
|-------|-------|
| `metric`, `metric_value`, `dimensions` | The metric's name, its amount, and its dimensions as JSON. |
| `duration`, `duration_human` | The duration in milliseconds, from the `measure_*` methods, and as text. |
| `exception_name`, `exception_message` | The class and message of the logged exception. |
| `exception_details` | The detail Ruby adds to its message, with `log_exception_details: true` (off by default); see [Exception details](config.html#exception-details). |
| `stack_trace` | Its backtrace, followed by each exception that caused it. |
| `pid`, `thread` | The process id and the thread name, unless [`structured_metadata:`](#pid-and-thread-as-structured-metadata) keeps them as labels. |

Structured metadata holds only Strings, so a nested value in the payload is written as JSON, and any
other value as its text. A payload key named like one of these fields is written with a `payload_`
prefix, as in `payload_duration`, whether or not the entry has that field, so that logged data cannot
replace them. Loki stores a name with characters other than ASCII letters and digits with each run of
them replaced by `_`, so a key that it would store under one of these names, such as `metric.value`,
is prefixed too, and written as Loki stores it: `payload_metric_value`. When another payload key has
that name once Loki has stored it, the prefix is added again, as in `payload_payload_metric_value`,
so that Loki keeps the value of each prefixed key. A key that is exactly one of these names gets the
name with one prefix, so `payload_metric_value` always holds the payload's `metric_value`. Loki keeps
only one value of other payload keys that it stores alike, such as `a.b` and `a_b`. Loki rejects a
payload key without an ASCII letter or digit, such as an empty key or `-`, so it is prefixed too, and
written as `payload_`.

Loki also rejects a label name other than an ASCII letter or underscore followed by letters, digits,
and underscores. A named tag or context key that it would reject, such as `request-id` or `1st`, is
written under the name Loki would give it as structured metadata, such as `request_id` or `key_1st`,
and an empty key as `key_`. A named tag or context value that is nil is left out.

Loki keeps one value of a label name, so a label whose name another label already has, such as a
named tag `host`, is written with the first number added that no other label has, as in `host_2`,
so that both values are kept. When the label of that name, or of a numbered name before it, has the
same value, as Loki stores them, it is not written again. The labels come in this order: the
formatter's own (`pid`, `application`, `environment`, `host`, `level`, `thread`, and `tags`, without
`pid` or `thread` when it is structured metadata), the named tags, and the context, each under its
own name; then each named tag and context key whose name was replaced, under that name when no label
has it yet; and then the rest, numbered, so that every label keeps the name it was written under. So
the named tags `host: "db-1", host_2: "db-2"` are written as `host_2="db-2"` and `host_3="db-1"`, and
so are `host: "db-1", "host-2": "db-2"`, in either order.

#### pid and thread as structured metadata

Loki [advises against](https://grafana.com/docs/loki/latest/get-started/labels/bp-labels/) labels
whose values are many and keep changing, as `pid` and `thread` do: every process restart, and every
thread, adds a stream, which Loki indexes and stores on its own. Its documentation names process and
thread ids as data for
[structured metadata](https://grafana.com/docs/loki/latest/get-started/labels/structured-metadata/)
instead. So the formatter writes both there by default, where a query can still filter on them, as
in `{application="shop"} | thread="worker-1"`, but a stream selector cannot.

Structured metadata needs a Loki that accepts it: one with schema v13, and with
`allow_structured_metadata`, which is on by default since Loki 3.0. Any other Loki rejects each
entry that has structured metadata, which with `:pid` is every entry, rather than only those with a
payload, a metric, a duration, or an exception. For such a Loki, keep both as labels with the
formatter's `structured_metadata:` option, which names the labels to write as structured metadata:
`:pid`, `:thread`, both (`[:pid, :thread]`, the default), or neither (`[]`):

~~~ruby
SemanticLogger.add_appender(
  appender:  :loki,
  url:       "https://logs-prod-001.grafana.net",
  formatter: {loki: {structured_metadata: []}}
)
~~~

A payload key named `pid` or `thread` is then written with the `payload_` prefix, as for the other
fields above. A named tag or context key of that name is written as a label with a number added, as
in `thread_2`, since Loki would otherwise show the structured metadata as `thread_extracted`.

#### Loki's label limits

By default Loki rejects the whole push, with every entry in it, for a stream with more than 15
labels, a label name longer than 1024 bytes, or a label value longer than 2048 bytes. So a label past
these limits is written to the structured metadata instead, where a query can still filter on it, as
in `{application="shop"} | tenant="acme"`, but a stream selector cannot:

* each label after the 15th, in the order above;
* a label with a longer name;
* a label with a longer value, such as many `tags`.

A label with an empty value, which Loki leaves out, is never moved, whatever the length of its name.
As Loki does, it is not counted, nor is `service_name`, which Loki adds to each stream.
A moved label is written as Loki stores structured metadata: as a String, under its name with each
run of underscores as one, and with the `payload_` prefix when a payload key with its name would
have it, as in `payload_duration`. When the structured metadata already has that name, a number is
added, as in `tenant_2`, unless the only payload key that Loki stores under that name, such as
`a.b` for `a_b`, has the same value, when the label is written once. So a moved label is numbered,
as a label is, while a payload key whose prefixed name is taken gets the prefix again, as in
`payload_payload_duration`.

When your Loki raises these limits in its `limits_config`, set the formatter's options of the same
names to match, each an Integer of 1 or more:

~~~ruby
SemanticLogger.add_appender(
  appender:  :loki,
  url:       "https://logs-prod-001.grafana.net",
  formatter: {
    loki: {
      max_label_names_per_series: 30,
      max_label_name_length:      2048,
      max_label_value_length:     4096
    }
  }
)
~~~

| Option | Default | Loki's limit |
|--------|---------|--------------|
| `max_label_names_per_series` | `15` | The most labels a stream can have. |
| `max_label_name_length` | `1024` | The longest label name, in bytes. |
| `max_label_value_length` | `2048` | The longest label value, in bytes. |

### CloudWatch Logs

Forward all log entries to AWS CloudWatch Logs (requires the `aws-sdk-cloudwatchlogs` gem):

~~~ruby
SemanticLogger.add_appender(
  appender:      :cloudwatch_logs,
  client_kwargs: {region: "eu-west-1"},
  group:         "/my/application",
  create_stream: true
)
~~~

### New Relic Logs

Forward log entries to New Relic Logs through the New Relic Ruby agent (requires the `newrelic_rpm`
gem):

~~~ruby
SemanticLogger.add_appender(appender: :new_relic_logs)

# Only forward warnings and above:
SemanticLogger.add_appender(appender: :new_relic_logs, level: :warn)
~~~

The appender hands each entry to the agent, which sends it to New Relic on its own thread, so the
agent's log forwarding must be on (`application_logging.forwarding.enabled`). Each entry
carries the agent's linking metadata of the thread that logged it, such as `trace.id` and
`entity.name`, so that New Relic shows it with its trace. The `NewRelicLogs` formatter captures it,
so an entry written with that formatter by any appender, such as a file appender, carries it too.

### OpenTelemetry over OTLP/HTTP {#otlp}

Send log entries to an OpenTelemetry collector, or any other receiver of OTLP/HTTP, such as Grafana
Alloy, Datadog, Honeycomb, or New Relic's OTLP endpoint, as OTLP log records. It needs no OpenTelemetry
gems, nor the `google-protobuf` gem: Semantic Logger writes OTLP's binary Protobuf encoding
(`http/protobuf`, the default) or its JSON encoding (`http/json`) itself.

~~~ruby
SemanticLogger.add_appender(appender: :otlp)

SemanticLogger.add_appender(
  appender:            :otlp,
  url:                 "https://otlp.example.com",
  header:              {"Authorization" => "Bearer TOKEN"},
  resource_attributes: {"service.version" => "1.2.3"}
)
~~~

It is batched by default: each batch of entries is posted as one `ExportLogsServiceRequest` to
`<url>/v1/logs`. Its resource is that of the [`metric: :otlp` appender](metrics.html#opentelemetry-otlp):
`service.name`, `host.name`, `deployment.environment.name`, the `telemetry.sdk.*` attributes, and the
`process.pid` and `service.instance.id` of the process that sends it, so that each forked worker
reports its own, the same ones as with its metrics. Each logger name in the batch is an
instrumentation scope of its own, such as `MyApp::Orders`, holding the records it logged.

Each entry is a log record with the time it was logged, its level as the severity number and text,
such as `9` and `info`, and its message as the body. An exception logged without a message, such as
`logger.error(exception)`, has the exception as its body, as `ArgumentError: the message`, so that a
log view that shows the body, such as Grafana's, shows what happened; its `exception.*` attributes are
written too. An entry with neither, such as a metric-only entry, has no body. For example, inside a
span:

~~~ruby
SemanticLogger.named_tagged(request_id: "abc") do
  logger.info("Created user", user_id: 42)
end
~~~

logged by the logger of `UserService`, is sent as a record of the scope `UserService`, with the trace
and span ids of that span, and:

~~~
body:       "Created user"
attributes: {"request_id" => "abc", "user_id" => 42, "thread.name" => "puma srv tp 001"}
~~~

Each named tag and payload key is an attribute of its own; a payload key takes precedence over a
named tag of the same name. Semantic Logger adds these attributes when the entry has the value:

| Attribute | Value |
|-----------|-------|
| `exception.type`, `exception.message` | The class and message of the logged exception. |
| `exception.stacktrace` | Its backtrace, followed by each exception that caused it. |
| `code.file.path`, `code.line.number` | Where the entry was logged, when it has a call site (see [`call_site_level`](config.html#recording-where-each-entry-was-logged)) or a backtrace (see [Capturing backtraces](config.html#capturing-backtraces)), unless the log call passed `call_site: false`. |
| `code.function.name` | The method that logged the entry, such as `Order#submit`, when it has a call site. |
| `thread.name` | The name of the thread that logged the entry, or its object id when it has none. |
| `semantic_logger.tags` | The tags, as an array. |
| `semantic_logger.duration_ms` | The duration in milliseconds, from the `measure_*` methods. |
| `semantic_logger.metric`, `semantic_logger.metric_amount` | The metric name and amount. |
| `semantic_logger.dimensions.<key>` | Each of the metric's dimensions, such as `semantic_logger.dimensions.region`. |

The first five rows use the names from the
[OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/). A named tag or
payload key named like one of these attributes is prefixed with its source, as in
`payload.exception.type`, so that logged data cannot replace or forge them. The logger's name is the
scope of the record, and the process id is in the resource, so neither is an attribute.

A Hash in the payload or named tags is flattened into an attribute for each of its values, its keys
joined with `.`, at any depth, as the OpenTelemetry semantic conventions name attributes, so that
every backend can query each value. An Array is sent as an array, which may mix types, such as
`[1, "two"]`, and a Hash within it as a map. A `nil` attribute value, or a `nil` value in a Hash, is
left out. A String, Integer, Float, `true`, or `false` keeps its type; any other value, such as a
Symbol or a Time, is sent as its text, as is an Integer beyond 64 bits, and a structure nested
deeper than 20 levels is sent as a placeholder.

For example, `logger.info("Charged", order: {id: 42, address: {zip_code: "10001"}})` has the
attributes `order.id` and `order.address.zip_code`. A flattened name never replaces one of the
entry's own attributes, such as `thread.name`: that value alone is then prefixed with `payload.` or
`named_tags.`. When two values of the same Hash get one name, such as the key `"a.b"` and
`{a: {b: 1}}`, the first is kept, and the internal logger warns once for the name. Each value of a
nested Hash is an attribute of its own, so a large payload makes many attributes, which a collector or
backend may limit per record.

To send each Hash as a map instead, up to 20 structures deep:

~~~ruby
SemanticLogger.add_appender(appender: :otlp, formatter: SemanticLogger::Formatters::Otlp.new(flatten: false))
~~~

**Traces.** Each record is linked to the trace it was logged in. When the `opentelemetry-api` gem is
loaded, as it is by any OpenTelemetry instrumentation, the appender captures the span that is current
on the thread that logs the entry, and sends its trace id, span id, and sampled flag. It never requires
the gem itself. Without it, or outside a span, it takes the trace from the named tags `trace_id` and
`span_id`, when the application sets them as hex text, such as from a `traceparent` header:

~~~ruby
SemanticLogger.named_tagged(trace_id: "5b8efff798038103d269b633813fc60c", span_id: "eee19b7ec3c1b174") do
  logger.info("Created user")
end
~~~

A `trace_id` that is not 32 hex digits, or a `span_id` that is not 16, or either all zeros, is sent as
an ordinary attribute instead.

| Option | Description |
|--------|-------------|
| `url:` | Base url of the receiver; the entries are posted to `v1/logs` under its path. Default: `OTEL_EXPORTER_OTLP_ENDPOINT`, or else `http://localhost:4318`. |
| `endpoint:` | The full url to post the entries to, used as it is, instead of `url:`. Default: `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT`, unless `url:` is given. |
| `protocol:` | `"http/protobuf"` or `"http/json"`. Default: `OTEL_EXPORTER_OTLP_LOGS_PROTOCOL`, or else `OTEL_EXPORTER_OTLP_PROTOCOL`, or else `"http/protobuf"`. |
| `application:`, `host:`, `environment:`, `resource_attributes:` | The resource, as for the [`metric: :otlp` appender](metrics.html#opentelemetry-otlp). |
| `header:`, `compress:`, `ssl:`, `open_timeout:`, `read_timeout:` | As for the [`metric: :otlp` appender](metrics.html#opentelemetry-otlp), with defaults from the same variables, in their `_LOGS_` form, such as `OTEL_EXPORTER_OTLP_LOGS_HEADERS`. |
| `export_timeout:` | Seconds that the export of each batch may take in all, from when its request is ready to send, encoded and compressed, to the end of the response; `0` for no limit. Each wait on the receiver is bounded by the time left, as for the [`metric: :otlp` appender](metrics.html#opentelemetry-otlp). A batch whose time ran out before its request was sent is handled as one that could not be sent, and one whose time ran out after that is discarded, since the receiver may have stored it: see [when the server does not accept a request](#when-the-server-does-not-accept-a-request). Default: `OTEL_BLRP_EXPORT_TIMEOUT`, in milliseconds (`0` for no limit), or else `30`, as in the OpenTelemetry logs SDK. |
| `formatter:` | `SemanticLogger::Formatters::Otlp`, or a subclass of it. Any other formatter, or a formatter block, raises `ArgumentError`, since the appender sends what it returns as a log record. |
| `level:`, `filter:`, `metrics:`, `batch_size:`, ... | As for any [HTTP appender](#https). |

It reads the same [environment variables](metrics.html#opentelemetry-otlp) as `metric: :otlp`, each
in its `_LOGS_` form, such as `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT`, which replaces the generic form as
a whole, other than `OTEL_METRIC_EXPORT_INTERVAL`, and `OTEL_METRIC_EXPORT_TIMEOUT`, in place of
which it reads `OTEL_BLRP_EXPORT_TIMEOUT`. A partial success, where the receiver stored only some of
the records, is reported on the internal logger; the rest are not sent again. A `502 Bad Gateway` or
`504 Gateway Timeout` is sent again after the back-off, as OTLP/HTTP asks and as `metric: :otlp`
does, unlike the other HTTP appenders: a proxy may answer either after the receiver stored the
records, which are then stored twice. Any other response is handled as by the [HTTP
appender](#when-the-server-does-not-accept-a-request).

### Logstash

Forward log entries to Logstash through the `logstash-logger` gem. Configure a `LogStashLogger` and
hand it to Semantic Logger as a `logger:` appender:

~~~ruby
require "logstash-logger"

# See https://github.com/dwbutler/logstash-logger for further options
log_stash = LogStashLogger.new(type: :tcp, host: "localhost", port: 5229)

SemanticLogger.add_appender(logger: log_stash)
~~~

Note: `:trace` level messages are mapped to `:debug`.

### logentries.com

Obtain a token by following the [logentries instructions](https://logentries.com/doc/input-token/),
then prefix each JSON line with the token using a small custom formatter over the TCP appender:

~~~ruby
module Logentries
  class Formatter < SemanticLogger::Formatters::Json
    attr_accessor :token

    def initialize(token, **args)
      super(**args)
      @token = token
    end

    def call(log, logger)
      "#{token} #{super(log, logger)}"
    end
  end
end

formatter = Logentries::Formatter.new("xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx")
SemanticLogger.add_appender(appender: :tcp, server: "api.logentries.com:20000", ssl: true, formatter: formatter)
~~~

### loggly.com

After signing up with Loggly, obtain a token under `Source Setup` -> `Customer Tokens`, then post to
the Loggly input URL with the HTTP appender:

~~~ruby
SemanticLogger.add_appender(
  appender: :http,
  url:      "https://logs-01.loggly.com/inputs/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx/tag/semantic_logger/"
)
~~~

Once entries have been sent, open the Loggly web interface, select Search, and start with
`tag:"semantic_logger"`. In the Field Explorer switch to Grid view and add the columns `host`,
`duration`, `name`, `level`, and `message`.

### Papertrail

Papertrail accepts log entries over TLS TCP in syslog format:

~~~ruby
SemanticLogger.add_appender(
  appender:   :syslog,
  url:        "tcp://something.papertrailapp.com:1234",
  tcp_client: {
    ssl: {
      ca_file: "config/papertrail-bundle.pem"
    }
  }
)
~~~

In a Rails application, declare it in the appenders block, as `appenders.add(...)` with the same
arguments.

See [Papertrail's documentation](http://help.papertrailapp.com/kb/configuration/encrypting-remote-syslog-with-tls-ssl/)
for more.

## Error and exception monitoring

> **Note:** These appenders forward the payload and named tags. Name the keys whose values must not
> be sent with [`SemanticLogger.sensitive_keys`](security.html#redacting-sensitive-data), and keep
> sensitive information out of messages and tags, which are sent as they are.

The `:bugsnag`, `:sentry_ruby`, `:honeybadger`, and `:honeybadger_insights` appenders send the text
of an entry, such as its message, payload, and named tags, converted to valid UTF-8, as the JSON
formatters write it: binary text, such as a response body, is read as the UTF-8 it usually holds,
and invalid bytes are dropped. A Hash or Array nested more than 32 levels deep, or that holds itself,
is cut off there with a placeholder such as `"#<Hash nested too deeply>"`, as the JSON formatters cut
it off. Any other object in the data is handed over unchanged, for the service to write. When an
entry has an exception, `:bugsnag`, `:sentry_ruby`, and `:honeybadger` report that exception itself,
whose message the service's gem cleans.

### Bugsnag

Forward `:info`, `:warn`, or `:error` entries to Bugsnag (requires the `bugsnag` gem). Configure
Bugsnag following the
[Ruby Bugsnag documentation](https://bugsnag.com/docs/notifiers/ruby#sending-handled-exceptions), then
add the appender, choosing the minimum level to forward:

~~~ruby
# :error and above (the default)
SemanticLogger.add_appender(appender: :bugsnag)

# :warn and above
SemanticLogger.add_appender(appender: :bugsnag, level: :warn)

# :info and above
SemanticLogger.add_appender(appender: :bugsnag, level: :info)
~~~

Each entry without an exception, or with one that was never raised, is sent with the backtrace of the
code that logged it, which the appender captures as the entry is logged, since Bugsnag groups errors
by their stack trace.

### Sentry

Use the `sentry-ruby` gem and the corresponding appender:

~~~ruby
SemanticLogger.add_appender(appender: :sentry_ruby)
~~~

Each entry is sent with the Sentry context of the thread (or fiber) that logged it: the user, tags,
contexts, breadcrumbs, trace, and event processors that `sentry-ruby`, `sentry-rails`, or the
application set for it, such as with `Sentry.set_user`. The request itself (its url, headers, and
body) is left out, since Sentry reads the request body to send it, which the appender thread must not
do while the request is using it; the errors that `sentry-rails` reports itself still include it. The appender sends the entry from its own thread, so it
keeps a copy of that Sentry scope with each entry it will send (with `Log#capture`, so that no
formatter writes it), as the entry is logged, and the backtrace of the code that logged an entry
without an exception, which Sentry shows as the stack trace of its message.

Some logging context is also forwarded to Sentry, added to that of the thread:

* From named tags, `transaction_name`. See
  <https://docs.sentry.io/platforms/ruby/enriching-events/transaction-name/>.
* From named tags, `user` is built from the `user_id`, `username`, `user_email`, and
  `ip_address` keys, plus any `user` key that is itself a hash. Its fields replace the same fields
  of the thread's Sentry user. See
  <https://docs.sentry.io/platforms/ruby/enriching-events/identify-user/>.
* From named tags, `fingerprint` (an Array of Strings, Symbols, or numbers) configures grouping
  granularity. See
  <https://docs.sentry.io/platforms/ruby/usage/sdk-fingerprinting/>.
* Named tags are sent as Sentry tags. See
  <https://docs.sentry.io/platforms/ruby/enriching-events/tags/>.
* Unnamed tags are sent as the `:tag` tag, separated by commas.
* The payload and the rest of the context are added to `extras`. The user and fingerprint are never
  taken from the payload, since it often holds untrusted data, such as a request body, that could
  set the user an error is reported for.

~~~ruby
SemanticLogger.tagged(transaction_name: "foo", user_id: 42, username: "joe", fingerprint: ["bar"], baz: "quz") do
  logger.error("some message")
end
~~~

### Honeybadger and Honeybadger Insights

Forward errors to Honeybadger (requires the `honeybadger` gem):

~~~ruby
SemanticLogger.add_appender(appender: :honeybadger)
~~~

Or forward log entries at `:info` and above, its default level, to Honeybadger Insights as events:

~~~ruby
SemanticLogger.add_appender(appender: :honeybadger_insights)
~~~

`:honeybadger` sends each entry without an exception with the backtrace of the code that logged it,
which it captures as the entry is logged.

Both appenders use the Honeybadger
[gem configuration](https://docs.honeybadger.io/lib/ruby/gem-reference/configuration/).

### Rollbar

Rollbar needs its own current-thread context, so it cannot run as a regular appender unless logging is
[synchronous](operations.html#synchronous-operation). Integrate it with an `on_log` subscriber instead
(as recommended by @gingerlime):

~~~ruby
SemanticLogger.on_log do |log|
  next unless log.try(:level) == :error

  err = RuntimeError.new(log.try(:message))
  err.set_backtrace(log.capture_backtrace!)
  Rollbar.error(err, :log_extra => log.to_h)
end
~~~

It sends the whole entry, payload included, as it was logged: `on_log` subscribers run before
[`SemanticLogger.sensitive_keys`](security.html#redacting-sensitive-data) redacts the entry, so its
values are not filtered. Send only the fields Rollbar needs when entries can hold sensitive values.

## Databases and message queues

### MongoDB

Write log entries as documents into a MongoDB capped collection (requires the `mongo` gem):

~~~ruby
appender = SemanticLogger::Appender::MongoDB.new(
  uri:             "mongodb://127.0.0.1:27017/test",
  collection_size: 1024**3, # 1 gigabyte
  application:     Rails.application.class.name
)
SemanticLogger.add_appender(appender: appender)
~~~

Each entry is stored as a document:

~~~javascript
> db.semantic_logger.findOne()
{
	"_id" : ObjectId("53a8d5b99b9eb4f282000001"),
	"host" : "appserver1",
	"application" : "my_application",
	"time" : ISODate("2026-06-24T01:34:49.489Z"),
	"level" : "info",
	"level_index" : 2,
	"pid" : 18934,
	"thread" : "puma srv tp 001",
	"name" : "Example",
	"message" : "This message is written to mongo as a document"
}
~~~

MongoDB stores only valid UTF-8 text, and keys without NUL bytes. An entry holding other text, such
as a binary response body in its payload, or an exception message that quotes invalid input, is
stored with that text converted, as the JSON formatters write it: binary text is read as the UTF-8 it
usually holds, invalid bytes are dropped, and NUL bytes are removed from keys. Such an entry nested
more than 32 levels deep is cut off there, as the JSON formatters cut it off.

### Apache Kafka

Publish log entries to an Apache Kafka broker (requires the `ruby-kafka` gem):

~~~ruby
SemanticLogger.add_appender(
  appender:     :kafka,
  seed_brokers: ["kafka1:9092", "kafka2:9092"]
)
~~~

Pass `metrics: true` to also publish metric-only entries, which have a metric but no message and no
exception.

### RabbitMQ (AMQP)

Stream log entries through a queue on a RabbitMQ broker (requires the `bunny` gem):

~~~ruby
SemanticLogger.add_appender(
  appender:      :rabbitmq,
  queue_name:    "semantic_logger",
  rabbitmq_host: "localhost",
  username:      "the-username",
  password:      "the-password"
)
~~~

Pass `metrics: true` to also send metric-only entries, which have a metric but no message and no
exception.

The appender declares a durable queue, which survives a restart of the broker, as it writes its first
entry. Pass `queue_options:` to declare it with other options of Bunny's `Channel#queue`, such as for
a quorum queue, which stays durable:

~~~ruby
SemanticLogger.add_appender(
  appender:      :rabbitmq,
  queue_name:    "semantic_logger",
  queue_options: {arguments: {"x-queue-type" => "quorum"}}
)
~~~

When the queue exists with other options, RabbitMQ refuses to declare it, with `PRECONDITION_FAILED`,
so no entry is written, and each failure is reported to the internal logger. Pass the options that the
queue has. `passive: true` does not replace them: when Bunny recovers the connection, it declares the
queue again without it. To use a queue that is not durable, pass `queue_options: {durable: false}`: RabbitMQ 4.2 and earlier
accept it, while 4.3 and later refuse to declare one by default.

When the appender cannot connect as it is added, such as while RabbitMQ is down or its name does not
resolve, it reports `Could not connect to RabbitMQ` to the internal logger rather than raising, and
the next write connects. That includes a misspelled host name: check the internal logger when entries
do not arrive. An entry is discarded when its write cannot connect. Until one can, each write tries
again, which can hold up the thread that writes every appender's entries: pass `async: true` and
`non_blocking: true` when RabbitMQ may be down, as for [UDP](#udp-appender), which also describes the retry
limit. Credentials or a vhost that RabbitMQ refuses, and a TLS failure, including a server that closes
the connection during the TLS handshake, still raise as it is added, except that RabbitMQ 3.1 and
earlier do not say that they refused the credentials, so that is reported as a failure to connect. A
broker that ends the connection itself while it is being opened, such as one that is shutting down,
can still raise too.

With several `hosts:`, Bunny tries the next one when it cannot connect to one. When a host accepts the
connection and then resets it, the appender tries again only at its next write, starting with any of
them. With a `hosts_shuffle_strategy:` that always puts that host first, every write starts with it,
so the others are not used, and the entries are lost, until it recovers or refuses connections.

When it is reopened, such as with `SemanticLogger.reopen(force: true)`, it connects to RabbitMQ again,
publishes the next entries on a new channel, and closes the connection it replaced. When it cannot
connect, it keeps the connection it has. In a forked child, it leaves the connection it inherited to
the parent (see [Process forking](operations.html#process-forking)).

RabbitMQ closes the channel when it refuses an entry, such as one larger than its `max_message_size`
(`PRECONDITION_FAILED`). The appender then publishes the next entries on a new channel on the same
connection, and reports the close to the internal logger. The refused entry is lost: RabbitMQ closes
the channel after the entry was published, without answering the publish. While Bunny recovers the
connection from a network failure, its channels are closed too: the appender then leaves them to
Bunny, and the entries are written again once it has recovered. Once Bunny will not recover the
connection, such as after its `recovery_attempts` have run out, or after a network failure with
`automatic_recovery: false`, the appender closes it and publishes on a new connection. With
`recover_from_connection_close: false` and automatic recovery on, Bunny does not recover a connection
that RabbitMQ closed, and the appender cannot tell it from one about to be recovered: it raises until
it is reopened, such as with `SemanticLogger.reopen(force: true)`. When Bunny itself fails to write
an entry to the socket, such as with a `write_timeout:` set, it does not raise, so that entry is
lost without a report.

## Logging to several destinations at once

Add as many appenders as you like; every entry is written to all of them. Use a per-appender `level`
so each destination keeps a different subset.

~~~ruby
require "semantic_logger"

SemanticLogger.default_level = :info

# Everything at :warn and above to one file:
SemanticLogger.add_appender(file_name: "log/warnings.log", level: :warn)

# Everything at :trace and above to another:
SemanticLogger.add_appender(file_name: "log/trace.log", level: :trace)

logger = SemanticLogger["MyClass"]
logger.level = :trace
logger.trace "This is a trace message"
logger.info  "This is an info message"
logger.warn  "This is a warning message"
~~~

Each file receives only the entries at or above its level:

~~~
==> trace.log <==
2013-08-02 14:15:56.733532 T [35669:70176909690580] MyClass -- This is a trace message
2013-08-02 14:15:56.734273 I [35669:70176909690580] MyClass -- This is an info message
2013-08-02 14:15:56.735273 W [35669:70176909690580] MyClass -- This is a warning message

==> warnings.log <==
2013-08-02 14:15:56.735273 W [35669:70176909690580] MyClass -- This is a warning message
~~~

A common combination is colorized text to a local file plus a remote aggregator:

~~~ruby
SemanticLogger.add_appender(file_name: "development.log", formatter: :color)
SemanticLogger.add_appender(appender: :syslog, url: "tcp://myloghost:514")
~~~

## Standalone appenders

An appender can be created and logged to directly, using the same API as any logger. This is useful to
send specific activity on the current thread to a separate destination, without writing it to the
appenders registered with Semantic Logger:

~~~ruby
require "semantic_logger"

appender = SemanticLogger::Appender::File.new("separate.log", level: :info, formatter: :color)

appender.warn "Only send this to separate.log"

appender.measure_info "Called supplier" do
  # Call supplier ...
end
~~~

Note: once an appender has been registered with Semantic Logger, do not also call it directly.
Non-deterministic concurrency issues arise when it is used across threads.
