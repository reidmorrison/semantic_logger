---
layout: default
title: Rails
description: >-
  Using Semantic Logger in Rails through the rails_semantic_logger gem:
  configuring appenders, finding slow and N+1 queries in production,
  tuning what Rails logs, metrics, common recipes, and upgrading.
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
  [Strict loading violations](#strict-loading-violations) and [Metrics](#metrics).
* **Where each entry came from.** In development, each entry records the file, line, and method of
  the code behind it, such as `orders_controller.rb:12 OrdersController#create`. For Rails' own
  events, such as a query, a redirect, a render, or a job, that is the application code behind them,
  not Active Support's frame. Elsewhere, slow queries and strict loading violations always record it.
  See [Source file name, line number, and method](#source-file-name-line-number-and-method).
* **One structured line per request.** The several lines Rails logs for a request become a single
  "Completed" entry, whose fields (controller, action, status, durations, query counts, and so on)
  stay searchable.
* **Metrics without extra instrumentation.** Requests, queries, views, jobs, mailers, and the cache
  are measured under OpenTelemetry's names, whatever is logged, and sent once a metric appender, such
  as OTLP, is added. See [Metrics](#metrics).
* **No secrets in the logs.** The keys in `config.filter_parameters`, such as `password` and
  `token`, are redacted from every entry, not only from the request parameters. See
  [Redacting sensitive data](#redacting-sensitive-data).
* **Background jobs too.** Active Job, Sidekiq, and Solid Queue log structured entries, with their
  own metrics. See [Background job loggers](#background-job-loggers).
* **Logs anywhere.** The standard Rails log file, standard out as JSON for a container platform, a
  centralized log service, OpenTelemetry, or several of these at once. See
  [Configuring where logs go](#configuring-where-logs-go-the-appenders-block).

> **New in v6:** [slow query logging](#slow-queries), [strict loading violations](#strict-loading-violations)
> at `:warn` with where they happened, the queries each action sends to the database, and
> [metrics](#metrics) under OpenTelemetry's names, recorded whatever is logged. Rails'
> `verbose_query_logs`, `verbose_enqueue_logs`, and `verbose_redirect_logs` record where each entry
> came from at any level. `bin/rails generate rails_semantic_logger:observability` adds a local
> OpenTelemetry Collector, ClickHouse, and Grafana with dashboards (see
> [ClickHouse](clickhouse.html)). Upgrading? See [Upgrading to v6](#upgrading-to-v6), and run
> `bin/rails generate rails_semantic_logger:install` on Rails Semantic Logger 5.4 first, to convert
> the application off the options removed in v6.

This page is a step-by-step guide that assumes no prior knowledge of either gem. Work through it
top to bottom: each section builds on the previous one. For the underlying logging API (logging
methods, tags, metrics, and so on) see the [Programmer's Guide](api.html), and for the full catalog
of log destinations see [Appenders](appenders.html).

> **Upgrading from v4?** The way appenders (log destinations) are configured changed in v5. Jump to
> [Migrating from v4 to v5](#migrating-from-v4-to-v5), then come back here.

### Requirements

Rails Semantic Logger v6 requires **Ruby 3.2 or later**, **Rails 7.2 or later**, and Semantic Logger v6. For the exact
list of tested Ruby and Rails versions, see the
[CI workflow](https://github.com/reidmorrison/rails_semantic_logger/blob/main/.github/workflows/ci.yml).

### Installation

> This guide describes Rails Semantic Logger v6, which is not released yet. The lines below install
> v5, which requires Semantic Logger v5: see
> [its guide](https://github.com/reidmorrison/semantic_logger/blob/v5.4.0/docs/rails.md).

Add the following lines to your `Gemfile`:

~~~ruby
gem "rails_semantic_logger"
gem "amazing_print" # optional
~~~

`amazing_print` is optional but recommended: it produces colorized, readable output of the
structured data (the Hash payload) in development.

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
* Colorizes that output when Rails colorized logging is enabled (the default in development).
* Logs to **standard out** when you run `rails server`, so you see requests in your terminal.
* Logs to **standard error** when you run `rails console`, so log lines do not get mixed up with
  the return values of the commands you type.
* Replaces the multi-line Rails request log with a single structured "Completed" line.
* Redacts the keys in `config.filter_parameters`, such as `password` and `token`, from every log
  entry, not only from the request parameters. See [Redacting sensitive data](#redacting-sensitive-data).
* In development, records the file, line number, and method of the code behind each entry, such as
  `orders_controller.rb:12 OrdersController#create`. See
  [Source file name, line number, and method](#source-file-name-line-number-and-method).

Standard Rails log output for a single page request:

![Rails Default](images/rails_default.png)

The same request after adding the `rails_semantic_logger` gem:

![Rails Single Line](images/rails_single_line.png)

The rest of this page shows how to change **where** logs go and **how** they are formatted (the
appenders block), and then how to fine-tune **what** Rails logs.

Configuration goes in `config/application.rb` (for all environments) or in an environment file under
`config/environments/` (for one environment).

Use those two places, not `config/initializers/*`. Rails builds the logger **before** it loads
initializers, so the appenders block and the `semantic`, `replace_sidekiq_logger`, and
`replace_solid_queue_logger` options have no effect from an initializer; Rails Semantic Logger
prints a warning when it detects this. The output-tuning options consumed later in boot (`started`,
`processing`, `rendered`, `quiet_assets`, `action_message_format`, `redact_filter_parameters`) do
still work from an initializer, but not once the application has finished booting.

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
| `add_server` | Only when serving requests: `rails server` (see the note under [Step 3](#step-3-log-to-the-screen-only-while-serving)) and Sidekiq in server mode | `$stdout` |
| `add_console` | Only inside a `rails console` session | `$stderr` |

The arguments to all three are exactly the arguments to `SemanticLogger.add_appender` (covered in
detail in [the next section](#appender-options-and-destinations)), so anything Semantic Logger can
log to, any of these can declare. One default of note: since `add_server` and `add_console` are
screen appenders, their `formatter:` defaults to `:color` when not specified; `add` uses the
Semantic Logger default of plain text.

> **Important:** As soon as you declare **any** appender in this block, Rails Semantic Logger stops
> adding **all** of its automatic appenders: the default `log/<env>.log` file, the standard-out
> logger it normally adds under `rails server`, and the standard-error logger it normally adds in
> `rails console`. The block becomes the single source of truth for every destination. So declare
> what you want: `add` for an always-on destination (such as the file log), `add_server` for screen
> output while serving, and `add_console` for the Rails console. The
> [install generator](#the-deprecated-appender-options-are-removed) writes the block that
> reproduces the automatic appenders, for you to change.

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
requests (under `rails server` or Sidekiq in server mode), and never during rake tasks, runners, or
generators. It defaults to `$stdout`:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: :json)
  appenders.add_server(formatter: :color) # → $stdout, only when serving
end
~~~

> **Note:** Under `rails server`, the appender is created when Rails itself would log to standard
> out: in development, when not daemonized. To get it in another environment, pass
> `--log-to-stdout` to `rails server`. App servers started directly (bare `puma`, `rackup`, and so
> on) need a one-line boot hook; see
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
| `level` | Only write entries at this level or higher to this appender; for what it defaults to, and how it works with each logger's own level, which Rails Semantic Logger sets from `config.log_level`, see [Per-appender settings](config.html#per-appender-settings). |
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
| Text or JSON file | `file_name:` | A path under `log/`. |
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

Custom formatter. Create `app/lib/my_formatter.rb`:

~~~ruby
# A custom colorized formatter
class MyFormatter < SemanticLogger::Formatters::Color
  # Return the complete log level name in uppercase
  def level
    "#{color}#{log.level.upcase}#{color_map.clear}"
  end
end
~~~

Then use it:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log", formatter: MyFormatter.new)
end
~~~

See [SemanticLogger::Formatters::Color](https://github.com/reidmorrison/semantic_logger/blob/main/lib/semantic_logger/formatters/color.rb)
for the methods you can override, and [Custom formatters](config.html#custom-formatters) for more on formatters.

#### Amazing Print options for the color formatter

The color formatter renders the payload Hash with Amazing Print. To pass options to it, give the
`:color` formatter a Hash:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(
    file_name: "log/#{Rails.env}.log",
    formatter: {color: {ap: {multiline: false}}}
  )
end
~~~

See the [Amazing Print documentation](https://github.com/amazing-print/amazing_print) for the
available options (or set defaults in a `~/.aprc` file). This has no effect if Amazing Print is not
installed.

---

## Common recipes

### Development

Color to both the log file and the screen:

~~~ruby
# config/environments/development.rb
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/development.log", formatter: :color)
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
config.log_level = ENV["LOG_LEVEL"] || :info

if ENV["LOG_TO_CONSOLE"] || ENV["KUBERNETES_SERVICE_HOST"]
  config.rails_semantic_logger.appenders do |appenders|
    appenders.add(io: $stdout, formatter: :json)
  end
end
~~~

Outside the cluster the block is skipped, so the default `log/<env>.log` file and the usual screen
loggers apply; inside the cluster JSON to stdout becomes the only destination.

On Heroku, also allow the log level to be set from the environment:

~~~ruby
config.log_level = ENV["LOG_LEVEL"].presence&.downcase&.to_sym || :info
~~~

`heroku config:set LOG_LEVEL=debug`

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
log-to-stdout rule: development and not daemonized, or the `--log-to-stdout` flag) and under Sidekiq
in server mode, because those have a definitive startup hook. App servers started **directly** (bare `puma`,
`rackup`, Passenger, Unicorn) have no such first-party hook, and Rails Semantic Logger deliberately
does **not** guess (a detection that only sometimes works is worse than none).

If you start your app with one of those servers and want your `add_server` appenders created, call
the helper from that server's own boot hook. For example, in `config/puma.rb`:

~~~ruby
on_booted { RailsSemanticLogger.add_server_appenders }
~~~

Alternatively, if you simply want a destination created in every context, declare it with `add`
instead of `add_server`.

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
2026-11-28 10:14:03.118245 W [8462:puma srv tp 001 order.rb:42 Order.recent] (612.4ms) ActiveRecord::Base -- Order Load -- {sql: "SELECT ...", binds: {status: "open"}, allocations: 1842}
~~~

To log them at another level, `:info`, `:error`, or `:fatal`:

~~~ruby
config.rails_semantic_logger.slow_query_log_level = :info
~~~

Only a slow query looks for where it ran. Its entry carries the query's SQL, as at `:debug`. Bind
values are filtered by `config.filter_parameters`, as Active Record filters them, but values written
into the SQL itself, such as `where("email = 'user@example.com'")`, are not: pass values as binds,
such as `where(email: email)`, in code whose queries may be slow.

To log every query in production for a while, give Active Record's logger its own level, which
leaves the rest of the application at its level:

~~~ruby
ActiveRecord::Base.logger.level = :debug
~~~

### Strict loading violations

With `config.active_record.action_on_strict_loading_violation = :log`, Active Record reports a lazy
load of an association that is marked for strict loading, such as an N+1 query, instead of raising.
Rails Semantic Logger logs each violation at `:warn`, where Rails logs it at `:debug`, with where it
happened, so that it is seen in production, and counts it as
`rails.active_record.strict_loading_violations` (see [Metrics](#metrics)).

### Re-enable Started, Processing, and Rendered messages

By default these messages are logged at `:debug` so they do not appear in production. To show them:

~~~ruby
config.rails_semantic_logger.started    = true # Rack "Started" line
config.rails_semantic_logger.processing = true # Controller "Processing" line
config.rails_semantic_logger.rendered   = true # Action View render lines
~~~

![Semantic](images/rails_semantic.png)

### Keep Rails' original wording

By default Action Controller and Active Record messages are converted to structured data:

~~~
Rack -- Started -- { :ip => "127.0.0.1", :method => "GET", :path => "/users" }
UserController -- Completed #index -- { :action => "index", :db_runtime => 54.64, :format => "HTML", :method => "GET", :path => "/users", :status => 200, :status_message => "OK", :view_runtime => 709.88 }
~~~

To keep Rails' original text messages (with Semantic Logger formatting) instead:

~~~ruby
config.rails_semantic_logger.semantic   = false
config.rails_semantic_logger.started    = true
config.rails_semantic_logger.processing = true
config.rails_semantic_logger.rendered   = true
~~~

![Semantic Disabled](images/rails_semantic_false.png)

### Quiet asset logging

Rails logs asset requests at the debug level, which can clutter development logs:

~~~
Rack -- Started -- {:ip => "127.0.0.1", :method => "GET", :path => "/assets/application.css"}
~~~

To silence them:

~~~ruby
config.rails_semantic_logger.quiet_assets = true
~~~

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
level, in every environment.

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
| `Processing`, `Completed`, CSRF warnings | The controller's action |
| `rescue_from` | Where the exception was raised |
| `Rendering`, `Rendered` | The code that called `render`, or the template that rendered a partial |
| Active Job | The code that enqueued or performed the job, or else the job's `#perform`, as for a job that a worker, or the inline or test adapter, performs from its queue |
| Action Mailer | The code that delivered the mail, or else the mailer's action |
| An exception that a request raised | Where your code raised it |

Entries with no application code behind them record no call site: `Started`, a halted filter chain,
a template that Rails renders once the action has returned, and the entries of Sidekiq's and Solid
Queue's own processes. Code that only wraps what Rails runs, such as an `around_action` or a
worker's middleware, is not taken for the code behind an entry that Rails logs once it has taken over
from your code, as it does to render an action's template, or to perform a job from its queue. The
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

![with_source](images/rails_with_backtrace.png)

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
Rails -- 404 Not Found -- Exception: ActionController::RoutingError: No route matches [GET] "/apple-touch-icon.png"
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
`api_key_id`, the `concurrency_key` of Solid Queue's entries, and every `email`.

That list does not match the `Authorization` or `Cookie` header. Add them:

~~~ruby
# config/initializers/filter_parameter_logging.rb
Rails.application.config.filter_parameters += %i[authorization cookie]
~~~

What is not redacted:

* Active Job `arguments` and Action Mailer `args`, which are logged as JSON text. For a job that takes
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

### Customize the Completed message text

Provide a Proc to build the Action Controller message from the message and payload:

~~~ruby
config.rails_semantic_logger.action_message_format = ->(message, payload) do
  "#{message} - #{payload[:controller]}##{payload[:action]}"
end
~~~

### Background job loggers

By default Rails Semantic Logger replaces the Sidekiq and SolidQueue loggers. To leave them alone:

~~~ruby
config.rails_semantic_logger.replace_sidekiq_logger     = false
config.rails_semantic_logger.replace_solid_queue_logger = false
~~~

Sidekiq v7 and v8 are supported. Earlier Sidekiq versions were supported up to
Rails Semantic Logger v5.0.

#### Sidekiq job lifecycle messages

For every Sidekiq job, Rails Semantic Logger emits a `Start #perform` and a `Completed #perform`
entry. On very high job volumes these can add noise and cost in log aggregation tools. To turn them
off (the job still runs, any exceptions are still logged, and its
[metrics](#sidekiq-metrics) are still recorded):

~~~ruby
# config/initializers/sidekiq.rb
RailsSemanticLogger::Sidekiq::JobLogger.perform_messages = false
~~~

This defaults to `true`, so the messages are emitted unless you opt out. It turns off only the log
entries: the job's metrics do not depend on it.

On Sidekiq 8, the standard Sidekiq setting has the same effect and is also honored:

~~~ruby
Sidekiq.configure_server do |config|
  config[:skip_default_job_logging] = true
end
~~~

#### Sidekiq metrics

Once a [metric appender](metrics.html) is added, each Sidekiq job records two histograms, in
seconds, named after the OpenTelemetry conventions:

| Metric | What it measures | Dimensions |
|--------|------------------|------------|
| `sidekiq.queue.duration` | How long the job waited in its queue, from when it was enqueued until it started. No OpenTelemetry convention covers it, so it is named after Sidekiq. | `messaging.system.name` (`sidekiq`), `messaging.destination.name` (the queue) |
| `messaging.process.duration` | How long the job ran. | The same, plus `messaging.operation.name` (`process`), `sidekiq.job.class`, and `error.type`, the exception class, when the job raised. An iterable job that Sidekiq interrupts between iterations and re-queues, such as at a deploy, has no `error.type` |

A job enqueued by a host whose clock is ahead records a queue duration of zero, and a job without an
`enqueued_at` records none. `config.rails_semantic_logger.metrics = false` turns them off, with the
other [Rails metrics](#metrics).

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

Rails Semantic Logger records metrics for requests, database queries, jobs, views, mailers, and the
cache, whatever is logged. They are named after the
[OpenTelemetry semantic conventions](https://opentelemetry.io/docs/specs/semconv/) where one
exists, so dashboards built for those conventions work unchanged, and under the system that owns
the event otherwise. Each duration histogram is in seconds, and
`rails.action_controller.process_action.queries` counts queries.

Nothing is sent until a [metric appender](metrics.html) is added, such as OTLP to a local
OpenTelemetry Collector; until then a metric costs about 40 ns:

~~~ruby
config.rails_semantic_logger.appenders do |appenders|
  appenders.add(file_name: "log/#{Rails.env}.log")
  appenders.add(metric: :otlp)
end
~~~

To record none of them, Sidekiq's included, set this in `config/application.rb` or
`config/environments/*.rb`:

~~~ruby
config.rails_semantic_logger.metrics = false
~~~

| Metric | Kind | What it measures | Dimensions |
|--------|------|------------------|------------|
| `http.server.request.duration` | histogram | Each request, from the first middleware until its body is closed | `http.request.method`, `url.scheme`, `http.route` (`/articles/:id`), `http.response.status_code`, `error.type` |
| `rack.request.queue.duration` | histogram | How long each request waited between the proxy and the application; see [Request queue time](#request-queue-time) | |
| `rails.action_controller.process_action.duration` | histogram | The controller action, without the middleware | `code.function.name` (`ArticlesController#show`), `http.response.status_code`, `error.type` |
| `rails.action_controller.redirects` | counter | Redirects | `code.function.name`, `http.response.status_code` |
| `rails.action_controller.halted_callbacks` | counter | Filter chains halted by a callback | `rails.action_controller.filter` |
| `rails.action_controller.rescued_exceptions` | counter | Exceptions handled by `rescue_from` (Rails 8.1+) | `error.type` |
| `rails.action_controller.unsafe_redirects` | counter | Open and path relative redirects reported with `:notify` (Rails 8.1+) | `rails.action_controller.redirect.kind` |
| `rails.action_controller.csrf_events` | counter | CSRF checks that failed or fell back (Rails 8.2+) | `rails.action_controller.csrf.reason` |
| `rails.action_controller.send_file.duration`, `send_data.duration`, `fragment_cache.duration` | histogram | Sending files and data, and fragment caching | `rails.cache.operation.name` (fragment cache) |
| `rails.action_view.render.duration` | histogram | Each template, partial, layout, and collection rendered | `rails.action_view.render.kind`, `rails.action_view.template` (`articles/show.html.erb`) |
| `rails.action_controller.process_action.queries` | histogram | The queries an action sent to the database before it returned: all but schema and transaction statements, and those served from the query cache. A high count points to an N+1 query | `code.function.name` |
| `db.client.operation.duration` | histogram | Each query sent to the database (not cached, schema, or explain queries) | `db.system.name`, `db.namespace`, `db.query.summary` (`Article Load`), `error.type` |
| `db.client.connection.count` | up-down counter | The open connections of each pool. A dead connection, which a thread checked out and never returned before it ended, is `used` until Rails reclaims it | `db.client.connection.pool.name` (`primary`), `db.client.connection.state` (`used` or `idle`) |
| `db.client.connection.limit` | up-down counter | The most connections each pool allows. None for a pool without a limit (Rails 8.1+) | `db.client.connection.pool.name` |
| `db.client.connection.pending_requests` | up-down counter | The threads waiting for a connection from each pool | `db.client.connection.pool.name` |
| `rails.active_record.strict_loading_violations` | counter | Strict loading violations, with `action_on_strict_loading_violation = :log` | `rails.active_record.model` (`Article`), `rails.active_record.association` (`comments`) |
| `messaging.client.sent.messages` | counter | Attempts to enqueue a job, including those that failed; see [Jobs enqueued](#jobs-enqueued) | `messaging.system.name` (`active_job`), `messaging.destination.name` (the queue), `active_job.job.class`, `messaging.operation.name` (`enqueue`, `enqueue_at`, `enqueue_all`), `error.type` |
| `messaging.client.operation.duration` | histogram | Enqueuing, one job or several | `messaging.system.name` (`active_job`), `messaging.operation.name` (`enqueue`, `enqueue_at`, `enqueue_all`), `messaging.operation.type` (`send`), `active_job.adapter.name`, `error.type`, and except for `enqueue_all`, `messaging.destination.name` and `active_job.job.class` |
| `messaging.process.duration` | histogram | Each job performed | `messaging.system.name` (`active_job` or `sidekiq`), `messaging.destination.name` (the queue), `messaging.operation.name` (`process`), `active_job.job.class` or `sidekiq.job.class`, by the system, `error.type` |
| `active_job.queue.duration` | histogram | How long a job waited in its queue from when it was due | `messaging.system.name`, `messaging.destination.name`, `active_job.job.class` |
| `active_job.retries`, `exhausted_retries`, `discards`, `interrupts`, `resumes` | counter | Retries, given-up retries, discards, and continuation interrupts and resumes | `messaging.system.name`, `messaging.destination.name`, `active_job.job.class`, and for the first three `error.type` |
| `active_job.step.duration` | histogram | Each continuation step (Rails 8.1+) | `messaging.system.name`, `messaging.destination.name`, `active_job.job.class`, `active_job.step.name`, `active_job.step.interrupted`, `error.type` |
| `rails.action_mailer.delivery.duration`, `process.duration` | histogram | Delivering and building a mail | `rails.action_mailer.mailer` or `code.function.name`, `error.type` |
| `rails.cache.operation.duration` | histogram | Each cache operation | `rails.cache.operation.name`, `rails.cache.store`, `rails.cache.hit` |
| `solid_queue.operation.duration` | histogram | Each Solid Queue operation | `solid_queue.operation.name`, `error.type` |

Sidekiq's own metrics are described in [Sidekiq metrics](#sidekiq-metrics). A job that Active Job
runs on Sidekiq is recorded by both, under `messaging.system.name` `active_job` and `sidekiq`: sum
one system or the other, never both.

`error.type` is set only when the operation did not complete as usual. It is the exception's class, or
for a request without one, the status code of a 5xx response. These are its other values:

- `failed` and `partial`, when `perform_all_later` enqueued none or only some of its jobs, without
  raising. A job that it did not enqueue is also counted as `failed` when nothing says why.
- `aborted`, when a callback halted a job. A job halted as it was enqueued is timed, with `aborted`,
  but not counted as sent.
- `enqueue_error`, when Solid Queue could not enqueue a recurring task.
- `_OTHER`, when the exception's class has no name.

Every dimension has a small, fixed set of values, so no id, path, or
SQL text becomes a series, as long as the application's own names keep to that too (see
[Query summaries](#query-summaries)).

### Request queue time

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

The time is the seconds, milliseconds, or microseconds since the epoch, with or without `t=` before
it. Without a header nothing is recorded, nor for a time that is invalid, in the future, or over an
hour old. If the proxy's clock is ahead of the application's, the shortest waits look like times in the
future and are left out, so keep the clocks synchronized. The time that Puma waited for a slow client
to send the request body is left out of the wait.

Have the proxy set or remove both headers, as above: a client can send them too, and would otherwise
choose the wait that is recorded.

### Query summaries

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

### Connection pools

Each process reports its own pools each time the metrics are collected, without checking out a
connection. `db.client.connection.pool.name` is the name of the database configuration in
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

### Jobs enqueued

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
- Some adapters, such as Sidekiq's, say only how many jobs they enqueued. When only some were, both the
  sent and the failed ones have the queue and job class only if all the jobs share them.

---

## Operational notes

### Process forking

If you use a forking server (Puma, Unicorn) or fork worker processes, see
[Process Forking](operations.html#process-forking). With Semantic Logger v5 appenders are reopened automatically after
a fork, so the manual `after_fork { SemanticLogger.reopen }` hook is usually no longer needed.

### Drop messages instead of blocking

By default, if log messages arrive faster than the appenders can write them, calls to `logger.info`
wait once the in-memory queue is full, so requests, jobs, and shutdown hooks that log can stall behind
a slow destination. When staying responsive matters more than keeping every message, have them dropped
instead, in `config/application.rb` or `config/environments/production.rb`:

~~~ruby
config.semantic_logger.non_blocking = true
~~~

This needs Semantic Logger v5.2 or later. See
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
and the loggers of Active Record, Action Controller, Action View, Action Mailer, Active Job, and
Active Support's cache store, each named after its component, such as `ActiveRecord::Base`. After
they initialize, it also replaces the loggers of these libraries when present:

- Action Cable
- Bugsnag
- Delayed Job
- IOStreams
- Mongo
- Mongoid
- Moped
- Resque
- Sidekiq (unless `replace_sidekiq_logger = false`)
- Sidetiq
- Solid Queue (unless `replace_solid_queue_logger = false`)

Each of these loggers is the one through which its component or library logs. The
[metrics](#metrics) of Active Record, Action Controller, Action View, Action Mailer, Active Job, the
cache store, Sidekiq, and Solid Queue are recorded through it too. Action Controller logs each
controller's entries through that controller's own logger, named after it, such as
`ArticlesController`, and only its metrics through `ActionController::Base`'s.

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

## Upgrading to v6

v6 requires Semantic Logger v6; see [Upgrading to Semantic Logger v6](upgrading.html#upgrading-to-semantic-logger-v6)
for the changes there. For a Rails application the largest change is the metrics: renamed after the
OpenTelemetry conventions, and recorded apart from the logs.

### The deprecated appender options are removed

`config.rails_semantic_logger.format`, `ap_options`, `filter`, `console_logger`, and
`add_file_appender` have warned since v5 and are gone: setting one raises `NoMethodError`, which names
the `rails_semantic_logger:install` generator that converts them. Declare the destinations in the
[appenders block](#configuring-where-logs-go-the-appenders-block) instead:

| Removed option | Instead |
|----------------|---------|
| `config.rails_semantic_logger.format = :json` | `appenders.add(file_name: RailsSemanticLogger.default_log_file_name(config), formatter: :json)` |
| `config.rails_semantic_logger.ap_options = {multiline: true}` | `formatter: {color: {ap: {multiline: true}}}` on the appender |
| `config.rails_semantic_logger.filter = /MyClass/` | `filter: /MyClass/` on the appender |
| `config.rails_semantic_logger.console_logger = false` | Declare your appenders, without an `add_console` one |
| `config.rails_semantic_logger.add_file_appender = false` | Declare your appenders: declaring any replaces the default file appender |

Without an appenders block nothing changes: Rails Semantic Logger writes `log/<environment>.log` in
color (plain text when `config.colorize_logging` is `false`), and to the screen under `rails server`,
Sidekiq, and `rails console`.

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
You can also run the generator after you upgrade. In v6:

* It removes the Rails logger settings that Rails Semantic Logger replaces: `config.logger`,
  `config.log_formatter`, and a `RAILS_LOG_TO_STDOUT` block that only sets the Rails logger. It keeps
  `config.log_level` and `config.log_tags`, which are used.
* In each environment file that declares no appenders, unless `config/application.rb` declares them,
  it writes an appenders block with today's defaults, the log file at
  `RailsSemanticLogger.default_log_file_name(config)`: `config.paths["log"].first`, with each `%` of
  `config.root` doubled, so that an application under a directory such as `my%20app` boots and logs
  to that file, since Semantic Logger reads a `%` in a file name as a format directive. A directive
  in the log path itself, such as `config.paths["log"] = "log/app-%p.log"`, still expands.
  The deployed environments also get commented-out alternatives: JSON on standard out for a
  container, or text on standard out with the logs and metrics over OTLP to a Collector. Since
  declarations from every file add up, it writes no environment blocks at all when `config/application.rb` declares appenders.
* It applies the removed options to the lines of that block: `format`, `ap_options`, and `filter` to
  the default file appender, and `add_file_appender = false` or `console_logger = false` comment out
  the default lines they turned off. Top-level `config.semantic_logger.add_appender(...)` calls become
  `appenders.add(...)` lines. A converted appender that writes to standard out or standard error
  comments out the default screen lines, so that nothing is written twice.
* Where appenders are already declared, it removes the removed options and reports them, for you to
  carry into your block.
* It leaves settings inside a condition, such as an `if ENV["RAILS_LOG_TO_STDOUT"].present?` block
  that sets `add_file_appender`, in place, and reports them, for you to move into the appenders block.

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

### The metrics are renamed, and recorded apart from the logs

The metrics take OpenTelemetry names where a convention exists, gain dimensions, and are recorded
whatever is logged, so the log entries no longer carry a `metric`. Update any dashboard or alert
that reads the old names; see [Metrics](#metrics) for the new ones:

| v5 | v6 |
|----|----|
| `rails.controller.process_action` | `http.server.request.duration` for the whole request, and `rails.action_controller.process_action.duration` for the action |
| `rails.controller.redirect_to`, `halted_callback`, `rescue_from_callback`, `open_redirect`, `unsafe_redirect`, `csrf_*` | `rails.action_controller.redirects`, `halted_callbacks`, `rescued_exceptions`, `unsafe_redirects`, `csrf_events` |
| `rails.controller.send_file`, `send_data`, and the fragment cache events | `rails.action_controller.send_file.duration`, `send_data.duration`, `fragment_cache.duration` |
| `rails.view.render.template`, `partial`, `layout`, `collection` | `rails.action_view.render.duration`, by `rails.action_view.render.kind` |
| none | `rack.request.queue.duration`, `db.client.operation.duration`, `db.client.connection.count`, `limit`, `pending_requests`, `rails.cache.operation.duration`, `rails.action_controller.process_action.queries`, and `rails.active_record.strict_loading_violations` |
| `rails.job.enqueue`, `enqueue_at`, `enqueue_all` | `messaging.client.sent.messages` and `messaging.client.operation.duration` |
| `rails.job.perform`, `perform_start` | `messaging.process.duration` and `active_job.queue.duration` |
| `rails.job.enqueue_retry`, `retry_stopped`, `discard`, `interrupt`, `resume`, `step` | `active_job.retries`, `exhausted_retries`, `discards`, `interrupts`, `resumes`, `step.duration` |
| `rails.mailer.deliver` | `rails.action_mailer.delivery.duration` |
| `rails.solid_queue.<event>` | `solid_queue.operation.duration`, by `solid_queue.operation.name` |
| `sidekiq.queue.latency`, the `metric_amount` of the `Start #perform` entry, in milliseconds | `sidekiq.queue.duration`, a histogram in seconds |
| `sidekiq.job.perform`, the `duration` of the `Completed #perform` entry | `messaging.process.duration`, a histogram in seconds |

v5 recorded a metric only with an entry logged at `:info` or above, so it recorded no render metric
by default; v6 records every render, query, and job. Turning off the Sidekiq perform messages with
`perform_messages = false` or `skip_default_job_logging` no longer turns off its metrics; set
`config.rails_semantic_logger.metrics = false` for that.

### Log output changes

* `config.active_record.verbose_query_logs`, `config.active_job.verbose_enqueue_logs` and
  `config.action_dispatch.verbose_redirect_logs` record each entry's call site instead of a `source`
  in its payload: the text formatters write it after the thread, such as `user.rb:12 User.recent`,
  the `:json` formatter as `file`, `line`, and `method`, where `file` is the full path rather than
  one relative to `Rails.root`, and the OpenTelemetry formatter as `code.file.path`,
  `code.line.number`, and `code.function.name`. Update any query or alert that reads `source`. They
  record it at any level, even with `call_site_level = nil`.
* A strict loading violation is logged at `:warn` instead of `:debug`.
* A query no longer carries a backtrace of its own while the deprecated `backtrace_level` is set:
  its call site says where it ran. Without one, as outside development while `verbose_query_logs`
  is off, or for a query that no application code ran, as in a migration, the entry keeps the
  backtrace that Semantic Logger captures, which starts in Active Support, and names no file and
  line. Outside development, set `config.semantic_logger.call_site_level = :debug`, or turn on
  `verbose_query_logs`, to record where each query ran.
* Development records the call site of every entry whatever `call_site_level` was before the
  application's configuration is read. Set it in `config/application.rb`,
  `config/environments/development.rb`, or an initializer.

### `add_server` and `add_console` give only a stream or a file the color formatter

A metric appender, which refuses a formatter in Semantic Logger v6, an appender instance, a logger
(`logger:`), and an appender named by a Symbol (such as `appender: :syslog`) keep their own default
formatter, so the last two no longer write colored text.

### Backtraces with no application frames are shortened

An exception with none of your application's frames, such as an
`ActionController::InvalidAuthenticityToken` raised by Rails' own callbacks, now logs the framework's
frames shortened by `Rails.backtrace_cleaner`, as in Rails' own log, such as
`actionpack (8.1.4) lib/...`, rather than every frame with its absolute path. See
[Cleaning exception backtraces](#cleaning-exception-backtraces).

`SemanticLogger.backtrace_cleaner` is now a `RailsSemanticLogger::BacktraceCleaner` that wraps
`Rails.backtrace_cleaner`, and has only `#clean`. Add silencers and filters to
`Rails.backtrace_cleaner`, as `config/initializers/backtrace_silencers.rb` does: a call such as
`SemanticLogger.backtrace_cleaner.add_silencer { ... }` now raises `NoMethodError`.

### Other log output changes

Each of these makes the text log match Rails' own. Update a log search or alert that matches the old
text.

* Active Job: a job is performed `from` its queue, as in
  `Performed MyJob (Job ID: 1a2b) from Sidekiq(default) in 4.2ms`, where it said `to`, and the
  `Retrying`, `Stopped retrying`, `Discarded`, `Interrupted`, `Resuming` and step messages no longer
  name the queue.
* Active Job's `arguments` and Action Mailer's `args` are JSON on one line, such as `[7]`, rather than
  pretty-printed across several lines. Active Job's `scheduled_at` is to the nanosecond, as Active Job
  serializes it.
* Action Mailer: a field that the event does not have, such as the `subject` of the
  `processed outbound mail` entry, is left out rather than logged as `nil`.
* Action Controller: the fragment cache entries name the expanded key, such as
  `Read fragment views/pages/home:5f66/home-orders`, rather than the key's Array. The `Completed`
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
* Writes an explicit [appenders block](#configuring-where-logs-go-the-appenders-block) at the top of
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
change it there: see [Common recipes](#common-recipes).

The generator writes no block where it cannot keep the same logging, and says why for each
environment and each setting it left in place:

* An environment that already declares its appenders gets no block, nor does any environment when
  `config/application.rb` declares them. Their ignored logger settings are still removed.
* An environment that loads another one, such as a `staging.rb` that starts with
  `require_relative "production"`, gets no block of its own: it gets the other one's.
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
[Cleaning exception backtraces](#cleaning-exception-backtraces).

### `config.filter_parameters` are redacted from every entry

The keys in `config.filter_parameters` are now redacted from the payload, named tags, and context of
every log entry, not only from the request parameters. A filter matches any key that contains it, so
Rails' default filters also redact keys such as `email`, `max_tokens`, `cache_key`, and
`api_key_id`. Rails' defaults do not match the `Authorization` or `Cookie` headers, so consider adding
them. To turn redaction off:

~~~ruby
config.rails_semantic_logger.redact_filter_parameters = false
~~~

See [Redacting sensitive data](#redacting-sensitive-data).

### Call sites are recorded in development

In development, each entry now records the file, line, and method of the code behind it. The text
formatters write it after the thread name, and the `:json` formatter as `file`, `line`, and `method`.
In the Rails console it replaces capturing a backtrace for every entry. To turn it off:

~~~ruby
config.semantic_logger.call_site_level = nil
~~~

See [Source file name, line number, and method](#source-file-name-line-number-and-method).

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

On Sidekiq 8 two of its own settings are now honored: `logged_job_attributes` adds job attributes to
the logging context, and `skip_default_job_logging` suppresses the `Start #perform` /
`Completed #perform` messages (an alternative to
`RailsSemanticLogger::Sidekiq::JobLogger.perform_messages = false`). See
[Sidekiq](#sidekiq) for the logging configuration.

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
[appenders block](#configuring-where-logs-go-the-appenders-block).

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

* `sidekiq.job.perform` &mdash; the duration of each Sidekiq job; `duration` contains the time in
  milliseconds that the job took to run.
* `sidekiq.queue.latency` &mdash; the time between when a Sidekiq job was enqueued and when it was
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
