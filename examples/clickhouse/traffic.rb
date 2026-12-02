# Keeps sending log entries and metrics from a pretend online store, so that the Grafana dashboards of
# compose.yml have something to show. The `traffic` service of compose.yml runs it in two containers,
# each a process of its own, with the lib directory of this checkout. See docs/observability.md.
#
# Every few minutes the payment gateway has a bad minute, with more failures and slower charges.
#
# To run it on this host instead, against the Collector of compose.yml:
#
#   bundle exec ruby examples/clickhouse/traffic.rb
require "securerandom"
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__))
require "semantic_logger"

SemanticLogger.application   = "storefront"
SemanticLogger.environment   = "development"
SemanticLogger.default_level = :debug

# Log entries, in batches, to the Collector: http://localhost:4318 unless OTEL_EXPORTER_OTLP_ENDPOINT
# names another, as compose.yml does.
SemanticLogger.add_appender(appender: :otlp)
# Metrics every 10 seconds, with Semantic Logger's own metrics about its queues (internal_metrics).
SemanticLogger.add_appender(metric: :otlp, interval: 10, internal_metrics: true)
# Warnings and errors also on standard out, for `docker compose logs traffic`.
SemanticLogger.add_appender(io: $stdout, formatter: :color, level: :warn)

module Storefront
  # Raised by the payment gateway when the card is declined.
  class PaymentDeclined < StandardError; end

  # Raised by the payment gateway when it does not answer, with the network error as its cause.
  class GatewayTimeout < StandardError; end

  # Whether the payment gateway is having a bad minute: one minute in every five.
  def self.incident?
    (Time.now.to_i / 60) % 5 == 4
  end

  class Inventory
    include SemanticLogger::Loggable

    WAREHOUSES = %w[east west].freeze

    def initialize
      @stock = WAREHOUSES.to_h { |warehouse| [warehouse, 500] }
    end

    def reserve(items)
      warehouse = WAREHOUSES.sample
      @stock[warehouse] -= items
      if @stock[warehouse] < 50
        logger.warn("Low stock, restocking", warehouse: warehouse, remaining: @stock[warehouse])
        @stock[warehouse] += 450
      end
      logger.gauge("inventory.stock_level", @stock[warehouse], unit: "{item}", dimensions: {warehouse: warehouse})
      logger.record("inventory.items_reserved", items, unit: "{item}")
      logger.debug("Reserved items", warehouse: warehouse, items: items)
    end
  end

  class Payments
    include SemanticLogger::Loggable

    GATEWAYS = %w[stripe paypal].freeze

    # Charges the order, trying again after a timeout. Most charges need no retry.
    def charge(total)
      gateway = GATEWAYS.sample
      retries = 0
      begin
        logger.time("payments.charge", dimensions: {gateway: gateway}) { call_gateway }
      rescue GatewayTimeout => e
        retries += 1
        logger.warn("Payment gateway timed out, retrying", gateway: gateway, attempt: retries, exception: e)
        retry if retries < 2
        raise
      ensure
        logger.record("payments.charge.retries", retries, unit: "{retry}", dimensions: {gateway: gateway})
      end
      logger.info("Charged card", gateway: gateway, total: total)
    end

    private

    def call_gateway
      bad = Storefront.incident?
      sleep(rand(0.005..(bad ? 0.2 : 0.04)))
      raise(PaymentDeclined, "card declined: insufficient funds") if rand < (bad ? 0.08 : 0.02)
      return unless rand < (bad ? 0.15 : 0.01)

      begin
        raise(Errno::ECONNRESET, "payment gateway")
      rescue Errno::ECONNRESET
        # Raised while the network error is handled, so that it becomes the cause.
        raise(GatewayTimeout, "no answer within 30s")
      end
    end
  end

  class Orders
    include SemanticLogger::Loggable

    PLANS = %w[free pro enterprise].freeze

    def create(items, total)
      plan  = PLANS.sample
      order = SecureRandom.random_number(1_000_000)
      logger.measure_debug("Saved order", metric: "orders.save", order_id: order) { sleep(rand(0.001..0.01)) }
      logger.increment("orders.created", dimensions: {plan: plan})
      logger.info("Created order", order_id: order, items: items, total: total, plan: plan)
      order
    end
  end

  class Mailer
    include SemanticLogger::Loggable

    def receipt(order)
      logger.debug("Sent receipt", order_id: order)
    end
  end

  # One request to place an order, with the trace that every one of its log entries is linked to.
  class Checkout
    include SemanticLogger::Loggable

    def initialize
      @inventory = Inventory.new
      @payments  = Payments.new
      @orders    = Orders.new
      @mailer    = Mailer.new
      @carts     = {"active" => 20, "abandoned" => 5}
      # The carts open now, reported once per interval as an up-down counter.
      logger.observe_metrics do |metrics|
        @carts.each_pair do |state, total|
          metrics.up_down_counter("carts.open", total, unit: "{cart}", dimensions: {state: state})
        end
      end
    end

    def call
      trace = {request_id: SecureRandom.uuid, trace_id: SecureRandom.hex(16), span_id: SecureRandom.hex(8)}
      SemanticLogger.named_tagged(trace) { place_order }
    end

    private

    def place_order
      items = rand(1..5)
      total = (items * rand(5.0..80.0)).round(2)
      move_carts
      @inventory.reserve(items)
      @payments.charge(total)
      @mailer.receipt(@orders.create(items, total))
    rescue PaymentDeclined, GatewayTimeout => e
      logger.error("Order failed", exception: e, items: items, total: total)
    end

    def move_carts
      @carts["active"]    = (@carts["active"] + rand(-2..2)).clamp(5, 60)
      @carts["abandoned"] = (@carts["abandoned"] + rand(-1..1)).clamp(0, 30)
    end
  end
end

# `docker compose down` stops the container with TERM, and Ctrl-C sends INT: stop between two orders,
# rather than in the middle of one, where a duration being timed would be recorded with the error.type
# of the exception that stopped it, then exit, which sends what is queued.
stopping = false
%w[TERM INT].each { |signal| trap(signal) { stopping = true } }
SemanticLogger["Storefront"].info("Started", pid: Process.pid)
checkout = Storefront::Checkout.new
until stopping
  checkout.call
  sleep(rand(0.1..0.4))
end
