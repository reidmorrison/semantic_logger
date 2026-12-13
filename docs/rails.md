---
layout: default
title: Rails
description: >-
  Using Semantic Logger in Rails through the rails_semantic_logger gem:
  configuring appenders, finding slow and N+1 queries in production,
  tuning what Rails logs, background jobs, and common recipes.
---


**Contents**

* TOC
{:toc}

[rails_semantic_logger](https://github.com/reidmorrison/rails_semantic_logger) is a companion gem
that wires Semantic Logger into Rails for you. It replaces the Rails logger and Rails' own log
subscribers, so Rails, your application code, and many common gems log structured data through
Semantic Logger, and it reports what Rails' own logs leave out in production:

* **Slow queries in production.** Rails logs every query at `:debug`, which production does not
  log. Set `slow_query_duration`, and each query that takes at least that long is logged at
  `:warn`, with the file, line, and method of the code that ran it. See [Slow queries](#slow-queries).
* **N+1 queries in production.** With Active Record's strict loading set to report rather than
  raise, each lazy load of an association, the start of an N+1 query, is logged at `:warn` with where
  it happened, and counted by model and association. The queries each action sends to the database
  are recorded too, so the actions that send the most stand out across all of their requests. See
  [Strict loading violations](#strict-loading-violations) and [Metrics](rails-metrics.html).
* **Where each entry came from.** In development, each entry records the file, line, and method of
  the code behind it, such as `orders_controller.rb:12 OrdersController#create`. For Rails' own
  events, such as a query, a redirect, a render, or a job, that is the application code behind them,
  not Active Support's frame. Elsewhere, slow queries and strict loading violations always record it.
  See [Source file name, line number, and method](#source-file-name-line-number-and-method).
* **One structured line per request.** The several lines Rails logs for a request become a single
  "Completed" entry, whose fields (controller, action, status, durations, query counts, and so on)
  stay searchable.
* **Metrics without extra instrumentation.** Requests, queries, transactions, connection pools, views,
  jobs, mailers, the cache, Active Storage, Action Cable, and Puma (with its plugin) are measured
  whatever is logged, under OpenTelemetry's names where a convention exists, and sent once a metric
  appender, such as OTLP, is added. See [Rails Metrics](rails-metrics.html).
* **Dashboards in development.** One generator adds a local OpenTelemetry Collector, ClickHouse, and
  Grafana, with dashboards for requests, the database, jobs, and the logs. See
  [Rails Observability](rails-observability.html).
* **No secrets in the logs.** The keys in `config.filter_parameters`, such as `password` and
  `token`, are redacted from every entry, not only from the request parameters. See
  [Redacting sensitive data](#redacting-sensitive-data).
* **Background jobs too.** Active Job, Sidekiq, Solid Queue, and Delayed Job log structured entries, with their
  own metrics. See [Background job loggers](#background-job-loggers).
* **Logs anywhere.** The standard Rails log file, standard out as JSON for a container platform, a
  centralized log service, OpenTelemetry, or several of these at once. See
  [Configuring where logs go](#configuring-where-logs-go-the-appenders-block).

> **New in v6:** [slow query logging](#slow-queries), [strict loading violations](#strict-loading-violations)
> at `:warn` with where they happened, the queries each action sends to the database, and
> [metrics](rails-metrics.html) under OpenTelemetry's names, recorded whatever is logged. Rails'
> `verbose_query_logs`, `verbose_enqueue_logs`, and `verbose_redirect_logs` record where each entry
> came from at any level. `bin/rails generate rails_semantic_logger:observability` adds a local
> OpenTelemetry Collector, ClickHouse, and Grafana with dashboards (see
> [Rails Observability](rails-observability.html)). Upgrading? See [Upgrading to v6](rails-upgrading.html#upgrading-to-v6), and run
> `bin/rails generate rails_semantic_logger:install`, on Rails Semantic Logger 5.4 before you upgrade
> or on v6 after, to convert the application off the options removed in v6.

This page is a step-by-step guide that assumes no prior knowledge of either gem. Work through it
top to bottom: each section builds on the previous one. For the underlying logging API (logging
methods, tags, metrics, and so on) see the [Programmer's Guide](api.html), and for the full catalog
of log destinations see [Appenders](appenders.html).

The other Rails pages build on this one: [Rails Observability](rails-observability.html) shows the
logs and metrics on dashboards, [Rails Metrics](rails-metrics.html) lists every metric, and
[Upgrading Rails](rails-upgrading.html) covers each version's changes.

> **Upgrading from v4?** The way appenders (log destinations) are configured changed in v5. Jump to
> [Migrating from v4 to v5](rails-upgrading.html#migrating-from-v4-to-v5), then come back here.

### Requirements

Rails Semantic Logger v6 requires **Ruby 3.2 or later**, **Rails 7.2 or later**, and Semantic Logger v6. For the exact
list of tested Ruby and Rails versions, see the
[CI workflow](https://github.com/reidmorrison/rails_semantic_logger/blob/main/.github/workflows/ci.yml).

### Installation

> This guide describes Rails Semantic Logger v6, which is a pre-release and requires Semantic Logger
> v6. For v5, which requires Semantic Logger v5, see
> [its guide](https://github.com/reidmorrison/semantic_logger/blob/v5.4.0/docs/rails.md).

Add the following lines to your `Gemfile`:

~~~ruby
gem "rails_semantic_logger", "~> 6.0.0.beta1"
gem "semantic_logger", "~> 6.0.0.beta1"
gem "amazing_print" # optional
~~~

`amazing_print` is optional but recommended: it produces colorized, readable output of the
structured data (the Hash payload) wherever the color formatter is used, such as the default log file.

Install with bundler:

    bundle install

That is all that is required. Rails Semantic Logger automatically replaces the standard Rails logger
with Semantic Logger and writes to the usual Rails log file.

#### Remove conflicting gems

Remove the following gems if present. They conflict with or duplicate what Rails Semantic Logger
already does:

* `lograge`
* `rails_stdout_logging`
* `rails_12factor`

### Out of the box

With no configuration at all, Rails Semantic Logger:

* Writes to `log/<environment>.log` (for example `log/development.log`), the same file Rails uses.
* Colorizes that output unless `config.colorize_logging` is false (Rails' default is true in every
  environment, production included).
* Logs to **standard out** when you run `rails server` in development (unless daemonized) or with
  `--log-to-stdout`, so you see requests in your terminal. It does so too under Sidekiq in server
  mode and in a Delayed Job worker that prints to stdout, such as `rake jobs:work`, in every
  environment.
* Logs to **standard error** when you run `rails console`, so log lines do not get mixed up with
  the return values of the commands you type.
* Replaces the multi-line Rails request log with a single structured "Completed" line.
* Gives each payload field and named tag that it logs the same type in every entry, such as a String
  for every `job_id` and `provider_job_id`, whatever the queue adapter, so that a store that maps its
  fields as it first sees them, such as Elasticsearch, does not reject an entry because one of them
  changed type. See [Field types](#field-types).
* Redacts the keys in `config.filter_parameters`, such as `password` and `token`, from every log
  entry, not only from the request parameters. See [Redacting sensitive data](#redacting-sensitive-data).
* In development, records the file, line number, and method of the code behind each entry, such as
  `orders_controller.rb:12 OrdersController#create`. See
  [Source file name, line number, and method](#source-file-name-line-number-and-method).

Standard Rails log output for a single page request, at `:info`, the default log level in production:

![Rails Default](images/rails_default.png)

The same request after adding the `rails_semantic_logger` gem is a single `Completed` entry, with
its values in a structured payload:

![Rails Single Line](images/rails_single_line.png)

In development, where the log level is `:debug`, the same request, followed by a request for a
product that does not exist. Each entry is a fixed message with its values in a structured payload,
a duration in a field of its own where it has one, and, where application code is behind it, that
code's file, line number, and method:

![Rails Development](images/rails_development.png)

The rest of this page shows how to change **where** logs go and **how** they are formatted (the
appenders block), and then how to fine-tune **what** Rails logs.

Configuration goes in `config/application.rb` (for all environments) or in an environment file under
`config/environments/` (for one environment).

Use those two places, not `config/initializers/*`. Rails builds the logger **before** it loads
initializers, so the appenders block and the `semantic`, `metrics`, `replace_sidekiq_logger`,
`replace_solid_queue_logger`, `replace_delayed_job_logger`, `solid_queue_queue_depth`, and
`sidekiq_queue_depth` options have no effect from an initializer: Rails Semantic Logger prints a
warning, ignores the change, and keeps the value set before, and does not run an appenders block.
The output-tuning options consumed later in boot (`started`, `processing`, `rendered`,
`quiet_assets`, `action_message_format`, `redact_filter_parameters`, `slow_query_duration`,
`slow_query_log_level`) do still work from an initializer, but not once the application has finished
booting, when a change is ignored with the same warning.

---

## Configuring where logs go: the appenders block

An **appender** is a destination for log output: a file, standard out, a centralized log service,
and so on. You declare the appenders you want inside a single block:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :color)
end
~~~

There are three ways to declare an appender. **The method name says _when_ the appender is created;
the arguments say _where_ it writes and _how_ it is formatted.**

| Method | Created when… | Default destination |
|--------|---------------|---------------------|
| `add` | Always, during Rails initialization | (you must specify one) |
| `add_server` | Only when serving requests: `rails server` (see the note under [Step 3](#step-3-log-to-the-screen-only-while-serving)), Sidekiq in server mode, and a Delayed Job worker that prints to stdout | `$stdout` |
| `add_console` | Only inside a `rails console` session | `$stderr` |

The arguments to all three are exactly the arguments to `SemanticLogger.add_appender` (covered in
detail in [the next section](#appender-options-and-destinations)), so anything Semantic Logger can
log to, any of these can declare. One default of note: `add_server` and `add_console` give
`formatter: :color` to a stream or file appender (`io:`, their default, or `file_name:`) that names
no formatter; any other destination keeps its own default. `add` uses the Semantic Logger default of
plain text.

> **Important:** As soon as you declare **any** appender in this block, Rails Semantic Logger stops
> adding **all** of its automatic appenders: the default `log/<env>.log` file, the standard-out
> logger it normally adds under `rails server`, Sidekiq and a Delayed Job worker, and the
> standard-error logger it normally adds in `rails console`. The block becomes the single source of
> truth for every destination. So declare what you want: `add` for an always-on destination (such as
> the file log), `add_server` for screen output while serving, and `add_console` for the Rails
> console. The [install generator](rails-upgrading.html#the-deprecated-appender-options-are-removed)
> writes the block that reproduces the automatic appenders, for you to change. In an environment
> whose `config.logger` wrote to standard out, as a new application's
> `config/environments/production.rb` does, and where no appender that the application added already
> writes to the screen, its block always writes to standard out instead, in plain text unless the
> environment set the removed `format` option, in place of the log file and the `add_server` and
> `add_console` lines.

### Step 1: a single log file

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :color)
end
~~~

### Step 2: add a JSON file for a log aggregator

Keep the human-readable color log and *also* write a JSON file for ingestion by Elasticsearch,
Splunk, Datadog, and the like:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :color)
  appenders.add(file_name: "log/#{Rails.env}.json", formatter: :json)
end
~~~

You can declare as many appenders as you like; every log entry is sent to all of them.

### Step 3: log to the screen only while serving

`add_server` declares an appender that is created **only** when the application is actually serving
requests (under `rails server`, Sidekiq in server mode, or a Delayed Job worker that prints to
stdout, such as `rake jobs:work`), and never during other rake tasks, runners, or generators. It
defaults to `$stdout`:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :json)
  appenders.add_server(formatter: :color) # → $stdout, only when serving
end
~~~

> **Note:** Under `rails server`, the appender is created when Rails itself would log to standard
> out: in development, when not daemonized. To get it in another environment, pass
> `--log-to-stdout` to `rails server`. App servers started directly (bare `puma`, `rackup`, and so
> on) need one line in `config.ru`; see
> [Other app servers](#other-app-servers-puma-rackup-passenger-unicorn).

### Step 4: a dedicated console logger

`add_console` declares an appender created **only** inside a `rails console` session. It defaults to
`$stderr` so log output does not interleave with the results of the expressions you type:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :json)
  appenders.add_server(formatter: :color)  # $stdout while serving
  appenders.add_console(formatter: :color) # $stderr inside `rails console`
end
~~~

### Several appenders in one context

Because each call simply appends to its context, a context can have more than one appender. For
example, write a color stream *and* a JSON file, but only while serving:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add_server(io: $stdout, formatter: :color)
  appenders.add_server(file_name: "log/#{Rails.env}.log", formatter: :json)
end
~~~

---

## Appender options and destinations

Every `add`, `add_server`, and `add_console` call accepts the same arguments as
`SemanticLogger.add_appender`. This section is the one-stop reference for those arguments, written as
Rails examples. For the complete list of destinations and their service-specific options, see
[Appenders](appenders.html).

### Common options

In addition to a destination, most appenders accept these options:

| Option | Description |
|--------|-------------|
| `level` | Only write entries at this level or higher to this appender; for what it defaults to, and how it works with the loggers' level (`SemanticLogger.default_level`, which Rails Semantic Logger sets from `config.log_level`, unless a logger has a level of its own), see [Per-appender settings](config.html#per-appender-settings). |
| `formatter` | How to format the output: `:default`, `:color`, `:json`, `:logfmt`, `:one_line`, or a custom formatter (see [Output formats](#output-formats)). |
| `filter` | A `Regexp` or `Proc` selecting which entries this appender accepts. See [Filtering](config.html#filtering). |
| `application`, `environment`, `host` | Override the global values for this appender only. |

For example, send only warnings and above to a separate JSON file:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :color)
  appenders.add(file_name: "log/#{Rails.env}_errors.json", formatter: :json, level: :warn)
end
~~~

### Destinations

The destination is chosen by the argument you pass:

| Destination | Argument | Notes |
|-------------|----------|-------|
| Text or JSON file | `file_name:` | A file path, such as `log/production.json`. Its directory is created. |
| IO stream | `io:` | `$stdout`, `$stderr`, or any `IO`. |
| Built-in appender | `appender: :name` | Selects a packaged appender by name (syslog, elasticsearch, http, bugsnag, and many more). |
| Existing Ruby/Rails logger | `logger:` | Wrap another logger instance. |
| Metrics destination | `metric:` | See [Metrics](metrics.html). |

A few common examples, all inside the appenders block:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  # Local file
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :color)

  # Local Syslog
  appenders.add(appender: :syslog)

  # Remote syslog such as syslog-ng over TCP
  appenders.add(appender: :syslog, url: "tcp://myloghost:514")

  # Elasticsearch
  appenders.add(appender: :elasticsearch, url: "http://localhost:9200")

  # A generic HTTP(S) endpoint
  appenders.add(appender: :http, url: "https://logs.example.com/ingest")

  # Bugsnag (errors and above)
  appenders.add(appender: :bugsnag, level: :error)
end
~~~

Appenders for third-party services require their backing gem to be installed. See
[Appenders](appenders.html) for the full list of destinations, their gems, and their options.

### Output formats

The `formatter:` option controls how each appender renders a log entry. Because it is per appender,
you can write color to the screen and JSON to a file at the same time.

| Formatter | Output |
|-----------|--------|
| `:default` | Plain text, no color. |
| `:color` | Plain text with color (uses Amazing Print for the payload when installed). |
| `:json` | One JSON object per entry. |
| `:logfmt` | `key=value` logfmt output. |
| `:one_line` | Each entry reduced to a single line: line breaks are removed from every field (or escaped with `escape_control_chars: true`) and an exception shows only its class and message, without the backtrace. |
| A class instance | Any instance of a class derived from `SemanticLogger::Formatters::Base`. |
| A `Proc` | Called with the `log` entry; returns the formatted output. |

JSON example:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.json", formatter: :json)
end
~~~

Custom formatter. Create `lib/my_formatter.rb` (not under `app/`, as Rails cannot autoload a class
while it reads its configuration):

~~~ruby
# A custom colorized formatter
class MyFormatter < SemanticLogger::Formatters::Color
  # Return the complete log level name in uppercase
  def level
    "#{color}#{log.level.upcase}#{color_map.clear}"
  end
end
~~~

Then require it and use it, such as in `config/environments/production.rb`:

~~~ruby
require_relative "../../lib/my_formatter"

config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: MyFormatter.new)
end
~~~

See [SemanticLogger::Formatters::Color](https://github.com/reidmorrison/semantic_logger/blob/main/lib/semantic_logger/formatters/color.rb)
for the methods you can override, and [Custom formatters](config.html#custom-formatters) for more on formatters.

#### Amazing Print options for the color formatter

The color formatter renders the payload Hash with Amazing Print, on one line (`multiline: false`).
To pass other options to it, give the `:color` formatter a Hash:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(
    file_name: "log/#{Rails.env}.log",
    formatter: {color: {ap: {multiline: true}}} # each payload over several lines
  )
end
~~~

The options given replace that default, so add `multiline: false` to them to keep each payload on
one line. See the [Amazing Print documentation](https://github.com/amazing-print/amazing_print) for the
available options (or set defaults in a `~/.aprc` file). This has no effect if Amazing Print is not
installed.

### Field types

Rails Semantic Logger gives each payload field and [named tag](#named-tags) that it logs the same type
in every entry, so that a store that maps its fields as it first sees them, such as Elasticsearch,
does not reject an entry because one of them changed type. A job's `job_id` and `provider_job_id` are
Strings whatever the queue adapter, `status` is always an HTTP status, an Integer, and a value that
would have another type is logged under another name, such as Action Cable's `data_text` beside
`data`.

The values inside a Hash field keep the types and the keys that they were given, by the request, the
client, the database or the job: `params`, Active Record's `binds`, MongoDB's `command`, Action
Cable's `data` and `subscription_identifier`, the `context` of `Unpermitted parameters`, and the `job`
of Sidekiq's error entries. Map those fields as `flattened` in Elasticsearch (`flat_object` in
OpenSearch), or leave them unindexed (`enabled: false`), so that a value of another type inside them
does not reject an entry, and their keys do not add up to the store's limit of fields. `params` is
also logged as given, rather than as a Hash, when another library instruments a request with
parameters that are not a Hash.

Give the fields that your application logs one type each too, and the same type as a field of that
name that Rails Semantic Logger logs, such as `status`.

---

## Common recipes

### Development

Color to both the log file and the screen:

~~~ruby
# config/environments/development.rb
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/development.log", formatter: :color)
  appenders.add_server(formatter: :color)  # $stdout while serving
  appenders.add_console(formatter: :color) # $stderr inside rails console
end
~~~

(The default already does this, so in development you often need no configuration at all.)

### Production on a container platform (Docker, Kubernetes, Heroku)

On a container platform the convention is to log JSON to standard out and let the platform collect
it. Use `add` (not `add_server`) so that rake tasks and one-off processes also log to stdout:

~~~ruby
# config/environments/production.rb
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(io: $stdout, formatter: :json)
end
~~~

Because the block disables the automatic appenders, this JSON-to-stdout appender is the *only*
destination: there is no default file log and no separate color logger under `rails server`, which
is exactly what a container platform wants.

To keep one configuration that works both locally and in-cluster, gate the JSON appender on an
environment variable that is only set in the container platform. For example, in
`config/application.rb` (so it applies to every environment), switch to JSON on standard out only
when running inside Kubernetes:

~~~ruby
# config/application.rb
config.semantic_logger.application = "my_application"
config.semantic_logger.environment = ENV["STACK_NAME"] || Rails.env

if ENV["LOG_TO_CONSOLE"] || ENV["KUBERNETES_SERVICE_HOST"]
  config.rails_semantic_logger.appenders do |appenders|
    appenders.add(io: $stdout, formatter: :json)
  end
end
~~~

Outside the cluster the block is skipped, so the default `log/<env>.log` file and the usual screen
loggers apply; inside the cluster JSON to stdout becomes the only destination.

On Heroku, set the log level from the environment, in `config/environments/production.rb`, which
Rails reads after `config/application.rb`. The one that Rails generates already reads it from
`RAILS_LOG_LEVEL`:

~~~ruby
config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")
~~~

`heroku config:set RAILS_LOG_LEVEL=debug`

### Production writing to files plus an error service

~~~ruby
# config/environments/production.rb
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/production.json", formatter: :json)
  appenders.add(appender: :bugsnag, level: :error)
end
~~~

### Other app servers: puma, rackup, Passenger, Unicorn

`add_server` appenders are created automatically under `rails server` (following Rails' own
log-to-stdout rule: development and not daemonized, or the `--log-to-stdout` flag), under Sidekiq
in server mode, and by a Delayed Job worker that prints to stdout, because those have a definitive
startup hook. App servers started **directly** (bare `puma`,
`rackup`, Passenger, Unicorn) have no such first-party hook, and Rails Semantic Logger deliberately
does **not** guess (a detection that only sometimes works is worse than none).

If you start your app with one of those servers and want your `add_server` appenders created, call
the helper in `config.ru`, which every Rack server loads, after it loads the application:

~~~ruby
# config.ru
require_relative "config/environment"
RailsSemanticLogger.add_server_appenders

run Rails.application
Rails.application.load_server
~~~

This works in each of Puma's modes: in a cluster that preloads the application, the master creates
them before it forks its workers, and in one that does not, each worker creates its own. Do not call
it from a Puma hook such as `after_booted`: Puma runs that hook only in its master, after the workers
have started, so they never get the appenders, and without preloading the master has not loaded the
application at all.

`rails server` loads `config.ru` too, so with this line it creates the `add_server` appenders in every
environment, not only where Rails logs to stdout. `add_server_appenders` creates them once per process,
so calling it again adds nothing while they are still there, as in a process that is a server in more
than one way, such as `rails server` in development, or `rails server` that also starts a Delayed Job
worker.

Alternatively, if you simply want a destination created in every context, declare it with `add`
instead of `add_server`.

Puma's thread pool, its busy threads and the requests waiting for one, is reported as metrics by
Puma's plugin for Rails Semantic Logger, in `config/puma.rb`, under `rails server` or bare `puma`
alike:

~~~ruby
plugin :rails_semantic_logger
~~~

See [Puma](rails-metrics.html#puma) for what it reports, and which process reports it in cluster
mode.

### Sidekiq

Sidekiq in server mode is treated as a serving context, so `add_server` appenders are created
automatically. No extra configuration is required.

This wiring is part of the Sidekiq logger integration, so setting
`config.rails_semantic_logger.replace_sidekiq_logger = false` also turns off the automatic creation.
In that case, call `RailsSemanticLogger.add_server_appenders` yourself from a Sidekiq startup hook:

~~~ruby
# config/initializers/sidekiq.rb
Sidekiq.configure_server do |config|
  config.on(:startup) { RailsSemanticLogger.add_server_appenders }
end
~~~

---

## Tuning what Rails logs

The options below adjust Rails' own log output. They are independent of the appenders block and can
be combined with it.

### Log level

~~~ruby
# One of :trace, :debug, :info, :warn, :error, :fatal
config.log_level = :debug
~~~

To change the level inside a running `rails console`:

~~~ruby
SemanticLogger.default_level = :debug
~~~

### Slow queries

Active Record logs each query at `:debug`, which production does not log. To log the queries that
take at least a number of milliseconds there, at `:warn`, with where each one ran:

~~~ruby
config.rails_semantic_logger.slow_query_duration = 500
~~~

~~~
2026-11-28 10:14:03.118245 W [8462:puma srv tp 001 order.rb:42 Order.recent] (612.4ms) ActiveRecord::Base -- Order Load -- {sql: "SELECT ...", binds: {status: "open"}}
~~~

To log them at another level, `:info`, `:error`, or `:fatal`:

~~~ruby
config.rails_semantic_logger.slow_query_log_level = :info
~~~

Outside development, by default, only a slow query looks for where it ran (see
[Source file name, line number, and method](#source-file-name-line-number-and-method) for when
every query does). Its entry carries the query's SQL, as at `:debug`. Bind
values are filtered by `config.filter_parameters`, as Active Record filters them, but values written
into the SQL itself, such as `where("email = 'user@example.com'")`, are not: pass values as binds,
such as `where(email: email)`, in code whose queries may be slow.

To log every query in production for a while, give Active Record's logger its own level, which
leaves the rest of the application at its level, such as in `config/initializers/logging.rb`:

~~~ruby
# Set as Active Record loads, rather than loading it early.
ActiveSupport.on_load(:active_record) { logger.level = :debug }
~~~

### Strict loading violations

With `config.active_record.action_on_strict_loading_violation = :log`, Active Record reports a lazy
load of an association that is marked for strict loading, such as an N+1 query, instead of raising.
Rails Semantic Logger logs each violation at `:warn`, where Rails logs it at `:debug`, with where it
happened, so that it is seen in production, and counts it as
`rails.active_record.strict_loading_violations` (see [Metrics](rails-metrics.html)).

### Active Storage

Rails Semantic Logger logs Active Storage's operations as structured entries, at the levels Rails
logs them at, through Active Storage's logger, named `ActiveStorage`:

| Message | Level | Payload |
|---------|-------|---------|
| `Uploaded file` | `:info` | `service`, `key`, `checksum` |
| `Downloaded file` | `:info` | `service`, `key` (a streamed download too, whose `event_name` is `service_streaming_download.active_storage`) |
| `Previewed file` | `:info` | `service`, `key` |
| `Deleted file` | `:info` | `service`, `key` |
| `Deleted files by key prefix` | `:info` | `service`, `prefix` |
| `Checked if file exists` | `:debug` | `service`, `key`, `exist` |
| `Generated URL for file` | `:debug` | `service`, `key`, `url` |
| `Mirrored file` | `:debug` | `service`, `key`, `checksum` |

Each entry also has its `event_name`, and the time the operation took as its `duration`. `service`
is the kind of service, such as `Disk`, `S3` or `GCS`. The fields are named as Rails 8.1's structured
events name them. Rails wrote all of these values into the text of its message.

An operation that raised, which Rails logs as if it had succeeded, is logged at the same level, with
the exception, and a message that says so: `Failed to upload file`, `Failed to download file`,
`Failed to preview file`, `Failed to delete file`, `Failed to delete files by key prefix`,
`Failed to check if file exists`, `Failed to generate URL for file`, or `Failed to mirror file`. A
streamed download that raised is logged as `Download of file interrupted`, as its event also times
the caller's block, which receives each chunk, so the exception may be the caller's, such as a client
that disconnected. The exception goes on to the code that called Active Storage, which handles or reports
it.

To log less from Active Storage, raise the level of its logger (see
[Loggers that are replaced automatically](#loggers-that-are-replaced-automatically)). The URLs
logged at `:debug` can be signed: keep Active Storage's logger above `:debug` where the logs are
shared.

### Action Cable

Rails Semantic Logger logs what Action Cable logs as structured entries, at the levels Rails logs
them at, through Action Cable's logger, named `ActionCable`. Each connection's entries also have the
connection's log tags, those of `config.action_cable.log_tags` and those that its `connect` adds
with `logger.add_tags`, as Rails gives them.

| Message | Level | Payload |
|---------|-------|---------|
| `Started` | `:info` | `method`, `path` (filtered), `ip`, `websocket` (whether the request asks for a WebSocket) |
| `Successfully upgraded to WebSocket` | `:info` | `method`, `http_connection`, `http_upgrade` |
| `Failed to upgrade to WebSocket` | `:error` | `method`, `http_connection`, `http_upgrade` |
| `Finished` | `:info` | `method`, `path`, `ip`, `websocket`, and how long the connection was open as its `duration` |
| `Request origin not allowed` | `:error` | `origin` |
| `WebSocket error occurred` | `:error` | `error` |
| `Couldn't handle non-string message` | `:error` | `message_class` |
| `Ignoring message processed after the WebSocket was closed` | `:error` | `command_name` (or `command_name_text`, `command_name_length`), `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`) |
| `Registered connection` | `:info` | `connection_identifier` |
| `Removing connection` | `:info` | `connection_identifier` |
| `Received unrecognized command` | `:error` | `command_name` (or `command_name_text`, `command_name_length`), `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`) |
| `Could not execute command` | `:error` | `command_name` (or `command_name_text`, `command_name_length`), `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`), and the exception |
| `Subscription class not found` | `:error` | `channel_class` (or `channel_class_text`, `channel_class_length`) |
| `Unsubscribing from channel` | `:info` | `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`) |
| `Unable to process action` | `:error` | `channel_class`, `action` (or `action_text`, `action_length`), `data` (or `data_text`, `data_length`) |
| `Performed ChatChannel#speak` | `:debug` | `channel_class`, `action`, `data` (or `data_text`, `data_length`), `gc_time` |
| `Failed to perform ChatChannel#speak` | `:debug` | `channel_class`, `action`, `data` (or `data_text`, `data_length`), `exception_class`, `gc_time` |
| `ChatChannel transmitted` | `:debug` | `channel_class`, `via`, `data` (or `data_text`, `data_length`) |
| `ChatChannel transmitted the subscription confirmation` | `:debug` | `channel_class`, `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`) |
| `ChatChannel transmitted the subscription rejection` | `:debug` | `channel_class`, `subscription_identifier` (or `subscription_identifier_text`, `subscription_identifier_length`) |
| `ChatChannel is streaming` | `:info` | `channel_class`, `broadcasting` |
| `ChatChannel stopped streaming` | `:info` | `channel_class`, `broadcasting` |
| `Broadcast` | `:debug` | `broadcasting`, `data` (or `data_text`, `data_length`) |
| `Error performing work` | `:error` | `receiver`, `method`, and the exception |
| `Could not process internal message` | `:error` | `connection_identifier`, and the exception |

An action performed, a message transmitted or broadcast, and a subscription confirmed or rejected
also have the time they took as their `duration`. An exception is the entry's exception, with its
backtrace, in one entry, where Rails logs its message and its backtrace as two lines of text. An
action that raised is logged as `Failed to perform`, with the class of its exception: the exception
itself is in the `Could not execute command` entry that follows it, or on Rails 8.2 in Rails' own text
line about the message (or is handled by the channel's `rescue_from`, after which the action is
logged as performed).

`data` (the arguments of an action, without its name, a message that a channel transmits, or a
message broadcast) is logged at `:debug`, where Rails logs it as text cut short at 300 characters.
Each field holds one type, whatever the data, so that a store that maps its fields as it first sees
them (such as Elasticsearch) does not reject an entry because one of them changed type: only a Hash
is logged under `data` (its values keep the types that they were given), only a String under
`data_text`, and only an Integer under `data_length`, the whole length, in characters, of the text
that `data_text` was cut from. A message broadcast is logged under `data` too, not `message`, which
the CSRF entries of Action Controller log as a String. The data is first filtered by
`config.filter_parameters`, as Rails filters the arguments of an action, each Hash in it however
deep in Arrays, then:

- a small Hash, holding only Hashes, Arrays, Strings, Symbols, numbers, `true`, `false` and `nil`,
  with an `inspect` of at most 300 characters, is logged as it is, under `data`;
- any other data, an Array (however small), a number, a Symbol, `true` or `false` alone, or a Hash
  that is large or holds another object (such as an Active Record model), is logged as text: its
  `inspect`, after filtering, cut at 300 characters with `...`, as Rails logs it, under `data_text`,
  with the whole length of its `inspect` under `data_length`;
- a String alone, such as the HTML of a Turbo Stream, is text already, and cannot be filtered, so
  it is logged cut at 300 characters with `...`, under `data_text`, with its length.

`subscription_identifier` is the subscription's identifier, the channel and its parameters, decoded
from its JSON as a Hash, filtered, and bounded in the same way: only a small Hash is logged under
`subscription_identifier`; a large one as `subscription_identifier_text`, its `inspect` cut at 300
characters with `...`, with `subscription_identifier_length`. An identifier that is not the JSON of a
Hash cannot be filtered, so it is logged only as `subscription_identifier_text` `[FILTERED]`, without
a length, which would tell how long a secret is. It is not named `identifier`, which Action View's
entries log as a String, the template's path.

A command that a client sent is never logged whole in an error entry, as its data may hold a
secret: only the command's name, such as `subscribe` or `message`, and the subscription that it
names. The name is logged under `command_name` only while it is a String of at most 300 characters;
otherwise, such as a long String or a Hash, it (or its filtered `inspect`, when it is not a String)
is logged cut at 300 characters with `...` as `command_name_text`, with the whole length as
`command_name_length`. The entries of [MongoDB commands](#mongodb-commands) name a command's name
the same way, and log the whole command as a Hash under `command`.

The entries at `:debug` are logged from the events that Action Cable instruments, so below `:debug`,
as in production, the events are not built at all, unless a metric appender records them (see
[Metrics](rails-metrics.html)). They have the connection's log tags wherever they are logged, in a
worker thread or in the event loop that confirms a subscription once its streams are subscribed. A
`Broadcast` is made by the server, outside any connection, so it has no connection's tags.

On Rails 8.2, which moved the WebSocket to `ActionCable::Server::Socket` and changed how it handles
commands and streams, the `Started`, `Finished`, upgrade, WebSocket error, `Removing connection`,
channel and broadcast entries are structured, while a message that arrives after the WebSocket
closes, a refused origin, `Registered connection`, what the subscriptions log, and the streams that
`stream_from` starts and `stop_stream_from` stops are still Rails' text (the streams that a channel
stops when it unsubscribes are structured).

To log less from Action Cable, raise the level of its logger, such as with
`ActionCable.server.config.logger.level = :warn` (see
[Loggers that are replaced automatically](#loggers-that-are-replaced-automatically)).

Action Cable's metrics, the actions that channels perform, the subscriptions they confirm and
reject, the messages broadcast, and the state of each process's server and worker pool, are listed
in [Rails Metrics](rails-metrics.html#every-metric), and how each process reports its server in
[Action Cable server](rails-metrics.html#action-cable-server).

### MongoDB commands

With the MongoDB Ruby driver (`mongo` 2.15 or later, as Mongoid 8 and 9 use), each command is logged
as one entry at `:debug` through the driver's logger, `Mongo::Logger.logger`, once it completes, in
place of the driver's `MONGODB | ... | STARTED` and `SUCCEEDED` or `FAILED` text lines:

~~~text
D [12345:puma 1] (12.5ms) Mongo -- find -- { database: "blog", collection: "articles", command_name: "find", command: { "find" => "articles", "filter" => { "title" => "Hello" }, "limit" => 1 }, server: "db.example.com:27017", command_request_id: 7, operation_id: 11, connection_generation: 1, connection_id: 3, server_connection_id: 42 }
~~~

The entries are named `Mongo`, or `Mongoid` with Mongoid 8 or 9, which gives the driver
`Mongoid.logger` once the application has initialized.

The message is the command's name, or `find failed` when the command failed, with the failure's
message in the payload as `failure`. `collection` is in the payload only for a command about a
collection, such as `find`, `insert`, `aggregate` or `getMore`, not for one about the database or a
user, such as `listCollections` or `dropUser`. `command_request_id` is the driver's id of the
command's message, which its text names `req`: not `request_id`, which the entries of a request have
as a named tag.

The command keeps its shape, its filter, sort, pipeline, projection and options, without the `$db`,
`lsid`, `$clusterTime`, `txnNumber` and `signature` that the driver adds to commands, and with each BSON
number as its value and each BSON timestamp as its seconds and increment (`t` and `i`), but not its data: the documents of
an `insert`, the updates of an `update` and the deletes of a `delete` are logged as their number, in
`documents_count`, `updates_count` and `deletes_count`, and a binary value anywhere in it, such as a
GridFS chunk, as its size, such as `"<binary 262144 bytes>"`:

~~~text
D [12345:puma 1] (3.1ms) Mongo -- insert -- { database: "blog", collection: "articles", command_name: "insert", command: { "insert" => "articles", "ordered" => true }, documents_count: 3, server: "db.example.com:27017", ... }
~~~

Where the driver cuts its whole text at 250 characters, the command stays a Hash: while the client
truncates its logs (`truncate_logs`, on by default), each String in it is cut at 250 characters, and
each Array at its first 100 items, such as a filter's `$in` of many ids, with the number of items left
out of all its Arrays in `omitted_elements_count`. A Hash keeps all its keys. A client created with `truncate_logs: false` logs them whole.

The application's filter parameters redact the command's keys (see
[Redacting sensitive data](#redacting-sensitive-data)). An authentication, or another command that the
driver treats as sensitive, is logged without it.

To log no commands, raise the level of the driver's logger, such as in
`config/initializers/logging.rb`:

~~~ruby
Mongo::Logger.logger.level = :info
~~~

With Mongoid 8 or 9, which gives the driver `Mongoid.logger` only after the files in
`config/initializers` have run, set the level of that logger instead:
`Mongoid.logger.level = :info`.

Every client that logs through `Mongo::Logger.logger` is logged in this way, one created before Rails
initialized included. A client given a logger of its own, with
`Mongo::Client.new(..., logger: my_logger)`, chose where its commands are logged: it keeps the
driver's text lines in that logger, and its commands are not logged as these entries. Semantic
Logger's [MongoDB appender](appenders.html#mongodb) is one, so that the inserts that write the log
entries are not logged themselves. With a driver older than 2.15, or with
`config.rails_semantic_logger.semantic = false`, the driver logs its text lines as before.

### Re-enable Started, Processing, and Rendered messages

By default these messages are logged at `:debug` so they do not appear in production. To show them:

~~~ruby
config.rails_semantic_logger.started    = true # Rack "Started" line
config.rails_semantic_logger.processing = true # Controller "Processing" line
config.rails_semantic_logger.rendered   = true # Action View render lines
~~~

The request from [Out of the box](#out-of-the-box), at `:info`, with all three on:

![Semantic](images/rails_semantic.png)

### Keep Rails' original wording

By default Rails' log messages, such as those of Action Controller and Active Record, are converted to structured data:

~~~
Rack -- Started -- {method: "GET", path: "/users", ip: "127.0.0.1"}
UsersController -- Completed #index -- {controller: "UsersController", action: "index", format: "HTML", method: "GET", path: "/users", status: 200, view_runtime: 3.4, db_runtime: 0.15, queries_count: 1, cached_queries_count: 0, cpu_time: 4.07, idle_time: 0.07, gc_time: 0.0, status_message: "OK"}
~~~

To keep Rails' original text messages (with Semantic Logger formatting) instead:

~~~ruby
config.rails_semantic_logger.semantic = false
~~~

Rails' own middleware and log subscribers then log their text at Rails' own levels. The `started`,
`processing`, `rendered`, `quiet_assets`, `action_message_format`, `slow_query_duration` and
`slow_query_log_level` options apply only while `semantic` is true.

The request from [Out of the box](#out-of-the-box), in development:

![Semantic Disabled](images/rails_semantic_false.png)

### Quiet asset logging

Rails logs asset requests at the debug level, which can clutter development logs:

~~~
Rack -- Started -- {method: "GET", path: "/assets/application.css", ip: "127.0.0.1"}
~~~

To silence them:

~~~ruby
config.rails_semantic_logger.quiet_assets = true
~~~

`config.assets.quiet = true` turns it on too, and `rails new` sets that in
`config/environments/development.rb` (on every supported Rails version but 8.0).

### Color output

Color is chosen per appender with the `formatter:` option: use `:color` for colorized output and
`:default` for plain text (see [Output formats](#output-formats)). For example, color on screen and
plain text in a file:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :default)
  appenders.add_server(formatter: :color)
end
~~~

The Rails `config.colorize_logging` setting does **not** affect appenders declared in the block; it
only influences the default file appender, which is created when the application declares no
appenders. Set it to `false` for a plain text `log/<environment>.log`.

### Named tags

Add tags to every log entry on a per-request basis by setting `config.log_tags` to a Hash:

~~~ruby
config.log_tags = {
  request_id: :request_id,
  ip:         :remote_ip,
  user:       ->(request) { request.cookie_jar["login"] }
}
~~~

With `request_id: :request_id` and `ip: :remote_ip`, the requests from
[Out of the box](#out-of-the-box) at `:info`:

![Named Tags](images/rails_named_tags.png)

Notes:

* If a value returns `nil`, that key is omitted for that request.
* To turn named tags off in development, set `config.log_tags = nil` in
  `config/environments/development.rb`.
* The tags are computed when the request enters the middleware stack, before the session is loaded
  and before authentication middleware such as Warden (used by Devise) runs. A value can come from
  the request's headers or cookies, but not from the signed-in user.

#### Tag a request with the signed-in user

To tag every entry logged while a controller handles a request with values that are only known
inside the controller, such as the signed-in user, wrap the action in an `around_action`:

~~~ruby
class ApplicationController < ActionController::Base
  around_action :tag_logs

  private

  def tag_logs(&)
    SemanticLogger.tagged({user_id: current_user&.id}.compact, &)
  end
end
~~~

The tags apply until the action finishes, and are removed even when it raises an exception. The
`compact` leaves the tag out for a request without a signed-in user. The tags are not on the
`Started`, `Processing`, and `Completed` entries, which are logged outside the action's callbacks. To
add the user to the `Completed` entry as well, see
[Add custom data to the Completed message](#add-custom-data-to-the-completed-message).

Use the block form, as above, rather than `SemanticLogger.push_named_tags` in a `before_action`.
Tags added with `push_tags` or `push_named_tags` stay on the thread until they are popped, and web
servers such as Puma serve many requests on each thread, so tags pushed during one request would be
logged for every later request on that thread.

When a nested block sets a named tag that is already set, its value replaces the earlier one. A
Hash value, such as `user: {id: 1}`, is replaced as a whole rather than merged with the earlier
Hash, so prefer flat keys such as `user_id:`.

### Source file name, line number, and method

In development, Rails Semantic Logger records the file, line number, and method of the code behind
each entry, at every level. In the Rails console it records them for each entry at the console's log
level, in every environment, unless the application sets `call_site_level` itself.

~~~
2026-11-15 13:58:05.906754 I [8462:puma srv tp 001 orders_controller.rb:12 OrdersController#create] OrdersController -- Creating order
~~~

Other environments record them for the entries at `:error` and above, Semantic Logger's default. To
record them at another level, set it:

~~~ruby
config.semantic_logger.call_site_level = :info
~~~

To stop recording them in development, set it to `nil` in `config/application.rb`,
`config/environments/development.rb`, or an initializer:

~~~ruby
config.semantic_logger.call_site_level = nil
~~~

Rails' `config.active_record.verbose_query_logs`, `config.active_job.verbose_enqueue_logs` and, on
Rails 8.1+, `config.action_dispatch.verbose_redirect_logs` ask for where their entries come from, so
the queries, jobs, and redirects they cover record their call site at any level, even with
`call_site_level = nil`. A new application turns all three on in development. Turn an option off
to leave its call sites out.

This reads only the stack frames up to the code that made the log call, so it is cheap enough to
leave on in production. See
[Recording where each entry was logged](config.html#recording-where-each-entry-was-logged) for its
cost, and for which formatters write it.

Rails logs the entries for its own events from Active Support's notifications, so the code that makes
their log call is Active Support's. Rails Semantic Logger records the application code behind each
one instead:

| Entry | Call site |
|-------|-----------|
| SQL query, strict loading violation | The code that ran the query |
| `Redirected to`, `Sent data`, `Sent file`, unpermitted parameters, fragment caching | The line in the action |
| `Redirected to` of a redirect declared in the routes, such as `get "/old", to: redirect("/new")` | Where the routes declare it, on Rails 8.1+ with `verbose_redirect_logs` |
| `Processing`, `Completed`, and on Rails 8.2 the CSRF warnings | The controller's action |
| `rescue_from` | Where the exception was raised |
| `Rendering`, `Rendered` | The code that called `render`, or the template that rendered a partial |
| Active Job | The code that enqueued or performed the job, or else the job's `#perform`, as for a job that a worker, or the inline or test adapter, performs from its queue |
| Action Mailer | The code that sent the mail, such as with `deliver_now`, or else, for `processed outbound mail`, the mailer's action (`Delivered mail` and `Error delivering mail` then record none, as for a mail that a job delivers) |
| An exception that a request raised | Where your code raised it |
| Action Cable `Performed`, `Failed to perform` | The channel's action |
| Action Cable `transmitted`, a subscription confirmed or rejected, `Broadcast`, `is streaming`, `stopped streaming` | The code that transmitted, broadcast or streamed, if any |
| Action Cable `Could not execute command`, `Could not process internal message`, `Error performing work` | Where your code raised the exception |

Entries with no application code behind them record no call site: `Started`, a halted filter chain,
a redirect declared in the routes without `verbose_redirect_logs` (or before Rails 8.1),
a template that Rails renders once the action has returned, the entries of Sidekiq's, Solid Queue's
and Delayed Job's own processes, and Action Cable's entries about its connections, such as `Started`,
`Registered connection` and `Unsubscribing from channel`. Code that only wraps what Rails runs, such as
an `around_action`, an Action Cable connection's `around_command`, or a worker's middleware, is not
taken for the code behind an entry that Rails logs once it has taken over from your code, as it does
to render an action's template, to perform a job from its queue, or to run a command that an Action
Cable client sent. The
application code is the first frame that the subscriber's `backtrace_cleaner` keeps,
`Rails.backtrace_cleaner` unless you assign another, such as
`RailsSemanticLogger::ActiveRecord::LogSubscriber.backtrace_cleaner`. Finding it walks the stack and
asks the cleaner about each frame, as Rails' own `verbose_query_logs` does, which measured about 150
to 200 µs per query, so an entry records it only when the call site level or one of the options
above asks for it, or for a slow query or a strict loading violation (see
[Slow queries](#slow-queries)).

As of v6 no backtrace is captured for every entry: an appender that sends one, such as
`:sentry_ruby`, captures it for the entries it sends (see
[Capturing backtraces](config.html#capturing-backtraces)). The deprecated `backtrace_level` still
captures the whole backtrace of each entry at that level and above, until v7:

~~~ruby
config.semantic_logger.backtrace_level = :info
~~~

**Warning:** capturing a backtrace for every log entry allocates many objects. It is off by default.
This feature is best used in development.

### Cleaning exception backtraces

Rails Semantic Logger cleans the backtraces of logged exceptions with `Rails.backtrace_cleaner`, as
Rails' own log does: only your application's frames are logged, relative to `Rails.root`. The
silencers and filters added in `config/initializers/backtrace_silencers.rb` apply, since they change
the same cleaner. Set the `BACKTRACE` environment variable to log full backtraces again, as with the
rest of Rails.

The text and JSON formatters use it, including the JSON sent by the HTTP, Elasticsearch HTTP, TCP,
UDP, Kafka, RabbitMQ, and CloudWatch Logs appenders. Error services, such as Sentry, still receive
the full backtrace. When none of an exception's frames is your application's, such as one raised
entirely within a gem, every frame is logged, shortened by the same cleaner as in Rails' own log,
such as `actionpack (8.1.4) lib/action_controller/metal.rb:252`.

A request for a missing route, and the other exceptions that Rails logs without a backtrace when
none of its frames is your application's (those in `ActionDispatch::ExceptionWrapper.silent_exceptions`),
is logged on one line, after the response's status, as in Rails' own log:

~~~
ActionController::Base -- 404 Not Found -- Exception: ActionController::RoutingError: No route matches [GET] "/apple-touch-icon.png"
~~~

That entry has the exception's class and message, and names the exceptions that caused it, which
Rails lists as "Caused by", but not the exception itself (`log_exception: :partial`): the `:json`
formatter writes them in its `message`, and Semantic Logger's own error service appenders, such as
`sentry_ruby`, receive a message rather than an exception. Error services hooked into Rails still receive the exception. Set `BACKTRACE` to log
these with their backtrace, or set `config.action_dispatch.log_rescued_responses = false` to leave
them out of the log.

To use another cleaner, or none, assign it in `config/application.rb`. This does not change how the
exceptions above are logged:

~~~ruby
config.semantic_logger.backtrace_cleaner = nil
~~~

See [Cleaning backtraces](config.html#cleaning-backtraces) for which formatters use it, and how to
choose for one appender.

### Redacting sensitive data

Rails filters `config.filter_parameters` only from the request parameters that it logs. Rails Semantic
Logger also has Semantic Logger redact them from every log entry: the value of each key that they
match is written as `"[FILTERED]"`, at any depth, in the payload, named tags, and context, by every
appender. That covers your own calls, such as `logger.info("Charged", card: card_params)`, and the
entries of other gems, as well as Rails' own. The filters are read once the application has
initialized, so those in `config/initializers/filter_parameter_logging.rb` apply.

Keys are matched by name, both as written and in snake_case, so `:_key` also matches an `X-Api-Key`
header, as `x_api_key`. A filter matches any key that contains it, so the default list of a new Rails
application (`:passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv,
:cvc`) also redacts keys that are not secret, such as `max_tokens`, `token_count`, `cache_key`, and
`api_key_id`, the `concurrency_key` of Solid Queue's entries, the `unpermitted_keys` of
`Unpermitted parameters`, and every `email`.

That list does not match the `Authorization` or `Cookie` header. Add them:

~~~ruby
# config/initializers/filter_parameter_logging.rb
Rails.application.config.filter_parameters += %i[authorization cookie]
~~~

What is not redacted:

* Active Job `arguments`, which are logged as JSON text. For a job that takes
  a secret, leave its arguments out of the log with `self.log_arguments = false`.
* A key that only a Proc filter matches: a Proc changes a value rather than naming a key, so it is
  left out.
* A key nested under the one a dotted filter names. A filter such as `"credit_card.code"` only
  matches a key with that whole name, not `code` inside `credit_card`. That includes the
  `"model.attribute"` filters that Rails adds for Active Record encrypted attributes.
* The message, plain tags, and exception messages: only keyed data is redacted.
* Entries logged while the application starts, before the list is complete.

To use other keys instead, assign them in `config/application.rb`, and Rails Semantic Logger keeps
them:

~~~ruby
config.semantic_logger.sensitive_keys = %i[passw secret token _key authorization cookie]
~~~

To turn redaction off:

~~~ruby
config.rails_semantic_logger.redact_filter_parameters = false
~~~

Assigning `config.semantic_logger.sensitive_keys = nil` does not turn it off, since that cannot be
told apart from never assigning it. See [Redacting sensitive data](security.html#redacting-sensitive-data)
for what `sensitive_keys` accepts, and when redaction runs.

### Add custom data to the Completed message

Add an `append_info_to_payload` method to a controller to include extra fields in its Completed
message:

~~~ruby
class ThingController < ApplicationController
  private

  def append_info_to_payload(payload)
    super
    payload[:user_id] = current_user&.id
  end
end
~~~

### Customize the Processing and Completed message text

Provide a Proc to build the Action Controller `Processing` and `Completed` messages from the message
and payload:

~~~ruby
config.rails_semantic_logger.action_message_format = ->(message, payload) do
  "#{message} - #{payload[:controller]}##{payload[:action]}"
end
~~~

### Background job loggers

By default Rails Semantic Logger replaces the Sidekiq, Solid Queue and Delayed Job loggers. To leave
them alone:

~~~ruby
config.rails_semantic_logger.replace_sidekiq_logger     = false
config.rails_semantic_logger.replace_solid_queue_logger = false
config.rails_semantic_logger.replace_delayed_job_logger = false
~~~

Sidekiq v7 and v8 are supported. Earlier Sidekiq versions were supported up to
Rails Semantic Logger v5.0.

Delayed Job's jobs and worker are logged as structured entries, with job metrics: see
[Delayed Job](#delayed-job).

#### Solid Queue queue depth

To watch whether the Solid Queue workers keep up, report how many jobs are ready to run in each
queue, and how long the oldest of them has waited, as the gauges `solid_queue.queue.depth` and
`solid_queue.queue.latency`, by `messaging.destination.name`:

~~~ruby
config.rails_semantic_logger.solid_queue_queue_depth = true
~~~

They are off by default, as they read the database each time the metrics are collected, with one
query, grouped by queue, over every job ready to run. Those are usually few, but a large backlog
makes it slower. Only Solid Queue's supervisor reads them, not its workers, and only while a metric
appender collects the metrics, `metrics` is on, and Rails Semantic Logger replaces Solid Queue's
logger (`replace_solid_queue_logger`). Every supervisor reads the same queues, so average or take the
highest of the readings of several processes, never their sum.

A queue with no ready jobs reports 0 while Solid Queue still keeps any of its jobs, such as finished
ones, or while it has had ready jobs recently. The supervisor lists the queues again every 5 minutes,
which takes longer the more jobs Solid Queue keeps, so a queue no longer used stops reporting once
Solid Queue keeps none of its jobs.

#### Sidekiq job lifecycle messages

For every Sidekiq job, Rails Semantic Logger emits a `Start #perform` and a `Completed #perform`
entry, whose duration is how long the job ran, and whose `gc_time` is the milliseconds that the
process spent in garbage collection meanwhile. A job that raised is logged at `:error`, with the
exception that the job raised, rather than the `Sidekiq::JobRetry::Handled` that Sidekiq raises in
its place when it will retry the job. A job that Sidekiq skipped, or stopped as it shut down, did not
fail: an iterable job that Sidekiq interrupted and re-queued, such as at a deploy, or a job that
Sidekiq stopped as it shut down, is logged as `Interrupted #perform`, and a job skipped for any other
reason (`Sidekiq::JobRetry::Skip`, from Sidekiq 7.3) as `Skipped #perform`, both at `:info` without
an exception, with the same duration and `gc_time`. Every entry logged while a job runs, and Sidekiq's `Job raised exception` entry, is
tagged with the job's `jid`, `class` and `queue`, and a job that Active Job runs also with its Active
Job `job_id`. Exceptions that Sidekiq reports outside a job, such as in its scheduled job poller, are
logged at `:error` through Sidekiq's logger, with Sidekiq's context as the message, or
`Sidekiq raised exception` when Sidekiq gives none.

On very high job volumes, the `Start #perform` and `Completed #perform` entries can add noise and
cost in log aggregation tools. To turn them off (the job still runs, any exceptions are still
logged, and its [metrics](#sidekiq-metrics) are still recorded):

~~~ruby
# config/initializers/sidekiq.rb
RailsSemanticLogger::Sidekiq::JobLogger.perform_messages = false
~~~

This defaults to `true`, so the messages are emitted unless you opt out. It turns off only the log
entries: the job's metrics do not depend on it.

From Sidekiq 7.3, the standard Sidekiq setting has the same effect and is also honored:

~~~ruby
Sidekiq.configure_server do |config|
  config[:skip_default_job_logging] = true
end
~~~

#### Sidekiq metrics

Once a [metric appender](metrics.html) is added, while Rails Semantic Logger replaces Sidekiq's
logger, each Sidekiq job records two histograms, in seconds, named after the OpenTelemetry
conventions:

| Metric | What it measures | Dimensions |
|--------|------------------|------------|
| `sidekiq.queue.duration` | How long the job waited in its queue, from when it was enqueued until it started. No OpenTelemetry convention covers it, so it is named after Sidekiq. | `messaging.system.name` (`sidekiq`), `messaging.destination.name` (the queue) |
| `messaging.process.duration` | How long the job ran. | The same, plus `messaging.operation.name` (`process`), `sidekiq.job.class`, and `error.type`, the exception class, when the job raised. A job that Sidekiq skips (`Sidekiq::JobRetry::Skip`), such as an iterable job that Sidekiq interrupts between iterations and re-queues at a deploy, has no `error.type`, as Sidekiq::Metrics does not count it as failed from Sidekiq 7.3. A job that Sidekiq stops as it shuts down has the `error.type` `Sidekiq::Shutdown`, as Sidekiq counts it as failed |

A job enqueued by a host whose clock is ahead records a queue duration of zero, and a job whose
`enqueued_at` is not a number records none. `enqueued_at` is read as seconds or milliseconds since the
epoch by its size, whatever its type, as Sidekiq 7 writes seconds and Sidekiq 8 milliseconds. `config.rails_semantic_logger.metrics = false` turns them off, with the
other [Rails metrics](rails-metrics.html).

#### Sidekiq queue depth

To report how many jobs wait in each Sidekiq queue, and how long the oldest of them has waited, set
this in `config/application.rb` or `config/environments/*.rb`, for the gauges `sidekiq.queue.depth`
and `sidekiq.queue.latency`, by `messaging.destination.name`:

~~~ruby
config.rails_semantic_logger.sidekiq_queue_depth = true
~~~

They are off by default, as they read Redis each time the metrics are collected, with two commands
for each queue, through Sidekiq's API. Every Sidekiq server process reads them, as Sidekiq has no
supervisor to read them once for all, but no web process does, and only while a metric appender
collects the metrics, `metrics` is on, and Rails Semantic Logger replaces Sidekiq's logger. Every
process reads the same queues, so take the highest of the readings of several processes, never their
sum. Each queue that Sidekiq lists reports, 0 when it is empty.

#### Sidekiq job logging context

Every log entry emitted while a job runs is tagged with the job's `jid`, class, and queue, plus its
`bid` (batch id) and `tags` when present. On Sidekiq 8, the standard `logged_job_attributes` setting
is honored, so additional job attributes can be added to the logging context:

~~~ruby
Sidekiq.configure_server do |config|
  config[:logged_job_attributes] = %w[bid tags priority]
end
~~~

#### Testing Sidekiq jobs and middleware

Use the [test helpers](testing.html) (`capture_semantic_logger_events` in RSpec,
`semantic_logger_events` in Minitest) to capture the log events from jobs and server middleware. This
relies on `replace_sidekiq_logger` being on (the default): with it off, jobs and middleware log
through a plain `Sidekiq::Logger`, which the helpers do not capture.

Two things differ from a running Sidekiq server:

- Sidekiq's testing modes (`inline!`, and `fake!` with `drain` or `perform_one`) run only the
  middleware added to `Sidekiq::Testing.server_middleware`, not the chain from
  `Sidekiq.configure_server`. Add the middleware under test there.
- The job logger does not run, so there are no `Start #perform` or `Completed #perform` entries, and
  no `jid`, class, or queue named tags. Named tags added by your own middleware are still present.

Capture every event rather than one class's. Middleware that includes `Sidekiq::ServerMiddleware`
logs through Sidekiq's configured logger, which a capture scoped to a class, such as
`capture_semantic_logger_events(Sidekiq)`, does not reach.

The example below turns on Sidekiq's testing modes with `Sidekiq.testing!(:fake)`, available from
Sidekiq 8.1.1. On earlier versions use `require "sidekiq/testing"` instead.

~~~ruby
# spec/rails_helper.rb
Sidekiq.testing!(:fake)

# app/sidekiq/tenant_logging_middleware.rb
class TenantLoggingMiddleware
  include Sidekiq::ServerMiddleware

  def call(_job_instance, job, _queue, &block)
    SemanticLogger.tagged(tenant: job["tenant"], &block)
  end
end

# app/sidekiq/report_job.rb
class ReportJob
  include Sidekiq::Job

  def perform
    logger.info("Building report")
  end
end

# spec/sidekiq/tenant_logging_middleware_spec.rb
RSpec.describe TenantLoggingMiddleware do
  around { |example| Sidekiq::Testing.inline! { example.run } }
  before { Sidekiq::Testing.server_middleware { |chain| chain.add TenantLoggingMiddleware } }
  after  { Sidekiq::Testing.server_middleware { |chain| chain.remove TenantLoggingMiddleware } }

  it "tags the job's log entries with the tenant" do
    events = capture_semantic_logger_events { ReportJob.set(tenant: "acme").perform_async }
    event  = events.find { |e| e.name == "ReportJob" }

    expect(event).to be_a_semantic_logger_event(message: "Building report")
    expect(event.named_tags).to include(tenant: "acme")
  end
end
~~~

The last line checks only the `tenant` tag, so the test still passes when other named tags are
active.

#### Delayed Job

When Delayed Job is loaded, Rails Semantic Logger gives it a logger named `Delayed::Worker`, adds a
plugin to `Delayed::Worker.plugins`, and replaces the text that the worker logs, such as
`Job ReportJob (id=42) (queue=default) COMPLETED after 0.1234`, with structured entries:

| Entry | Level | Instead of | Payload |
|-------|-------|------------|---------|
| `Start #perform` | the worker's `default_log_level` (`:info`) | `RUNNING` | |
| `Completed #perform` | the worker's `default_log_level` | `COMPLETED after <seconds>` | `gc_time` |
| `Completed #perform` | `:error` | `FAILED (<n> prior attempts) with <class>: <message>` | `attempts`, `gc_time`, and the exception |
| `Failed permanently` | `:error` | `FAILED permanently because of <n> consecutive failures`, `FAILED permanently with <class>: <message>` | `attempts` |
| `Error when running failure callback` | `:error` | `Error when running failure callback: <message>`, then the backtrace | `worker`, and the exception |
| `Error while reserving job` | the worker's `default_log_level` | `Error while reserving job: <message>` | `worker`, and the exception |
| `Jobs processed` | the worker's `default_log_level` | `<n> jobs processed at <rate> j/s, <m> failed` | `worker`, `processed_jobs`, `failed_jobs` |

`Completed #perform` has the time the job ran as its `duration`, which includes rescheduling or
failing the job when it failed, and as its `gc_time` the milliseconds that the process spent in
garbage collection meanwhile, and `Jobs processed` the time the batch took. `attempts` is how many
times the job has failed, as Delayed Job counts them. A job whose payload cannot be loaded fails at
once, with a `Delayed::DeserializationError`.

Every entry logged while a job runs, the job's own included, has the named tags `job_class`, `job_id`
and `queue` (when the job has one), the names that Active Job uses, so the Logs dashboard's job and
job id filters find them. `job_class` is the job's class, or for a method run with `delay`, its class
and method, such as `User#send_welcome` or `UserMailer.welcome`. For a job that Active Job runs on
Delayed Job, `job_class` and `job_id` are those of the Active Job job, which Active Job's own entries
inside it have too, and the named tag `provider_job_id` is the Delayed Job id, so either id finds
every entry of the job. A Delayed Job id is tagged as a String, as Active Job's and Sidekiq's ids
are, so that `job_id` and `provider_job_id` hold one type in every entry.

The worker's other messages, such as `Starting job worker`, keep their text, without the timestamp
and the worker's name that Delayed Job writes into it: the name is in the payload, as `worker`. They
go to the worker's logger only. A worker that prints to stdout, as `rake jobs:work` does unless
`QUIET` is set, adds the [server appenders](#step-3-log-to-the-screen-only-while-serving) as it
starts, in place of printing each message, so its entries go to the screen, or, when the application
declares its own appenders, to its `add_server` appenders. A worker that runs jobs without starting,
such as one that calls `work_off` from a script, no longer prints its messages to stdout, even when it
is not quiet.

Only a job that a worker runs is logged: one that Delayed Job runs at once, while
`Delayed::Worker.delay_jobs` is false, is not, as Delayed Job does not log it either.

Each job also records two histograms, in seconds, once a [metric appender](metrics.html) is added:

| Metric | What it measures | Dimensions |
|--------|------------------|------------|
| `delayed_job.queue.duration` | How long the job waited, from when it was due (its `run_at`: when it was enqueued, or the time it was scheduled or rescheduled for) until a worker started it. No OpenTelemetry convention covers it, so it is named after Delayed Job. | `messaging.system.name` (`delayed_job`), `messaging.destination.name` (the queue, when the job has one) |
| `messaging.process.duration` | How long the job ran, including rescheduling or failing it when it failed. | The same, plus `messaging.operation.name` (`process`), `delayed_job.job.class`, and `error.type`, the exception class, when the job failed |

A job due later than now, by a clock that is ahead, records a wait of zero.
`config.rails_semantic_logger.metrics = false` turns them off, with the other
[Rails metrics](rails-metrics.html).

To leave Delayed Job's logger and its text as Delayed Job has them, without these entries and job
metrics:

~~~ruby
config.rails_semantic_logger.replace_delayed_job_logger = false
~~~

### Custom controller base class

If your application uses a controller base class other than `ActionController::Base` or
`ActionController::API`, Rails Semantic Logger falls back to the `ActionController::Base` logger, so
those entries are named `ActionController::Base`. To give them the correct class name, include the
mixin in your base class:

~~~ruby
include SemanticLogger::Loggable
~~~

If the base class lives in a third-party gem, do it from an initializer:

~~~ruby
CustomControllerBase.include(SemanticLogger::Loggable)
~~~

---

## Metrics

Rails Semantic Logger records metrics for requests, database queries, transactions and MongoDB
commands, jobs and queues, views, mailers, file storage, Action Cable, Puma's thread pool (with its
plugin), and the cache, whatever is logged, under OpenTelemetry's names where they have one. They are sent once a metric appender is
added. See [Rails Metrics](rails-metrics.html) for every metric and its dimensions, and
[Rails Observability](rails-observability.html) to see them on dashboards in development.

---

## Operational notes

### Process forking

If you use a forking server (Puma, Unicorn) or fork worker processes, see
[Process Forking](operations.html#process-forking). Semantic Logger reopens its appenders automatically after a fork,
so the manual `after_fork { SemanticLogger.reopen }` hook is usually no longer needed.

### Drop messages instead of blocking

By default, if log messages arrive faster than the appenders can write them, calls to `logger.info`
wait once the in-memory queue is full, so requests, jobs, and shutdown hooks that log can stall behind
a slow destination. When staying responsive matters more than keeping every message, have them dropped
instead, in `config/application.rb` or `config/environments/production.rb`:

~~~ruby
config.semantic_logger.non_blocking = true
~~~

See
[Drop messages instead of blocking](operations.html#drop-messages-instead-of-blocking) for how it
relates to the per-appender `non_blocking:` option and how dropped messages are reported.

### Log rotation

Because the log file is held open between writes, rotate it with a **copy-truncate** strategy rather
than deleting and recreating the file. Example `logrotate` configuration for Linux:

~~~
/var/www/my_app/shared/log/*.log {
  daily
  missingok
  copytruncate
  rotate 14
  compress
  delaycompress
  notifempty
}
~~~

### Loggers that are replaced automatically

Rails Semantic Logger gives Rails and its components a Semantic Logger logger each: `Rails.logger`,
and the loggers of Active Record, Action Controller, Action View, Action Mailer, Active Job,
Active Storage, and Active Support's cache store, each named after its component, such as
`ActiveRecord::Base`, or `ActiveStorage` for Active Storage. An application that sets
`config.active_storage.logger` must give it a Semantic Logger logger, such as
`SemanticLogger["Storage"]`. It also replaces the loggers of these libraries when present:

- Action Cable
- Bugsnag
- Delayed Job (unless `replace_delayed_job_logger = false`; see [Delayed Job](#delayed-job))
- IOStreams
- Mongo
- Mongoid
- Moped
- Resque
- Sidekiq (unless `replace_sidekiq_logger = false`)
- Solid Queue (unless `replace_solid_queue_logger = false`)

Each of these loggers is the one through which its component or library logs. The
[metrics](rails-metrics.html) of Active Record, Action Controller, Action View, Action Mailer, Action
Cable, Active Job, Active Storage, the cache store, Sidekiq, Solid Queue, Delayed Job, and the MongoDB
driver (`Mongo`, or `Mongoid` with Mongoid 8 or 9) are recorded through it too. Action
Controller logs each controller's entries through that controller's own logger, named after it, such
as `ArticlesController`, and only its metrics through `ActionController::Base`'s. A redirect declared
in the routes, which no controller serves, is logged through `ActionController::Base`'s logger, as
Rails 8.2 logs it, and so is an exception that a request raised, which Rails logs from its
middleware, so that logger's level applies to those entries too.

Do not replace one of these loggers yourself, with a Ruby `Logger`, another logger that is not a
Semantic Logger one, or `nil`, such as with `config.solid_queue.logger = Logger.new($stdout)`: that
is not supported, and can break its log entries and its metrics.

To log less from a component or library, set the level of its logger instead, such as in
`config/initializers/logging.rb`:

~~~ruby
# No SQL queries, which are logged at :debug. Set as Active Record loads, rather than loading it early.
ActiveSupport.on_load(:active_record) { logger.level = :info }

SolidQueue.logger.level = :warn
~~~

Active Storage assigns `ActiveStorage.logger` from `config.active_storage.logger` in an
`after_initialize` block of its own, which runs after those of `config/application.rb` and the
environment files: in a file under `config/initializers`, or in one of those blocks,
`ActiveStorage.logger` is still `nil`. Rails Semantic Logger sets `config.active_storage.logger`
before the files in `config/initializers` run, so set the level of that logger, such as in
`config/initializers/logging.rb`:

~~~ruby
# No uploads, downloads or deletes of Active Storage files, which are logged at :info.
Rails.application.config.active_storage.logger.level = :warn
~~~

For a controller, set the level of its own logger, in the controller:

~~~ruby
class ArticlesController < ApplicationController
  logger.level = :warn
end
~~~

Rails logs a line for each cache operation, such as `Cache read: <key>`, through the cache store's
logger, which logs them at `:trace` rather than `:debug`, so that they do not appear at the usual
`:debug`. To see them, set its level in a file under `config/initializers`, which Rails loads once
Rails Semantic Logger has given the cache store its logger:

~~~ruby
ActiveSupport::Cache::Store.logger.level = :trace if Rails.env.development?
~~~

These lines show each cache key as it is: `config.filter_parameters` does not redact them. The errors
that a cache store swallows, such as a lost connection to Redis or Memcached, are logged at
`:error`.

A logger's level applies to its log entries only: its metrics are recorded whatever it logs. To
record no Rails metrics, set `config.rails_semantic_logger.metrics = false`.

---

## Upgrading

Upgrading from an earlier version of Rails Semantic Logger, such as v5 to v6, or from v4? See
[Upgrading Rails](rails-upgrading.html).
