# frozen_string_literal: true
# Offline: no account, no network.
require "json"
require "openssl"
require_relative "../lib/onepay"

KEY = "01p_test_#{'x' * 40}"
SECRET = "test-secret-not-real"
BODY = JSON.generate("id" => "evt_1", "type" => "invoice.paid", "data" => { "order_id" => "A-1" })

def sign(time, body = BODY)
  { "X-01Pay-Timestamp" => time.to_s, "X-01Pay-Event-Id" => "evt_1", "X-01Pay-Signature" => "v1=" + OpenSSL::HMAC.hexdigest("SHA256", SECRET, "#{time}.#{body}") }
end

def refused(name)
  yield
rescue OnePay::Error
  nil
else
  abort "FAIL: #{name} was accepted"
end

now = Time.now.to_i
abort "FAIL: a good webhook" unless OnePay.verify_webhook(BODY, sign(now), SECRET)["type"] == "invoice.paid"
refused("a changed body") { OnePay.verify_webhook("#{BODY} ", sign(now), SECRET) }
refused("an old webhook") { OnePay.verify_webhook(BODY, sign(now - 900), SECRET) }
refused("another event id") { OnePay.verify_webhook(BODY, sign(now).merge("X-01Pay-Event-Id" => "evt_2"), SECRET) }
refused("no headers") { OnePay.verify_webhook(BODY, {}, SECRET) }
refused("an empty secret") { OnePay.verify_webhook(BODY, sign(now), "") }
refused("plain http") { OnePay::Client.new(KEY, base_url: "http://pay.example.com") }
refused("a malformed key") { OnePay::Client.new("nope") }
refused("a path in an id") { OnePay::Client.new(KEY).get_invoice("../../admin") }
puts "ok"
