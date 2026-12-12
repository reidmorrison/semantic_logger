---
layout: default
title: Configuration
description: >-
  Configure Semantic Logger once at startup: global settings, per-appender
  levels and formats, filtering, and writing your own formatters and
  appenders.
---


**Contents**

* TOC
{:toc}

Semantic Logger is configured once, when your application starts, by setting a few global values
and adding one or more appenders (destinations). This page walks through that configuration from
the simplest, most common settings at the top to formatter and appender customization further down.

Production concerns such as process forking, performance tuning, signals, and log rotation are
covered separately in [Operations](operations.html).

If you are using Rails, most of this is handled for you by the companion gem
[rails_semantic_logger](rails.html); configure it through `config.semantic_logger` and
`config.rails_semantic_logger` instead.

A minimal configuration looks like this:

~~~ruby
require "semantic_logger"

# 1. Choose the lowest level to log.
SemanticLogger.default_level = :info

# 2. Add at least one destination.
SemanticLogger.add_appender(io: $stdout, formatter: :color)

# 3. Get a logger and use it.
logger = SemanticLogger["MyApp"]
logger.info("Ready")
~~~

The sections below explain each piece, and everything you can tune around it.

---

## Global settings

These module level settings apply to the whole process. Set them once, before or just after adding
your appenders.

### Default log level

Semantic Logger logs `:info` and above by default. The levels, from most detail to least, are:

    :trace, :debug, :info, :warn, :error, :fatal

Setting the level to `:debug` includes `:info`, `:warn`, `:error`, and `:fatal`, but not `:trace`.
To log everything, set the global default to `:trace`:

~~~ruby
SemanticLogger.default_level = :trace
~~~

It also takes the level as a String, such as `"warn"`, or as a Ruby `Logger` level, such as
`Logger::WARN`, and keeps it as its Symbol. It raises `ArgumentError` for nil or an unknown level,
and the default level is left as it was.

Every logger uses this global default unless it has been given its own level. Once a logger has an
explicit level, changing `SemanticLogger.default_level` no longer affects it. An appender does not
use the global default: without a level of its own it writes every entry that the loggers emit, and
with one it keeps only those at or above it (see [Per-appender settings](#per-appender-settings)).
The global default can also be changed at runtime (see [Signals](operations.html#linux-signals) for
changing it in a running process without a restart):

~~~ruby
SemanticLogger.default_level = :debug
~~~

### Application, environment, and host name

Semantic Logger can include the application name, environment, and host name in every log entry.
Not every appender uses these fields, but structured appenders (JSON, Elasticsearch, Splunk, and so
on) and centralized logging systems rely on them to tell apart logs coming from different
applications and servers:

~~~ruby
SemanticLogger.application = "my_app"
SemanticLogger.environment = "production"
SemanticLogger.host        = "web-server-1"
~~~

When not set explicitly, these default to:

- `application`: the `SEMANTIC_LOGGER_APP` environment variable, otherwise `"Semantic Logger"`.
- `environment`: the first of `SEMANTIC_LOGGER_ENV`, `RAILS_ENV`, or `RACK_ENV` that is set.
- `host`: the machine's host name.

Each value can also be overridden for a single appender by passing `application:`, `environment:`,
or `host:` to `add_appender` (see [Per-appender settings](#per-appender-settings)).

The default and `:color` text formatters do not print these values. To see them in text output, use
the `:pattern` formatter with `%{application}`, `%{environment}`, or `%{host}`, or a structured
formatter such as `:json`.

### Capturing backtraces

As of v6 Semantic Logger captures no backtrace for every log entry. Where each entry was logged comes
from its call site instead, recorded for the entries at `:error` and above by default, at a fraction of
the cost (see [Recording where each entry was logged](#recording-where-each-entry-was-logged) below).

An appender that sends a backtrace captures one itself, on the thread that logged the entry, for the
entries it sends: `:sentry_ruby`, `:bugsnag`, and `:honeybadger` capture one for each entry without an
exception, at their level, `:error` by default (`:bugsnag` also for an exception that was never raised,
which has none). Each entry captures one backtrace however many appenders ask for it. A custom appender
does the same with a source capture that calls `log.capture_backtrace!` (see
[Capturing what the logging thread knows](#capturing-what-the-logging-thread-knows)), and so can an
`on_log` subscriber that needs one.

`SemanticLogger.backtrace_level` still captures a backtrace for every entry at that level and above,
whichever appender writes it, but it is deprecated, will be removed in v7, and is off (`nil`) by
default:

~~~ruby
# Deprecated: a backtrace for every :error and :fatal entry, as v5 captured by default
SemanticLogger.backtrace_level = :error
~~~

### Recording where each entry was logged

To record the file, line, and method of the code that made each log call, set `call_site_level`.
Entries at this level or higher record their call site. It is `:error` by default:

~~~ruby
# Record where :info and higher entries were logged
SemanticLogger.call_site_level = :info

# Every entry
SemanticLogger.call_site_level = :trace

# Off
SemanticLogger.call_site_level = nil
~~~

In Rails, set it in `config/application.rb` with `config.semantic_logger.call_site_level = :info`.

The text formatters then show the method after the file name and line number, and the JSON formatter
adds a `method` field:

~~~
2026-11-15 13:58:05.906754 I [8462:main order.rb:42 Order#submit] Order -- Submitted
~~~

~~~json
{"file":"/app/models/order.rb","line":42,"method":"Order#submit","name":"Order","message":"Submitted"}
~~~

Unlike a backtrace, the call site is found by reading only the stack frames up to the code that made
the log call. A backtrace builds a String for every frame of the stack, so its cost grows with the
depth of the stack:

| | `backtrace_level` | `call_site_level` |
|-|-------------------|-------------------|
| Records | The whole stack, as an Array of Strings | The file, line, and method of the log call |
| Time added to a `logger.info` call, 100 frames deep | About 16 µs (Ruby 3.2) to 26 µs (Ruby 4.0) | About 1.5 µs |
| On a deeper stack | Grows with the depth | The same |
| Default | `nil` (off), deprecated | `:error` |

(Measured on an Apple M5; a `logger.info` call without either takes about 1.3 µs. Reading the stack
costs much more on JRuby: about 25 µs for the call site, and 180 µs for a backtrace.) The call site is
cheap enough to record for every entry in most applications, but it still about doubles the time a
log call spends on the thread that logs, so measure it when an application logs at a very high rate.

The method is the label Ruby gives the frame in a backtrace:

| Code that logged | Ruby 3.4 and later | Ruby 3.2, 3.3, and JRuby |
|------------------|--------------------|--------------------------|
| Instance method | `Order#submit` | `submit` |
| Class method | `Order.find_open` | `find_open` |
| Block inside a method | `block in Order#submit` | `block in submit` |
| Method defined with `define_method` | `block in <class:Order>` | `block in <class:Order>` |
| Outside any method | `<main>`, `<class:Order>` | `<main>`, `<class:Order>` |

JRuby gives a method defined with `define_method` its name, such as `submit`.

Where each formatter writes the call site:

| Formatter | File and line | Method |
|-----------|---------------|--------|
| `:default`, `:color`, `:one_line`, `:syslog` | `order.rb:42`, after the thread name | After the line number |
| `:pattern` | `%{file_name}`, `%{line}` | `%{method}` |
| `:json`, `:raw`, `:syslog_cee`, `:fluentd` (with `need_process_info: true`), and the appenders that use them | `file`, `line` | `method` |
| `:ecs` | `log.origin.file.name`, `log.origin.file.line` | `log.origin.function` |
| `:new_relic_logs` | `file.name`, `line.number` | `method.name` |
| `:otlp`, `:otlp_json_lines` | `code.file.path`, `code.line.number` | `code.function.name` |

The `:logfmt` and `:loki` formatters write neither. A custom formatter reads the call site from
[`log.call_site`](log.html#attributes).

Which code counts as the call site:

* When the log call, or a `measure_*` call, supplies `call_site:`, that call site. Code that logs on
  behalf of other code, such as a log subscriber, can say which code the entry is about with a
  `Thread::Backtrace::Location` (for example from `Thread.each_caller_location`) or a
  `SemanticLogger::CallSite`, or that it has no such code with `false`, which records no call site
  without reading the stack for one. `nil` means none was supplied, so the call site is found as
  usual. A supplied call site is recorded at any level, even when `call_site_level` is `nil`, since
  the code that supplies it decides when an entry needs one, such as for a query slower than a
  threshold. To supply one only when the application asked for call sites at the entry's level,
  and to skip the work of finding it otherwise, ask `SemanticLogger.call_site?(level)` first:

  ~~~ruby
  # The application code that ran the query, or none when no frame is the application's
  if SemanticLogger.call_site?(:debug)
    call_site = backtrace_cleaner.first_clean_location || false
  end
  logger.debug(message: "Order Load", duration: 0.4, call_site: call_site)
  logger.info(message: "Started GET /orders", call_site: false)
  ~~~

  A String, or any other value that parsed data can hold, is not accepted as a call site, nor is a
  `CallSite` without a String path, an Integer line, and a String or `nil` label: a log call logs it
  as part of the payload, and a `measure_*` call ignores it. An entry
  with `call_site: false` has no file name and line number either, even when it has a backtrace (see
  [Capturing backtraces](#capturing-backtraces)) or logs an exception, since the log call said that no
  code is where it was logged. The backtrace is still kept.
* The first frame outside Semantic Logger, `rails_semantic_logger`, and Ruby's internal files (paths
  that start with `<internal:`). So an entry logged by a `measure_*` call, or by a logging block,
  records the code that called the logger. When the logger is called through `public_send`,
  `Method#call`, or `UnboundMethod#bind_call`, the call site is the code that called that method. (On
  JRuby, `Method#call` inside a block records the right file and line, but the label `block in call`.)
  Code in Ruby's standard library that calls the logger for you, such as a method that `Forwardable`
  delegates, is recorded as the call site: add its path to `call_site_skip_paths` (see below).
* When the log call supplies a `backtrace:`, the first line of that backtrace. For example
  `logger.backtrace` passes the backtrace of the thread it logs, and `rails_semantic_logger` passes
  the stack trace of an open or path relative redirect that Rails reports. A backtrace returned by a
  logging block does not change the call site.
* `rails_semantic_logger` supplies `call_site:` for the entries that it logs for Rails' own events,
  such as `Processing`, `Completed`, `Rendered`, and SQL queries, which it logs from Active Support's
  notifications: the application code behind each one, or `false` when there is none (see
  [Source file name, line number, and method](rails.html#source-file-name-line-number-and-method)).
* With a call site, an entry's file name and line number are the call site's, also for an entry that
  logs an exception. Without one, they still come from a captured backtrace, or else the first line
  of the exception's backtrace, unless the log call passed `call_site: false`.

Code that logs on behalf of its caller, such as an application's own logging helper, would always be
recorded as the call site. Skip its frames with `call_site_skip_paths`, so that entries record the
code that called it. Each entry matches any file whose path includes it:

~~~ruby
# AuditLog.record(...) logs for its callers
SemanticLogger.call_site_skip_paths = ["app/lib/audit_log.rb"]

# Every file of a gem that wraps the logger
SemanticLogger.call_site_skip_paths = ["app/lib/audit_log.rb", "/my_logging_gem/"]
~~~

### Cleaning backtraces

Most of an exception's backtrace is usually gems and Ruby itself, with the application's own frames
somewhere in the middle. A backtrace cleaner leaves out or shortens lines before they are logged.
Set the application's cleaner once:

~~~ruby
SemanticLogger.backtrace_cleaner = Rails.backtrace_cleaner
~~~

In a Rails application, Rails Semantic Logger already sets it, wrapping `Rails.backtrace_cleaner`
(see [Cleaning exception backtraces](rails.html#cleaning-exception-backtraces)): add silencers and
filters to `Rails.backtrace_cleaner` instead.

A cleaner is any object that responds to `#clean`, as `ActiveSupport::BacktraceCleaner` does, or to
`#call`, such as a Proc. It is given each backtrace as an Array of Strings, and returns the lines to
log:

~~~ruby
app_root = "#{Dir.pwd}/"
SemanticLogger.backtrace_cleaner = lambda do |lines|
  lines.select { |line| line.start_with?(app_root) }.map { |line| line.delete_prefix(app_root) }
end
~~~

Only the text and JSON output changes: the `:default`, `:color`, `:pattern`, `:one_line`
(which does not write backtraces), `:syslog`, `:json`, and `:fluentd` formatters clean the backtrace
of the logged exception and of each exception that caused it. So do the appenders that use `:json`
unless given another formatter: `:http`, `:elasticsearch_http`, `:tcp`, `:udp`, `:kafka`,
`:rabbitmq`, and `:cloudwatch_logs`. To send full backtraces to a log service through one of them,
give it `formatter: {json: {backtrace_cleaner: false}}`.

The exception itself is never changed, so appenders that send the exception to an error service,
such as Sentry, Bugsnag, or Honeybadger, still send its full backtrace. The other formatters,
including `:raw` and the formatters written for a particular service, such as `:ecs`, `:loki`,
`:new_relic_logs`, `:otlp`, and `:otlp_json_lines`, write the full backtrace. So do the `:elasticsearch`,
`:opensearch`, `:mongodb`, `:graylog`, `:splunk_http`, and `:honeybadger_insights` appenders, which
build their entries with formatters of their own: giving one of them a `formatter` replaces how it
builds its entries.

The `backtrace_cleaner` option of an appender's formatter chooses for that appender:

| Value | Cleans backtraces with |
|-------|------------------------|
| `true` | The application's cleaner, `SemanticLogger.backtrace_cleaner`, when one is set. The default for the formatters listed above. |
| `false` | Nothing: the full backtrace is written. The default for every other formatter. |
| A cleaner | That cleaner, in place of the application's. |

~~~ruby
# Keep full backtraces in the JSON file:
SemanticLogger.add_appender(file_name: "production.json", formatter: {json: {backtrace_cleaner: false}})

# Clean the backtraces in logfmt output too:
SemanticLogger.add_appender(io: $stdout, formatter: {logfmt: {backtrace_cleaner: true}})

# Use a cleaner of its own for one appender:
SemanticLogger.add_appender(io: $stdout, formatter: {color: {backtrace_cleaner: MyCleaner.new}})
~~~

Notes:

* When the cleaner leaves out every line, for example for an exception raised entirely inside gems,
  the full backtrace is logged, so the only clue to where it came from is never lost. The full
  backtrace is also logged when the cleaner does not return an Array, or raises an error, which is
  reported to the internal logger.
* The cleaner is called on the appenders' threads, not the thread that logged the entry, so it must be
  thread safe. Its result is kept with the entry, so it is normally called once for each exception,
  however many appenders write it. Appenders that write the same entry at the same moment can each
  call it.
* The application's cleaner is looked up as each entry is written, so it can be set before or after
  the appenders are added.
* The file name and line number of an entry are not cleaned. They are where the entry was logged when
  it has a call site (see `call_site_level` above) or a backtrace (see
  [Capturing backtraces](#capturing-backtraces) above), and otherwise the first line of the
  exception's backtrace.

### Redacting sensitive keys

Name the keys whose values must never be logged, such as passwords and access tokens, and their
values are replaced with `[FILTERED]` in the payload, named tags, context, and metric dimensions of
every log entry, at any depth, before any appender writes it:

~~~ruby
SemanticLogger.sensitive_keys = %i[passw secret token _key authorization cookie]
~~~

Symbols and Strings match any key whose name contains them, ignoring case, as in Rails'
`config.filter_parameters`, and an `ActiveSupport::ParameterFilter`, a Regexp, or a Proc can be given
instead. rails_semantic_logger sets it from `config.filter_parameters`. See
[Redacting sensitive data](security.html#redacting-sensitive-data) for what is matched and redacted,
and what is not.

### Caching loggers

By default `SemanticLogger[...]` returns a brand new logger instance on every call. Enable logger
caching to have a single shared logger returned per class:

~~~ruby
SemanticLogger.cache_loggers = true

SemanticLogger[MyClass].equal?(SemanticLogger[MyClass]) # => true
~~~

This makes it possible to obtain a logger once and later change its level (or filter) so that every
holder of that logger sees the change:

~~~ruby
SemanticLogger[MyClass].level = :debug
~~~

Notes:

- Caching is opt-in and disabled by default.
- Only Classes and Modules are cached. A String always returns a new instance, since string call
  sites commonly want an independent logger (for example to set a different level per call site).
- Anonymous classes (those without a name) are never cached.
- With caching enabled, `SemanticLogger[MyClass]` and the `SemanticLogger::Loggable` mixin's
  `MyClass.logger` return the same instance.
- Setting `SemanticLogger.cache_loggers = false` clears the cache. It can also be cleared explicitly
  with `SemanticLogger.clear_logger_cache`, for example after redefining a class.

### Internal logger

Semantic Logger reports its own problems, such as an appender that fails to write, to its internal
logger rather than raising them in the application. By default it writes `:warn` and above to
`$stderr`. Send them elsewhere with `SemanticLogger.set_internal_logger`, which takes one
destination, as `add_appender` does: `file_name:`, `io:`, or a Ruby or Rails `Logger` as `logger:`,
whose own level also decides which reports it writes:

~~~ruby
SemanticLogger.set_internal_logger(file_name: "log/semantic_logger.log")

# Also write the :info and :trace reports, such as each flush, to $stdout, as JSON
SemanticLogger.set_internal_logger(io: $stdout, level: :trace, formatter: :json)

# Restore the default
SemanticLogger.set_internal_logger
~~~

Its level is `:warn` unless `level:` says otherwise. It does not follow `SemanticLogger.default_level`
or `SemanticLogger.silence`, so that turning down the application's logging never hides a problem
with logging itself. To change it, call `set_internal_logger` again with the destination.

With `file_name:` it also takes the options of `add_appender(file_name: ...)`: `reopen_period:`,
`reopen_count:`, `reopen_size:`, `retry_count:`, `permissions:`, and `encoding:`. Give it the same
`permissions:` as the appender that writes to the same file: after a fork, or for a file name with
`%p` or a date in it, the internal logger may be the first to create the file. Since another appender
may write to the same file, it takes neither `append:`, as it always appends, nor `exclusive_lock:`,
since a second lock on a file that the process already holds locked would wait for good. Any other
option raises `ArgumentError`. The internal logger reports its own problems, such as a log file that
it cannot open, to `$stderr` at `:warn` and above, whatever its `level:`, since it cannot report them
to itself. To report to the file of an appender, with that appender's options, add the appender
with `internal_logger: true` instead (see [Reporting to an appender's destination](#reporting-to-an-appenders-destination)).

`SemanticLogger.reopen`, such as after a log rotation, and the reopen in a forked child reopen that
file too. It is closed once the internal logger is replaced; a stream or Ruby `Logger` given to it
is neither reopened nor closed.

~~~ruby
SemanticLogger.set_internal_logger(file_name: "log/production.log", reopen_period: "1d", permissions: 0o640)
~~~

A formatter given as a Symbol or Hash, such as `formatter: :json`, is built for the internal logger
alone. Do not give it a formatter object that an appender already uses: the two write from different
threads, and a formatter keeps the entry it is formatting.

Each report is named after what made it, such as the appender that failed, or
`SemanticLogger::Appenders` for the processor that writes to the appenders; a report made with
`SemanticLogger.internal_logger.warn(...)` in the main Ractor is named `SemanticLogger`.
`set_internal_logger` cannot be called from a signal trap, where it raises `ThreadError`.

It takes effect at once: the running processor, and the appenders already added, report their next
problem to it, apart from an appender given a logger of its own with `appender.logger = ...` (set it
to `nil` to follow the internal logger again). `appender.logger` writes each report through the
internal logger as it is then, so the client library of the `:mongodb`, `:elasticsearch`,
`:opensearch`, `:kafka`, `:rabbitmq`, and `:sentry_ruby` appenders, which is given it as the appender
connects, follows the internal logger too.

It cannot be a logger returned by `SemanticLogger[...]`, which would log the report of a failing
appender back to that appender, nor an appender given as `logger:`: give its destination as
`file_name:` or `io:` instead. Code that extends Semantic Logger can report its own problems there
too, with `SemanticLogger.internal_logger.warn("...")`.

#### Reporting to an appender's destination

To have Semantic Logger report its problems to the destination of one of the appenders, such as the
application's log file, give that appender `internal_logger: true` as it is added, rather than call
`set_internal_logger`:

~~~ruby
SemanticLogger.add_appender(file_name: "log/production.log", formatter: :json, internal_logger: true)
SemanticLogger.add_appender(appender: :elasticsearch, url: "http://localhost:9200")

# Also write the :info reports, such as each reopen
SemanticLogger.add_appender(io: $stdout, formatter: :json, internal_logger: {level: :info})

# A formatter of its own, for an appender whose formatter is an object, a Proc, or a block
SemanticLogger.add_appender(file_name: "log/app.log", formatter: MyFormatter.new, internal_logger: {formatter: :default})
~~~

Pick the destination least likely to fail along with what it reports on: a local file, else a stream.
The internal logger writes to it with a writer of its own, since it is written from many threads and an
appender from one at a time. It takes the appender's destination, its formatter, which it builds again,
and with `file_name:` its file options, as `set_internal_logger` takes them, but not the appender's
`level:`, `filter:`, or `async:`: it writes `:warn` and above, or the `level:` of a Hash given as
`internal_logger:`, and is never asynchronous. A `formatter:` in that Hash, a Symbol or Hash, is the
internal logger's in place of the appender's.

It stays the internal logger while that appender is added: once it is removed, such as with
`SemanticLogger.remove_appender` or `SemanticLogger.close`, the default comes back. The last one set
wins: `set_internal_logger`, or another appender added with `internal_logger:`, replaces it, and the
appender it replaced can then be removed without bringing back the default. Each of these raises
`ArgumentError`, and adds no appender:

- `internal_logger:` with `appender:` or `metric:`, which may be the very destination that fails.
- `append: false`, since the appender would then write over the internal logger's reports, which
  always appends: give the internal logger a file of its own with `set_internal_logger` instead.
- A formatter that is not a Symbol or Hash, such as a formatter object, a Proc, or a block, which the
  appender and the internal logger would share, unless `internal_logger:` gives a `formatter:` of its
  own; and a `formatter:` of its own that is not a Symbol or Hash.
- A logger returned by `SemanticLogger[...]`, or an appender, as `logger:`.
- A value other than true, false, nil, or a Hash of `level:` and `formatter:`.

### Levels and settings in code that extends Semantic Logger

A library that builds on Semantic Logger, such as rails_semantic_logger, can ask about levels and the
settings above without depending on how Semantic Logger keeps them:

~~~ruby
# The level as Semantic Logger names it, for any level it accepts.
# Raises ArgumentError for nil or a level it does not know, so check a level once, as it is configured.
SemanticLogger.normalize_level("WARN")         # => :warn
SemanticLogger.normalize_level(::Logger::INFO) # => :info

# Whether an entry at the level records where it was logged (see call_site_level),
# such as before looking for the call site of an entry yourself, which is recorded at any level.
SemanticLogger.call_site?(:info)

# Whether an entry at the level captures a backtrace for every appender (see the deprecated
# backtrace_level, which is off by default). An entry about the
# application code that a library ran can then log the backtrace from that code, leaving out the
# frames of gems, of Ruby's own libraries, and of Semantic Logger, at the top of the stack.
if logger.debug? && SemanticLogger.backtrace?(:debug)
  logger.debug(message: "Query", backtrace: SemanticLogger.application_backtrace)
end
~~~

---

## Per-appender settings

Each destination is added with `SemanticLogger.add_appender`. The full catalogue of destinations,
and the options specific to each, is in [Appenders](appenders.html). Each call adds one destination,
given as one of `file_name:`, `io:`, `logger:`, `appender:`, or `metric:`; to write to several, call
it once for each. Given more than one of them, `add_appender` raises an `ArgumentError` that names
them. A destination given as `nil` is not one, so that
settings of which only one is set can be passed on, such as
`file_name: options[:log_file], io: options[:log_io]`.

In addition to its own settings, almost every appender accepts these common options:

| Option | Description |
|--------|-------------|
| `level` | Only write entries at this level or higher to this appender. Without it, an appender writes every entry it receives; those that send errors to a service, such as Bugsnag and Sentry, default to `:error` instead, and Honeybadger Insights to `:info`. Each logger only emits entries at or above its own level, which defaults to `SemanticLogger.default_level`, so set an appender's `level` to keep fewer entries than the loggers emit. |
| `formatter` | How to format the output, for example `:default`, `:color`, or `:json`. A [block given to `add_appender`](#formatter-as-a-block-or-proc) takes its place. See [Custom formatters](#custom-formatters). |
| `filter` | A `Regexp` or `Proc` selecting which entries this appender accepts. See [Filtering](#filtering). |
| `application`, `environment`, `host` | Override the global values for this appender only. |

A per-appender `level` lets each destination keep a different subset of the logs. For example, keep
a full trace log and a separate warnings-only log. An appender only receives the entries that the
loggers emit, so for the trace log to receive trace entries the loggers must emit them too:

~~~ruby
require "semantic_logger"

# Loggers emit every entry:
SemanticLogger.default_level = :trace

# Everything at :trace and above:
SemanticLogger.add_appender(file_name: "log/trace.log",    level: :trace)

# Only warnings and above:
SemanticLogger.add_appender(file_name: "log/warnings.log", level: :warn)
~~~

---

## Filtering

A filter decides, for each log entry, whether it should be written. Use a filter to:

* Quiet a noisy library without modifying its code.
* Send only certain messages to a particular destination (for example, a dedicated audit file).
* Strip sensitive data out of a message before it is written.

### A filter is one of three things

1. **A regular expression.** It is matched against the **class name** of the logger (the value you
   passed to `SemanticLogger["..."]`). The entry is kept only if the class name matches.

   ```ruby
   filter: /MyClass/
   ```

2. **A Proc (or lambda).** It receives the whole log event and must return `true` to **keep** the
   entry. Returning anything else (`false`, `nil`, a string, ...) **drops** it.

   ```ruby
   filter: ->(log) { log.message !~ /heartbeat/ }
   ```

3. **A module or object that responds to `.call`.** Same contract as a Proc, but in a named,
   reusable, testable place. Reach for this when the logic grows beyond a one-liner.

   ```ruby
   module ExcludeHealthChecks
     def self.call(log)
       !log.message.to_s.start_with?("GET /health")
     end
   end

   filter: ExcludeHealthChecks
   ```

> **The most common gotcha:** a Proc or `.call` filter must return **exactly `true`** to keep an
> entry. `0`, `"yes"`, or any truthy-but-not-`true` value will silently drop the entry. When in
> doubt, end the filter with an explicit boolean expression.

The log event passed to a Proc or module filter carries every attribute of the message: `name`,
`message`, `level`, `payload`, `tags`, `named_tags`, `duration`, `exception`, and more. The full
list is in [Log Event](log.html).

### Where a filter can be attached

* **On an appender** (a destination). The filter affects only what *that one destination* writes.
  Use this to give one file or service a curated subset of the logs.
* **On a logger instance.** The filter affects *every* appender, but only for entries coming
  *through that one logger*. Use this to quiet a single class or library across all destinations.

### Example: appender filter with a regular expression

Keep a full log in `development.log`, and additionally maintain a `my_class.log` that contains
**only** the messages from `MyClass`:

```ruby
require "semantic_logger"

# Step 1: a catch-all appender that records everything.
SemanticLogger.add_appender(file_name: "development.log")

# Step 2: a second appender that only keeps entries whose logger class name matches /MyClass/.
SemanticLogger.add_appender(file_name: "my_class.log", filter: /MyClass/)

# Step 3: log from two different classes.
SemanticLogger["MyClass"].info "Written to BOTH development.log and my_class.log"
SemanticLogger["OtherClass"].info "Written ONLY to development.log"
```

You can also set the filter after the appender exists:

```ruby
appender        = SemanticLogger.add_appender(file_name: "my_class.log")
appender.filter = /MyClass/
```

### Example: appender filter with a Proc

A `summary.log` that contains everything **except** the (very chatty) messages from `MyClass`:

```ruby
SemanticLogger.add_appender(
  file_name: "summary.log",
  # Keep the entry (return true) unless it came from MyClass.
  filter: ->(log) { log.name != "MyClass" }
)
```

Because the Proc receives the whole log event, you can filter on anything:

```ruby
# Drop entries below a duration threshold (only keep slow measure calls).
filter: ->(log) { log.duration.to_f >= 100 }

# Drop a specific noisy message regardless of which class logged it.
filter: ->(log) { log.message !~ /\Aheartbeat/ }
```

### Example: rewriting a message inside a filter

A filter can also **modify** the log event before it is written, as long as it still returns `true`
so the (now edited) entry is kept. This is handy for removing sensitive data from a message in a
logger's filter, as below, or in `on_log`. To redact the values of sensitive keys in every entry, use
[`SemanticLogger.sensitive_keys`](#redacting-sensitive-keys) instead. Do not redact in an appender's
filter: every appender writes the same log event, so the appenders added before it have already
written the data. Resque, for example, logs the entire job payload,
which may contain private information:

```ruby
Resque.logger.filter = ->(log) do
  if log.name == "Resque" && (match = log.message.to_s.match(/\A(got|done): /))
    log.message = match[1] # replace the full payload with just the action
  end
  true # always return true so the (edited) message is still logged
end
```

### Example: logger filter to quiet a library

When a library lets you replace its logger, attach a filter to a logger instance to suppress its
noise everywhere it is logged, without touching any appender:

```ruby
logger        = SemanticLogger[Resque]
logger.filter = ->(log) { log.message !~ /\A\*\*\* Checking/ }
Resque.logger = logger
```

---

## Custom formatters

The formatter turns each log event into the text or JSON that an appender writes. Pass a
`formatter:` when adding an appender. The simplest options are the built-in formatters selected by
name (`:default`, `:color`, `:json`, `:logfmt`, and others; see [Appenders](appenders.html)). For
anything beyond those, you have three choices, in increasing order of effort: a pattern string, a
block or Proc, or a formatter class.

### Pattern formatter

For simple layout changes there is no need to write any code. The built-in `:pattern` formatter
builds each log line from a pattern string. Placeholders use the form `%{directive}`; to emit a
literal `%{...}`, escape it as `%%{...}`.

~~~ruby
# A message-only format on stdout, for end users:
SemanticLogger.add_appender(
  io:        $stdout,
  formatter: {pattern: {pattern: "%{message}"}}
)

# A timestamped format to a file:
SemanticLogger.add_appender(
  file_name: "application.log",
  formatter: {pattern: {pattern: "%{time} %{level} %{name} -- %{message}"}}
)
~~~

The pattern is parsed once when the appender is created, so formatting every entry is fast. An
unknown directive (or an argument supplied to a directive that does not take one) raises an error
immediately, when the appender is configured.

Available directives:

| Directive              | Description                                              |
|------------------------|----------------------------------------------------------|
| `%{time}`              | Formatted timestamp. A strftime format may be supplied, e.g. `%{time:%Y-%m-%dT%H:%M:%S.%6N}`. |
| `%{level}`             | Full level name, e.g. `debug`.                           |
| `%{level_short}`       | Single character level, e.g. `D`.                        |
| `%{name}`              | Logger / class name.                                     |
| `%{message}`           | Log message.                                             |
| `%{payload}`           | Payload rendered as a string.                            |
| `%{exception_class}`   | Class of the logged exception, e.g. `RuntimeError`.      |
| `%{exception_message}` | Message of the logged exception.                         |
| `%{exception_details}` | Detail Ruby adds to the exception's message, such as did_you_mean suggestions. See [Exception details](#exception-details). |
| `%{backtrace}`         | Backtrace of the logged exception.                       |
| `%{duration}`          | Human readable duration, e.g. `1.2ms`.                   |
| `%{duration_ms}`       | Duration in milliseconds (numeric).                      |
| `%{thread_name}`       | Name of the thread that logged the message.              |
| `%{pid}`               | Process id.                                              |
| `%{file_name}`         | Ruby file name that logged the message, e.g. `app.rb`.   |
| `%{line}`              | Line number within the Ruby file, e.g. `42`.             |
| `%{method}`            | Method that logged the message, e.g. `Order#submit`, when the entry has a call site. See [Recording where each entry was logged](#recording-where-each-entry-was-logged). |
| `%{tags}`              | Tags, comma separated.                                   |
| `%{named_tags}`        | All named tags. One tag with `%{named_tags:request_id}`. |
| `%{host}`              | Host name.                                               |
| `%{application}`       | Application name.                                        |
| `%{environment}`       | Environment name.                                        |

When the pattern is omitted it defaults to a layout similar to the default text formatter:
`%{time} %{level} [%{pid}:%{thread_name}] %{name} -- %{message}`.

#### Example: a custom timestamp format

The `%{time}` directive accepts a [strftime](https://ruby-doc.org/core/Time.html#method-i-strftime)
format string, applied directly to the log time:

~~~ruby
SemanticLogger.add_appender(
  io:        $stdout,
  formatter: {pattern: {pattern: "%{time:%Y-%m-%dT%H:%M:%S.%6N%z} %{level} -- %{message}"}}
)
# => 2017-04-05T01:05:52.868286+0000 info -- Hello World
~~~

#### Example: include a request id from the named tags

Named tags (set with `SemanticLogger.tagged(request_id: "...")`) can be pulled out individually with
`%{named_tags:key}`:

~~~ruby
SemanticLogger.add_appender(
  io:        $stdout,
  formatter: {pattern: {pattern: "%{time} %{level} [%{named_tags:request_id}] %{name} -- %{message}"}}
)
~~~

### Formatter as a block or Proc

For full control with minimal ceremony, give `add_appender` a block. It formats every entry written
to that appender. It is called with two arguments, the log event and the appender. A block, or a
Proc made with `proc`, may take just the log event; a lambda or method, passed with `&` or as
`formatter:`, must accept both arguments. For the structure of the log event, see
[Log Event](log.html). The appender holds the `host`, `application`, and `environment` to write
with the entry.

~~~ruby
SemanticLogger.application = "MyApp"

SemanticLogger.add_appender(io: $stdout) do |log, appender|
  "#{log.level.upcase} #{appender.application} #{log.name} -- #{log.message}"
end
# => INFO MyApp Order -- Order submitted
~~~

The block returns what the appender writes. For `io:`, `file_name:`, and `logger:`, return the entry
as a String: `io:` and `file_name:` write it followed by a newline, and `logger:` passes it to the
wrapped logger.

A block works the same way for an appender named by a Symbol. It takes the
place of the formatter the appender uses by default, so it returns what that formatter returns: a
String for the text and JSON destinations, such as `:tcp`, `:udp`, `:http`, and `:syslog` with its
default local url, and a Hash for those that store a document, such as `:elasticsearch` and
`:mongodb`. For `:loki`, and for `:syslog` with a `tcp://` or `udp://` url, the default formatter
builds the whole request body or syslog packet, so a block would have to build it too: use a
formatter class instead, such as a subclass of `SemanticLogger::Formatters::Loki` or
`SemanticLogger::Formatters::Syslog` (see [Formatter as a class](#formatter-as-a-class)). A metric
appender, such as `metric: :statsd` or `metric: :signalfx`, takes no log entries, so it takes no
formatter: a block, or `formatter:`, given to one raises an `ArgumentError` (see
[Metrics](metrics.html#add-a-metric-appender)).

~~~ruby
SemanticLogger.add_appender(file_name: "development.log") { |log| "#{log.name} -- #{log.message}" }
SemanticLogger.add_appender(appender: :tcp, server: "localhost:514") { |log| "#{log.level} #{log.message}" }
~~~

A block formats one entry at a time, so it cannot format the single request that `:http` and
`:loki` send for a whole batch when added with `batch: true`: those need a formatter
that implements `#batch(logs, logger)`, such as the one each uses by default. `add_appender` raises
an `ArgumentError` for a block, or any other formatter that cannot format a batch, given to one of
them with `batch: true`. Add it without `batch: true` to send one request for each entry, formatted
by the block.

When both a block and `formatter:` are given, the block takes precedence, and `formatter:` is
ignored.

The same formatter can be given to `formatter:` as a Proc, for example to share it between
appenders:

~~~ruby
formatter = proc do |log|
  # This formatter just returns the log event as a string
  log.inspect
end
SemanticLogger.add_appender(io: $stdout, formatter: formatter)
SemanticLogger.add_appender(file_name: "development.log", formatter: formatter)
~~~

An appender created with `new` and added as `appender:` or `metric:` already has its formatter, so
`add_appender` raises an `ArgumentError` for a block given with it, as it does for `formatter:` and
the other appender options. Give the block, or `formatter:`, to `new` instead:

~~~ruby
appender = SemanticLogger::Appender::Tcp.new(server: "localhost:514") { |log| "#{log.level} #{log.message}" }
SemanticLogger.add_appender(appender: appender)
~~~

### Formatter as a class

When the formatting logic is substantial or reused, subclass one of the built-in formatters and
override just the methods you want to change.

Override the default text formatter to upper-case the level name:

~~~ruby
class MyFormatter < SemanticLogger::Formatters::Default
  # Return the complete log level name in uppercase
  def level
    log.level.upcase
  end
end

SemanticLogger.add_appender(file_name: "development.log", formatter: MyFormatter.new)
~~~

The colorized formatter can be customized the same way, keeping its color codes:

~~~ruby
class MyFormatter < SemanticLogger::Formatters::Color
  def level
    "#{color}#{log.level.upcase}#{color_map.clear}"
  end
end

SemanticLogger.add_appender(file_name: "development.log", formatter: MyFormatter.new)
~~~

A common request is to leave out the process id, for example when running a single process per
container (where the pid is always 1):

~~~ruby
class NoPidFormatter < SemanticLogger::Formatters::Default
  # Leave out the pid
  def pid
  end
end

SemanticLogger.add_appender(file_name: "development.log", formatter: NoPidFormatter.new)
~~~

See
[SemanticLogger::Formatters::Default](https://github.com/reidmorrison/semantic_logger/blob/main/lib/semantic_logger/formatters/default.rb)
and
[SemanticLogger::Formatters::Color](https://github.com/reidmorrison/semantic_logger/blob/main/lib/semantic_logger/formatters/color.rb)
for all the methods that can be overridden.

A formatter that writes something that only the thread that logged the entry can read, such as the
trace each entry was logged in, from `SemanticLogger::Otlp::TraceContext.of(log)`, returns its capture
from `#source_captures`, which its appender returns as its own (see
[Capturing what the logging thread knows](#capturing-what-the-logging-thread-knows)). A subclass of
`:json` or `:otlp` already returns `SemanticLogger::Otlp::TraceContext::CAPTURES`.

To replace the formatter on an appender that is already installed, for example in a Rails app:

~~~ruby
# Find the file appender and replace its formatter:
appender = SemanticLogger.appenders.find { |a| a.is_a?(SemanticLogger::Appender::File) }
appender.formatter = MyFormatter.new
~~~

### Escaping control characters

By design, the human readable text formatters (`:default` and `:color`) write log messages exactly
as supplied, including newlines and ANSI color codes. This is intentional and useful: multi-line
messages and colorized output make local logs easier to read.

When log messages can contain untrusted, attacker-controlled data (for example a user name, request
parameter, or `User-Agent` header), those same characters can be abused. A newline can forge an
additional, fake log entry ("log forging"), and an ANSI escape sequence can spoof or hide terminal
output when the log is viewed in a terminal.

Structured formatters such as `:json` are not affected, because JSON encoding always escapes control
characters. They are the recommended choice when forwarding logs that may contain untrusted data to
a centralized logging system.

For the text formatters, enable the `escape_control_chars` option to replace control characters in
untrusted log data (the logger name, thread name, message, payload, tags, named tags, the message,
details, and backtrace lines of the logged exception, and the message and backtrace lines of each
exception that caused it) with a printable, escaped form. For example a newline is written as `\n`
and the ANSI escape as `\e`. The Unicode characters that control how text is shown are escaped too,
in the `\uXXXX` form: the C1 control characters (U+0080 to U+009F), the line and paragraph
separators (U+2028, U+2029), at which editors and some log viewers start a new line, and the
bidirectional controls (U+202A to U+202E, U+2066 to U+2069), such as the right-to-left override that
can make logged text read backwards. The option is **disabled by default** to preserve the existing
human readable output. Without it, the `:one_line` formatter still removes line breaks (line feeds, carriage
returns, vertical tabs, form feeds, U+0085, U+2028, and U+2029), so each of its entries stays on one
line, but it writes the other control characters as supplied:

```ruby
# Text appender that escapes control characters in untrusted data:
SemanticLogger.add_appender(file_name: "production.log", formatter: {default: {escape_control_chars: true}})

# Colorized appender, still escaping control characters in the logged data
# (the formatter's own color codes are preserved):
SemanticLogger.add_appender(io: $stdout, formatter: {color: {escape_control_chars: true}})
```

The option only escapes the control characters in the logged data; it does not touch the formatter's
own decoration, so the `:color` formatter keeps emitting its color codes. It does render the payload
without Amazing Print's colors, and on a single line, since the colors and line breaks Amazing Print
adds cannot be told apart from those in the data. The text formatters still lay out an exception and
its backtrace over several lines, since that layout is generated by Semantic Logger rather than
supplied as log data. The `:syslog` formatter, which escapes control characters by
default, is the exception: it also escapes the newlines between an exception and its backtrace lines,
so that each entry is a single line. The pattern formatter supports the same option (`{pattern:
{pattern: "...", escape_control_chars: true}}`), and the syslog, TCP, and UDP appenders enable it
where appropriate; see [Appenders](appenders.html).

### Exception details

Since Ruby 3.2, Ruby keeps some of the most useful information about an exception out of its
`message`, and adds it in `Exception#detailed_message` instead: did_you_mean suggestions, the
error_highlight snippet that points at the failing call, and any detail an exception class adds by
overriding `#detailed_message`. Semantic Logger logs that detail, without repeating the class name
that Ruby also adds, on the line after the exception message:

~~~
2026-10-25 12:00:00.000000 E [12345:1234 orders.rb:12] Orders -- Failed to ship -- Exception: NoMethodError: undefined method 'upcas' for an instance of String
Did you mean?  upcase
               upcase!
orders.rb:12:in 'Orders#ship'
...
~~~

The `log_exception_details` formatter option controls it:

| Value | Logs |
|-------|------|
| `true` | The detail, without the error_highlight source snippet. |
| `:with_source` | The detail, including the error_highlight source snippet. It is about 100 times slower, because error_highlight re-parses the source file of the failing line, and it copies source code into the log. |
| `false` | No detail. The exception message is unchanged either way. |

It defaults to `true` for the `:default`, `:color`, and `:pattern` formatters, and to `false` for
every other formatter, including `:one_line` and the syslog formatters, so their output does not
change. The syslog appender also turns it off for the formatter it uses with a local syslog daemon.
When enabled, `:one_line` joins the detail onto the same line, after ` -- `. With the `:json`
formatter and the others built on `:raw`, it adds an `exception.details` field (and `details`
within each `cause`), which `:logfmt` writes as `exception_details`; `:ecs` and `:new_relic_logs`
append it to `error.message`, on a line of its own. `:loki` writes the logged
exception's detail as `exception_details` in the structured metadata:

```ruby
# Include the error_highlight source snippet in development:
SemanticLogger.add_appender(io: $stdout, formatter: {color: {log_exception_details: :with_source}})

# Add exception.details to JSON output:
SemanticLogger.add_appender(file_name: "production.json", formatter: {json: {log_exception_details: true}})
```

The pattern formatter's `%{exception_details}` directive interpolates the detail.

Notes:

* On Ruby 3.2, a `NameError` or `NoMethodError` calls `inspect` on its receiver every time its
  message is built, and logging the detail builds it twice more. If the receivers of logged
  exceptions are slow to inspect, set `log_exception_details: false`. Ruby 3.3 and later do not
  inspect the receiver.
* An exception class that overrides `#detailed_message` without accepting extra keyword arguments
  (`def detailed_message(highlight: false)`) cannot be asked to leave out error_highlight's source
  snippet. When error_highlight decorates that exception (a `NameError`, `TypeError`, or
  `ArgumentError`), its detail is only logged with `:with_source`.

---

## Custom appenders

To write your own log appender it should meet the following requirements:

* Inherit from `SemanticLogger::Subscriber`.
* In the initializer, connect to the resource being logged to.
* Implement `#log(log)`, which writes to the relevant resource.
* Implement `#flush` if the resource can be flushed.
* Write a test for the new appender.

The `#log` method receives the log event as its parameter. For its structure, see
[Log Event](log.html).

Basic outline for an appender:

~~~ruby
require "semantic_logger"

class SimpleAppender < SemanticLogger::Subscriber
  attr_reader :url

  # Add additional arguments to the initializer while supporting all existing ones.
  def initialize(url:, **args, &block)
    super(**args, &block)
    @url = url
  end

  # Display the log struct and the text formatted output
  def log(log)
    # Display the raw log structure
    p log

    # Display the formatted output
    puts format_log(log)
  end

  # Optional
  def flush
    puts "Flush :)"
  end

  # Optional
  def close
    puts "Closing :)"
  ensure
    super
  end
end
~~~

Call `super` from `#close`, as above.

#### Capturing what the logging thread knows

The appender writes on a thread of its own, so it cannot read what only the thread that logged the
entry knows, such as a client's current scope, or the current trace. Return the objects that keep it
on the entry from `#source_captures`: Semantic Logger calls each with the entry on the thread that
logged it, after the `on_log` subscribers, while the appender is added. A capture keeps an object for
the appender with `log.capture(key, value)`, which formatters do not write, and the appender reads it
with `log.captured(key)`. A capture can also take a backtrace with `log.capture_backtrace!`, which
does nothing when the entry already has one:

~~~ruby
class SimpleAppender < SemanticLogger::Subscriber
  # Constants, so that each runs once per entry however many of these appenders are added.
  CAPTURE_SCOPE     = ->(log) { log.capture(:my_service, MyService.current_scope) }
  CAPTURE_BACKTRACE = ->(log) { log.capture_backtrace! unless log.exception }

  # Those of the formatter, such as the capture of the current trace for :json, and its own.
  def source_captures = [*super, CAPTURE_SCOPE, CAPTURE_BACKTRACE]

  def log(log)
    MyService.deliver(format_log(log), scope: log.captured(:my_service), backtrace: log.backtrace)
  end
end
~~~

Each capture runs only for an entry that an appender returning it writes at its level, as its
`#writes_level?(log)` answers, and once per entry, however many appenders return it. An appender
whose `#should_log?` accepts entries below its level also overrides `#writes_level?` to accept them.
The capture decides anything more, such as to take a backtrace only for an entry without an
exception. The appender's `filter` runs later, on its own thread. A capture that raises is reported
to the internal logger. Keep captures fast: they run in every log call of the application. An appender whose captures change after it was added, other than
by `formatter=`, calls `SemanticLogger::SourceCaptures.changed` afterwards. In a Ractor other than the
main one, only the captures that are shareable run, such as a module with a `call` method, for every
entry logged there.

Do not give the appender an option of the same name as one that `super` already accepts, such as
`host` or `level`: the appender's own keyword would take the value, so `super` would never receive
it. Call `super` before setting the appender's own instance variables, since `super` sets those of
every appender, such as `@name` and `@host`.

When the appender runs asynchronously (`async: true` or batching), an exception raised by `#log`
discards the message, and the worker thread backs off before writing the next one, on the basis
that the destination may be briefly unavailable. An exception caused by the content of one message
says nothing about whether the destination is available, and nor does one that writing the
message again cannot fix, such as a request the destination refuses outright for its credentials,
so the thread carries on straight away instead. `#message_error?(exception)` decides which is
which, and these are the message errors. Format each message with `format_log(log)` (or
a batch with `format_batch(logs)`) rather than `formatter.call`: any error the
formatter raises, including a `ScriptError` such as `NotImplementedError`, which would otherwise
stop the worker thread, is then raised as a `SemanticLogger::Subscriber::FormatError`, which
`#message_error?` recognizes, since a formatter can only fail because of the content of the message.
By default it also recognizes the errors raised when serializing a value that cannot be written
(`JSON::GeneratorError`, `JSON::NestingError`, `EncodingError`, and `FloatDomainError`). Override it
to recognize errors your appender's client raises for content it cannot write:

~~~ruby
def message_error?(exception)
  exception.is_a?(MyClient::InvalidDocument) || super
end
~~~

Any other error is the destination's, and discards the message (or the batch) by default, since
the write may have stored some or all of it. When the write that raised it cannot have stored any of
the messages, and writing them again later may succeed, such as when the appender could not connect,
or the destination answered that it is unavailable for now, return `true` from
`#wrote_nothing?(exception)`. The worker thread then writes the same message, or batch, again once
it has backed off. Once the destination has answered it with a failure after it was written again 3
times, the worker thread discards it and carries on with the next one. Keep the default, `false`,
whenever the destination may have stored them, such as when its answer timed out, since writing
them again would store them twice, and when writing them again is bound to fail the same way. While
a flush or close is waiting, the message or batch is discarded either way, so that the flush does
not wait out the back-offs.

When the write never reached the destination, such as when the appender could not connect, also
return `true` from `#not_sent?(exception)`, which is asked only once `#wrote_nothing?` has returned
`true`. Writing it again after such a failure does not count towards the 3 times, since the
destination has said nothing about the message, so that an outage loses no messages until the
worker thread gives up after `async_max_retries`:

~~~ruby
def wrote_nothing?(exception)
  not_sent?(exception) || exception.is_a?(MyClient::ServiceUnavailable)
end

def not_sent?(exception)
  exception.is_a?(MyClient::ConnectionRefused)
end
~~~

When `#log` or `#batch` writes the messages in more than one request, return `false` for an error
from any request after the first: the destination stored the messages of the earlier ones, which
would otherwise be written again. That includes a subclass of `SemanticLogger::Appender::Http`
whose `#log` or `#batch` calls `post` more than once.

A `SystemStackError` is handled separately: the message is discarded, and since a thread must not
overflow its stack twice (on macOS that crashes Ruby), the worker carries on in a new thread. Do not
rescue it in `#log` or `#batch`.

An appender that supports batching implements `#batch(logs)`. When `#batch` raises a message error,
the whole batch is discarded by default, since it may already have written some of the messages.
If `#batch` writes nothing unless every message can be written, for example because it formats
them all into one request before sending it, return `true` from `#batch_all_or_nothing?`. The batch
is then split up and retried, so that only the offending message is discarded:

~~~ruby
def batch(logs)
  client.send_all(logs.map { |log| format_log(log) })
end

def batch_all_or_nothing?
  true
end
~~~

A message error that the destination raises for any batch, whatever messages it holds, such as a
request refused for its credentials or its url, would be raised again for every part. Recognize it in
`#message_error?`, since writing the batch again cannot fix it, and return `true` from
`#fails_any_batch?(exception)` for it, so that the whole batch is discarded at once, rather than
every message sent again on its own to be refused in turn. `#fails_any_batch?` is asked only about
a message error, and returns `false` by default:

~~~ruby
def message_error?(exception)
  exception.is_a?(MyClient::Unauthorized) || exception.is_a?(MyClient::InvalidDocument) || super
end

def fails_any_batch?(exception)
  exception.is_a?(MyClient::Unauthorized)
end
~~~

The HTTP appenders answer both from the status of the response: a request rejected with a `400`,
`413`, or `422` is a message error that only some of the messages cause, and one rejected with any
other 4xx but `408` and `429`, such as a `401`, `403`, or `404`, is one that fails any batch.

A destination that stores the messages of a batch in order, and stops at the first one it rejects,
may say which one that is. Return its position in the batch, counted from 0, from
`#rejected_entry(exception)`: the messages before it are then counted as written, it is discarded
(with every message after it, when `#fails_any_batch?` is true), and the messages after it are
written again as a batch, so that none is written twice. It returns `nil` by default, when the
appender cannot tell. The `:splunk_http` appender answers it from the HTTP Event Collector's
`invalid-event-number`:

~~~ruby
def rejected_entry(exception)
  exception.rejected_index if exception.is_a?(MyClient::Rejected)
end
~~~

`#batch_all_or_nothing?` says nothing about an error from the destination: a batch formatted before
any of it is sent can still be stored by a destination whose answer then times out. Answer that from
`#wrote_nothing?`, for `#log` and `#batch` alike.

Such a `#batch` works with any formatter, including a formatter block. An appender that cannot be
batched in some configuration says why from `#batch_refusal`, and what to do instead, so that
`add_appender` raises an `ArgumentError` with it when asked to batch the appender, with
`batch: true` or by default, rather than add an appender that writes nothing. It returns `nil`, by
default, when the appender can be batched. For example, a `#batch` that formats the whole batch with
`format_batch(logs)` needs a formatter that implements `#batch(logs, logger)`, so return
`format_batch_refusal`, which says whether the appender's formatter can format a batch:

~~~ruby
def batch(logs)
  client.send_request(format_batch(logs))
end

def batch_refusal
  format_batch_refusal
end
~~~

Like `format_log` and `format_batch`, `format_batch_refusal` is a private helper of
`SemanticLogger::Subscriber`. It returns `nil` when the formatter implements
`#batch(logs, logger)`, and otherwise why it cannot format a batch, naming the formatter's class,
and what to do instead. That includes an appender that is its own formatter, since it implements
`#call`, for which the only advice is `batch: false`.

The error starts with `add_appender cannot batch <class>: `, followed by the reason.
`SemanticLogger::Appender::Http`, and the appenders derived from it, such as `:loki`, answer for
their own `#batch`, so a subclass that replaces `#batch` is batched with any formatter, unless its
own `#batch_refusal` says otherwise. A subclass whose `#batch` calls `super`, or that a prepended
module wraps, still formats the whole batch with `format_batch`, yet is not refused on its own, so
define its `#batch_refusal` too:

~~~ruby
class FilteredHttp < SemanticLogger::Appender::Http
  def batch(logs)
    super(logs.reject { |log| log.name == "HealthCheck" })
  end

  def batch_refusal
    format_batch_refusal
  end
end
~~~

An appender that inherits a `#batch` that its destination rejects, whatever the formatter, returns a
reason of its own from `#batch_refusal`:

~~~ruby
def batch_refusal
  "the server takes one entry per request. Add it without batch: true."
end
~~~

Register the appender by passing an instance to `add_appender`:

~~~ruby
SemanticLogger.add_appender(appender: SimpleAppender.new(url: "https://logs.example.com"))
~~~

Give the instance its own options, such as `level:` and `formatter:`, and a formatter block, when
creating it, since `add_appender` adds it as it is. Only the options of `add_appender` itself, such as
`async:` and `batch:`, apply to an instance:

~~~ruby
appender = SimpleAppender.new(url: "https://logs.example.com", level: :warn, formatter: :json)
SemanticLogger.add_appender(appender: appender, async: true)
~~~

Look at the
[existing appenders](https://github.com/reidmorrison/semantic_logger/tree/main/lib/semantic_logger/appender)
for good examples. To have a custom appender included in the standard list, submit it with complete
working tests; see the
[Graylog Appender Test](https://github.com/reidmorrison/semantic_logger/blob/main/test/appender/graylog_test.rb)
for an example.

---

## Managing appenders and lifecycle

### Adding and removing appenders

`SemanticLogger.add_appender` returns the appender it created, which can be used to remove that
appender later:

~~~ruby
appender = SemanticLogger.add_appender(file_name: "development.log")

# ... later
SemanticLogger.remove_appender(appender)
~~~

`remove_appender` stops sending log messages to the appender, then waits, as `SemanticLogger.flush`
does, until the messages already logged are written to the other appenders and those are flushed,
so that none is still being written to the appender when it closes it. Closing the appender closes
its log file, or its connections to its server, and `:cloudwatch_logs` sends the entries it has
buffered. In a forked child, closing an appender leaves the connections it inherited to the parent
process, and `remove_appender` first lets the appenders reopen, when they have not yet, so that the
appender closes only what the child built (see [Process forking](operations.html#process-forking)).

An appender added with `async: true` or in batches writes on a thread of its own, which the thread
that writes to every appender may be waiting for. So when `remove_appender` is called on that
thread, such as by an appender of your own as it writes, removing itself or another appender, it
does not wait: it returns `true` at once. The thread that writes to every appender then, once it
has written the messages logged before, closes the appender between writes, never while it is
writing to it, and removes it from the list. Until then, `SemanticLogger.appenders` still lists the
appender, and it is still given the messages logged before. An appender that removes itself is
closed once its current write has returned. When the process forks before that, the child still
removes the appender, once it has reopened it, so that it closes only what the child built.

A message logged on that thread, such as by a library that your appender calls as it writes, is
dropped at once when it finds the queue of the thread that writes to every appender full while your
appender's own queue is full too, or a flush or close of your appender is waiting, since that thread
may then be waiting for room on your appender's queue, or for your appender to flush. That holds
whoever asked for the flush or close, so such a message can be dropped even when it could safely
have waited: a dropped message is the price of never waiting forever.

Other appender management methods:

~~~ruby
# The list of currently active appenders
SemanticLogger.appenders

# Remove and close every appender
SemanticLogger.clear_appenders!

# Flush all appenders, then close them ( called automatically at process exit )
SemanticLogger.close
~~~

### Changing an appender while running

Keep the appender returned by `add_appender` to change its level or formatter later, without
restarting the application. The formatter accepts the same values as the `formatter:` option:

~~~ruby
console = SemanticLogger.add_appender(io: $stdout, formatter: :color)

# ... later
console.level     = :debug
console.formatter = :json
~~~

An appender that formats its messages as one batch, such as `:http` or `:loki` with `batch: true`,
needs a formatter that implements `#batch(logs, logger)`, such as `:json`. `add_appender` checks the
formatter it is added with, but not one set later: a batch that the new formatter cannot format is
not written.

Messages are formatted as they are written. When the appender runs asynchronously, messages still
on its queue are written with the new formatter. Call `SemanticLogger.flush` just before changing it
so that messages logged before the flush keep the old one.

Only one appender may write to each of `$stdout` and `$stderr`, since a second one would duplicate
every line, so `add_appender` ignores (and warns about) a second appender for the same console
stream, and returns `nil`. To change how the console output looks, find the existing appender and
change its formatter as above:

~~~ruby
console = SemanticLogger.appenders.find { |appender| appender.console_stream == :stdout }
console&.formatter = :json
~~~

`find` returns `nil` when no appender writes to that stream.

Or remove it with `SemanticLogger.remove_appender(console)` and then add the new one.

### Flushing

Semantic Logger automatically flushes all appenders (log files, etc.) when a process exits. During
an outage of the destination of an appender added with `async: true` or in batches, the flush
discards that appender's queued messages once a write fails, rather than wait for each one to fail
in turn. At exit, any other appender whose destination fails a write is given no more messages for
the rest of the flush, which still flushes it; see
[Retry a failing appender](operations.html#retry-a-failing-appender). The `flush` method
is not defined on individual logger instances, since there may be many of them. To perform a global
flush of all appenders and wait for any queued messages to be written:

~~~ruby
SemanticLogger.flush
~~~

It returns `true` once the flush has run, in synchronous mode too, as do `SemanticLogger.close` and
`SemanticLogger.clear_appenders!`. That does not mean that every appender succeeded: one that fails
is reported to the internal logger, and the others are still flushed or closed.

Called on the thread of an appender added with `async: true` or in batches, such as by an appender
of your own as it writes, `SemanticLogger.flush` returns `false` at once without flushing, since the
thread that writes to every appender waits for that thread to flush its appender, and so would wait
forever. So do `SemanticLogger.close` and `SemanticLogger.clear_appenders!`. The first such call is
reported to the internal logger.

### Capturing context with `on_log`

Register a block to be called for every log entry, just before it is placed on the queue. The block
runs inline on the thread that created the entry, so it can capture request-scoped or thread-local
context that would otherwise be lost once the entry is handed off to the background thread:

~~~ruby
SemanticLogger.on_log do |log|
  log.set_context(:request_id, Thread.current[:request_id])
end
~~~

Because these callbacks run on the application's own thread, keep them fast. The captured context is
available to appenders and formatters as `log.context`, and formatters that write the context, such
as `:loki`, write it too. An appender of your own that needs something from the logging thread that
is not log data, such as a client's current scope, captures it itself instead (see
[Capturing what the logging thread knows](#capturing-what-the-logging-thread-knows)). The `on_log`
subscribers run before those captures, so a subscriber that needs a backtrace takes one with
`log.capture_backtrace!`.
