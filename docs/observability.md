---
layout: default
title: Observability
description: >-
  See an application's logs and metrics on dashboards: start a demo application with a local
  OpenTelemetry Collector, ClickHouse, and Grafana in one command, look around the dashboards, then
  query the data and send your own application's logs and metrics to it.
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

This page starts a complete stack on your machine, in Docker, with a demo application, to show what
that gives you:

![Your application sends logs and metrics over OTLP/HTTP to the OpenTelemetry Collector, which writes them to ClickHouse, where Grafana queries them](images/observability-pipeline.svg)

* The **OpenTelemetry Collector** receives the logs and metrics, and writes them to ClickHouse.
* **ClickHouse** is a database that stores them, and answers SQL over them quickly.
* **Grafana** shows them on dashboards, and searches the log entries.

All three are open source, and the same stack can run in production (see
[Going to production](#going-to-production)).

The demo application is a Rails one, built with [Rails Semantic Logger](rails.html), as it shows the
most: Semantic Logger's own dashboards, which suit any Ruby application, beside those made for Rails.
To send another application's logs and metrics to the same stack, see
[Send your own application's logs and metrics](#send-your-own-applications-logs-and-metrics). To add
the stack to your own Rails application, see [Rails Observability](rails-observability.html).

## Start the demo

You need Docker with Compose, and a checkout of Rails Semantic Logger, for its
[demo](https://github.com/reidmorrison/rails_semantic_logger/tree/main/demo) directory:

~~~shell
git clone https://github.com/reidmorrison/rails_semantic_logger.git
cd rails_semantic_logger
docker compose -f demo/compose.yml up --build -d
~~~

This builds a Rails application, `demo`, with `rails new` and the Rails Semantic Logger generator, as
you would, and starts it with ClickHouse, the Collector, and Grafana. A traffic service keeps sending
it requests: a fast, cached list of orders; slow reports, each of which enqueues a job that is
sometimes retried and sometimes fails; a checkout that fails one time in ten; invoices that load their
customers one query at a time; and signups that sometimes fail on an email that is taken. The first
build takes a few minutes. Every port listens on your machine only.

## Look at the dashboards

Open Grafana at [http://localhost:3301](http://localhost:3301). It needs no sign-in, and opens on the
Rails dashboard. The others are in the Semantic Logger folder, and linked across the top of each
dashboard. Each shows the last 30 minutes, and refreshes every 10 seconds; the time range at the top
right applies to every panel. Metrics are sent every 10 seconds, so the rates and percentiles appear
10 to 30 seconds after the demo starts.

Each dashboard answers one question. These four suit any application that uses Semantic Logger:

| Dashboard | It answers | Panels |
|-----------|------------|--------|
| **Overview** | Is the service healthy, and where should I look? | Log entries, errors, the share of entries that are errors, the processes reporting, and entries lost; entries by level, the top exceptions, and each process with its entries, errors, and when it was last seen |
| **Logs** | What happened? | Log volume by level, errors by exception, the loggers that log the most, and the latest 500 entries, filtered by level, logger, text, exception, trace id, and process, and in Rails by request, action, job, and job id |
| **Metrics** | What is any one metric doing? | Every metric with its type, unit, series, and when it was last seen. Click one to see its rate by dimension, its percentiles (p50, p95, p99) for a histogram, or its latest value for a gauge or an up-down counter |
| **Semantic Logger** | Is logging keeping up, and are entries lost? | Entries written per second by appender, entries lost per second (dropped or failed), how full each queue is, and each process's queues |

The **Rails**, **Database**, and **Jobs** dashboards show the requests, the queries and connection
pools, and the Active Job jobs: see [Rails Observability](rails-observability.html#the-dashboards).

Click a number, a bar, or a row, such as an exception, a level, or a process on Overview, or an action
on Rails, to open the Logs dashboard with its filters set: the log entries behind that number, in the
same time range and process. On Logs, the trace id of an entry opens every entry of its trace in the
process chosen. Hover over the title of a panel to read what it shows.

The service menu at the top of each dashboard chooses the application, by its
`SemanticLogger.application`: here `demo`. The process menu shows every process, or one of them, by its
host and process id. In Docker, the host is the container id, and the process id is usually 1.

Each dashboard marks each release with a purple line, from the `service.version` that the application
sends. The demo's version is the time it started, so restarting it releases a new one:

~~~shell
docker compose -f demo/compose.yml restart app
~~~

The demo's [README](https://github.com/reidmorrison/rails_semantic_logger/tree/main/demo) lists the
tasks that send a burst of requests, a burst of errors, use up the database connections, or connect
a burst of busy chat clients to Action Cable.

### What they look like

These show ten minutes of the demo's traffic.

**Overview.** About 36 thousand entries and 136 errors in ten minutes, from four processes, Puma and
Solid Queue's supervisor, dispatcher and worker, with none lost, and the four exceptions behind the
errors: a report job that finds no rows, a mail server that is busy, a missing order, and the
checkout's payment gateway timing out. Click an exception or a process to see its log entries.

![The Overview dashboard: 36.3 thousand log entries, 136 errors, an error share of 0.37 percent, four processes, no entries lost; entries by level per 10 seconds; the top exceptions; and the processes](images/observability-overview.png)

**Rails**, its first two rows. Requests per second by status, their latency, the share of server
errors, the slowest routes and controller actions (the reports, at a p95 of 621 ms), the request
queue time (how long requests waited between the proxy and the application), then Puma's threads.
The rows below them show the controller events, render time and cache reads, mail, Active Storage,
and Action Cable.

![The Rails dashboard's Requests and Puma rows: request rate by status, request latency p50, p95 and p99, server errors; the slowest routes and controller actions, with GET /reports/:id first; the request queue time; Puma's threads, their use by process, and the requests waiting for a thread](images/observability-rails.png)

**Logs.** The filters across the top, then the volume by level, errors by exception, the loggers that
log the most (ActiveRecord::Base logs the strict loading warnings of the N+1 queries), and the latest
entries, with each one's logger and duration as columns: the field selector beside them adds any
other attribute as a column.

![The Logs dashboard: filters for level, logger, text, request, action, job, job id, exception, and trace id; log volume by level; errors by exception; top loggers; and the latest log entries, with their logger and duration columns and the field selector](images/observability-logs.png)

**Metrics**, with `http.server.request.duration` chosen. The metrics with their type and unit, then the
requests per second by route and status, and the percentiles of a request: most take a few
milliseconds, and the p95, about a third of a second, and the p99, about half a second, are the slow
reports.

![The Metrics dashboard: every metric with its type, unit, series, and when it was last seen; for http.server.request.duration, the rate by its dimensions and its p50, p95, and p99](images/observability-metrics.png)

**Semantic Logger.** About 60 entries a second through the main queue and the OTLP appender's own
queue, none lost, each queue under 3% full, and the queues of each process.

![The Semantic Logger dashboard: entries written per second by appender, entries lost per second at zero, queue use under three percent, and the queues of each process](images/observability-semantic-logger.png)

## Send your own application's logs and metrics

Add the two OTLP appenders to your application. Both send to `http://localhost:4318` by default,
where the demo's Collector listens:

~~~ruby
SemanticLogger.application = "checkout"
SemanticLogger.environment = "development"

SemanticLogger.add_appender(appender: :otlp)
SemanticLogger.add_appender(metric: :otlp, interval: 10, internal_metrics: true)

logger = SemanticLogger["Orders"]
logger.info("Created order", order_id: 42)
logger.increment("orders.created", dimensions: {plan: "pro"})
logger.time("orders.charge", dimensions: {gateway: "stripe"}) { charge(order) }
~~~

`SemanticLogger.application` becomes the service name that each dashboard's service menu chooses:
choose `checkout` to see it beside the demo. The metrics are sent every 10 seconds, the interval that
the dashboards are built for. `internal_metrics: true` adds Semantic Logger's own metrics, which the
Semantic Logger dashboard and the entries lost on Overview show (see
[Internal metrics](metrics.html#internal-metrics)): without it, Overview says `internal_metrics off`.

The [OTLP appender](appenders.html#otlp) and [OTLP metrics](metrics.html#opentelemetry-otlp) describe
what each sends, and their options. The Rails, Database, and Jobs dashboards stay empty for an
application without Rails.

## Query ClickHouse

Every panel is a SQL query, and you can write your own. Use Grafana's Explore view on the ClickHouse
data source, or send SQL to ClickHouse over HTTP, with the user `dev` and the password `dev`:

~~~shell
curl -u dev:dev 'http://localhost:8123/?database=otel' --data-binary @- <<'SQL'
SELECT Timestamp, SeverityText, ScopeName, Body, LogAttributes
FROM otel_logs
WHERE ServiceName = 'demo'
ORDER BY Timestamp DESC
LIMIT 20
FORMAT Vertical
SQL
~~~

ClickHouse also answers in the browser, at [http://localhost:8123/play](http://localhost:8123/play).
The Collector creates four tables in the `otel` database:

| Table | Holds |
|-------|-------|
| `otel_logs` | One row for each log entry |
| `otel_metrics_sum` | Counters, such as those of `increment` |
| `otel_metrics_exponential_histogram` | Durations, such as those of `time`, and the values of `record` |
| `otel_metrics_gauge` | Gauges, such as those of `gauge` |

[What ClickHouse holds](clickhouse.html#what-clickhouse-holds) describes the columns that each
field of an entry or a metric is written to. For your own application, replace `demo` with its name.

The latest errors, with their exception:

~~~sql
SELECT Timestamp, ScopeName, Body, LogAttributes['exception.type'] AS type,
       LogAttributes['exception.stacktrace'] AS stacktrace
FROM otel_logs
WHERE ServiceName = 'demo' AND SeverityNumber >= 17
ORDER BY Timestamp DESC
LIMIT 20
~~~

Every entry logged in a trace, by its trace id, here that of the demo's latest request. Copy one
from an entry on the Logs dashboard, in place of the subquery, to follow another trace:

~~~sql
SELECT Timestamp, ScopeName, Body
FROM otel_logs
WHERE TraceId = (SELECT argMax(TraceId, Timestamp) FROM otel_logs WHERE ServiceName = 'demo' AND TraceId != '')
ORDER BY Timestamp
~~~

A counter per minute, here the jobs enqueued, by their class:

~~~sql
SELECT toStartOfMinute(TimeUnix) AS minute, Attributes['rails.active_job.job.class'] AS job, sum(Value) AS enqueued
FROM otel_metrics_sum
WHERE ServiceName = 'demo' AND MetricName = 'messaging.client.sent.messages'
GROUP BY minute, job
ORDER BY minute
~~~

A duration's percentiles need a query of their own, as each is stored as a histogram: see
[Percentiles](clickhouse.html#percentiles).

## How the demo is put together

The [demo](https://github.com/reidmorrison/rails_semantic_logger/tree/main/demo) runs the stack that
`rails generate rails_semantic_logger:observability` writes, so its files are the generator's, to
read or to copy:

| File | What it does |
|------|--------------|
| `demo/compose.yml` | Starts the application, its traffic, and the generator's stack |
| `compose.observability.yml` | Starts ClickHouse, the Collector, and Grafana |
| `observability/otel-collector.yaml` | Receives OTLP/HTTP on port 4318, and writes the logs and metrics to ClickHouse, keeping them for 72 hours |
| `observability/grafana/` | Connects Grafana to ClickHouse, and loads the seven dashboards |
| `demo/template.rb` | The `rails new` template that adds the gems, runs the generator, and adds the endpoints, the jobs, Solid Queue, Action Cable with Solid Cable, and Puma's plugin |
| `demo/files/lib/tasks/demo.rake` | The traffic, with `demo_cable_client.rb`, its small WebSocket client |
| `demo/check_values.rb` | Sends log entries and metrics of known values, and checks that ClickHouse holds exactly those, percentiles included |
| `demo/check_dashboards.rb` | Checks that every dashboard panel shows data, that every link finds what it opens, and that the releases are marked |

The generator's files are in
[lib/generators/rails_semantic_logger/observability/templates](https://github.com/reidmorrison/rails_semantic_logger/tree/main/lib/generators/rails_semantic_logger/observability/templates).

| Service | Image | On this host |
|---------|-------|--------------|
| ClickHouse | `clickhouse/clickhouse-server:26.8.46.6` | SQL over HTTP on `localhost:8123`, user and password `dev` |
| OpenTelemetry Collector | `otel/opentelemetry-collector-contrib:0.166.0` | OTLP/HTTP on `localhost:4318` |
| Grafana | `grafana/grafana:13.3.2`, with `grafana-clickhouse-datasource` 4.24.0 | `localhost:3301`, without sign-in |
| The application | Built by `demo/Dockerfile` | `localhost:3300` |
| Traffic | The application's image, running `bin/rails demo:traffic` | Sends requests to the application |

Grafana lets anyone who can reach it change anything, which is safe only because it listens on your
machine alone: do not open its port to others. [ClickHouse](clickhouse.html) describes the Collector's
configuration in detail.

### When something does not work

* **A port is in use.** Stop what else uses it, or change the port on this host in its `ports:`
  entry: the application's in `demo/compose.yml`, and the others in the generator's
  `compose.observability.yml`. When you change the Collector's 4318, point your own application, and
  `check_values.rb`, at the new one with `OTEL_EXPORTER_OTLP_ENDPOINT`, such as
  `http://localhost:4319`; when you change ClickHouse's 8123 or Grafana's 3301, give the checks below
  the new one with `CLICKHOUSE_URL` or `GRAFANA_URL`.
* **ClickHouse stops with `memory limit exceeded`.** It needs about 1 GB of memory: give Docker more,
  such as with `colima start --memory 4`.
* **The dashboards are empty.** Check that the time range covers when the data was sent, and that the
  service menu names the application. The rates and percentiles need 10 to 30 seconds after the
  demo starts.
* **Check the whole demo.** The checks run on your machine, with Ruby: run `bundle install` in the
  checkout first. With the demo running, `bundle exec ruby demo/check_values.rb` checks that what is
  sent arrives. `ruby demo/check_dashboards.rb
  lib/generators/rails_semantic_logger/observability/templates/observability/grafana/dashboards demo`
  checks every panel and link, as its CI does. It also checks that each release is marked, so
  release a second version first, with `docker compose -f demo/compose.yml restart app`, and wait
  a minute for its first metrics.

## Stop the demo

~~~shell
docker compose -f demo/compose.yml stop traffic     # stop only the traffic
docker compose -f demo/compose.yml stop             # stop it, keeping the data
docker compose -f demo/compose.yml down --volumes   # remove it, and delete its data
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
