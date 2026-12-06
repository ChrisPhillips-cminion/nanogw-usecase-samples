"""fin-marketdata: market data and FX conversion."""
from nanolib import Project, BACKEND, BACKEND2

SPEC = r'''
openapi: 3.0.3
info:
  title: Market data and FX
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # Market data and FX on the DataPower Nano Gateway

    A finance firm resells market data to internal dashboards and partner
    applications. The data vendors charge by the call and go down. The gateway
    keeps the vendor bill in check and the service up.

    | Control | Policy |
    |---|---|
    | Only the dashboard's origin may call from a browser | `CORS` |
    | The query string matches the OpenAPI document | `ValidateAPISpecification` (`query: true`) |
    | The symbol looks like a ticker | `If` + `Throw` |
    | A full-depth request costs five times a top-of-book request | `Switch` + `Set` (header) |
    | Repeated reads inside 5 seconds are answered from memory | `Cache` |
    | The vendor call is rate limited, weighted by depth, and only when the cache missed | `RateLimit` with `weightExpr` |
    | Stop calling a primary feed that keeps failing | `EnforceCircuitBreaker` |
    | If the primary feed fails, use the secondary | `Or` |
    | If both fail, say so clearly | `Try` / catch, `Throw` |
    | FX conversion through a rate table | `LuaScript` |
    | The same conversion inside 30 seconds is answered from memory | `Cache` |

    Both feeds are the sample echo service (two pods), so the response says
    which feed answered. The sample feed returns no prices. A real feed's
    payload would be mapped in the final `Set`.

    ## Test hook - remove before production

    `X-Test-Feed` breaks feeds on request: `primary-down` fails the primary,
    `both-down` fails both. A header that lets a caller break your own feed
    selection has no place in production. Delete the two `Switch` policies and
    the `-down` `Invoke` policies.

    ## Running the tests twice

    The circuit breaker opens after three failures in 30 seconds and stays open
    for 10. Wait a minute between runs of `tests/fin-marketdata.sh`.

servers:
  - url: /fin-marketdata
tags:
  - name: prices
  - name: fx
paths:
  /prices/{symbol}:
    get:
      operationId: getPrice
      tags: [prices]
      summary: Read a price
      description: |
        Order of checks, each one stops the request:

        1. `depth` is `top` or `full` - `400`
        2. the symbol is 1 to 5 upper-case characters - `400`
        3. an answer from the last 5 seconds is returned from memory (the
           `snapshotId` is then the first answer's) and costs nothing
        4. otherwise 5 units a minute per client and symbol are available;
           `top` costs 1 and `full` costs 5 - `429`
        5. the primary feed is tried, then the secondary - `503` if both fail
      parameters:
        - name: symbol
          in: path
          required: true
          schema:
            type: string
        - name: depth
          in: query
          required: false
          description: Defaults to `top`.
          schema:
            type: string
            enum: [top, full]
        - name: X-Test-Feed
          in: header
          required: false
          description: Test hook. `primary-down` or `both-down`. Remove in production.
          schema:
            type: string
      responses:
        '200':
          description: Price
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Price'
        '400':
          description: Invalid symbol or depth
        '429':
          description: Allowance for this symbol used up
        '503':
          description: Both feeds failed
  /fx/convert:
    post:
      operationId: convert
      tags: [fx]
      summary: Convert an amount between currencies
      description: |
        Supported currencies: `USD`, `GBP`, `EUR`, `JPY`. Rates go through
        the US dollar. The result is rounded to two places, half up.
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/ConvertRequest'
      responses:
        '200':
          description: Converted
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Conversion'
        '400':
          description: Body does not match the schema
        '422':
          description: Unsupported currency
components:
  schemas:
    Price:
      type: object
      properties:
        symbol:
          type: string
        weight:
          type: integer
        feed:
          type: string
          enum: [primary, secondary]
        snapshotId:
          type: string
    ConvertRequest:
      type: object
      required: [from, to, amount]
      properties:
        from:
          type: string
          pattern: '^[A-Z]{3}$'
        to:
          type: string
          pattern: '^[A-Z]{3}$'
        amount:
          type: number
          minimum: 0.01
          maximum: 1000000000
    Conversion:
      type: object
      properties:
        from:
          type: string
        to:
          type: string
        amount:
          type: number
        rate:
          type: number
        converted:
          type: number
'''

CORS = """
- action: allow
  originList:
    - https://dashboard.example.test
  allowMethods: [GET, POST, OPTIONS]
  allowHeaders: [Content-Type]
  exposeHeaders:
    predefined: true
    backend: true
  allowCredentials: false
- action: deny
  originList:
    - '*'
"""

PRICE = r"""
{
  "symbol": $pathParameter('symbol'),
  "weight": $number($header('request', 'X-Request-Weight')),
  "feed": $variable('feed'),
  "snapshotId": $gtid()
}
"""

CONVERSION = r"""
{
  "from": $body('request').from,
  "to": $body('request').to,
  "amount": $body('request').amount,
  "rate": $number($header('request', 'X-Fx-Rate')),
  "converted": $number($header('request', 'X-Fx-Converted'))
}
"""

FEED_ERRORS = ("InternalError", "ConnectionError", "TimeoutError", "CustomError")


def build():
    p = Project("fin-marketdata", "Market data and FX",
                "Market data and FX: feed failover with a circuit breaker, weighted rate limit behind a cache, and an FX rate table.")

    # ---- GET /prices/{symbol} ----------------------------------------------------
    validate_query = p.policy("validate-query", "ValidateAPISpecification",
                              "input: request\nvalidate:\n  request:\n    query: true\n")
    g_symbol = p.guard("guard-symbol",
                       "$length($pathParameter('symbol')) > 5 or $uppercase($pathParameter('symbol')) != $pathParameter('symbol')",
                       400, "symbol must be 1 to 5 upper-case characters")
    w_full = p.set_header("set-weight-full", "X-Request-Weight", "5", jsonata=False)
    w_top = p.set_header("set-weight-top", "X-Request-Weight", "1", jsonata=False)
    weight = p.switch("switch-weight",
                      [("$queryParameter('request', 'depth') = 'full'", [w_full])], [w_top])

    allowance = p.ratelimit("feed-allowance", "feed-calls", 5, "minute",
                            "$telemetry('client_id') & '|' & $pathParameter('symbol')",
                            weight="$number($header('request', 'X-Request-Weight'))")

    primary_live = p.invoke("primary-live",
                            "'" + BACKEND + "/echo?feed=primary&symbol=' & $pathParameter('symbol')",
                            urltype="jsonata", output="core")
    primary_down = p.invoke("primary-down", f"{BACKEND}/fail", output="core")
    primary_pick = p.switch(
        "primary-switch",
        [("$header('request', 'X-Test-Feed') = 'primary-down' or $header('request', 'X-Test-Feed') = 'both-down'",
          [primary_down])], [primary_live])
    open_circuit = p.throw("throw-circuit-open", 503, "primary feed circuit is open")
    breaker = p.breaker("primary-breaker", [primary_pick], [open_circuit],
                        failures=3, window=30, recovery=10)
    feed_primary = p.set_var("set-feed-primary", "feed", "'primary'")

    secondary_live = p.invoke("secondary-live",
                              "'" + BACKEND2 + "/echo?feed=secondary&symbol=' & $pathParameter('symbol')",
                              urltype="jsonata", output="core")
    secondary_down = p.invoke("secondary-down", f"{BACKEND2}/fail", output="core")
    secondary_pick = p.switch("secondary-switch",
                              [("$header('request', 'X-Test-Feed') = 'both-down'", [secondary_down])],
                              [secondary_live])
    feed_secondary = p.set_var("set-feed-secondary", "feed", "'secondary'")

    failover = p.or_("feed-failover", [[breaker, feed_primary], [secondary_pick, feed_secondary]])
    unavailable = p.throw("throw-feeds-down", 503, "market data unavailable")
    guarded = p.try_("feed-try", [failover], [unavailable], errors=FEED_ERRORS)
    price = p.set_body("price-response", PRICE)

    cache = p.cache("cache-price",
                    "$telemetry('client_id') & '|' & $pathParameter('symbol') & '|' & $header('request', 'X-Request-Weight')",
                    5, [allowance, guarded, price])
    p.op("GET", "/prices/{symbol}", [validate_query, g_symbol, weight, cache])

    # ---- POST /fx/convert -------------------------------------------------------------
    parse = p.parse()
    validate = p.validate()
    fx = p.lua("fx-convert", "fx-convert")
    g_fx = p.guard("guard-currency", "$not($header('request', 'X-Fx-Supported') = 'true')",
                   422, "unsupported currency")
    conversion = p.set_body("conversion-response", CONVERSION)
    fx_cache = p.cache("cache-conversion",
                       "$telemetry('client_id') & '|' & $body('request').from & '|' & $body('request').to & '|' & $string($body('request').amount)",
                       30, [fx, g_fx, conversion])
    p.op("POST", "/fx/convert", [parse, validate, fx_cache])

    p.finish(SPEC, cors_rules=CORS)
    return p
