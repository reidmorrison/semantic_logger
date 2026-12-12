---
layout: default
title: ClickHouse
description: >-
  The reference for sending Semantic Logger's log entries and metrics to ClickHouse through the
  OpenTelemetry Collector: the Collector's configuration, the tables and their columns, percentile
  queries, and running it in production.
---

Semantic Logger sends log entries and metrics as OpenTelemetry (OTLP), which the OpenTelemetry
Collector writes to ClickHouse with its `clickhouse` exporter. No OpenTelemetry gems are needed in the
application: `appender: :otlp` and `metric: :otlp` write OTLP themselves.

To try it, [Observability](observability.html) starts the whole stack in Docker, with a demo
application and Grafana dashboards, and shows sample queries. This page is the reference behind it:
how the stack is configured, what ClickHouse holds, and how to run it in production. In Rails, see
[Rails Observability](rails-observability.html).

## The Collector

The demo's
[otel-collector.yaml](https://github.com/reidmorrison/rails_semantic_logger/blob/main/lib/generators/rails_semantic_logger/observability/templates/observability/otel-collector.yaml)
receives OTLP/HTTP and writes logs and metrics to the `otel` database, creating its tables, as
the exporter does by default:

~~~yaml
receivers:
  otlp:
    protocols:
      http:
        endpoint: 0.0.0.0:4318

exporters:
  clickhouse:
    endpoint: tcp://clickhouse:9000?dial_timeout=10s
    database: otel
    username: dev
    password: dev
    ttl: 72h
    sending_queue:
      batch:
        flush_timeout: 1s

service:
  pipelines:
    logs:
      receivers: [otlp]
      exporters: [clickhouse]
    metrics:
      receivers: [otlp]
      exporters: [clickhouse]
~~~

`ttl` is how long rows are kept: raise it for production.

## The application

The application sends to the Collector with the two OTLP appenders, whose default is
`http://localhost:4318`:

~~~ruby
SemanticLogger.add_appender(appender: :otlp)
SemanticLogger.add_appender(metric: :otlp, interval: 10)
~~~

The [OTLP appender](appenders.html#otlp) and [OTLP metrics](metrics.html#opentelemetry-otlp) pages
describe what each sends and their options.

## What ClickHouse holds

| Table | Holds | From Semantic Logger |
|-------|-------|----------------------|
| `otel_logs` | One row for each log entry | `Body` the message, or an exception logged without one, as `ArgumentError: the message`; `SeverityText` and `SeverityNumber` the level; `ScopeName` the logger name; `ServiceName` the application; `LogAttributes` the payload, named tags, exception, and call site; `TraceId` and `SpanId` the trace |
| `otel_metrics_sum` | Counters, as deltas, and up-down counters, as their current total | `up_down_counter` in an `observe_metrics` block, `increment`, and a log call given `metric:` without a duration |
| `otel_metrics_exponential_histogram` | Histograms, as deltas: durations in seconds, and other values | `time`, `measure_*` given `metric:`, and `record` |
| `otel_metrics_gauge` | Gauges, each with the time that it was set | `gauge` |

Every row also has the resource of the process: `ServiceName`, and `ResourceAttributes` with
`host.name`, `deployment.environment.name`, `process.pid`, `service.instance.id`, and the
`telemetry.sdk.*` attributes.

## Percentiles

Each duration, of `time`, or of `measure_*` given `metric:`, arrives as a delta base-2 exponential
histogram, in seconds.
Its 95th percentile weights each positive bucket by its count, at the bucket's middle,
2<sup>(PositiveOffset + i + 0.5) × 2<sup>-Scale</sup></sup>, with `i` counted from 0, which is within
one bucket of the durations recorded. Zeros are in no positive bucket, but counted in `ZeroCount`, so
the query puts that count first, at 0: without it, a percentile leaves out every zero, and is too high
for a histogram that has them, such as one of `record` with a count that is often 0.

For `http.server.request.duration`, which the demo of [Observability](observability.html) records:

~~~sql
SELECT quantileExactWeighted(0.95)(
         if(index = 1, 0, pow(2, (PositiveOffset + index - 2 + 0.5) * pow(2, -Scale))), count
       ) AS p95_seconds
FROM otel_metrics_exponential_histogram
ARRAY JOIN arrayPushFront(PositiveBucketCounts, ZeroCount) AS count,
           arrayEnumerate(arrayPushFront(PositiveBucketCounts, ZeroCount)) AS index
WHERE ServiceName = 'demo' AND MetricName = 'http.server.request.duration'
  AND TimeUnix > now() - INTERVAL 1 HOUR AND count > 0
~~~

`count > 0` leaves out the empty buckets, so that 0 is only a result when zeros were recorded. The
query reads no negative buckets, as a duration has none. `record` can be given negative values, which
are counted in `NegativeBucketCounts`: the query leaves them out, so its percentiles are wrong, and
usually too high, for a histogram that has them, and `nan` when it has nothing else.

Every percentile of the demo's dashboards uses this query, and the demo's
[check_values.rb](https://github.com/reidmorrison/rails_semantic_logger/blob/main/demo/check_values.rb)
checks it against histograms of known values, with and without zeros.

## Materialized columns

Each log entry's payload, named tags, exception, and call site are attributes, in the `LogAttributes`
map. To filter on one,
such as `LogAttributes['request_id'] = '...'`, ClickHouse uses the text indexes that the exporter
creates on the map's keys and values, and reads only the parts of the table that hold the value. To
group or sort by one, such as the errors by `exception.type`, it reads the whole map of every entry.

For an attribute that you group by often, add a materialized column: ClickHouse fills it from the
map as each entry is written, and reads only that column.

~~~sql
ALTER TABLE otel_logs
  ADD COLUMN ExceptionType LowCardinality(String) MATERIALIZED LogAttributes['exception.type']
~~~

Queries must name the column to read it, as ClickHouse does not read it in place of the map:

~~~sql
SELECT ExceptionType, count() AS errors
FROM otel_logs
WHERE ServiceName = 'demo' AND ExceptionType != '' AND Timestamp > now() - INTERVAL 1 DAY
GROUP BY ExceptionType
ORDER BY errors DESC
~~~

On ClickHouse 26.8, over 59,000 entries of the [demo](observability.html), grouping by
`LogAttributes['exception.type']` read 28 MiB, and grouping by `ExceptionType` read 58 KiB.
`LowCardinality(String)` suits an attribute with few distinct values, such as a class or an action;
use `String` for one with many, such as a request id.

* The Collector's exporter writes the column without changes to its configuration, and keeps it when
  it starts again, as it creates its tables only when they do not exist.
* Entries written before the column was added have it computed as each query reads them, which is
  no faster. To store it for them too, run
  `ALTER TABLE otel_logs MATERIALIZE COLUMN ExceptionType`, which writes the column into each part of
  the table in the background: on a large table, run it when the load is low, or let the older data
  expire.
* `SELECT *` leaves out materialized columns: name them.
* The dashboards of the demo read the map, so they do not read such a column unless you change their
  queries.
* The exporter already materializes a few resource attributes, among them the environment that
  Semantic Logger sends: read it as `` `__otel_materialized_deployment.environment.name` ``, with the
  backticks, as its name has dots, rather than adding another column of
  `ResourceAttributes['deployment.environment.name']`.

## In production

In production, have Semantic Logger write only to its own host: a local file, or an OpenTelemetry
Collector on `localhost`. The agent then owns the network, its retries, and a buffer on disk, so a
ClickHouse that is down or slow never reaches the application. Run the Collector beside each
application, as a sidecar or one per host, with the `clickhouse` exporter of [The Collector](#the-collector) pointed
at your ClickHouse, and a persistent queue:

~~~yaml
extensions:
  # A directory that the Collector's user can write to, on a persistent volume.
  file_storage/queue:
    directory: /var/lib/otelcol/queue
    create_directory: true

exporters:
  clickhouse:
    # endpoint, database, username, password, ttl as above
    sending_queue:
      storage: file_storage/queue

service:
  extensions: [file_storage/queue]
~~~

Then choose how the application hands its entries to the Collector:

* **A log file (preferred)**: write `formatter: :json` to a file, and have the Collector read it with
  the `filelog` receiver of [examples/filelog/filelog.yaml](appenders.html#json-filelog), or write
  `formatter: :otlp_json_lines` and read it with the `otlpjsonfile` receiver
  ([OTLP JSON Lines](appenders.html#otlp-json-lines)). Logs pile up in the file while the Collector is
  down, and it carries on from where it was. Metrics still go over OTLP.
* **OTLP to `localhost`**: keep `appender: :otlp` and `metric: :otlp` at their default,
  `http://localhost:4318`. Add the log appender with a bounded queue that drops rather than blocks,
  so that a Collector that is down never stalls the application:

  ~~~ruby
  SemanticLogger.add_appender(appender: :otlp, non_blocking: true)
  ~~~

  Its queue holds 10,000 entries by default (`max_queue_size:`); once it is full, the entries dropped
  are counted, and reported on the internal logger. After `async_max_retries` failures in a row,
  100 by default, the appender stops, until `SemanticLogger.reopen(force: true)` or a restart of the process: give
  `async_max_retries: -1` to keep trying through a long outage of the Collector.
