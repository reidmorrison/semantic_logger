---
layout: default
title: Rails Metrics
description: >-
  The metrics that Rails Semantic Logger records for requests, queries, transactions, connection
  pools, jobs and queues, views, mailers, Action Cable, Puma, and the cache, under OpenTelemetry's
  names, and how to read them.
---

**Contents**

* TOC
{:toc}

Rails Semantic Logger records metrics for requests, database queries and transactions, connection
pools, jobs, views, mailers, the cache, Active Storage, Action Cable, and Puma, whatever is logged. They are named after the
[OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/) where one
exists, so dashboards built for those conventions work unchanged, and under the system that owns
the event otherwise, such as `rails.active_job.retries` or `puma.thread_pool.thread.count`, never
under a namespace of OpenTelemetry's, such as `messaging`. Each duration histogram is in seconds, and
`rails.action_controller.process_action.queries` counts queries.

To see them on dashboards in development, run the observability generator: see
[Rails Observability](rails-observability.html).

## Send the metrics

Nothing is sent until a [metric appender](metrics.html) is added, such as OTLP to a local
OpenTelemetry Collector; until then a metric costs about 40 ns:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log")
  appenders.add(metric: :otlp)
end
~~~

A metric appender declared there by name, such as `metric: :otlp`, also sends Semantic Logger's
[own metrics](metrics.html#internal-metrics), the log entries that it processed, dropped and queued,
which the Semantic Logger dashboard shows: next to the metrics of Rails they are few, and they tell
whether logging keeps up. To leave them out, add `internal_metrics: false`. A metric appender added
with `SemanticLogger.add_appender` sends them only with `internal_metrics: true`, as in Semantic
Logger without Rails, and one given as an instance only when it was created with
`internal_metrics: true`.

To record none of them, those of Sidekiq, Delayed Job, Puma and MongoDB included, set this in
`config/application.rb` or `config/environments/*.rb`:

~~~ruby
config.rails_semantic_logger.metrics = false
~~~

## Every metric

| Metric | Kind | What it measures | Dimensions |
|--------|------|------------------|------------|
| `http.server.request.duration` | histogram | Each request, from the first middleware until its body is closed. Not a request whose connection the application took over (a full hijack, such as a WebSocket or a message_bus long poll), whatever status it returned | `http.request.method`, `url.scheme`, `http.route` (`/articles/:id`), `http.response.status_code`, `error.type` |
| `rack.request.queue.duration` | histogram | How long each request waited between the proxy and the application; see [Request queue time](#request-queue-time) | |
| `rails.action_controller.process_action.duration` | histogram | The controller action, without the middleware | `code.function.name` (`ArticlesController#show`), `http.response.status_code`, `error.type` |
| `rails.action_controller.redirects` | counter | Redirects by a controller's `redirect_to`; a redirect declared in the routes is a request in `http.server.request.duration`, with its `http.route` and `http.response.status_code` | `code.function.name`, `http.response.status_code` |
| `rails.action_controller.halted_callbacks` | counter | Filter chains halted by a callback | `rails.action_controller.filter` |
| `rails.action_controller.rescued_exceptions` | counter | Exceptions handled by `rescue_from` (Rails 8.1+) | `error.type` |
| `rails.action_controller.unsafe_redirects` | counter | Open and path relative redirects reported with `:notify` (Rails 8.1+) | `rails.action_controller.redirect.kind` |
| `rails.action_controller.csrf_events` | counter | CSRF checks that failed or fell back (Rails 8.2+) | `rails.action_controller.csrf.reason` |
| `rails.action_controller.send_file.duration`, `send_data.duration`, `fragment_cache.duration` | histogram | Sending files and data, and fragment caching (and page caching, with the `actionpack-page_caching` gem) | For `fragment_cache.duration`, `rails.cache.operation.name`: `read_fragment`, `write_fragment`, `exist_fragment`, `expire_fragment`, and with the gem `write_page` and `expire_page` |
| `rails.action_view.render.duration` | histogram | Each template, partial, layout, and collection rendered | `rails.action_view.render.kind`, `rails.action_view.template` (`articles/show.html.erb`) |
| `rails.action_controller.process_action.queries` | histogram | The queries an action sent to the database before it returned: every query but schema and transaction statements and those that the query cache served. A high count points to an N+1 query | `code.function.name` |
| `db.client.operation.duration` | histogram | Each query that Active Record sends to the database (not cached, schema, or explain queries), and each command of the MongoDB driver; see [MongoDB commands](#mongodb-commands) | `db.system.name` (`sqlite`, `postgresql`, `mongodb`, ...), `db.namespace`, `db.query.summary` (`Article Load`, or `find`), `error.type`, and for MongoDB `db.operation.name` (`find`) |
| `rails.active_record.transaction.duration` | histogram | Each transaction that Active Record sent to the database, from its `BEGIN` (or `SAVEPOINT`, when nested with `requires_new: true`) until it ended; see [Transactions](#transactions) | `rails.active_record.transaction.outcome` (`commit`, `rollback`, `restart` or `incomplete`), `db.system.name`, `db.namespace` |
| `db.client.connection.count` | up-down counter | The open connections of each pool. A dead connection, which a thread checked out and never returned before it ended, is `used` until Rails reclaims it | `db.client.connection.pool.name` (`primary`), `db.client.connection.state` (`used` or `idle`) |
| `db.client.connection.limit` | up-down counter | The most connections each pool allows. None for a pool without a limit (Rails 8.1+) | `db.client.connection.pool.name` |
| `db.client.connection.pending_requests` | up-down counter | The threads waiting for a connection from each pool | `db.client.connection.pool.name` |
| `rails.active_record.strict_loading_violations` | counter | Strict loading violations, with `action_on_strict_loading_violation = :log` | `rails.active_record.model` (`Article`), `rails.active_record.association` (`comments`) |
| `messaging.client.sent.messages` | counter | Attempts to enqueue a job, including those that failed; see [Jobs enqueued](#jobs-enqueued) | `messaging.system.name` (`active_job`), `messaging.destination.name` (the queue), `rails.active_job.job.class`, `messaging.operation.name` (`enqueue`, `enqueue_at`, `enqueue_all`), `error.type` |
| `messaging.client.operation.duration` | histogram | Enqueuing, one job or several | `messaging.system.name` (`active_job`), `messaging.operation.name` (`enqueue`, `enqueue_at`, `enqueue_all`), `messaging.operation.type` (`send`), `rails.active_job.adapter.name`, `error.type`, and except for `enqueue_all`, `messaging.destination.name` and `rails.active_job.job.class` |
| `messaging.process.duration` | histogram | Each job performed | `messaging.system.name` (`active_job`, `sidekiq` or `delayed_job`), `messaging.destination.name` (the queue), `messaging.operation.name` (`process`), `rails.active_job.job.class`, `sidekiq.job.class` or `delayed_job.job.class`, by the system, `error.type` |
| `rails.active_job.queue.duration` | histogram | How long a job waited in its queue from when it was due | `messaging.system.name`, `messaging.destination.name`, `rails.active_job.job.class` |
| `sidekiq.queue.duration` | histogram | How long a Sidekiq job waited in its queue, from when it was enqueued until it started; see [Sidekiq metrics](rails.html#sidekiq-metrics) | `messaging.system.name` (`sidekiq`), `messaging.destination.name` (the queue) |
| `delayed_job.queue.duration` | histogram | How long a Delayed Job job waited, from when it was due (its `run_at`) until a worker started it; see [Delayed Job](rails.html#delayed-job) | `messaging.system.name` (`delayed_job`), `messaging.destination.name` (the queue, when the job has one) |
| `rails.active_job.retries`, `exhausted_retries`, `discards`, `interrupts`, `resumes` | counter | Retries of a job that raised (not a continuation that Active Job enqueues again after an interruption), given-up retries, discards, and continuation interrupts and resumes (Rails 8.1+) | `messaging.system.name`, `messaging.destination.name`, `rails.active_job.job.class`, and for the first three `error.type` |
| `rails.active_job.step.duration` | histogram | Each continuation step (Rails 8.1+) | `messaging.system.name`, `messaging.destination.name`, `rails.active_job.job.class`, `rails.active_job.step.name`, `rails.active_job.step.interrupted`, `error.type` |
| `rails.action_mailer.delivery.duration`, `process.duration` | histogram | Delivering and building a mail. A delivery skipped by `perform_deliveries = false` is not recorded | `rails.action_mailer.mailer` or `code.function.name`, `error.type` |
| `rails.action_cable.perform_action.duration` | histogram | Each action that a channel performed for a client | `code.function.name` (`ChatChannel#speak`), `error.type` |
| `rails.action_cable.broadcasts` | counter | Messages broadcast, by `ActionCable.server.broadcast` or a channel's `broadcast_to`. Not by broadcasting, whose names, often made from a record's id, are not a fixed set | `error.type` |
| `rails.action_cable.subscriptions` | counter | Subscriptions that a channel confirmed or rejected | `rails.action_cable.channel` (`ChatChannel`), `rails.action_cable.subscription.status` (`confirmed` or `rejected`) |
| `rails.action_cable.connection.count` | up-down counter | The WebSocket connections open to the process's Action Cable server; see [Action Cable server](#action-cable-server) | |
| `rails.action_cable.worker_pool.pending_tasks` | up-down counter | The work waiting for a thread of the server's worker pool, such as an action a client asked for. Only while the server has connections | |
| `rails.action_cable.worker_pool.thread.count` | up-down counter | The threads of the worker pool. Only while the server has connections | `rails.action_cable.worker_pool.thread.state` (`busy` or `idle`) |
| `rails.action_cable.worker_pool.thread.limit` | up-down counter | The most threads the worker pool starts, `config.action_cable.worker_pool_size`. Only while the server has connections | |
| `puma.thread_pool.thread.count` | up-down counter | The threads that Puma started; only with Puma's plugin, see [Puma](#puma) | `puma.thread_pool.thread.state` (`busy` or `idle`), and in cluster mode `puma.worker.index` |
| `puma.thread_pool.thread.limit` | up-down counter | Puma's `max_threads`, which Puma 8's threads for io-bound requests (`max_io_threads`) can exceed | in cluster mode `puma.worker.index` |
| `puma.thread_pool.pending_requests` | up-down counter | The requests that Puma has read and that wait for a thread, its `backlog` | in cluster mode `puma.worker.index` |
| `rails.active_storage.operation.duration` | histogram | Each operation of an Active Storage service, such as an upload or a download. Not previews, analysis or variant transformations. A `streaming_download`'s duration and `error.type` include the block that the caller gives each chunk to | `rails.active_storage.operation.name` (`upload`, `download`, `streaming_download`, `download_chunk`, `delete`, `delete_prefixed`, `exist`, `url`, `update_metadata`, `mirror`), `rails.active_storage.service` (the kind of service, such as `Disk`, `S3`, `GCS`, `Mirror`, or `AzureStorage` on Rails 7.2; a custom service adds its own), `error.type` |
| `rails.cache.operation.duration` | histogram | Each cache operation | `rails.cache.operation.name`, `rails.cache.store`, `rails.cache.hit` |
| `solid_queue.operation.duration` | histogram | Each Solid Queue operation. Only while `replace_solid_queue_logger` is on | `solid_queue.operation.name`, `error.type` |
| `solid_queue.failed_claimed_jobs` | counter | Jobs that Solid Queue failed because the process that claimed them died or stopped, which no Active Job metric counts, as they never finished performing. Only while `replace_solid_queue_logger` is on | `error.type`, such as `SolidQueue::Processes::ProcessPrunedError`, or `_OTHER` for an event without one |
| `solid_queue.queue.depth` | gauge | The jobs ready to run in each queue, not those scheduled, blocked or running. Only with `solid_queue_queue_depth = true`, while `metrics` and `replace_solid_queue_logger` are on; see [Solid Queue queue depth](rails.html#solid-queue-queue-depth) | `messaging.destination.name` (the queue) |
| `solid_queue.queue.latency` | gauge | How long, in seconds, the oldest job ready in each queue has waited. Only with `solid_queue_queue_depth = true`, while `metrics` and `replace_solid_queue_logger` are on | `messaging.destination.name` (the queue) |
| `sidekiq.queue.depth` | gauge | The jobs in each Sidekiq queue, not those scheduled, waiting for a retry, or running. Only with `sidekiq_queue_depth = true`, while `metrics` and `replace_sidekiq_logger` are on; see [Sidekiq queue depth](rails.html#sidekiq-queue-depth) | `messaging.destination.name` (the queue) |
| `sidekiq.queue.latency` | gauge | How long, in seconds, the oldest job in each Sidekiq queue has waited. Only with `sidekiq_queue_depth = true`, while `metrics` and `replace_sidekiq_logger` are on | `messaging.destination.name` (the queue) |

The Sidekiq and Delayed Job job loggers record `sidekiq.queue.duration`, `delayed_job.queue.duration`
and their `messaging.process.duration` only while Rails Semantic Logger replaces those loggers
(`replace_sidekiq_logger`, `replace_delayed_job_logger`). A job that Active Job runs on Sidekiq or
Delayed Job is recorded by both, under `messaging.system.name` `active_job` and `sidekiq` or
`delayed_job`: sum one system or the other, never both.

`error.type` is set only when the operation did not complete as usual. It is the exception's class, or
for a request without one, the status code of a 5xx response. These are its other values:

- `failed` and `partial`, when `perform_all_later` enqueued none or only some of its jobs, without
  raising. A job that it did not enqueue is also counted as `failed` when nothing says why.
- `aborted`, when a callback halted a job. A job halted as it was enqueued is timed, with `aborted`,
  but not counted as sent.
- `enqueue_error`, when Solid Queue could not enqueue a recurring task.
- For a MongoDB command, the name of the server's error code, such as `Unauthorized`, else its
  number; see [MongoDB commands](#mongodb-commands).
- `_OTHER`, when the exception's class has no name, when a MongoDB command failed before the server
  replied, or when Solid Queue failed claimed jobs without naming an error.

`http.request.method` is the request's method when OpenTelemetry knows it (CONNECT, DELETE, GET, HEAD,
OPTIONS, PATCH, POST, PUT, QUERY and TRACE), else `_OTHER`. To record others by name, such as WebDAV's
PROPFIND, set `OTEL_INSTRUMENTATION_HTTP_KNOWN_METHODS` to a comma-separated, case-sensitive list of
methods, which replaces that list rather than adds to it, such as
`GET,HEAD,POST,PUT,PATCH,DELETE,OPTIONS,PROPFIND`. It is read once, as the application starts.

Every dimension has a small, fixed set of values, so no id, path, or
SQL text becomes a series, as long as the application's own names keep to that too (see
[Query summaries](#query-summaries)).

## Request queue time

`rack.request.queue.duration` shows when requests wait for a free thread before they reach Rails. It
needs the proxy to send when it received each request, in an `X-Request-Start` header, or else an
`X-Queue-Start` one. With NGINX:

~~~
proxy_set_header X-Request-Start "t=${msec}";
proxy_set_header X-Queue-Start "";
~~~

With HAProxy, use `date(0,ms)`, as the microseconds of `%[date()]%[date_us()]` have no leading zeros,
so the time could be misread:

~~~
http-request set-header X-Request-Start t=%[date(0,ms)]
http-request del-header X-Queue-Start
~~~

The time is the seconds, milliseconds, microseconds, or nanoseconds since the epoch, with or without
`t=` before it. Without a header nothing is recorded, nor for a time that is invalid, more than a minute
in the future, or over an hour old. A time up to a minute in the future, as when the proxy's clock is a
little ahead of the application's, is recorded as no wait, so keep the clocks synchronized. The time
that Puma waited for a slow client to send the request body is left out of the wait.

Have the proxy set or remove both headers, as above: a client can send them too, and would otherwise
choose the wait that is recorded.

## Query summaries

`db.query.summary` is the name that Rails gives a query: `TRANSACTION`, or a model and an operation,
such as `Article Load` or `Admin::User Update All`. It is never parsed from the SQL. A query with any
other name has no summary, as an application can choose that name, which could change with each query
or hold sensitive data:

~~~ruby
# "Article Load"
Article.where(published: true).to_a

# No summary
Article.with_connection do |connection|
  connection.select_all(sql, "Report for #{customer.email}")
end
~~~

Only the shape of the name is checked, so do not put a value that changes in a name of that shape,
such as `"Tenant#{id} Load"`. Rails names some of its own queries `SQL`, so they have no summary: before
Rails 8.1, the one that loads the records of `eager_load`, and on any version, the one that first finds
their ids, as when there is also a limit on a collection association.

## MongoDB commands

With the MongoDB Ruby driver, each command that it sends is recorded in
`db.client.operation.duration`, as Active Record's queries are, through the driver's logger, so its
meter is `Mongo`, or `Mongoid` with Mongoid 8 or 9, which gives the driver `Mongoid.logger`. Its
dimensions are `db.system.name` (`mongodb`), `db.namespace` (the database), `db.operation.name` and
`db.query.summary`, both the command's name, such as `find`, `insert` or `aggregate`, and
`error.type` when the command failed: the name of the server's error code, such as `Unauthorized`,
else its number, or `_OTHER` when it failed before the server replied, such as on a network error. A
write that the server accepted with write errors, such as a duplicate key, is not a failed command.

The collection is never a dimension: an application can name its collections from its data, such as
one for each tenant or month, which would make a new series for each.

The commands of every client created once Rails starts to initialize are recorded, a client given a
logger of its own included, such as the one of Semantic Logger's MongoDB appender, whose commands are
not logged as structured entries: its time in the database counts too. A client created before Rails
initialized records none.

## Connection pools

Each process reports its own pools each time the metrics are collected, without checking out a
connection (reading them builds the pool of each database configuration that the process has yet to
use, without connecting). `db.client.connection.pool.name` is the name of the database configuration in
`config/database.yml`, and pools of the same name are added together.

Alert when `db.client.connection.pending_requests` stays above zero, or when the `used` connections
are close to the `limit`, for each process and pool. That needs a destination that keeps the
dimensions, and tells the processes apart, as `:otlp` does by their `service.instance.id`, unless they
share one that was set:

- `:statsd` and `:new_relic` have no dimensions, so `db.client.connection.count` is the total of the
  used and idle connections of every pool. The total `limit` leaves out the pools without a limit, so
  do not compare the two when there are any.
- With `:statsd` and `:signalfx`, the processes of a host send the same gauges, so their values cannot
  be told apart. With `:statsd`, the last one to send replaces the others, which can hide a pool whose
  threads are waiting.

## Transactions

`rails.active_record.transaction.duration` times each transaction from when Active Record sent its
`BEGIN` until its `COMMIT` or `ROLLBACK`: how long it held its locks and its connection. Rails 7.1
and later instrument them. A transaction that ran no query is never sent to the database, so it is
not recorded, nor one nested in another without `requires_new: true`, which is part of the outer
one. A nested one with `requires_new: true` is a savepoint, and is recorded as well as the
transaction around it.

`rails.active_record.transaction.outcome` is how it ended:

- `commit` and `rollback`, as most do.
- `restart`: rolled back to its start and begun again, as Rails does for a transaction that has made
  no write when one nested in it with `requires_new: true` rolls back.
- `incomplete`: neither committed nor rolled back, such as when its thread was killed, or when Rails
  retried it after the connection was lost.

A high rate of `rollback` usually means validations or errors inside transactions; long
transactions hold locks that other requests wait for.

## Action Cable server

Each process that has built its Action Cable server reports it each time the metrics are collected:
`rails.action_cable.connection.count`, its open WebSocket connections, which is 0 in a process that
serves none, such as a job worker whose routes mounted the server. A process that never builds one
reports nothing. Under Puma in cluster mode with `preload_app!`, each worker reports its own copy of
the server that the master built before forking it. While the server has connections, it also reports its worker
pool, the threads that run the channels' actions and send the messages that the channels stream:
`rails.action_cable.worker_pool.pending_tasks`, the work waiting for one of its threads, and its
threads, by state, with their limit. Work that keeps waiting means the pool is too small for the
work, or its threads too slow, such as an action that waits on a slow query: raise
`config.action_cable.worker_pool_size`, with as many database connections, or make the actions
quicker. A server with no connections has no work for its pool, and it is not read, as asking for
it would create one.

Only the server built last in a process reports: an application that builds a second server beside
`ActionCable.server` stops reporting `ActionCable.server`.

## Puma

To report Puma's thread pool, enable the plugin that Rails Semantic Logger ships, in
`config/puma.rb`:

~~~ruby
plugin :rails_semantic_logger
~~~

Once Puma has booted, it reports, each time the metrics are collected:

- `puma.thread_pool.thread.count`, the threads that Puma has started, by
  `puma.thread_pool.thread.state`: `busy` while one handles a request, else `idle`.
- `puma.thread_pool.thread.limit`, Puma's `max_threads`. Puma 8's threads for io-bound requests
  (`max_io_threads`) can take the busy threads past it.
- `puma.thread_pool.pending_requests`, the requests that Puma has read and that wait for a thread,
  its `backlog`. Requests that keep waiting mean every thread is busy: add threads or processes.
  `rack.request.queue.duration` shows how long they waited.

In a single process, that process reports them. In cluster mode, the master reports each worker's
last reading, which the worker sends it every 5 seconds (Puma's `worker_check_interval`), by
`puma.worker.index`, and the workers report none, so they are under the master's
`service.instance.id`. The master has a metric appender only when it loads the application before
forking its workers (`preload_app!`, Puma's default with more than one worker). With
`config.rails_semantic_logger.metrics = false` it reports nothing.

Reading Puma's stats sets back to zero the highest backlog that Puma has seen since the last
reading (`backlog_max`), so another reader of Puma's stats, such as its control app, sees only the
highest since this one's.

## Jobs enqueued

`messaging.client.sent.messages` counts every attempt to enqueue a job. One that failed has an
`error.type`, and one that succeeded has none, so count the jobs enqueued as those without it.

- A job that a callback halted or skipped is not counted, as it was never sent. One whose callback
  raised before it was sent is counted as failed, as Rails does not tell that apart from a failure to
  send it. One whose callback raised after it was sent is counted as sent.
- Before Rails 8.1, a job deferred until its transaction commits (`enqueue_after_transaction_commit`)
  is counted as sent when it is deferred, even if the transaction rolls back. A skipped job that failed
  to be enqueued before is counted as failed, as it keeps that error.
- With `perform_all_later`, every job that Rails tries to enqueue is counted, as sent or failed. From
  Rails 8.1, the jobs deferred until their transaction commits are counted only then, and not at all
  if it rolls back. A failed job has the class of its
  own `enqueue_error`, else of the exception raised, else `failed`. When it raises, every job not
  marked as enqueued is counted as failed, which can include jobs that the adapter had yet to try, or
  had sent without marking them.
- Some adapters, such as Sidekiq's, say only how many jobs they enqueued, and mark none. When such an
  adapter enqueued only some, without raising, both the sent and the failed ones have the queue and
  job class only if all the jobs share them, and otherwise only `messaging.system.name` and
  `messaging.operation.name`.
