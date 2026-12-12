---
layout: default
title: Rails Observability
description: >-
  One generator adds a local OpenTelemetry Collector, ClickHouse, and Grafana to a Rails
  application, with dashboards for requests, the database, jobs, and the logs, so that you can see
  what Rails Semantic Logger records while you develop.
---

**Contents**

* TOC
{:toc}

Rails Semantic Logger records structured logs and [metrics](rails-metrics.html) for every request,
query, and job. One generator adds a stack that collects them on your machine and shows them in
Grafana, so that you can see what your application is doing, while you develop, with nothing to sign
up for:

~~~shell
bin/rails generate rails_semantic_logger:observability
docker compose -f compose.observability.yml up -d
bin/rails semantic_logger:traffic
~~~

Then open Grafana at [http://localhost:3301](http://localhost:3301), which opens on the Rails
dashboard. The stack is the one described in
[Observability](observability.html), with three dashboards made for Rails beside Semantic Logger's
own four:

![Your Rails application sends logs and metrics over OTLP to the OpenTelemetry Collector, which writes them to ClickHouse, where Grafana reads them](images/observability-pipeline.svg)

The stack is for development only: Grafana needs no sign-in, and ClickHouse has a fixed password, so
each of its ports listens only on your own machine. To send the same logs and metrics to a shared stack, see
[Production](#production).

## Add the stack

Run the generator in the root of the application. It needs Rails Semantic Logger 6.0.0.beta1 or
later, and Docker with Compose to run the stack.

~~~shell
bin/rails generate rails_semantic_logger:observability
~~~

It writes:

| File | What it is |
|------|------------|
| `compose.observability.yml` | The stack: ClickHouse, the OpenTelemetry Collector, and Grafana |
| `observability/otel-collector.yaml` | Receives OTLP on port 4318 and writes the logs and metrics to ClickHouse, keeping them for 72 hours |
| `observability/grafana/` | Grafana's ClickHouse data source, and the Rails, Database, Jobs, Overview, Logs, Metrics, and Semantic Logger dashboards |
| `lib/tasks/semantic_logger.rake` | `bin/rails semantic_logger:traffic`, which sends sample requests, log entries, and metrics |

It then runs `rails_semantic_logger:install`, which writes an explicit appenders block into each
environment file, unless the application already declares its appenders (see
[Configuring where logs go](rails.html#configuring-where-logs-go-the-appenders-block)), and adds two
OTLP appenders to the development one. In a new application, `config/environments/development.rb`
then has:

~~~ruby
# Where the logs go. ... (the comments that the install generator writes)
config.rails_semantic_logger.appenders do |appenders|
  # log/<environment>.log, or config.paths["log"] when the application sets it
  appenders.add(file_name: RailsSemanticLogger.default_log_file_name(config), formatter: {color: {ap: {multiline: false}}})
  appenders.add_server(io: $stdout, formatter: :color)
  appenders.add_console(io: $stderr, formatter: :color)

  # Send the logs and metrics to the local observability stack in compose.observability.yml:
  # the OpenTelemetry Collector on localhost:4318, ClickHouse, and Grafana on http://localhost:3301.
  # Added by `bin/rails generate rails_semantic_logger:observability`.
  appenders.add(appender: :otlp)
  appenders.add(metric: :otlp, interval: 10)
end

# The service.name of the logs and metrics sent to the observability stack.
config.semantic_logger.application = "my_shop"
~~~

The log file and the screen keep working as before: the OTLP appenders are added beside them. The
metrics are sent every 10 seconds, the interval that the dashboards are built for, with Semantic
Logger's [own metrics](metrics.html#internal-metrics), which the Semantic Logger dashboard shows.

It adds OTLP appenders to no other environment, and adds only what development is missing, as it
finds it in `config/application.rb` and `config/environments/development.rb`. It does not read
`config/initializers`: if a file there already adds an OTLP appender, remove that one or the
generator's, or development sends its logs or metrics twice.

* When development already sends its logs or its metrics over OTLP, it adds only the other one. An
  OTLP appender sends them always when it is added with no condition: with `add` in an appenders
  block, or with `SemanticLogger.add_appender` (or `config.semantic_logger.add_appender`) at the top
  level of the settings, or in a `config.after_initialize do` or `config.before_initialize do` block
  there.
* When an OTLP appender may apply only some of the time, such as one added with `add_server` or
  inside a condition, it leaves it as it is, adds none of its kind, and warns that development may
  send its logs or metrics to OTLP only sometimes, since another could send each entry twice. In
  `config/application.rb`, an appender is taken as another environment's only when its condition,
  from `Rails.env` alone and without an `else`, plainly excludes development, such as
  `if Rails.env.production?` or `unless Rails.env.local?`; under any other condition, such as
  `if ENV["OTLP"]`, it may apply in development too.
* When `config/application.rb` declares the appenders, with no condition, so that development has no
  block of its own, it adds the OTLP appenders in a block of their own in
  `config/environments/development.rb`, as the declarations of every file add up. When that file has
  no `.configure do` block to put it in, it says so, and shows the lines to add.
* Otherwise, when it finds no appenders block that always applies to add them to, such as when
  development declares its appenders only inside a condition, it says so, and shows the lines to add,
  in a block that must also list the default appenders, since a block of only these turns off the
  default log file and screen output.

It names the application, with `config.semantic_logger.application`, only when neither file names it
already. It also warns when development already sends its metrics to OTLP but not Semantic Logger's
own, which the Semantic Logger dashboard reads.

## Start it and look around

Start the stack, then send some sample data so that the dashboards have something to show, and open
Grafana at [http://localhost:3301](http://localhost:3301):

~~~shell
docker compose -f compose.observability.yml up -d
bin/rails semantic_logger:traffic
~~~

`semantic_logger:traffic` runs 50 requests through the application in its own process (no server is
needed), 5 more to a page that does not exist, and 50 timings of a sample metric between them, then
logs a sample error.
Send more with `bin/rails semantic_logger:traffic COUNT=200`, or start `bin/rails server` and use the
application: everything that it logs and records in development now goes to the stack as well.

Grafana needs no login. Its dashboards are in the Semantic Logger folder, and the time range at the
top right applies to every panel: choose the last 15 minutes while you try it out.

ClickHouse answers SQL at `http://localhost:8123/play`, with the user `dev` and the password `dev`.
The tables it holds, and queries to start from, are described in
[Observability](observability.html#query-clickhouse): use your application's name as the
`ServiceName`.

### The dashboards

Each dashboard answers one question. Its service menu, at the top, chooses the application, by its
`config.semantic_logger.application`.

| Dashboard | It answers | Panels |
|-----------|------------|--------|
| **Rails**, the home page | How are the requests doing, and which actions need attention? Does Puma have threads to spare? Is mail delivered, are files stored and read quickly, and are WebSocket clients served? | Request rate by status, request latency (p50, p95, p99), the share of server errors, the slowest routes and controller actions, and how long requests waited before they reached the application (p50, p95); with Puma's plugin, Puma's busy and idle threads against its limit, the share of threads busy in each process or worker, and the requests waiting for a thread; the controller events: exceptions that `rescue_from` handled, callbacks that halted the request, redirects by action, and unsafe redirects; render time by kind, and cache hits against misses; mail deliveries by mailer, their p95, the p95 of building each mailer action, and failed deliveries by error; with Active Storage, its operations by kind (such as `Disk upload`), their p95, those that failed by error, and each operation's calls, errors, p50, p95 and mean; with Action Cable, its WebSocket connections, the subscriptions confirmed and rejected by channel, and its worker pool's pending tasks and threads |
| **Database** | Is the database, or how the application uses it, slowing it down? | Queries, time in queries, and p95 by query (such as `Order Load`, or a MongoDB command such as `find`), failed queries and MongoDB commands, queries by total time, the actions that send the most queries (a sign of N+1 queries), strict loading violations, transactions by outcome (commit, rollback, restart, incomplete), their p50, p95 and p99, and the share rolled back, and the connection pools: connections used against the limit, and threads waiting for one |
| **Jobs** | Are the Active Job jobs succeeding and keeping up? | Jobs performed and failed, job duration and time in the queue, jobs enqueued, and retries and discards; with Solid Queue, the jobs ready in each queue, how long the oldest has waited, and Solid Queue's own operations; with continuable jobs, the p95 of each step, and the jobs interrupted and resumed |
| **Overview** | Is the application healthy, and where should I look? | Log entries, errors, the share of entries that are errors, the processes reporting, and entries lost; entries by level, the top exceptions, and each process |
| **Logs** | What happened? | Log volume by level, errors by exception, the loggers that log the most, and the log entries themselves, filtered by level, logger, text, request, action, job, job id, exception, trace, and process |
| **Metrics** | What is any one metric doing? | Every metric with its type, unit, series, and when it was last seen. Click one to see its rate by dimension, its percentiles, or its latest value, such as one that the application records itself |
| **Semantic Logger** | Is logging keeping up, and are entries lost? | Entries written per second by appender, entries lost (dropped or failed), how full each queue is, and each process's queues |

Each dashboard also has a process menu, which shows every process, or one of them, so that one Puma
worker with a full connection pool, or one process whose requests are slow, is not hidden by the
others. A link to the logs keeps the process.

The Logs dashboard's Log entries panel shows each entry's logger and duration as columns before its
message. Unlike the charts, the duration is in milliseconds, and is empty for an entry without one.
To show other columns, open the field selector beside the entries (experimental in Grafana 13) and
pick any field: the level, the trace id (`trace_id`), or any attribute of the entry, such as
`request_id`, `job_class` or `status`. An attribute named like one of the panel's own fields
(`timestamp`, `body`, `level`, `logger`, `duration` or `trace_id`) is listed as `attribute.<name>`.
Your choice lasts until the page is reloaded; to keep it, save the dashboard, or better a copy of it
(**Save as**), since Grafana replaces the dashboard when its file changes.

The Database dashboard shows MongoDB's commands with Active Record's queries, by the command's name.
A link from a failed MongoDB command finds no log entries by its error, as its entry logs the error
as its `failure`, not as an exception.

Hover over the title of a panel to read what it shows and where its numbers come from. Rates are
per second, and every duration on a chart is in seconds.

### From a number to its log entries

Click a row or a line on the other dashboards, such as an action, a query, a failed job, an
exception, a level, or a process, to open the Logs dashboard with its filters set: the log entries
behind that number, in the same time range and process.

* **An action**, such as `OrdersController#show`, finds every entry of its requests, not only the
  one that Rails logs when the request completes, by their `request_id` named tag. Add the tag, as
  below, or the filter finds only the entries that name the action.
* **A query** finds the entries whose message is its name, such as `Order Load`. Rails logs each
  query at `:debug`, so it finds them in development, and elsewhere only the
  [slow queries](rails.html#slow-queries).
* **A job**, the class of an Active Job, Sidekiq or Delayed Job job, finds the entries about the
  job, Sidekiq's and Delayed Job's own included, and those logged while it ran.
* **A job id**, typed into the Logs dashboard's `Job id` filter, finds the entries about one job, and
  those logged while it ran: its Active Job `job_id`, Sidekiq's `jid`, or Delayed Job's id, which an
  Active Job job that Sidekiq or Delayed Job runs has as its `provider_job_id`.
* **An exception** finds the entries logged with it, those of an exception that it caused, such as a
  failed query behind an error in a view, and the entry that Rails Semantic Logger logs when a
  controller's `rescue_from` handles it, which names it in its payload.
* **Active Storage**: its operations link to the log entries of the `ActiveStorage` logger, which
  logs each upload, download, deletion and check, and each error of an operation, such as
  `ActiveStorage::FileNotFoundError`, to the entries logged with that exception: the operation's own,
  such as `Failed to download file`, and those of the application that rescues it, or of Rails when
  it ends the request.
* **Controller events**: a halted callback links to the entries `Filter chain halted as a callback
  rendered or redirected`, a redirect to every entry of the requests of the action that redirected,
  and an unsafe redirect to the entries `Open redirect detected` and `Path relative URL redirect
  detected`, each with the stack of the redirect.
* **Mail**: deliveries link to the entries `Delivered mail`, and a failed delivery to the entries
  logged with its exception. Rails Semantic Logger logs a delivery only while Action Mailer's logger
  logs `:debug`, as Rails does, but it logs a failed delivery, `Error delivering mail`, at `:error`
  whatever the level, so in production the failures are found too (by their `message_id`: the
  subject and addresses are logged only at `:debug`).
* **Transactions** link to the entries of their `BEGIN`, `COMMIT` and `ROLLBACK` statements, whose
  message is `TRANSACTION`. Rails logs them at `:debug`, so they are found in development only.
* **Action Cable**: the connections link to the log entries of the `ActionCable` logger, and a
  channel's subscriptions to the entries `ChatChannel transmitted the subscription confirmation` and
  `... rejection`, which Action Cable logs at `:debug`.
* **A Puma process**, in the Puma row, finds the entries of that process. In cluster mode the master
  reports its workers' threads, so the link finds the master's own entries.
* **A trace id**, on an entry of the Logs dashboard, finds every entry of its trace in the process
  chosen: choose All to follow it across processes.

## Get more from the dashboards

Some panels stay empty until the application sends what they show.

**The request of each log entry.** Rails sets no named tags in development. Add the request id, so
that the Logs dashboard can show every entry of a request, in `config/application.rb`:

~~~ruby
config.log_tags = {request_id: :request_id}
~~~

A new application's `config/environments/production.rb` sets `config.log_tags = [ :request_id ]`, a
positional tag, which the dashboards cannot filter by, and which replaces this setting in production.
If production sends its logs to these dashboards too (see [Production](#production)), change it to
the same Hash, or delete it. See [Named tags](rails.html#named-tags) for more.

**The trace of each log entry.** With the OpenTelemetry SDK in the application, each entry carries
the trace of the span that was current when it was logged. Without it, set the `trace_id` named tag,
such as from the W3C `traceparent` header that a proxy or a tracing agent in front of the
application sends:

~~~ruby
config.log_tags = {
  request_id: :request_id,
  trace_id:   ->(request) { request.headers["traceparent"].to_s.split("-")[1] }
}
~~~

**Strict loading violations.** The panel shows the associations that were loaded lazily, where N+1
queries start, once strict loading reports rather than raises. See
[Strict loading violations](rails.html#strict-loading-violations).

**Request queue time.** The Rails dashboard's request queue time, how long each request waited, such
as for a free Puma thread, needs a proxy in front of the application, such as NGINX, to send the time
that it received the request in `X-Request-Start` or `X-Queue-Start`. In development there is usually
none, so the panel stays empty (the demo's traffic sends the header). See
[Request queue time](rails-metrics.html#request-queue-time).

**Releases.** Every dashboard marks each release with a purple line, so that you can see whether a
change began with one, once the application sends its version. Set `service.version` for both OTLP
appenders when the application starts, such as from your deploy:

~~~shell
OTEL_RESOURCE_ATTRIBUTES="service.version=$(git rev-parse --short HEAD)" bin/rails server
~~~

Or pass it to each appender with `resource_attributes: {"service.version" => "1.4.2"}`. A process that
starts with another version than the one that started before it is a release, so a rollback is
marked too, and a restart of the same version is not. Changes less than 10 minutes apart, as when
the old and new processes of a rolling deploy start in turn, are marked once, and again if they end on
another version, such as a rollback soon after a release. The oldest version in the data that is kept
is never marked, as nothing shows what ran before it.

**Jobs.** The Jobs dashboard shows Active Job, whatever runs the jobs. Its Solid Queue row shows the
jobs ready to run in each queue and how long the oldest has waited, which Solid Queue's supervisor
reports once you turn them on (see [Solid Queue queue depth](rails.html#solid-queue-queue-depth)),
and how long Solid Queue's own operations take, such as claiming jobs. In development, Rails runs
the jobs in the app unless you set `config.active_job.queue_adapter = :solid_queue` and start Solid
Queue, so that row stays empty; the demo runs them on Solid Queue. Sidekiq's and Delayed Job's own
metrics are recorded too, Sidekiq's queue depth and latency included (see
[Sidekiq metrics](rails.html#sidekiq-metrics), [Sidekiq queue depth](rails.html#sidekiq-queue-depth)
and [Delayed Job](rails.html#delayed-job)), but no dashboard shows them yet.

**Active Storage.** The Rails dashboard's Active Storage row shows the operations of every storage
service (upload, download, delete, exist, URL, and so on), by the kind of service (`Disk`, `S3`,
`GCS`, `Mirror`), from `rails.active_storage.operation.duration` (see
[Rails Metrics](rails-metrics.html)). It stays empty in an application that does not use Active
Storage. Previews, analysis and variants are not service operations, so it does not show them; the
download of a preview's file is.

**Controller events.** The Rails dashboard's Controller events row counts the exceptions that a
`rescue_from` handled (Rails 8.1 and later), the requests that a callback halted by rendering or
redirecting, such as a `before_action` that redirects to sign in, every redirect by the action that
redirected, and the redirects to another host or to a path relative URL. Rails reports those
redirects only on Rails 8.1 and later, and only when they are allowed and reported rather than
logged or raised:

~~~ruby
config.action_controller.action_on_open_redirect = :notify
config.action_controller.action_on_path_relative_redirect = :notify
~~~

The CSRF failures that Rails 8.2 reports as events are recorded too, as
`rails.action_controller.csrf_events`, but no panel shows them yet.

**Mail.** The Rails dashboard's Mail row shows the mail delivered by each mailer, how long each
delivery and each mailer action took, and the deliveries that failed, wherever the mail is sent, such
as from a job: so the process menu lists the job workers too. A delivery fails on the dashboard only
while `config.action_mailer.raise_delivery_errors` is on, which `rails new` turns off in development.

**Continuations.** The Jobs dashboard's Continuations row shows, for jobs that include
`ActiveJob::Continuable` (Rails 8.1 and later), the p95 of each step by job and step, and the jobs
interrupted and resumed. Active Job interrupts a job at a checkpoint while the queue adapter stops,
such as Solid Queue during a deploy, or before a step that is `isolated: true`, and resumes it in a
new execution.

**Puma.** The Rails dashboard's Puma row shows Puma's threads, busy and idle, against its
`max_threads`, the share of its `max_threads` that each process, or each worker in cluster mode, had
busy (which Puma 8's threads for io-bound requests, `max_io_threads`, can take past 100%), and the requests that Puma had read and that wait for a thread. It stays empty until Puma's plugin is
enabled, in `config/puma.rb`:

~~~ruby
plugin :rails_semantic_logger
~~~

See [Puma](rails-metrics.html#puma) for which process reports them in cluster mode.

**Transactions.** The Database dashboard's Transactions row shows the transactions that reached the
database by how they ended, their p50, p95 and p99, and the share that rolled back, from
`rails.active_record.transaction.duration` (see [Transactions](rails-metrics.html#transactions)).

**Action Cable.** The Rails dashboard's Action Cable row shows the WebSocket connections open to
every process, the subscriptions that each channel confirmed and rejected, and the worker pool of
Action Cable: the work waiting for one of its threads, its busy and idle threads, and its limit,
`config.action_cable.worker_pool_size`. The worker pool is read only while a process has
connections.

## Try the demo

To see every panel filled without an application of your own, run the demo in a checkout of
[rails_semantic_logger](https://github.com/reidmorrison/rails_semantic_logger). It builds a Rails
application with the generator, adds endpoints that are fast, slow, failing, full of N+1 queries,
that store files with Active Storage, mail receipts from a job, redirect, halt and rescue, roll back
transactions, and start a continuable job, and a chat over Action Cable whose clients connect,
subscribe (some are rejected), speak and receive broadcasts. It enables Puma's plugin, and keeps
sending traffic to the endpoints, as a proxy would, with the time that it received each request. It is the demo of [Observability](observability.html):

~~~shell
git clone https://github.com/reidmorrison/rails_semantic_logger.git
cd rails_semantic_logger
docker compose -f demo/compose.yml up --build -d
~~~

Then open Grafana at [http://localhost:3301](http://localhost:3301). Its
[README](https://github.com/reidmorrison/rails_semantic_logger/tree/main/demo) lists the tasks that
send a burst of requests, a burst of errors, use up the database connections, or connect a burst of
busy chat clients.

## Stop or remove it

~~~shell
docker compose -f compose.observability.yml stop        # stop it, keeping the data
docker compose -f compose.observability.yml down -v     # remove it, and delete its data
~~~

While the stack is stopped, the OTLP appenders cannot connect, and say so in `log/development.log`,
where Semantic Logger reports its own problems. That is expected: start the stack again, or comment
out the `appenders.add` lines that the generator added to `config/environments/development.rb`.

To remove it for good, first delete the stack and its data with `down -v`, as above, then run
`bin/rails destroy rails_semantic_logger:observability`, which deletes the files in
[Add the stack](#add-the-stack), and delete those lines, which it leaves.

### When something does not work

* **A port is in use.** The stack uses ports 3301 (Grafana), 4318 (the Collector), and 8123
  (ClickHouse). Stop what else uses them, or change the port on this host in its `ports:` entry in
  `compose.observability.yml`, such as `127.0.0.1:3302:3000` for Grafana on 3302. When you change 4318, point the application at the new one with
  `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4319`.
* **ClickHouse stops with `memory limit exceeded`.** It needs about 1 GB of memory: give Docker more,
  such as with `colima start --memory 4`.
* **The dashboards are empty.** Check that the time range covers when the data was sent, and that the
  service menu names the application. Metrics arrive up to 10 seconds after they are recorded.

## Production

The generated stack keeps its data for 72 hours, has fixed passwords, and has no disk queue: it is
not meant to run in production. In production, the application should write only to its own host,
such as to a Collector beside it, which owns the network, the retries, and a buffer on disk. See
[In production](clickhouse.html#in-production) for how to send the same logs and metrics to a
ClickHouse that you run, and [Appenders](appenders.html) and [Metrics](metrics.html) for every other
destination.

The dashboards in `observability/grafana/dashboards/` read the tables that the Collector's
ClickHouse exporter creates, so they work against any ClickHouse that it writes to: import them into
your own Grafana, with a ClickHouse data source whose uid is `clickhouse`, which every panel names,
and a Collector that writes to the `otel` database, which every query reads
(`observability/grafana/provisioning/datasources/clickhouse.yaml` is an example).
