# stripe

A typed [Stripe](https://docs.stripe.com/api) client for Okkama. It covers:

- hosted Checkout;
- payment status;
- refunds;
- verified, deduplicated webhook events.

Card data never passes through Okkama: the customer pays on Stripe's Checkout page. The package is pure Okkama over std's HTTP client (0.7.5 or later).

```typescript
let stripe = Stripe(key: Environment().text("STRIPE_SECRET_KEY"));
let session = await stripe.checkout(
    request: CheckoutRequest(
        items: [CheckoutItem(name: "T-shirt", unit_amount: 2000, currency: "usd")],
        success_url: "https://example.com/paid",
        cancel_url: "https://example.com/cart",
        reference: "order-7"
    ),
    idempotency_key: "checkout-order-7"
);
// Send the customer to session.url().
```

## Installation

```toml
[dependencies]
stripe = { path = "../okkama-stripe", version = "0.1.0" }
```

with this repository checked out beside your project; `blade sync` installs it into `pkg/stripe`.

## The client

`Stripe(key:, base:, version:, client:, timeout:, live:)`:

- **Test keys only.** `key` must be a test secret or restricted key (`sk_test_…`, `rk_test_…`); a live key is refused unless you pass `live: true`.
- **API version.** `version` pins `Stripe-Version`. When it is `""`, the account's default applies; pin it in production so that objects and events keep their shape.
- **Timeout.** A call without an answer within `timeout` (30 s) is ambiguous; see Failures.

The secret key goes only in the `Authorization` header, never into a failure.

| Call | API |
|---|---|
| `checkout(request:, idempotency_key:)` | `POST /v1/checkout/sessions`, a one-off payment |
| `session(id)` | `GET /v1/checkout/sessions/:id` |
| `payment(id)` | `GET /v1/payment_intents/:id` |
| `refund(request:, idempotency_key:)` | `POST /v1/refunds` |
| `call(method, path, fields, idempotency_key)` | any other call, its answer as `Json` |

**Building a checkout.** `CheckoutRequest(items:, success_url:, cancel_url:, reference:, customer_email:, extra:)` takes a list of items:

- `CheckoutItem(price:, quantity:)` uses a Price created in Stripe;
- `CheckoutItem(name:, unit_amount:, currency:, quantity:)` defines the price inline, with `unit_amount` in minor units (cents).

`reference` is `client_reference_id`, which ties the session to your order. `extra` adds any other Checkout parameter as form fields, for example `metadata[order]`.

**Reading the answers.**

- A `CheckoutSession` has `url()`, `status()` (`open`, `complete`, `expired`), `payment()` (`paid`, `unpaid`, `no_payment_required`), `payment_intent()`, `reference()` and `amount_total()`.
- A `PaymentIntent` has `status()`, `succeeded()`, `amount()` and `received()`.
- `RefundRequest(payment_intent:, amount:, reason:)` refunds the whole payment when `amount` is 0. The `Refund` it returns has `status()` (`pending`, `succeeded`, `failed`, `canceled`, `requires_action`) and `failure_reason()`.

Do not treat a customer reaching `success_url` as payment. Fulfil the order when the `checkout.session.completed` webhook says `payment()` is `paid`, or when `session(id)` says so.

## Idempotency and ambiguous outcomes

Every POST carries an `Idempotency-Key`. Pass your own, made once per order or operation and stored with it, for example `IdempotencyKey().text()` or `"checkout-" + order_id`. When you pass none, a fresh random key is made for that call.

Some failures leave the outcome unknown:

- no answer within the timeout;
- a connection that failed;
- an HTTP 5xx.

Each of these throws `StripeFailure.ambiguous(idempotency_key, reason)` with the key the call used.

Retry with **that same key**. If the first attempt reached Stripe, Stripe answers with its first result, and `replayed()` is true on the session or refund. Nothing is charged, refunded or created twice. A new key on a retry can do the work twice.

A key reused with other parameters is `StripeFailure.idempotency(400, …)`. A key whose first request is still running is `StripeFailure.idempotency(409, …)`: wait, then retry.

## Failures

`StripeFailure`; each one carries the response's `Request-Id` where there is one:

- `ambiguous(idempotency_key, reason)`: see above. For a read (`session`, `payment`), the key is `""`, and repeating the read is safe.
- `rate_limited(request_id)`: HTTP 429. Back off and retry, with the same key.
- `unauthorized(request_id)`: HTTP 401.
- `declined(code, decline_code, message, request_id)`: HTTP 402, a card or payment that was declined.
- `idempotency(status, message, request_id)`: see above.
- `api(status, kind, code, message, param, request_id)`: any other failure, for example `charge_already_refunded` or `resource_missing`.
- `malformed(reason)`.

## Webhooks

`StripeWebhook(secret:, tolerance:).event(signature, body)` checks a delivery and returns its `StripeEvent`:

- `signature` is the `Stripe-Signature` header; `body` is the **raw** request body, as bytes, exactly as received. Re-encoding the body changes it and breaks the signature.
- The check is HMAC-SHA256 of `t.body` with the endpoint's signing secret (`whsec_…`). Any `v1` signature may match, which allows a rotated secret. The comparison runs in constant time.
- A delivery signed more than `tolerance` ago (5 minutes) is refused as `stale`, which stops replays.
- Every other refusal is a `WebhookFailure`: `unsigned`, `malformed_signature`, `mismatch` or `malformed`.

A `StripeEvent` has `id()`, `type()`, `created()`, `livemode()` and `api_version()`. `object()` gives `data.object`, and `session()` gives it as a `CheckoutSession` for `checkout.session.*` events.

Stripe delivers at least once, and may send the same event again. `ProcessedEvents` remembers the ids already processed, the last 10000 of them, in memory:

- `first(event)` is true only once per id;
- `forget(event)` lets the next delivery of the event through, after your work failed.

A service with several instances, or one that restarts, should record event ids in its database instead, in the same transaction as the work.

`StripeWebhookHandling(webhook:, events:, processed:)` is a ready endpoint for std's HTTP server. For each delivery it:

1. reads the raw body;
2. answers 400 if the delivery is not genuine;
3. answers 200 at once if the event was already processed;
4. otherwise passes the event to your `StripeEventHandling` once and answers 200.

If your handler throws, the endpoint forgets the event and answers 500, so Stripe delivers it again. Keep handlers short: enqueue long work and answer.

```typescript
object Fulfilment does StripeEventHandling {
    async handled(event is StripeEvent) is void {
        if event.type() == "checkout.session.completed" && event.session().payment() == PaymentState.paid {
            // mark event.session().reference() as paid
        }
    }
}
```

## Quickstart

`examples/quickstart.ok` creates a Checkout Session for an order and prints the payment link. It then retries with the same idempotency key, as you would after an ambiguous failure, and Stripe answers with the same session:

```sh
STRIPE_SECRET_KEY=sk_test_… blade run -- order-7
```

`STRIPE_API_BASE` points it at another endpoint; the tests use that to reach the fake.

## Tests

```sh
scripts/okkama-tests.sh
```

The script builds a clean Blade project with a copy of this repository and serves the fake Stripe API of `tests/fake.ok` with `tools/fake_server.ok` on 127.0.0.1. The fake keeps idempotency keys the way Stripe does. The script runs the quickstart against the fake and compares its output, then runs these suites:

- Checkout and payment status;
- a repeated key that replays, and one reused with other parameters;
- an ambiguous timeout retried with its key that pays once;
- a 5xx and a refused connection, both ambiguous;
- refunds: a duplicate, a second refund that fails, a declined card;
- a wrong key, rate limits and missing objects;
- a webhook endpoint with a duplicate delivery, a forged signature, and work that fails and is redelivered.

The signature check also has a fixed vector made with Python's `hmac`. The tests use no real key and contact nothing beyond 127.0.0.1.

A live smoke test is opt in: run the quickstart with a test-mode key (`sk_test_…`) of a sandbox account, and pay on the Checkout page with Stripe's test card `4242 4242 4242 4242`. Never use a live key for it.

## License

Licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or <https://www.apache.org/licenses/LICENSE-2.0>)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or <https://opensource.org/licenses/MIT>)

at your option.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in this package by you,
as defined in the Apache-2.0 license, shall be dual licensed as above, without any additional terms or conditions.
