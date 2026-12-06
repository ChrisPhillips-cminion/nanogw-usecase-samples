"""ins-motorquotes: motor insurance quoting and policy schedule."""
from nanolib import Project, BACKEND, BACKEND2

SPEC = r'''
openapi: 3.0.3
info:
  title: Motor insurance quotes
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # Motor insurance quoting on the DataPower Nano Gateway

    An insurer sells motor cover through aggregators and its own website. A
    quote request should be refused quickly when the risk is outside appetite,
    priced consistently, answered from memory when the same question comes
    twice in a minute, and recorded in a quote store that may be briefly
    unavailable.

    | Control | Policy |
    |---|---|
    | The request matches the contract | `Parse`, `ValidateAPISpecification` |
    | Underwriting appetite: age, licence history, convictions, vehicle | `LuaScript` (`eligibility`) |
    | A refusal names the reason | `If` + `Throw`, one per reason |
    | Premium arithmetic | `LuaScript` (`rating`) |
    | The same question inside 60 seconds is not priced twice | `Cache` |
    | The quote is stored on one of two store instances | `LoadBalancer` (round robin) |
    | A store outage does not lose the quote | `Try` / catch, `Set` |
    | A policy schedule as plain text | `HandlebarsTemplate`, `Set` (header) |

    The quote store is the sample echo service on two pods. It answers with
    the name of the pod that took the call, so the response shows which
    instance stored the quote.

    ## Appetite rules

    | Reason | Rule |
    |---|---|
    | `dob-invalid` | `dateOfBirth` is not a real date |
    | `under-age` | younger than 18 |
    | `over-age` | older than 85 |
    | `licence-history` | licence held for longer than the driver could have held one (age minus 17) |
    | `convictions` | more than 3 |
    | `vehicle-value` | worth more than 100000 |
    | `vehicle-age` | more than 25 years old |

    ## Premium

    `(base + vehicle loading) x risk factor x (1 - excess discount)`.
    Base is 420, 310 or 240 for comprehensive, third party fire and theft, and
    third party only. Loading is 0.8% or 0.5% of the vehicle value for the
    first two. The risk factor starts at 100% and moves with age, then adds 20
    points per conviction, 12 per claim and 30 for a licence under two years.
    Excess of 100, 250 or 500 takes off 3%, 6% or 10%. Over 2500 a year the
    quote is `REFERRED` to an underwriter instead of `QUOTED`.

    ## Test hook - remove before production

    `X-Test-Store: down` sends the store call to a failing endpoint so the
    fallback can be demonstrated. Delete the `Switch` and `store-down` `Invoke`
    from the sequence before production.

servers:
  - url: /ins-motorquotes
tags:
  - name: quotes
paths:
  /quotes/motor:
    post:
      operationId: quoteMotor
      tags: [quotes]
      summary: Price a motor policy
      description: |
        Order of checks, each one stops the request:

        1. body matches the schema - `400`
        2. appetite rules - `422`, with the reason as the message
        3. an identical question inside 60 seconds is answered from memory
           (the `quoteId` is then the first answer's)
        4. otherwise the premium is calculated and the quote stored
      parameters:
        - name: X-Test-Store
          in: header
          required: false
          description: Test hook. `down` simulates a store outage. Remove in production.
          schema:
            type: string
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/QuoteRequest'
      responses:
        '200':
          description: Quoted or referred
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Quote'
        '400':
          description: Body does not match the schema
        '422':
          description: Outside underwriting appetite
  /quotes/motor/schedule:
    post:
      operationId: policySchedule
      tags: [quotes]
      summary: Render a policy schedule
      description: |
        Returns the schedule as `text/plain`, built from the request with a
        Handlebars template.
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/ScheduleRequest'
      responses:
        '200':
          # No schema for a non-JSON media type: the Nano runtime refuses to
          # start an API that declares one
          # ("Improper type found for Non-JSON schema", defects/08), and every
          # operation of the API then answers 503.
          description: The schedule
          content:
            text/plain:
              example: |
                MOTOR INSURANCE - POLICY SCHEDULE
                Quote: QUOTE-1
        '400':
          description: Body does not match the schema
components:
  schemas:
    QuoteRequest:
      type: object
      required: [driver, vehicle, cover, voluntaryExcess]
      properties:
        driver:
          type: object
          required: [dateOfBirth, licenceYears, convictions, claimsLast5Years]
          properties:
            dateOfBirth:
              type: string
              pattern: '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            licenceYears:
              type: integer
              minimum: 0
              maximum: 70
            convictions:
              type: integer
              minimum: 0
              maximum: 20
            claimsLast5Years:
              type: integer
              minimum: 0
              maximum: 20
        vehicle:
          type: object
          required: [registration, year, value]
          properties:
            registration:
              type: string
              maxLength: 8
            make:
              type: string
            year:
              type: integer
              minimum: 1900
              maximum: 2100
            value:
              type: number
              minimum: 0
            annualMileage:
              type: integer
              minimum: 0
        cover:
          type: string
          enum: [comprehensive, tpft, tpo]
        voluntaryExcess:
          type: integer
          enum: [0, 100, 250, 500]
    Quote:
      type: object
      properties:
        quoteId:
          type: string
        status:
          type: string
          enum: [QUOTED, REFERRED]
        cover:
          type: string
        driverAge:
          type: integer
        annualPremium:
          type: number
        monthlyPremium:
          type: number
        currency:
          type: string
        storedBy:
          type: string
          description: The store instance that took the quote, or `unavailable`.
    ScheduleRequest:
      type: object
      required: [quoteId, holder, vehicle, cover, annualPremium, startDate]
      properties:
        quoteId:
          type: string
        holder:
          type: object
          required: [name]
          properties:
            name:
              type: string
        vehicle:
          type: object
          required: [registration]
          properties:
            registration:
              type: string
        cover:
          type: string
        annualPremium:
          type: number
        startDate:
          type: string
'''

QUOTE = r"""
{
  "quoteId": $gtid(),
  "status": $header('request', 'X-Quote-Status'),
  "cover": $header('request', 'X-Cover'),
  "driverAge": $number($header('request', 'X-Driver-Age')),
  "annualPremium": $number($header('request', 'X-Premium-Annual')),
  "monthlyPremium": $number($header('request', 'X-Premium-Monthly')),
  "currency": 'GBP',
  "storedBy": $variable('storedBy')
}
"""

CACHE_KEY = (
    "$telemetry('client_id') & '|' & $body('request').driver.dateOfBirth"
    " & '|' & $string($body('request').driver.licenceYears)"
    " & '|' & $string($body('request').driver.convictions)"
    " & '|' & $string($body('request').driver.claimsLast5Years)"
    " & '|' & $body('request').vehicle.registration"
    " & '|' & $string($body('request').vehicle.year)"
    " & '|' & $string($body('request').vehicle.value)"
    " & '|' & $body('request').cover"
    " & '|' & $string($body('request').voluntaryExcess)"
)

REASONS = [
    ("dob-invalid", "dateOfBirth is not a real date"),
    ("under-age", "driver is under 18"),
    ("over-age", "driver is over 85"),
    ("licence-history", "licence history is longer than the driver's age allows"),
    ("convictions", "more than 3 convictions"),
    ("vehicle-value", "vehicle is worth more than 100000"),
    ("vehicle-age", "vehicle is more than 25 years old"),
]

TEMPLATE = ("POLICY SCHEDULE\nQuote: {{{message.body.quoteId}}}\n"
            "Policyholder: {{{message.body.holder.name}}}\n"
            "Vehicle: {{{message.body.vehicle.registration}}}\n"
            "Cover: {{{message.body.cover}}}\n"
            "Annual premium: GBP {{{message.body.annualPremium}}}\n"
            "Starts: {{{message.body.startDate}}}\n")

# CustomError is in the list because `statusException` on an Invoke raises a
# custom error, not an internal one (defects/30): without it the stand-in branch
# below is dead code and a store outage is a 500 to the caller.
STORE_ERRORS = ("InternalError", "ConnectionError", "TimeoutError", "CustomError")


def build():
    p = Project("ins-motorquotes", "Motor quotes",
                "Motor insurance quoting: appetite rules, premium rating, quote cache, load-balanced quote store and a plain-text policy schedule.")

    parse = p.parse()
    validate = p.validate()
    eligibility = p.lua("eligibility", "eligibility")
    guards = [p.guard(f"guard-{code}", f"$header('request', 'X-Eligibility') = '{code}'",
                      422, f"not eligible: {text}") for code, text in REASONS]

    rating = p.lua("rating", "rating")

    store_lb = p.balance("store-lb", [f"{BACKEND}/instance", f"{BACKEND2}/instance"], output="core")
    store_down = p.invoke("store-down", f"{BACKEND}/fail", output="core")
    store_pick = p.switch("store-switch",
                          [("$header('request', 'X-Test-Store') = 'down'", [store_down])],
                          [store_lb])
    parse_store = p.parse("parse-store", "core")
    stored_by = p.set_var("set-stored-by", "storedBy", "$body('core').instance")
    stored_none = p.set_var("set-stored-none", "storedBy", "'unavailable'")
    store = p.try_("store-try", [store_pick, parse_store, stored_by], [stored_none],
                   errors=STORE_ERRORS)
    quote = p.set_body("quote-response", QUOTE)
    cache = p.cache("cache-quote", CACHE_KEY, 60, [rating, store, quote])

    p.op("POST", "/quotes/motor", [parse, validate, eligibility] + guards + [cache])

    # ---- policy schedule ---------------------------------------------------------
    s_parse = p.parse("parse-schedule")
    s_validate = p.validate("validate-schedule")
    render = p.handlebars("schedule-template", TEMPLATE)
    ctype = p.set_header("schedule-content-type", "Content-Type", "text/plain; charset=utf-8",
                         message="response", jsonata=False)
    p.op("POST", "/quotes/motor/schedule", [s_parse, s_validate, render, ctype])

    p.finish(SPEC)
    return p
