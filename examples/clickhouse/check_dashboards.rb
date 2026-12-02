# Runs the query of every panel of the dashboards in grafana/dashboards through Grafana's query API,
# and reports each panel that returns an error or no rows. It proves that the dashboards, the data
# source, the Collector, and ClickHouse fit together, against what the traffic service sent.
#
# It also follows the links of each panel: one to the Logs dashboard must find log entries for at least
# one of the panel's rows, with the filters that it sets; one to another dashboard must name one that
# exists.
#
# test.rb runs it. To run it against a stack that is up, such as the one of the quick start:
#
#   ruby examples/clickhouse/check_dashboards.rb [grafana url]
require "json"
require "net/http"
require "uri"

class DashboardCheck
  # A link from a panel to a dashboard: which dashboard it opens, and the variables that it sets there.
  class Link
    # The values that Grafana fills in from the row or series that was clicked.
    ROW_VALUE = /\$\{__(?:data\.fields|field\.labels)\.(\w+):percentencode\}/
    # A variable of the panel's dashboard, passed on as it is.
    PASSED_ON = /\A\$\{(\w+):queryparam\}\z/

    attr_reader :title

    # Returns [Array<Link>] the links of the panel's series and of its columns.
    def self.of(panel)
      config    = panel.fetch("fieldConfig", {})
      overrides = config.fetch("overrides", []).flat_map { |override| override.fetch("properties", []) }
      links     = overrides.select { |property| property["id"] == "links" }.flat_map { |property| property["value"] }
      [*config.dig("defaults", "links"), *links].compact.map { |link| new(title: link["title"], url: link["url"]) }
    end

    def initialize(title:, url:)
      @title        = title
      @path, @query = url.split("?", 2)
      @query      ||= ""
    end

    # Returns [String] the uid of the dashboard that the link opens.
    def dashboard_uid = @path[%r{\A/d/([^/]+)}, 1]

    # Whether the row has every value that the link uses. Without one, the link would leave its filter
    # empty, which matches every entry.
    def for?(row) = @query.scan(ROW_VALUE).flatten.none? { |name| row.fetch(name, "").to_s.empty? }

    # Returns [Hash] the variables that the link sets, given those of its panel's dashboard, and the
    # values of the row. The time range, the only other part of a link, is not a variable.
    def variables(current, row)
      @query.split("&").each_with_object({}) do |part, variables|
        if (name = part[PASSED_ON, 1])
          variables[name] = current.fetch(name)
        elsif part.start_with?("var-")
          name, value     = part.delete_prefix("var-").split("=", 2)
          value           = value.gsub(ROW_VALUE) { encode(row.fetch(Regexp.last_match(1))) }
          variables[name] = URI.decode_www_form_component(value)
        end
      end
    end

    private

    def encode(value) = URI.encode_www_form_component(value.to_s)
  end

  DASHBOARDS = File.join(__dir__, "grafana", "dashboards")

  # The most rows of a panel that a link is tried with: a link that finds nothing for any of them is
  # as broken as one that finds nothing for hundreds, and each row costs a query.
  LINK_ROWS = 20

  # The metrics that the panels of the Metric menu are tried with, one of each type that traffic.rb
  # sends: a panel passes when any of them gives it rows, as each panel shows only some types.
  METRICS = ["orders.created", "payments.charge", "carts.open", "inventory.stock_level"].freeze

  # Parameters:
  #   grafana_url: [String] Where Grafana answers, without signing in.
  #   service:     [String] The service that the dashboards are checked for.
  #   since:       [Integer] How far back to query, in seconds.
  def initialize(grafana_url:, service: "storefront", since: 1800)
    @grafana   = URI(grafana_url)
    @since_ms  = since * 1000
    # A filter of the log entries left empty matches every entry, and the process "all" every process.
    @variables = {
      "service" => service, "process" => "all", "level" => "all", "logger" => "", "exception" => "",
      "trace_id" => "", "search" => "", "metric" => METRICS.first
    }
  end

  # Returns [Array<String>] a line for each panel or link that failed, empty when every panel returned
  # rows and every link found what it opens. Prints a line for each one that passed.
  def failures
    dashboards.flat_map do |dashboard|
      panels(dashboard).flat_map { |panel| panel_failures("#{dashboard['title']} / #{panel['title']}", panel) }
    end
  end

  private

  def dashboards
    @dashboards ||= Dir[File.join(DASHBOARDS, "*.json")].map { |path| JSON.parse(File.read(path)) }
  end

  def panels(dashboard) = dashboard["panels"].reject { |panel| panel["type"] == "row" }

  def panel_failures(title, panel)
    variables, frames = first_with_rows(panel)
    return ["#{title}: no rows"] unless frames

    puts("ok   #{title} (#{row_count(frames)} rows#{", metric #{variables['metric']}" if metric?(panel)})")
    rows = link_values(frames)
    Link.of(panel).filter_map { |link| link_failure("#{title} / #{link.title}", link, variables, rows) }
  rescue StandardError => e
    ["#{title}: #{e.message}"]
  end

  # Returns [Array] the variables and frames of the first metric that gives the panel rows, or nil.
  def first_with_rows(panel)
    candidates = metric?(panel) ? METRICS.map { |metric| @variables.merge("metric" => metric) } : [@variables]
    candidates.each do |variables|
      frames = frames_of(panel, variables)
      return [variables, frames] if row_count(frames).positive?
    end
    nil
  end

  def metric?(panel) = panel["targets"].any? { |target| target["rawSql"].include?("${metric") }

  # Some rows may have no log entries to find, so one row is enough: it stops at the first row that
  # finds some.
  def link_failure(title, link, variables, rows)
    return dashboard_failure(title, link) unless link.dashboard_uid == "semantic-logger-logs"

    entries = log_entries_panel
    usable  = rows.select { |row| link.for?(row) }.first(LINK_ROWS)
    return "#{title}: no row has every value that the link uses" if usable.empty?

    tried = usable.index do |row|
      row_count(frames_of(entries, @variables.merge(link.variables(variables, row)))).positive?
    end
    return "#{title}: no log entries for any of #{usable.size} rows" unless tried

    puts("ok   #{title} (found by row #{tried + 1} of #{usable.size})")
    nil
  rescue StandardError => e
    "#{title}: #{e.message}"
  end

  def dashboard_failure(title, link)
    uid = link.dashboard_uid
    return "#{title}: no dashboard #{uid}" unless dashboards.any? { |board| board["uid"] == uid }

    puts("ok   #{title} (opens #{uid})")
    nil
  end

  def log_entries_panel
    logs = dashboards.find { |board| board["uid"] == "semantic-logger-logs" } || raise("no Logs dashboard")
    panels(logs).find { |panel| panel["type"] == "logs" } || raise("no log entries panel in Logs")
  end

  # Returns [Integer] the rows that hold a value other than their time: Grafana shows no data for a
  # query that returns only NULLs, such as Entries lost without internal metrics.
  def row_count(frames)
    frames.sum do |frame|
      fields  = frame.dig("schema", "fields") || []
      columns = (frame.dig("data", "values") || []).reject.with_index { |_, i| fields.dig(i, "type") == "time" }
      columns.empty? ? 0 : columns.transpose.count { |row| row.any? { |value| !value.nil? } }
    end
  end

  # Returns [Array<Hash>] the values that a link can use: the labels of each series, or else the
  # columns of each row.
  def link_values(frames)
    frames.flat_map do |frame|
      fields = frame.dig("schema", "fields")
      labels = fields.filter_map { |field| field["labels"] }
      next labels if labels.any?

      frame.dig("data", "values").transpose.map { |row| fields.map { |field| field["name"] }.zip(row).to_h }
    end.uniq
  end

  def frames_of(panel, variables)
    panel["targets"].flat_map { |target| target_frames(target, variables) }
  end

  def target_frames(target, variables)
    now      = (Time.now.to_f * 1000).to_i
    query    = target.merge(
      "rawSql" => interpolate(target["rawSql"], variables), "intervalMs" => 30_000, "maxDataPoints" => 500
    )
    body     = {"queries" => [query], "from" => (now - @since_ms).to_s, "to" => now.to_s}
    results  = JSON.parse(post("/api/ds/query", body).body).fetch("results")
    results.values.flat_map do |result|
      raise(result["error"]) if result["error"]

      result.fetch("frames", [])
    end
  end

  # Grafana's front end fills in the dashboard variables; the query API does not, so it is done here,
  # as the `:sqlstring` format does: quoted, with each quote doubled.
  def interpolate(sql, variables)
    sql.gsub(/\$\{(\w+)(:sqlstring)?\}/) do
      value = variables.fetch(Regexp.last_match(1))
      Regexp.last_match(2) ? "'#{value.gsub("'", "''")}'" : value
    end
  end

  def post(path, body)
    request      = Net::HTTP::Post.new(path, "Content-Type" => "application/json")
    request.body = JSON.generate(body)
    response     = Net::HTTP.start(@grafana.host, @grafana.port) { |http| http.request(request) }
    raise("HTTP #{response.code}: #{response.body[0, 300]}") unless response.is_a?(Net::HTTPSuccess)

    response
  end
end

if $PROGRAM_NAME == __FILE__
  failures = DashboardCheck.new(grafana_url: ARGV.fetch(0, "http://localhost:3000")).failures
  failures.each { |failure| warn("FAIL #{failure}") }
  exit(failures.empty? ? 0 : 1)
end
