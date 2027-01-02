[![Crypto payment gateway SDK for Ruby and Rails by 01Pay](.github/banner.png)](https://01pay.io)

# Crypto payment gateway SDK for Ruby and Rails

Accept USDT, USDC, Bitcoin, Ethereum, Solana and other coins from Ruby. The gem opens a payment page or an invoice in a chosen coin and checks signed webhooks. Ruby 2.7+, with or without Rails, standard library only.

[Download](https://github.com/01pay-io/crypto-payment-gateway-ruby/releases/latest) · [API reference](https://app.01pay.io/docs) · [Create an account](https://app.01pay.io/?lang=en#register) · [01pay.io](https://01pay.io)

## Install

Add to the Gemfile:

```ruby
gem "onepay-sdk", git: "https://github.com/01pay-io/crypto-payment-gateway-ruby.git"
```

The gem is not on RubyGems yet. Without Bundler copy the `lib` folder and use `require_relative "lib/onepay"`.

## Take a payment

```ruby
PAY = OnePay::Client.new(ENV.fetch("ONEPAY_API_KEY"))

checkout = PAY.create_checkout(
  order_id: "A-1001",
  amount_usd: 49.90,
  description: "Pro plan, 1 month",
  success_url: "https://shop.example/thanks"
)
redirect_to checkout["pay_url"], allow_other_host: true
```

## Prices in another currency

If your prices are not in dollars, send them as they are. 01Pay converts the price at the current rate when the order is opened, and the buyer sees your price and the exact amount in the coin.

```ruby
checkout = PAY.create_checkout(order_id: "A-1002", price_amount: 1000, price_currency: "CZK")
```

When the order is paid, compare `price_amount` and `price_currency` of the payment with your order. `currencies` lists the currencies available now.

## Handle the webhook (Rails)

```ruby
class OnepayWebhooksController < ActionController::API
  def create
    event = OnePay.verify_webhook(request.raw_post, request.headers, ENV.fetch("ONEPAY_WEBHOOK_SECRET"))

    if event["type"] == "invoice.paid"
      # Ask the API again, then compare the amount with your order
      invoice = PAY.get_invoice(event["data"]["id"])
      order = Order.find_by(number: invoice["order_id"])
      if order && %w[paid overpaid].include?(invoice["status"]) && invoice["amount_usd"] >= order.total_usd
        order.mark_paid! # must do nothing the second time
      end
    end
    head :ok
  rescue OnePay::Error => e
    head(e.status.zero? && e.message.start_with?("Webhook") ? :unauthorized : :service_unavailable)
  end
end
```

`503` tells 01Pay to send the webhook again later, so a short network problem loses nothing.

## Show the address on your own page

```ruby
coins = PAY.coins
invoice = PAY.pick_coin(checkout["id"], network: "tron", coin: "trc20/usdt")
# invoice["address"], invoice["amount"], invoice["memo"]
```

## A permanent address for every customer

```ruby
wallet = PAY.static_wallet("user-42", network: "evm") # or "tron"
# every transfer to wallet["addresses"][0]["address"] arrives as a deposit.received webhook
```

## Test without money

Create a test key (`01p_test_…`) in the [dashboard](https://app.01pay.io), under **API keys**. It comes with its own webhook secret. Create a payment as usual, then finish it with one request, or with a button on the payment page:

```bash
curl -s https://app.01pay.io/v1/test/payments/chk_… \
  -H "Authorization: Bearer $ONEPAY_TEST_KEY" -H "Content-Type: application/json" \
  -d '{"result":"paid"}'
```

You get the same signed webhook as for a real payment. Before you launch, replace both the key and the secret with live ones.

## All methods

| Task | Call | API |
|---|---|---|
| Open a hosted payment page | `create_checkout` | `POST /v1/checkouts` |
| Read a checkout | `get_checkout` | `GET /v1/checkouts/:id` |
| Pick a coin on your own page | `pick_coin` | `POST /v1/checkouts/:id/coin` |
| Coins, networks and minimums | `coins` | `GET /v1/coins` |
| Currencies a price may be in | `currencies` | `GET /v1/currencies` |
| Invoice in a chosen coin (H2H) | `create_invoice` | `POST /v1/invoices` |
| Read an invoice | `get_invoice` | `GET /v1/invoices/:id` |
| Find invoices | `list_invoices` | `GET /v1/invoices` |
| Permanent address for a customer | `static_wallet` | `POST /v1/static-wallets` |
| Issued addresses of a customer | `get_static_wallet` | `GET /v1/static-wallets` |
| Deposits to permanent addresses | `static_deposits` | `GET /v1/static-wallets/deposits` |
| Balance | `balances` | `GET /v1/balances` |
| Saved withdrawal addresses | `addresses` | `GET /v1/addresses` |
| Request a withdrawal | `create_payout` | `POST /v1/payouts` |
| Withdrawal status | `get_payout` | `GET /v1/payouts/:id` |

Withdrawals go only to addresses you saved in the dashboard and need a key with the "Withdraw" permission. Errors come as `OnePay::Error` with `status` and `code`.

## Payment statuses

| Status | Meaning |
|---|---|
| `pending` | No confirmed payment yet |
| `partial` | Less arrived; the buyer can add the rest to the same address |
| `paid`, `overpaid` | Paid. Deliver the order |
| `expired` | The time to pay ran out |
| `late` | Money arrived after that: it is on your balance, the order is not paid |

## Three rules

- **The API key stays on your server.** Never in a browser, a mobile app or a public repository.
- **The buyer coming back is not proof of payment.** Ask the API.
- **Verify every webhook** against the raw body, before any JSON parsing. The function for it is in this SDK.

## Coins and minimum amounts

| Coin | Network | Invoices from |
|---|---|---|
| USDT, USDC | Polygon | $1 |
| USDT, USDC, BNB | BNB Smart Chain | $2 |
| USDT, USDC, SOL | Solana | $2 |
| USDC, ETH | Base | $1 / $2 |
| USDT | TRON (TRC-20) | $10 |
| BTC | Bitcoin Lightning | $1 |
| BTC | Bitcoin | $20 |
| LTC, DOGE, BCH, DASH | own networks | $5 |
| ETH | Ethereum | $20 |

The [full list](https://01pay.io/accept/) has more than 30 coins on 24 networks. `GET /v1/coins` returns the ones that are available now.

## FAQ

### Does it work with Sinatra?

Yes. Pass `request.body.read` and the request headers to `OnePay.verify_webhook`.

### Why does the gem name differ from the repository name?

The gem is called `onepay-sdk`, because a Ruby module name cannot start with a digit.

### How much does 01Pay cost?

The SDK is free. The fee is 0.4% of each credited payment, with no monthly cost. See [pricing](https://01pay.io/pricing/).

## Help

Bugs and ideas: open an issue, without API keys and customer data. Your account or a payment: [support@01pay.io](mailto:support@01pay.io). Vulnerabilities: see [SECURITY.md](SECURITY.md).

## More from 01Pay

- Shops: [WooCommerce](https://github.com/01pay-io/woocommerce-crypto-payment-gateway) · [PrestaShop](https://github.com/01pay-io/prestashop-crypto-payment-gateway) · [Magento 2](https://github.com/01pay-io/magento-2-crypto-payment-gateway) · [OpenCart](https://github.com/01pay-io/opencart-crypto-payment-gateway) · [Easy Digital Downloads](https://github.com/01pay-io/easy-digital-downloads-crypto-payment-gateway) · [Paid Memberships Pro](https://github.com/01pay-io/paid-memberships-pro-crypto-payment-gateway)
- Hosting billing: [WHMCS](https://github.com/01pay-io/whmcs-crypto-payment-gateway) · [Blesta](https://github.com/01pay-io/blesta-crypto-payment-gateway) · [WISECP](https://github.com/01pay-io/wisecp-crypto-payment-gateway) · [FOSSBilling](https://github.com/01pay-io/fossbilling-crypto-payment-gateway) · [Paymenter](https://github.com/01pay-io/paymenter-crypto-payment-gateway)
- Forums and game servers: [XenForo](https://github.com/01pay-io/xenforo-crypto-payment-gateway) · [Invision Community](https://github.com/01pay-io/invision-community-crypto-payment-gateway) · [Azuriom](https://github.com/01pay-io/azuriom-crypto-payment-gateway)
- SDKs: [Node.js and TypeScript](https://github.com/01pay-io/crypto-payment-gateway-nodejs) · [Python](https://github.com/01pay-io/crypto-payment-gateway-python) · [PHP](https://github.com/01pay-io/crypto-payment-gateway-php) · [Laravel](https://github.com/01pay-io/crypto-payment-gateway-laravel) · [Go](https://github.com/01pay-io/crypto-payment-gateway-go) · [C# and .NET](https://github.com/01pay-io/crypto-payment-gateway-dotnet) · [Java and Kotlin](https://github.com/01pay-io/crypto-payment-gateway-java)
- Telegram bots: [Python](https://github.com/01pay-io/telegram-crypto-payments-python) · [Node.js](https://github.com/01pay-io/telegram-crypto-payments-nodejs)
- [MCP server for AI agents](https://github.com/01pay-io/crypto-payments-mcp-server) · [Postman collection](https://github.com/01pay-io/crypto-payment-api-postman)

## License

[MIT](LICENSE). Made by [01Pay](https://01pay.io).
