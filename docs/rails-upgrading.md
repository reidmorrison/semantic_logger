---
layout: default
title: Upgrading Rails
description: >-
  Upgrading Rails Semantic Logger: v6, v5.4, v5.3, v5.1, from v4 to v5, and earlier versions.
---

**Contents**

* TOC
{:toc}

What changes in a Rails application with each version of Rails Semantic Logger, newest first. The
changes to Semantic Logger itself are in [Upgrading](upgrading.html).

## Upgrading to v6

v6 requires Semantic Logger v6; see [Upgrading to Semantic Logger v6](upgrading.html#upgrading-to-semantic-logger-v6)
for the changes there. Change the requirements of both gems in the `Gemfile`, as
[Rails Semantic Logger](upgrading.html#rails-semantic-logger) explains:

~~~ruby
# Gemfile
gem "semantic_logger", "~> 6.0.0.beta1"
gem "rails_semantic_logger", "~> 6.0.0.beta1"
~~~

For a Rails application the largest change is the metrics: renamed after the OpenTelemetry
conventions, and recorded apart from the logs.

### The deprecated appender options are removed

`config.rails_semantic_logger.format`, `ap_options`, `filter`, `console_logger`, and
`add_file_appender` have warned since v5 and are gone: setting one raises `NoMethodError`, which names
the `rails_semantic_logger:install` generator that converts them. Declare the destinations in the
[appenders block](rails.html#configuring-where-logs-go-the-appenders-block) instead:

| Removed option | Instead |
|----------------|---------|
| `config.rails_semantic_logger.format = :json` | `appenders.add(file_name: RailsSemanticLogger.default_log_file_name(config), formatter: :json)` |
| `config.rails_semantic_logger.ap_options = {multiline: true}` | `formatter: {color: {ap: {multiline: true}}}` on the appender |
| `config.rails_semantic_logger.filter = /MyClass/` | `filter: /MyClass/` on the appender |
| `config.rails_semantic_logger.console_logger = false` | Declare your appenders, without an `add_console` one |
| `config.rails_semantic_logger.add_file_appender = false` | Declare your appenders: declaring any replaces the default file appender |

Without an appenders block nothing changes: Rails Semantic Logger writes `log/<environment>.log` in
color (plain text when `config.colorize_logging` is `false`), and to the screen under `rails server`,
Sidekiq, a Delayed Job worker that prints to stdout, and `rails console`.

`bin/rails generate rails_semantic_logger:install`, added in Rails Semantic Logger 5.4, converts an
existing application. Run it on 5.4 before you upgrade, where the options it converts still work, so
that you can check the logs of the converted application first. The default lines of the block that
5.4 writes work unchanged in v6, except that the log file is `config.paths["log"].first`: if the path
of `config.root` contains a `%`, change that to `RailsSemanticLogger.default_log_file_name(config)`
once you are on v6. The generator copies the arguments of your own
`config.semantic_logger.add_appender` calls into the block as they are, and v6 refuses some of them,
which stops the boot. Change those as for any other appender, see
[Options that now raise `ArgumentError`](upgrading.html#options-that-now-raise-argumenterror),
[Options given with an appender instance raise `ArgumentError`](upgrading.html#options-given-with-an-appender-instance-raise-argumenterror),
and the appenders removed in [Upgrading to Semantic Logger v6](upgrading.html#upgrading-to-semantic-logger-v6).

5.4's generator has two bugs, so check what it wrote:

* It leaves a call on `config.logger` in place, such as `config.logger.level = :info`, which stops
  the boot, since `config.logger` is `nil` while the settings run. Delete it (set `config.log_level`
  for the level), or run v6's generator, which removes it.
* It writes a block into an environment that loads another one with `load`, with `eval`, or by a
  path that names a directory, such as `require_relative "../environments/production"`. That
  environment then has both blocks, so each entry is written twice. Delete the block from that
  environment: v6's generator leaves alone an environment that declares its appenders, so it does
  not remove it.

You can also run the generator after you upgrade. In v6:

* It removes the Rails logger settings that Rails Semantic Logger replaces, when set without a
  condition: `config.logger` and `config.log_formatter`, each call on them, such as
  `config.logger.level = :info`, and a `RAILS_LOG_TO_STDOUT` block that only sets the Rails logger.
  It keeps `config.log_level` and `config.log_tags`, which are used. It also keeps `config.logger` or
  `config.log_formatter` while a line that it leaves in place reads it, such as
  `config.logger.level = :debug if ENV["DEBUG"]`, which would fail without it.
* In each environment file that declares no appenders, unless `config/application.rb` declares them,
  it writes an appenders block with today's defaults, the log file at
  `RailsSemanticLogger.default_log_file_name(config)`: `config.paths["log"].first`, with each `%` of
  `config.root` doubled, so that an application under a directory such as `my%20app` boots and logs
  to that file, since Semantic Logger reads a `%` in a file name as a format directive. A directive
  in the log path itself, such as `config.paths["log"] = "log/app-%p.log"`, still expands.
  The deployed environments also get commented-out alternatives: JSON on standard out for a
  container, or text on standard out with the logs and metrics over OTLP to a Collector, and
  development's block ends with a comment that points to
  `bin/rails generate rails_semantic_logger:observability`. Since declarations from every file add
  up, it writes no environment blocks at all when `config/application.rb` declares appenders.
* Where the environment's `config.logger` wrote to standard output, as Rails 7.1 and later write in
  production, and no appender that the application added already writes to the screen, the block
  logs to standard output in place of the log file: it makes
  `appenders.add(io: $stdout, formatter: :default)` active, with any `format` and `filter` that you
  set, and comments out the lines of the log file and the screen. Production then logs to standard
  output, for a platform such as Kamal or Docker to read, rather than to `log/production.log`, where
  Rails Semantic Logger, which ignores `config.logger`, writes by default, as does the block of 5.4's
  generator. To keep the log file, uncomment the lines it commented out, and delete the standard
  output line. A `RAILS_LOG_TO_STDOUT` block of Rails 6 or 7.0 that it removes keeps the log file,
  and it says how to log to standard output instead.
* It applies the removed options to the lines of that block: `format`, `ap_options`, and `filter` to
  the default file appender, and `add_file_appender = false` or `console_logger = false` comment out
  the default lines they turned off. Top-level `config.semantic_logger.add_appender(...)` calls become
  `appenders.add(...)` lines. A converted appender that writes to standard out or standard error
  comments out the default screen lines, so that nothing is written twice.
* The log file's formatter follows `config.colorize_logging` as Rails applies it: an environment's
  `true` overrides a `false` in `config/application.rb`, where 5.4's generator wrote plain text.
* Where the appenders are always declared (at the top level, without a condition), the removed
  options had no effect, so it deletes each one set at the top level, and says so: from an
  environment's file when it or `config/application.rb` declares the appenders so, and from
  `config/application.rb` when it does itself.
* It leaves in place, and reports, a removed option that it cannot carry into a block: one inside a
  condition, such as an `if ENV["RAILS_LOG_TO_STDOUT"].present?` block that sets
  `add_file_appender`, one with a condition of its own, unless the appenders are always declared,
  and each one of an environment that loads another environment, or whose appenders are declared
  only under a condition. An environment that keeps one gets no block of its own, as the block would
  override it: move the option into an appenders block by hand, then run the generator again.
* An environment that loads another one, such as a `staging.rb` that starts with
  `require_relative "production"`, gets no block of its own, as it gets the other one's. An
  environment loads another when its file names the other's file, beside it or in a directory named
  `environments`, with `require`, `require_relative` or `load`, or evaluates it with `eval` or
  `instance_eval`; 5.4 recognized only `require` and `require_relative` given the file's name
  without a directory. A file of `config/environments` that has no `.configure do` block and loads
  no environment, such as a module that the environments share, is left alone.
* It reports each setting that it leaves in place as
  `warn <file>: left in place, <what to do>: <setting>`. Do what each says: a removed option that
  stays raises `NoMethodError` at boot.

If you set `add_file_appender = false` or `console_logger = false`, do not just delete the line:
that brings back `log/<environment>.log`, or the screen output, which `console_logger` also turned off
under `rails server` and Sidekiq. Move every appender into the appenders block instead, including
those added with `config.semantic_logger.add_appender`. Declaring any appender there turns off the
default file appender and the default screen appenders:

~~~ruby
# v5
config.rails_semantic_logger.add_file_appender = false
config.rails_semantic_logger.console_logger    = false
config.semantic_logger.add_appender(io: $stdout, formatter: :json)

# v6
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(io: $stdout, formatter: :json)
end
~~~

The default file appender no longer changes the formatter of the file and IO appenders that an
application adds itself with `config.semantic_logger.add_appender`: each keeps the formatter it was
given.

`Rails.application.deprecators[:rails_semantic_logger]` is still registered, so configuration that
silences it keeps working.

### Loggers, levels, and boot

* If `config/puma.rb` calls `RailsSemanticLogger.add_server_appenders` from Puma's `on_booted` hook
  (`after_booted` from Puma 7), as these pages recommended for v5, move the call to `config.ru`,
  after `require_relative "config/environment"`; see
  [Other app servers](rails.html#other-app-servers-puma-rackup-passenger-unicorn). In cluster mode
  Puma runs that hook only in its master, after the workers have started, so the workers, which serve
  the requests, never get the `add_server` appenders.
* Set the appenders block and the `semantic`, `replace_sidekiq_logger` and
  `replace_solid_queue_logger` options in `config/application.rb` or an environment's file, not in a
  file under `config/initializers`, which Rails loads after the logger is built. Set in an
  initializer, they are now ignored. 5.4 warned about them too, but still applied them to what it set
  up later in the boot, such as its log subscribers.
* An appender option that Semantic Logger refuses now stops the boot with its error, where 5.4 fell
  back to logging to standard error at `:warn`. A log file that cannot be opened or written still
  falls back to standard error. See
  [Options that now raise `ArgumentError`](upgrading.html#options-that-now-raise-argumenterror).
* Action Controller and Active Job have loggers of their own, `ActionController::Base` and
  `ActiveJob::Base`, rather than `Rails.logger`, unless the application gives them one
  (`config.action_controller.logger`, `config.active_job.logger`). So these entries are named
  `ActiveJob::Base` or `ActionController::Base` rather than `Rails`: Active Job's, what a job logs
  through its own `logger`, the exceptions that a request raised (such as `404 Not Found`), and those
  of a controller without a logger of its own, such as an `ActionController::Metal` one. The
  `Filter chain halted`, `rescue_from handled exception`, `Sent file`, `Sent data`, fragment and page
  cache, and `Path relative URL redirect detected` entries are named after the controller that logged
  them, rather than `Rails`. `Rails.logger.level` no longer applies to them: set the level of their
  own logger; see [Loggers that are replaced automatically](rails.html#loggers-that-are-replaced-automatically).
  Update a search or alert that matches the logger's name.
* Active Storage logs through a logger of its own, `ActiveStorage`, rather than `Rails.logger`, so
  `Rails.logger.level` no longer applies to it. If you set `config.active_storage.logger`, give it a
  Semantic Logger logger, such as `SemanticLogger["Storage"]`.
* The cache store has a logger, `ActiveSupport::Cache::Store`, where it had none: Rails'
  `Cache read: <key>` lines are logged at `:trace`, below the usual `:debug`, and the errors that a
  Redis or Memcached store swallows, such as a lost connection, are logged at `:error`.
* A Delayed Job worker that prints to stdout, such as `rake jobs:work`, now creates the `add_server`
  appenders, in place of Delayed Job printing its text: with an appenders block, declare an
  `add_server` appender to see the worker's entries on the screen. A worker made with `quiet: false`
  that is never started, such as one whose `work_off` a script calls, prints nothing: call
  `RailsSemanticLogger.add_server_appenders` in that script.

### The metrics are renamed, and recorded apart from the logs

The metrics take OpenTelemetry names where a convention exists, gain dimensions, and are recorded
whatever is logged, so the log entries no longer carry a `metric`. Update any dashboard or alert
that reads the old names; see [Metrics](rails-metrics.html) for the new ones:

| v5 | v6 |
|----|----|
| `rails.controller.process_action` | `http.server.request.duration` for the whole request, and `rails.action_controller.process_action.duration` for the action |
| `rails.controller.redirect_to`, `halted_callback`, `rescue_from_callback`, `open_redirect` and `unsafe_redirect`, `csrf_*` | `rails.action_controller.redirects`, `halted_callbacks`, `rescued_exceptions`, `unsafe_redirects` (both, by `rails.action_controller.redirect.kind`: `open` or `path_relative`), `csrf_events` (by `rails.action_controller.csrf.reason`) |
| `rails.controller.send_file`, `send_data`, and the fragment cache events | `rails.action_controller.send_file.duration`, `send_data.duration`, `fragment_cache.duration` |
| `rails.view.render.template`, `partial`, `layout`, `collection` | `rails.action_view.render.duration`, by `rails.action_view.render.kind` |
| none | `rack.request.queue.duration`, `db.client.operation.duration` (Active Record's queries and MongoDB's commands), `db.client.connection.count`, `limit`, `pending_requests`, `rails.cache.operation.duration`, `rails.action_controller.process_action.queries`, `rails.active_record.transaction.duration`, `rails.active_record.strict_loading_violations`, `rails.action_mailer.process.duration`, `rails.active_storage.operation.duration`, `rails.action_cable.perform_action.duration`, `rails.action_cable.broadcasts`, `subscriptions`, `connection.count`, `worker_pool.thread.count`, `worker_pool.thread.limit`, `worker_pool.pending_tasks`, `puma.thread_pool.thread.count`, `thread.limit`, `pending_requests`, `solid_queue.failed_claimed_jobs`, `solid_queue.queue.depth` and `queue.latency` (with `solid_queue_queue_depth = true`), `sidekiq.queue.depth` and `queue.latency` (with `sidekiq_queue_depth = true`; a gauge, unlike v5's), and Delayed Job's `delayed_job.queue.duration` and `messaging.process.duration` |
| `rails.job.enqueue`, `enqueue_at`, `enqueue_all` | `messaging.client.sent.messages` and `messaging.client.operation.duration` |
| `rails.job.perform`, `perform_start` | `messaging.process.duration` and `rails.active_job.queue.duration` |
| `rails.job.enqueue_retry`, `retry_stopped`, `discard`, `interrupt`, `resume`, `step` | `rails.active_job.retries`, `exhausted_retries`, `discards`, `interrupts`, `resumes`, `step.duration` |
| `rails.job.step_started`, `step_skipped` | none: `rails.active_job.step.duration` records each step as it ends |
| `rails.mailer.deliver` | `rails.action_mailer.delivery.duration` |
| `rails.solid_queue.<event>` | `solid_queue.operation.duration`, by `solid_queue.operation.name` |
| `sidekiq.queue.latency`, the `metric_amount` of the `Start #perform` entry, in milliseconds | `sidekiq.queue.duration`, a histogram in seconds |
| `sidekiq.job.perform`, the `duration` of the `Completed #perform` entry | `messaging.process.duration`, a histogram in seconds |

v5 recorded a metric only with an entry logged at `:info` or above, so it recorded no render metric
by default; v6 records every render, query, and job. Turning off the Sidekiq perform messages with
`perform_messages = false` or `skip_default_job_logging` no longer turns off its metrics; set
`config.rails_semantic_logger.metrics = false` for that.

### Metric appenders in the appenders block send Semantic Logger's own metrics

A metric appender declared by name in `config.rails_semantic_logger.appenders`, such as
`appenders.add(metric: :otlp)`, now also sends Semantic Logger's
[own metrics](metrics.html#internal-metrics): the log entries that it processed, dropped and queued.
That includes one that `rails_semantic_logger:install` moved there from
`config.semantic_logger.add_appender`. To leave them out, add `internal_metrics: false` to it. A
metric class of your own under `SemanticLogger::Metric` must accept `internal_metrics:`, as every one
that includes `SemanticLogger::Metric::Snapshots` does.

### Log output changes

* `config.active_record.verbose_query_logs`, `config.active_job.verbose_enqueue_logs` and
  `config.action_dispatch.verbose_redirect_logs` (Rails 8.1+) record each entry's call site instead
  of a `source` in its payload: the text formatters write it after the thread, such as
  `user.rb:12 User.recent`, the `:json` formatter as `file`, `line`, and `method`, where `file` is the
  full path rather than one relative to `Rails.root`, and the OpenTelemetry formatter as
  `code.file.path`, `code.line.number`, and `code.function.name`. Update any query or alert that reads
  `source`. They record it at any level, even with `call_site_level = nil`.
* A strict loading violation is logged at `:warn` instead of `:debug`.
* Action View and Active Record payload fields are named as Rails 8.1's structured events name them:
  the `Rendering`, `Rendered`, `Rendering layout` and `Rendered layout` entries log the template or
  partial as `identifier` (was `template` or `partial`), the `Rendered` entry of a template or a
  partial logs the layout it renders within as `layout` (was `within`), a partial's cache hit is
  `cache_hit` (was `cache`), and a strict loading violation names the association as `name` (was
  `association`). A template's `Rendering` entry and a collection's `Rendered` entry, which had no
  layout, now log the `layout` too.
* Active Job's `provider_job_id`, the id that the queue adapter gives a job, is a String whatever the
  adapter, as Sidekiq gives it. It was an Integer under Solid Queue and Delayed Job, so a store that
  maps its fields as it first sees them (such as Elasticsearch) could reject the entries of another
  adapter.
* Solid Queue's entries log each field with the type that the other entries give it, as a store
  that maps its fields as it first sees them (such as Elasticsearch) rejects the entries whose field
  has another. Solid Queue's own `job_id` is a String, as Active Job's is, and `Discard job` and
  `Discard jobs` log the status of the jobs as `job_status` (was `status`). The entries about a
  terminated fork, such as `Replaced terminated Worker`, log its exit status as `exit_status` (was
  `status`), an Integer, and leave it out when the process has none, where `status` held the text
  `no exit status set`; they leave out `stopsig` and `termsig` too when it has none.
* The `Rendering` entries are logged at the level of the `Rendered` ones, so that
  `config.rails_semantic_logger.rendered = true` logs both at `:info`. They were always logged at
  `:debug`.
* A query no longer carries the backtrace of the application code that ran it while the deprecated
  `backtrace_level` is set: its call site says where it ran. While that level is set, each query's
  entry gets the backtrace that Semantic Logger captures instead, which starts in Active Support. An
  entry without a call site, as outside development while `verbose_query_logs` is off, or for a query
  that no application code ran, as in a migration, names no file and line. Outside development, set
  `config.semantic_logger.call_site_level = :debug`, or turn on `verbose_query_logs`, to record where
  each query ran.
* Development records the call site of every entry whatever `call_site_level` was before the
  application's configuration is read. Set it in `config/application.rb`,
  `config/environments/development.rb`, or an initializer.
* No entry logs `allocations` any more: Action Controller's `Completed`, Action View's `Rendered`
  and `Rendered layout`, and each Active Record query no longer have it. The count was the whole
  process's, so under Puma or a job worker it included what the other threads allocated, which is why
  Rails took it out of its own log in 7.2 ([rails/rails#51770](https://github.com/rails/rails/pull/51770)).
  Read `gc_time` instead, the milliseconds spent in garbage collection, which `Completed` and Action
  View's `Rendered` and `Rendered layout` entries keep (an Active Record query has none). Action
  Cable's `Performed` and `Failed to perform`, Action Mailer's `processed outbound mail`, Sidekiq's
  `Completed #perform`, `Interrupted #perform` and `Skipped #perform`, Delayed Job's
  `Completed #perform`, and Active Job's `Performed` and `Error performing` now log it too, as does
  the entry of an Active Job Continuation step that completed, was interrupted or raised.

### `add_server` and `add_console` give only a stream or a file the color formatter

A metric appender, which refuses a formatter in Semantic Logger v6, an appender instance, a logger
(`logger:`), and an appender named by a Symbol (such as `appender: :syslog`) keep their own default
formatter, so the last two no longer write colored text.

### Backtraces with no application frames are shortened

An exception with none of your application's frames, such as an
`ActionController::InvalidAuthenticityToken` raised by Rails' own callbacks, now logs the framework's
frames shortened by `Rails.backtrace_cleaner`, as in Rails' own log, such as
`actionpack (8.1.4) lib/...`, rather than every frame with its absolute path. See
[Cleaning exception backtraces](rails.html#cleaning-exception-backtraces).

`SemanticLogger.backtrace_cleaner` is now a `RailsSemanticLogger::BacktraceCleaner` that wraps
`Rails.backtrace_cleaner`, and has only `#clean`. Add silencers and filters to
`Rails.backtrace_cleaner`, as `config/initializers/backtrace_silencers.rb` does: a call such as
`SemanticLogger.backtrace_cleaner.add_silencer { ... }` now raises `NoMethodError`.

### Values are in the payload, not the message

Rails Semantic Logger now keeps the values out of its messages, so that nothing has to parse a message
to find them, and entries can be grouped and searched by message. A message names only what a reader
needs, such as a job's class and queue; each value that Rails writes into its message is in the
payload instead, or in the entry's own fields. Update a log search or alert that matches the old text.

* Active Job: `Performed MyJob (Job ID: 1a2b) to Sidekiq(default) in 4.2ms` is now
  `Performed MyJob from Sidekiq(default)`. The job id is in the payload's `job_id`, and the time the
  job took is the entry's own duration, which a text log prints before the message, the `:json`
  formatter writes as `duration_ms`, and OTLP sends as `semantic_logger.duration_ms`, rather than a
  payload `duration`. An exception is the entry's own, rather than text in the message, as in
  `Retrying MyJob`, `Stopped retrying MyJob` and `Discarded MyJob`; the attempts are in `executions`,
  the wait in `wait_seconds`, a step's cursor in `cursor`, the time a scheduled job is enqueued for
  in `scheduled_at` (`Enqueued MyJob to Sidekiq(default)`, with no ` at <time>`), and the counts of
  `perform_all_later` in `job_count`, `enqueued_count`, `failed_enqueue_count` and
  `enqueued_classes` (`Enqueued jobs to Sidekiq`, rather than `Enqueued 2 jobs to Sidekiq (2 MyJob)`).
  A job is performed `from` its queue, where it said `to`, and the `Retrying`, `Stopped retrying`,
  `Discarded`, `Interrupted`, `Resuming` and step messages name no queue.
* Active Job payload fields are named as Rails 8.1's structured events name them: `wait_seconds`
  (was `wait`), `step` (was `step_name`), `cursor` (was `step_cursor`), and `job_count` (was
  `total_count`), and `perform_all_later` adds `enqueued_classes`, the count of each class of the jobs
  that were enqueued. `aborted`, `resumed` and `interrupted` record what only the message said. A
  job's `arguments` are logged only on the enqueue and `Performing` entries, as Rails logs them, and
  only when the job has arguments: `Performed`, `Error performing`, retries, discards, interrupts,
  resumes and steps no longer log them.
* Action Mailer: `Delivered mail <abc@mail> (4.2ms)` is now `Delivered mail`,
  `Error delivering mail <abc@mail> (4.2ms)` is now `Error delivering mail`, and
  `Skipped delivery of mail <abc@mail> as ...` is now `Skipped delivery of mail as ...`, with the message
  id in the payload's `message_id`, and `UserMailer#welcome: processed outbound mail in 4.2ms` is now
  `UserMailer#welcome: processed outbound mail`. The time either took is the entry's own duration,
  rather than a payload `duration`. The mailer's `args` are no longer logged, as Rails never logs
  them, and a failed delivery, `Error delivering mail`, is logged at `:error` whatever the level of
  Action Mailer's logger, rather than only while it logs `:debug`. Its subject, addresses, date and
  encoded mail are logged only while the logger logs `:debug`, as Rails logs them, so that below
  `:debug` it names the mail by its `message_id` alone.
* Action Controller: `Read fragment views/pages/home:5f66/home-orders` is now `Read fragment`, with the
  key in the payload's `key` (a cached page's path in `path`). `Filter chain halted as :authenticate
  rendered or redirected` is now `Filter chain halted as a callback rendered or redirected`, with the
  `filter` in the payload; `Unpermitted parameters: name, age` is now `Unpermitted parameters`, with
  the `unpermitted_keys` (was `keys`) in the payload; and
  `rescue_from handled ActiveRecord::RecordNotFound` is now
  `rescue_from handled exception`, whose payload names the exception's `exception_class`,
  `exception_message` and `exception_backtrace` (were `exception` and `backtrace`). `Sent data` logs
  the file's name as `filename` (was `file_name`). `Path relative URL redirect detected: "foo"` is now
  `Path relative URL redirect detected`, with the URL in the payload's `url`. On Rails 8.2 the CSRF
  warnings are `CSRF request blocked` and `Cross-origin JavaScript request blocked`, with Rails'
  message, such as `Can't verify CSRF token authenticity.`, in the payload's `message`.
* Action Dispatch: a redirect declared in the routes, such as `get "/old", to: redirect("/new")`, was
  logged by Rails' own subscriber as the text lines `Redirected to http://example.com/new` and
  `Completed 301 Moved Permanently in 0ms`, through the `Rails` logger. It is now one
  `Redirected to` entry, as a controller's `redirect_to` is, named `ActionController::Base`, with the
  `location`, `status` and `status_name` in the payload, and the time it took as the entry's own
  duration. On Rails 8.1+ with `verbose_redirect_logs`, where the routes declare it is the entry's
  call site, rather than a `↳` line.
* Active Storage: `Disk Storage (4.2ms) Uploaded file to key: abc123 (checksum: xyz)` is now
  `Uploaded file`, logged through a logger named `ActiveStorage` rather than `Rails`, with the
  service's kind in the payload's `service`, the `key`, `prefix`, `checksum`, `exist` and `url` in the
  payload, and the time it took as the entry's own duration. The other operations change the same
  way, such as `Downloaded file`, `Deleted file` and `Checked if file exists`. An operation that
  raised, which Rails logged as if it had succeeded, is logged with the exception and a message that
  says so, such as `Failed to download file`, or `Download of file interrupted` for a streamed
  download.
* Action Cable logs structured entries, with their values in the payload, rather than Rails' text:
  see [Action Cable](rails.html#action-cable). A search or alert on its text, such as
  `Registered connection (` or `[ActionCable] Broadcasting to`, must look for the new message and
  its payload instead. An action that raised is logged as `Failed to perform ChatChannel#speak`
  rather than with the text of the action, and a command or message that a client sent is no longer
  logged in an error entry.
* MongoDB: the driver's `MONGODB | ... | STARTED` and `SUCCEEDED` or `FAILED` text lines are now one
  entry per command, at `:debug`, whose message is the command's name, such as `find`, or
  `find failed`, with the database, collection, command and server in the payload: see
  [MongoDB commands](rails.html#mongodb-commands). A client given a logger of its own keeps the text.
* Delayed Job: `Job ReportJob (id=42) (queue=default) RUNNING`, `COMPLETED after 0.1234` and
  `FAILED ...` are now `Start #perform`, `Completed #perform` (at `:error`, with the exception, when
  the job failed) and `Failed permanently`, with the job's
  class, id and queue in the named tags `job_class`, `job_id` and `queue`, and the worker's messages
  lose their timestamp and worker name, which is in the payload's `worker`: see
  [Delayed Job](rails.html#delayed-job).

### Sidekiq

Update a log search or alert that matches these entries or their levels.

* The `Completed #perform` entry of a job that Sidekiq will retry has the exception that the job
  raised, rather than `Sidekiq::JobRetry::Handled`.
* A job that Sidekiq stopped as it shut down, or, from Sidekiq 7.3, skipped
  (`Sidekiq::JobRetry::Skip`), is logged at `:info` rather than as an error: as
  `Interrupted #perform` for an iterable job that Sidekiq interrupted and re-queued, or a job that
  Sidekiq stopped as it shut down, and otherwise as `Skipped #perform`. A skipped job's
  `messaging.process.duration` has no `error.type`. Before 7.3, Sidekiq raises `Skip` in place of
  every job error that it will retry, so a skipped job is still logged as an error.
* The exceptions that Sidekiq reports other than a job's failure, such as in its scheduled job
  poller, in a lifecycle event, or from a `sidekiq_retries_exhausted` block, are logged at `:error`,
  with the exception, rather than at `:info` without it, and so is a job's failure while the
  `Start #perform` and `Completed #perform` entries are turned off, as no other entry then logs it.
  One that Sidekiq reports without a context message is logged as `Sidekiq raised exception`: 5.4
  skipped it when Sidekiq gave no context at all, and otherwise logged it at `:info` with no
  message. The error handler's entries are named after the job's class, or the class that Active
  Job wraps, even when the job sets a `display_class`.
* Sidekiq's `Job raised exception` entry has the job's named tags, such as its `jid`, and no longer
  repeats its message in a `context` payload field. It, and every other entry of the error handler,
  no longer logs the job's arguments, which held an Active Job job's arguments even when it sets
  `log_arguments = false`: its `job` payload has no `args`, and the raw job that Sidekiq could not
  parse (`jobstr`) is left out.

### Job tags

Everything logged while an Active Job job performs, what the job logs itself included, has the named
tags `job_class` and `job_id`, rather than the positional tags of the job's class and its id. Update
a search that matches those tags.

### Sidetiq is no longer supported

Rails Semantic Logger no longer replaces the logger of Sidetiq, which has not been released since
2016. An application that still runs it can give it a Semantic Logger logger itself, from an
initializer: `Sidetiq.logger = SemanticLogger[Sidetiq]`.

### Other log output changes

Each of these makes the text log match Rails' own. Update a log search or alert that matches the old
text.

* Active Job's `arguments` are JSON on one line, such as `[7]`, rather than
  pretty-printed across several lines. Active Job's `scheduled_at` is to the nanosecond, as Active Job
  serializes it.
* Action Mailer: a field that the event does not have, such as the `subject` of the
  `processed outbound mail` entry, is left out rather than logged as `nil`.
* Action Controller: the fragment cache entries log the expanded key, such as
  `views/pages/home:5f66/home-orders`, rather than the key's Array. The `Completed`
  entry of an action that raised no longer has `exception_object` in its payload: the exception is
  logged on its own entry when `ActionDispatch::DebugExceptions` renders it.

---

## Upgrading to v5.4

v5.4 needs no configuration changes.

### The install generator moves an application off the deprecated options

The install generator replaces the deprecated appender options, which
[v6 removes](#the-deprecated-appender-options-are-removed), and the Rails logger settings that Rails
Semantic Logger ignores, with an explicit appenders block in each environment. This is what it does
in v5.4; see [Upgrading to v6](#the-deprecated-appender-options-are-removed) for what it does in v6.
The deprecation warnings of those options now name the generator, and are not emitted while
`rails generate` runs, since it loads the application's configuration.

    bin/rails generate rails_semantic_logger:install

In `config/application.rb` and each `config/environments/*.rb`, the generator:

* Removes the logger settings that Rails Semantic Logger replaces or ignores, when set without a
  condition: `config.logger`, `config.log_formatter`, the `if ENV["RAILS_LOG_TO_STDOUT"].present?`
  block of Rails 6 and 7.0 when it holds only logger settings, and commented-out examples of another
  logger, such as `Syslog::Logger`. One with a condition, or a `RAILS_LOG_TO_STDOUT` block that does
  more, is left for you to move.
* Writes an explicit [appenders block](rails.html#configuring-where-logs-go-the-appenders-block) at the top of
  each environment's settings, listing the appenders that Rails Semantic Logger was already
  creating, so that nothing changes until you edit them.
* Carries the deprecated options (`format`, `ap_options`,
  `filter`, `add_file_appender`, `console_logger`) and the appenders added with
  `config.semantic_logger.add_appender` into that block, and removes them.

For a production application that set `config.rails_semantic_logger.format = :json`, it writes:

~~~ruby
# config/environments/production.rb
Rails.application.configure do
  # Where the logs go. Rails Semantic Logger creates exactly the appenders listed here, so change this
  # block to send them elsewhere. ...
  config.rails_semantic_logger.appenders do |appenders|
    appenders.add(file_name: config.paths["log"].first, formatter: :json)
    appenders.add_server(io: $stdout, formatter: :color)
    appenders.add_console(io: $stderr, formatter: :color)

    # Or, in a container (Docker, Kubernetes), replace the lines above with JSON on stdout, one line
    # per entry, and no log file:
    #   appenders.add(io: $stdout, formatter: :json)
  end

  # ...
end
~~~

`config.paths["log"].first` is the file Rails Semantic Logger wrote to by default,
`log/production.log` under the application's root. Since the block now lists every destination,
change it there: see [Common recipes](rails.html#common-recipes).

The generator writes no block where it cannot keep the same logging, and says why for each
environment and each setting it left in place:

* An environment that already declares its appenders gets no block, nor does any environment when
  `config/application.rb` declares them. Their ignored logger settings are still removed.
* An environment that loads another one with `require` or `require_relative` and the other's file
  name without a directory, such as a `staging.rb` that starts with `require_relative "production"`,
  gets no block of its own: it gets the other one's.
* An environment is left unchanged when a block would override a setting that has to stay where it
  is: a deprecated option or a screen appender inside a condition (`... if ENV["JSON"]`), an option
  set to a computed value, a conditional or computed `config.colorize_logging`, or
  `config.paths["log"]` set in that file. So is an environment that another one loads when the
  loading file sets any deprecated appender option, adds an appender that writes to the screen,
  declares its own appenders, sets `config.colorize_logging`, or sets `config.paths["log"]`, since
  the block would apply to it too. Move such a setting into the block by hand, then run the
  generator again.
* An environment is also left unchanged when its block would declare no appender at all (both
  `add_file_appender` and `console_logger` false, and no appender added), which would bring back
  the default appenders, or when its file has no `.configure do` block
  (`Rails.application.configure` or `MyApp::Application.configure`).
* When any environment is left unchanged, or declares its own appenders, the deprecated options and
  appenders of `config/application.rb` stay where they are, since they apply to that environment
  too. Its deprecated options then keep every environment from taking a block.
* An appender whose arguments read a local variable, call a method of the file, or read `config`
  stays in place, since the block goes at the top of the settings, where they may not exist yet.
  When it writes to standard out or standard error, its environment is left unchanged, since the
  block's screen appenders would repeat its output.

One change to expect: before, the default log file gave its formatter to every file and IO
appender (standard out, standard error) that the application added with
`config.semantic_logger.add_appender`. Listed in the block, such an appender keeps the formatter it
was given, or the default text formatter when it was given none.

Read the changes with `git diff` before you commit them. `bin/rails destroy rails_semantic_logger:install`
does nothing, since the generator cannot put back what it removed.

### A declared log file has its directory created

A log file declared in `config.rails_semantic_logger.appenders`, such as
`appenders.add(file_name: "log/json/production.log")`, has its directory created, as the default
log file always had. Before, an `add` log file could not be opened, and Rails Semantic Logger fell
back to logging to standard error at the `:warn` level (see
[A log file that cannot be opened now fails at boot](#a-log-file-that-cannot-be-opened-now-fails-at-boot)),
and an `add_server` or `add_console` one raised.

## Upgrading to v5.3

v5.3 requires Semantic Logger v5.3; see [Upgrading to Semantic Logger v5.3](upgrading.html#upgrading-to-semantic-logger-v53)
for the changes there. It needs no configuration changes, but several log entries change. Review
these before you upgrade if a log query, dashboard, or alert depends on them.

### Exception backtraces are cleaned

The backtraces of logged exceptions are now cleaned with `Rails.backtrace_cleaner`, as in Rails' own
log: only your application's frames are written, relative to `Rails.root`. Error services, such as
Sentry, still receive the full backtrace. To log full backtraces again, set the `BACKTRACE`
environment variable, or turn cleaning off in `config/application.rb`:

~~~ruby
config.semantic_logger.backtrace_cleaner = nil
~~~

A request for a missing route, and the other exceptions in
`ActionDispatch::ExceptionWrapper.silent_exceptions`, is now logged on one line, without the exception
itself, when none of its frames is your application's. Semantic Logger's own error service appenders,
such as `sentry_ruby`, therefore receive a message for it rather than an exception. See
[Cleaning exception backtraces](rails.html#cleaning-exception-backtraces).

### `config.filter_parameters` are redacted from every entry

The keys in `config.filter_parameters` are now redacted from the payload, named tags, and context of
every log entry, not only from the request parameters. A filter matches any key that contains it, so
Rails' default filters also redact keys such as `email`, `max_tokens`, `cache_key`, and
`api_key_id`. Rails' defaults do not match the `Authorization` or `Cookie` headers, so consider adding
them. To turn redaction off:

~~~ruby
config.rails_semantic_logger.redact_filter_parameters = false
~~~

See [Redacting sensitive data](rails.html#redacting-sensitive-data).

### Call sites are recorded in development

In development, each entry now records the file, line, and method of the code behind it. The text
formatters write it after the thread name, and the `:json` formatter as `file`, `line`, and `method`.
In the Rails console it replaces capturing a backtrace for every entry. To turn it off:

~~~ruby
config.semantic_logger.call_site_level = nil
~~~

See [Source file name, line number, and method](rails.html#source-file-name-line-number-and-method).

### Other log output changes

* Active Record: SQL bind values that have no column name are keyed by position (`$1`, `$2`, ...),
  as in Rails 8.2's own log, instead of all under a `nil` key. Update anything that matches
  `payload.binds.nil`.
* Active Job: the message of an enqueue that failed now closes its parentheses:
  `Failed enqueuing MyJob (Job ID: 1a2b) to Sidekiq(default): RuntimeError (boom)`.
* Action Controller: the `source` of a `Redirected to` entry, written when
  `ActionDispatch.verbose_redirect_logs` is on, is now relative to `Rails.root` instead of an absolute
  path.
* `config.active_record.verbose_query_logs` and `config.active_job.verbose_enqueue_logs`, which new
  Rails applications turn on in development, are now honored: query and enqueue entries gain a
  `source` in their payload.
* Rails 8.1+: open redirects and path relative redirects reported with `:notify` are now logged at
  `:warn`. On Rails 8.2, CSRF failures are logged at `:warn` again.

See the [CHANGELOG](https://github.com/reidmorrison/rails_semantic_logger/blob/main/CHANGELOG.md)
for the full list, including Rails 8.2 support.

---

## Upgrading to v5.1

v5.1 requires Semantic Logger v5.1 and needs no configuration changes. Two behaviors differ.

### A log file that cannot be opened now fails at boot

Semantic Logger v5.1 opens the file appender's log file when the appender is created, rather than on
the first write. A missing directory, a bad path, or insufficient permissions therefore raises
during boot, where Rails Semantic Logger catches it and falls back to logging to standard error at
the `:warn` level, with a message explaining the problem.

Previously that failure surfaced asynchronously on the appender thread after the application had
already booted, so the fallback never ran and the app kept running against an appender that silently
dropped every message. If you have been running with an unwritable log path without noticing, this
release is when you will find out.

As a side effect, the log file is created as soon as the appender is added, even if nothing has been
logged yet. This matches the standard Ruby and Rails loggers.

### Sidekiq v4, v5, and v6 are no longer supported

Sidekiq v7 and v8 are supported and tested. The patches for older versions have been removed, along
with the pre-7.1.6 error handler branches. Sidekiq v7 and v8 both predate this gem's Rails 7.2 and
Ruby 3.2 minimums, so upgrading Sidekiq is the path forward.

Two of Sidekiq's own settings are now honored: from Sidekiq 8, `logged_job_attributes` adds job
attributes to the logging context, and from Sidekiq 7.3, `skip_default_job_logging` suppresses the
`Start #perform` / `Completed #perform` messages (an alternative to
`RailsSemanticLogger::Sidekiq::JobLogger.perform_messages = false`). See
[Sidekiq](rails.html#sidekiq) for the logging configuration.

---

## Migrating from v4 to v5

### Ruby and Rails minimums

v5 requires Ruby 3.2+ and Rails 7.2+. It also depends on Semantic Logger v5; review the
[Semantic Logger upgrade notes](upgrading.html) for changes there (the most relevant for Rails apps
is that appenders are now reopened automatically after fork, so you can remove manual reopen hooks).

### Appender configuration is the main change

In v4 the log file, its format, and any extra destinations were configured through several separate
options (`format`, `add_file_appender`, `ap_options`, `filter`, `console_logger`) plus direct
`config.semantic_logger.add_appender(...)` calls. In v5 all of that lives in one place, the
[appenders block](rails.html#configuring-where-logs-go-the-appenders-block).

These v4 options still work in v5 but emit a deprecation warning, and were **removed in v6**.
Migrate them as follows:

| v4 | v5 |
|----|----|
| `config.rails_semantic_logger.format = :json` | `appenders.add(file_name: "log/#{Rails.env}.log", formatter: :json)` |
| `config.rails_semantic_logger.add_file_appender = false` then `config.semantic_logger.add_appender(...)` | Declare your destinations with `appenders.add(...)` (declaring any appender already replaces the default file appender) |
| `config.rails_semantic_logger.ap_options = {multiline: false}` | `appenders.add(..., formatter: {color: {ap: {multiline: false}}})` |
| `config.rails_semantic_logger.filter = /MyClass/` | `appenders.add(..., filter: /MyClass/)` |
| `config.rails_semantic_logger.console_logger = false` | Omit `add_console` (declare a console appender only if you want one) |

A v4 Heroku / standard-out configuration like:

~~~ruby
# v4
if ENV["RAILS_LOG_TO_STDOUT"].present?
  $stdout.sync = true
  config.rails_semantic_logger.add_file_appender = false
  config.semantic_logger.add_appender(io: $stdout, formatter: config.rails_semantic_logger.format)
end
~~~

becomes, in v5 and v6:

~~~ruby
# v5 and v6
if ENV["RAILS_LOG_TO_STDOUT"].present?
  config.rails_semantic_logger.appenders do |appenders|
    appenders.add(io: $stdout, formatter: :json)
  end
end
~~~

In v6 `add_file_appender` raises `NoMethodError`. The `rails_semantic_logger:install` generator (see
[Upgrading to v6](#upgrading-to-v6)) leaves such a block in place and reports it: replace it by hand
with the one above.

### Server standard-out behavior

In v4, running `rails server` always added a standard-out logger, which you suppressed with
`bin/rails s --daemon` or Puma's `--quiet`. In v5 this is the job of `add_server`: when you use the
appenders block, declare an `add_server` appender to log to the screen while serving, or omit it to
stay silent. If you do not use the appenders block at all, the v4 behavior is preserved.

---

## Migrating from earlier versions

These notes apply to upgrades between older releases and are retained for reference.

### v4.16: Sidekiq metrics support

Rails Semantic Logger added support for Sidekiq metrics, available when the JSON logging format is
used:

* `sidekiq.job.perform`: the duration of each Sidekiq job; `duration` contains the time in
  milliseconds that the job took to run.
* `sidekiq.queue.latency`: the time between when a Sidekiq job was enqueued and when it was
  started; `metric_amount` contains the time in milliseconds that the job was waiting in the queue.

### v4.15 and v4.16: Sidekiq support

Rails Semantic Logger introduced direct support for Sidekiq v4, v5, v6, and v7. Remove any previous
custom patches or configurations used to make Sidekiq work with Semantic Logger. To see the complete
list of patches and to contribute your own, see
[Sidekiq Patches](https://github.com/reidmorrison/rails_semantic_logger/blob/v5.0.0/lib/rails_semantic_logger/extensions/sidekiq/sidekiq.rb).
Support for Sidekiq v4, v5, and v6 ended after Rails Semantic Logger v5.0; Sidekiq v7 and v8 are
supported and tested.

### v4.4

With some forking frameworks it was necessary to call `reopen` after the fork. As of v4.4 the
workaround for Ruby 2.5 crashes is no longer needed. Remove the following line if it is called
anywhere:

~~~ruby
SemanticLogger::Processor.instance.instance_variable_set(:@queue, Queue.new)
~~~
