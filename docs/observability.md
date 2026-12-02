---
layout: default
title: Observability
description: >-
  See your application's logs and metrics on dashboards: start a local OpenTelemetry Collector,
  ClickHouse, and Grafana with one command, look around the dashboards, then query the data and
  send your own application's logs and metrics to it.
---

**Contents**

* TOC
{:toc}

Observability is being able to tell what your application is doing, and why, from what it reports
about itself. It grew out of centralized logging, which collects the log entries of every process
and server in one place to search them. Observability adds the metrics, such as how many requests
were served, how long they took, and how many failed, and puts both side by side, on dashboards that
show at a glance whether something is wrong and where to look.

Semantic Logger already records both: each log entry with its structured data, and the
[metrics](metrics.html) that you count and time. It sends them in the OpenTelemetry format (OTLP),
which every modern observability tool accepts, with no OpenTelemetry gems needed in your application.

This page starts a complete stack on your machine, in Docker, to show what that gives you:

![Your application sends logs and metrics over OTLP/HTTP to the OpenTelemetry Collector, which writes them to ClickHouse, where Grafana queries them](images/observability-pipeline.svg)

* The **OpenTelemetry Collector** receives the logs and metrics, and writes them to ClickHouse.
* **ClickHouse** is a database that stores them, and answers SQL over them quickly.
* **Grafana** shows them on dashboards, and searches the log entries.

All three are open source, and the same stack can run in production (see
[Going to production](#going-to-production)).

Using Rails? `bin/rails generate rails_semantic_logger:observability` adds this stack to your
application, with dashboards for requests, the database, and jobs. See
[Rails Observability](rails-observability.html).

## Start the demo

You need Docker with Compose, and a checkout of Semantic Logger, for its
[examples/clickhouse](https://github.com/reidmorrison/semantic_logger/tree/main/examples/clickhouse)
directory:

~~~shell
git clone https://github.com/reidmorrison/semantic_logger.git
cd semantic_logger
docker compose -f examples/clickhouse/compose.yml up -d --wait
~~~

This starts ClickHouse, the Collector, and Grafana, and `storefront`: a pretend online store, two
processes of a small Ruby program that keep taking orders, charging payments, and reserving stock,
and log and record metrics as they go. One minute in every five its payment gateway has an incident,
with more failures and slower charges, so that there is something to find. The first `up` builds the
store's image, which takes about a minute. Every port listens on your machine only.

## Look at the dashboards

Open Grafana at [http://localhost:3000](http://localhost:3000). It needs no sign-in, and opens on the
Overview dashboard. The others are in the Semantic Logger folder, and linked across the top of each
dashboard. Each shows the last 30 minutes, and refreshes every 10 seconds; the time range at the top
right applies to every panel. Metrics are sent every 10 seconds, so the rates and percentiles appear
10 to 30 seconds after the stack starts.

Each dashboard answers one question:

| Dashboard | It answers | Panels |
|-----------|------------|--------|
| **Overview** | Is the service healthy, and where should I look? | Log entries, errors, the share of entries that are errors, the processes reporting, and entries lost; entries by level, the top exceptions, and each process with its entries, errors, and when it was last seen |
| **Logs** | What happened? | Log volume by level, errors by exception, the loggers that log the most, and the latest 500 entries, filtered by level, logger, exception, trace id, text, and process |
| **Metrics** | What are my own metrics doing? | Every metric with its type, unit, series, and when it was last seen. Click one to see its rate by dimension, its percentiles (p50, p95, p99) for a histogram, or its latest value for a gauge or an up-down counter |
| **Semantic Logger** | Is logging keeping up, and are entries lost? | Entries written per second by appender, entries lost per second (dropped or failed), how full each queue is, and each process's queues |

Click a number, a bar, or a row, such as an exception, a level, or a process on Overview, to open
the Logs dashboard with its filters set: the log entries behind that number, in the same time range
and process. On Logs, the trace id of an entry opens every entry of its trace. Hover over the title
of a panel to read what it shows.

The service menu at the top of each dashboard chooses the application, by its
`SemanticLogger.application`: here `storefront`, and `checkout` once you run `app.rb` below. The
process menu shows every process, or one of them, by its host and process id. In Docker, the host is the
container id, and the process id is usually 1.


### What they look like

These show the first nine minutes after the stack started, which include a minute when the store's
payment gateway had an incident, from 20:24 to 20:25.

**Overview.** Fewer entries, and more warnings and errors, during the incident, and the two exceptions
behind the 99 errors. Click an exception or a process to see its log entries.

![The Overview dashboard: 17.7 thousand log entries, 99 errors, an error share of 0.56 percent, two processes, no entries lost; entries by level per 10 seconds, dipping from 20:24 to 20:25; the top exceptions; and the two processes](images/observability-overview.png)

**Logs.** The filters across the top, then the volume by level, errors by exception, the loggers that
log the most (Storefront::Checkout and Storefront::Payments log the warnings and errors), and the
latest entries.

![The Logs dashboard: filters for level, logger, exception, trace id, and text; log volume by level; errors by exception; top loggers; and the latest log entries](images/observability-logs.png)

**Metrics**, with `payments.charge` chosen. The store's metrics with their type and unit, then the
charges per second by gateway, with the failures by `error.type`, and the 95th percentile of a charge
rising from 0.04 to about 0.2 seconds during the incident.

![The Metrics dashboard: every metric with its type, unit, series, and when it was last seen; for payments.charge, the rate by its dimensions and its p50, p95, and p99, which rise sharply from 20:24 to 20:25](images/observability-metrics.png)

**Semantic Logger.** About 35 entries a second through the main queue and the OTLP appender's own
queue, none lost, and each queue under 1% full.

![The Semantic Logger dashboard: entries written per second by appender, entries lost per second at zero, queue use under one percent, and each process's queues](images/observability-semantic-logger.png)

## Send your own application's logs and metrics

Add the two OTLP appenders to your application. Both send to `http://localhost:4318` by default,
where the demo's Collector listens:

~~~ruby
SemanticLogger.application = "checkout"
SemanticLogger.environment = "development"

SemanticLogger.add_appender(appender: :otlp)
SemanticLogger.add_appender(metric: :otlp, interval: 10)

logger = SemanticLogger["Orders"]
logger.info("Created order", order_id: 42)
logger.increment("orders.created", dimensions: {plan: "pro"})
logger.time("orders.charge", dimensions: {gateway: "stripe"}) { charge(order) }
~~~

`SemanticLogger.application` becomes the service name that each dashboard's service menu chooses.
The metrics are sent every 10 seconds, the interval that the dashboards are built for.
[app.rb](https://github.com/reidmorrison/semantic_logger/blob/main/examples/clickhouse/app.rb) sends a
few of each: `bundle exec ruby examples/clickhouse/app.rb`.

The [OTLP appender](appenders.html#otlp) and [OTLP metrics](metrics.html#opentelemetry-otlp) describe what each
sends, and their options. The Semantic Logger dashboard, and the entries lost on Overview, need
`internal_metrics: true` on the metric appender, as the store has (see
[Internal metrics](metrics.html#internal-metrics)): without it, Overview says `internal_metrics off`.

[traffic.rb](https://github.com/reidmorrison/semantic_logger/blob/main/examples/clickhouse/traffic.rb),
the store, is a longer example: named tags, trace ids, exceptions with a cause, a gauge, and an
up-down counter from `observe_metrics`.

## Query ClickHouse

Every panel is a SQL query, and you can write your own. Use Grafana's Explore view on the ClickHouse
data source, or send SQL to ClickHouse over HTTP, with the user `otel` and the password `otel`:

~~~shell
curl -u otel:otel 'http://localhost:8123/?database=otel' --data-binary @- <<'SQL'
SELECT Timestamp, SeverityText, ScopeName, Body, LogAttributes
FROM otel_logs
WHERE ServiceName = 'checkout'
ORDER BY Timestamp DESC
LIMIT 20
FORMAT Vertical
SQL
~~~

The Collector creates four tables in the `otel` database:

| Table | Holds |
|-------|-------|
| `otel_logs` | One row for each log entry |
| `otel_metrics_sum` | Counters, such as those of `increment` |
| `otel_metrics_exponential_histogram` | Durations, such as those of `time`, and the values of `record` |
| `otel_metrics_gauge` | Gauges, such as those of `gauge` |

[What ClickHouse holds](clickhouse.html#what-clickhouse-holds) describes the columns that each
field of an entry or a metric is written to.

The latest errors, with their exception:

~~~sql
SELECT Timestamp, ScopeName, Body, LogAttributes['exception.type'] AS type,
       LogAttributes['exception.stacktrace'] AS stacktrace
FROM otel_logs
WHERE ServiceName = 'checkout' AND SeverityNumber >= 17
ORDER BY Timestamp DESC
LIMIT 20
~~~

Every entry logged in a trace, by its trace id:

~~~sql
SELECT Timestamp, ScopeName, Body
FROM otel_logs
WHERE TraceId = '5b8efff798038103d269b633813fc60c'
ORDER BY Timestamp
~~~

A counter, `increment`, per minute:

~~~sql
SELECT toStartOfMinute(TimeUnix) AS minute, Attributes['plan'] AS plan, sum(Value) AS created
FROM otel_metrics_sum
WHERE ServiceName = 'checkout' AND MetricName = 'orders.created'
GROUP BY minute, plan
ORDER BY minute
~~~

A duration's percentiles need a query of their own, as each is stored as a histogram: see
[Percentiles](clickhouse.html#percentiles).

## How the demo is put together

[examples/clickhouse](https://github.com/reidmorrison/semantic_logger/tree/main/examples/clickhouse)
holds the whole stack, to read or to copy:

| File | What it does |
|------|--------------|
| `compose.yml` | Starts the services below |
| `otel-collector.yaml` | Receives OTLP/HTTP on port 4318, and writes the logs and metrics to ClickHouse, keeping them for 72 hours |
| `grafana-datasource.yaml` | Connects Grafana to ClickHouse |
| `grafana-dashboards.yaml`, `grafana/dashboards/` | Loads the four dashboards into Grafana |
| `traffic.rb`, `traffic.Dockerfile` | The store, which keeps sending log entries and metrics |
| `app.rb` | Sends a few log entries and metrics, then exits |
| `test.rb`, `check_dashboards.rb` | Runs the demo on ports of its own, and checks that the data arrives, that every dashboard panel shows it, and that every link finds log entries |

| Service | Image | On this host |
|---------|-------|--------------|
| ClickHouse | `clickhouse/clickhouse-server:26.8.46.6` | SQL over HTTP on `localhost:8123`, user and password `otel` |
| OpenTelemetry Collector | `otel/opentelemetry-collector-contrib:0.166.0` | OTLP/HTTP on `localhost:4318` |
| Grafana | `grafana/grafana:13.3.2`, with `grafana-clickhouse-datasource` 4.24.0 | `localhost:3000`, without sign-in |
| Traffic | Built from `traffic.Dockerfile`, two copies | Sends to the Collector |

The store runs this checkout's `lib`, so the demo needs a checkout of Semantic Logger, not only the
installed gem. Grafana lets anyone who can reach it change anything, which is safe only because it
listens on your machine alone: do not open its port to others. [ClickHouse](clickhouse.html)
describes the Collector's configuration in detail.

### When something does not work

* **A port is in use.** Set `CLICKHOUSE_PORT`, `OTLP_PORT`, or `GRAFANA_PORT` before `up`, and point
  the application at the Collector with `OTEL_EXPORTER_OTLP_ENDPOINT`, such as
  `http://localhost:4319`.
* **ClickHouse stops with `memory limit exceeded`.** It needs about 1 GB of memory: give Docker more,
  such as with `colima start --memory 4`.
* **Nothing arrives at first.** `up --wait` returns once the Collector has started, which may be a
  moment before it accepts connections. Metrics arrive up to 10 seconds after they are recorded.
* **The dashboards are empty.** Check that the time range covers when the data was sent, and that the
  service menu names the application. The rates and percentiles need 10 to 30 seconds after the
  stack starts.
* **Check the whole demo.** `bundle exec ruby examples/clickhouse/test.rb` starts it on ports of its
  own and checks every panel and link, as CI does.

## Stop the demo

~~~shell
docker compose -f examples/clickhouse/compose.yml stop traffic   # stop only the store
docker compose -f examples/clickhouse/compose.yml stop      # stop it, keeping the data
docker compose -f examples/clickhouse/compose.yml down -v   # remove it, and delete its data
~~~

## Going to production

The demo keeps its data for 72 hours, uses fixed passwords, and runs everything on one machine. In
production, Semantic Logger should write only to its own host, such as to a Collector beside the
application, which owns the network, the retries, and a buffer on disk, so that a ClickHouse that is
down or slow never reaches the application. See [In production](clickhouse.html#in-production).

ClickHouse is one choice among many. The OTLP appenders send to any backend that accepts OTLP,
directly or through the Collector, such as Grafana Cloud, Honeycomb, Datadog, New Relic, or Elastic.
Semantic Logger also writes to many other destinations of its own: see [Appenders](appenders.html)
for log destinations, and [Metrics](metrics.html) for metric destinations.
