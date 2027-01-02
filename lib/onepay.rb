# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "time"
require "uri"

# 01Pay API client for Ruby 2.7+ (standard library only).
#
# Safe by default: HTTPS only (except localhost), no redirects, TLS verified,
# 20 s timeout, responses capped at 1 MB, ids checked before they go into a URL,
# webhook signatures compared in constant time with a 5-minute window.
module OnePay
  VERSION = "1.7.0"
  DEFAULT_URL = "https://app.01pay.io"

  # An error of the API (status > 0) or of a local check (0).
  class Error < StandardError
    attr_reader :status, :code

    def initialize(message, status = 0, code = nil)
      super(message)
      @status = status
      @code = code
    end
  end

  # Answers are plain hashes with string keys, as in the API reference.
  class Client
    MAX_BYTES = 1 << 20
    KEY = /\A(?:01p|cg)_(live|test)_[A-Za-z0-9_-]{40}\z/.freeze
    ID = /\A(?:(?:inv|chk|po|pay|wl)_[A-Za-z0-9]{6,40}|c[a-z0-9]{20,30})\z/.freeze

    def initialize(api_key, base_url: DEFAULT_URL, timeout: 20)
      raise Error, "Malformed API key: expected 01p_live_… or 01p_test_…." unless KEY.match?(api_key.to_s)

      begin
        u = URI.parse(base_url.to_s)
      rescue URI::InvalidURIError
        raise Error, "base_url is not a URL."
      end
      raise Error, "base_url is not a URL." if u.host.to_s.empty?

      local = ["localhost", "127.0.0.1", "[::1]"].include?(u.host)
      raise Error, "base_url must be https://" unless u.scheme == "https" || (local && u.scheme == "http")
      raise Error, "base_url must be a plain origin." if u.userinfo || u.query || u.fragment || !["", "/"].include?(u.path)

      @key = api_key
      @uri = u
      @timeout = timeout
    end

    # Never show the key in logs and error reports.
    def inspect
      "#<OnePay::Client #{@uri.host}>"
    end

    # ── coins ──

    def coins
      call(:get, "/v1/coins")["items"]
    end

    # The currencies a price may be in now, and the dollars for one unit of each.
    def currencies
      call(:get, "/v1/currencies")["items"]
    end

    # ── hosted checkout: send the buyer to checkout["pay_url"] ──

    # Open a checkout. The same order_id returns the same checkout.
    # The price: amount_usd, or price_amount with price_currency for a shop in another currency.
    def create_checkout(order_id:, amount_usd: nil, price_amount: nil, price_currency: nil, description: nil, coins: nil, success_url: nil, cancel_url: nil, callback_url: nil)
      call(:post, "/v1/checkouts", { order_id: order_id.to_s, **price(amount_usd, price_amount, price_currency), description: description, coins: coins,
                                     success_url: success_url, cancel_url: cancel_url, callback_url: callback_url })
    end

    def get_checkout(id)
      call(:get, "/v1/checkouts/#{id!(id)}")
    end

    # H2H: open the invoice for the coin the buyer picked on your own page.
    def pick_coin(checkout_id, network:, coin:)
      call(:post, "/v1/checkouts/#{id!(checkout_id)}/coin", { network: network, coin: coin })
    end

    # ── invoices (H2H with the coin chosen up front) ──

    def create_invoice(order_id:, network:, coin:, amount_usd: nil, price_amount: nil, price_currency: nil, description: nil, success_url: nil, callback_url: nil)
      call(:post, "/v1/invoices", { order_id: order_id.to_s, **price(amount_usd, price_amount, price_currency), network: network, coin: coin,
                                    description: description, success_url: success_url, callback_url: callback_url })
    end

    def get_invoice(id)
      call(:get, "/v1/invoices/#{id!(id)}")
    end

    def list_invoices(order_id: nil, status: nil, limit: nil)
      call(:get, "/v1/invoices#{query(order_id: order_id, status: status, limit: limit)}")["items"]
    end

    # ── permanent deposit addresses: one per customer, every deposit credited ──

    # The customer's address on a network (tron, or evm for all EVM networks); always the same for the same customer.
    def static_wallet(customer_id, network:)
      call(:post, "/v1/static-wallets", { customer_id: customer_id.to_s, network: network })
    end

    def get_static_wallet(customer_id)
      raise Error, "customer_id is empty." if customer_id.to_s.empty?

      call(:get, "/v1/static-wallets#{query(customer_id: customer_id)}")
    end

    def static_deposits(customer_id: nil, limit: nil, before: nil)
      before = before.getutc.iso8601(3) if before.is_a?(Time)
      call(:get, "/v1/static-wallets/deposits#{query(customer_id: customer_id, limit: limit, before: before)}")["items"]
    end

    # ── balance and withdrawals ──

    def balances
      call(:get, "/v1/balances")
    end

    def addresses
      call(:get, "/v1/addresses")["items"]
    end

    # Withdraw to one of your whitelisted addresses. Reuse the same idempotency_key when you retry.
    def create_payout(address_id:, amount_usd:, idempotency_key:, coin: nil)
      raise Error, "idempotency_key: 8–64 letters, digits, - or _." unless /\A[A-Za-z0-9_-]{8,64}\z/.match?(idempotency_key.to_s)
      raise Error, 'amount_usd: a string like "125.50".' unless amount_usd.is_a?(String) && /\A\d+(\.\d{1,2})?\z/.match?(amount_usd)

      call(:post, "/v1/payouts", { address_id: address_id, amount_usd: amount_usd, coin: coin }, "Idempotency-Key" => idempotency_key.to_s)
    end

    def get_payout(id)
      call(:get, "/v1/payouts/#{id!(id)}")
    end

    private

    def id!(id)
      ID.match?(id.to_s) ? id.to_s : raise(Error, "Malformed id.")
    end

    def price(usd, amount, currency)
      return { amount_usd: number(usd, "amount_usd") } if amount.nil? && currency.nil?
      raise Error, "Send amount_usd, or price_amount with price_currency." if !usd.nil? || amount.nil? || currency.to_s.strip.empty?

      { price_amount: number(amount, "price_amount"), price_currency: currency.to_s.strip.upcase }
    end

    # Takes a number, a BigDecimal or a string like "49.90".
    def number(amount, name)
      n = Float(amount)
      raise ArgumentError unless n.finite?

      n
    rescue ArgumentError, TypeError
      raise Error, "#{name} is not a number."
    end

    def query(params)
      params = params.reject { |_, v| v.nil? }
      params.empty? ? "" : "?#{URI.encode_www_form(params)}"
    end

    def call(method, path, body = nil, headers = {})
      req = (method == :post ? Net::HTTP::Post : Net::HTTP::Get).new(path)
      req["Authorization"] = "Bearer #{@key}"
      req["Accept"] = "application/json"
      req["User-Agent"] = "01pay-ruby/#{VERSION}"
      headers.each { |k, v| req[k] = v }
      if body
        req["Content-Type"] = "application/json"
        req.body = JSON.generate(body.reject { |_, v| v.nil? })
      end
      status, raw = send_request(req)
      data = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        nil
      end
      data = nil unless data.is_a?(Hash)
      raise Error.new((data && data["message"] || "HTTP #{status}").to_s, status, data && data["error"]) if status >= 400
      raise Error.new("Redirects are not followed.", status) if status >= 300
      raise Error.new("Response is not JSON.", status) unless data

      data
    end

    def send_request(req)
      http = Net::HTTP.new(@uri.hostname, @uri.port)
      http.use_ssl = @uri.scheme == "https"
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = [10, @timeout].min
      http.read_timeout = http.write_timeout = @timeout
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
      raw = +""
      status = 0
      http.start do |h|
        h.request(req) do |res|
          status = res.code.to_i
          res.read_body do |chunk|
            raw << chunk
            raise Error.new("Response too large.", status) if raw.bytesize > MAX_BYTES
            raise Error, "Network error: the request timed out." if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          end
        end
      end
      [status, raw.force_encoding(Encoding::UTF_8)]
    rescue Timeout::Error
      raise Error, "Network error: the request timed out."
    rescue SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse => e
      raise Error, "Network error: #{e.message}"
    end
  end

  # Check a webhook and return its event (a hash), or raise OnePay::Error: answer 401 then.
  #
  # raw_body - the request body before any JSON parsing: request.raw_post in Rails, request.body.read in Sinatra.
  # headers  - request.headers in Rails, request.env in Sinatra and Rack, or a hash of headers.
  #
  # Store event["id"] and ignore an id you have already handled.
  def self.verify_webhook(raw_body, headers, secret, tolerance: 300)
    raise Error, "Webhook: the secret is empty." if secret.to_s.empty?

    ts = header(headers, "X-01Pay-Timestamp")
    sig = header(headers, "X-01Pay-Signature")
    raise Error, "Webhook: missing signature headers." unless /\A\d{9,12}\z/.match?(ts) && sig.start_with?("v1=")
    raise Error, "Webhook: timestamp outside the allowed window." if (Time.now.to_i - ts.to_i).abs > tolerance

    raw = raw_body.to_s.b
    want = "v1=" + OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, "#{ts}.".b + raw)
    raise Error, "Webhook: bad signature." unless same?(want, sig)

    event = begin
      JSON.parse(raw.force_encoding(Encoding::UTF_8))
    rescue JSON::ParserError
      nil
    end
    raise Error, "Webhook: event id mismatch." unless event.is_a?(Hash) && event["id"].is_a?(String) && event["id"] == header(headers, "X-01Pay-Event-Id")

    event
  end

  def self.header(headers, name)
    value = headers[name] || headers["HTTP_" + name.upcase.tr("-", "_")]
    value ||= headers.find { |k, _| k.to_s.casecmp?(name) }&.last if headers.is_a?(Hash)
    (value.is_a?(Array) ? value.first : value).to_s
  end
  private_class_method :header

  def self.same?(a, b)
    return false unless a.bytesize == b.bytesize

    a.bytes.zip(b.bytes).reduce(0) { |acc, (x, y)| acc | (x ^ y) }.zero?
  end
  private_class_method :same?
end
