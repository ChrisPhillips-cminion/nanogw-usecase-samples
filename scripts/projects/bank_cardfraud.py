"""bank-cardfraud: card authorisation and fraud screening."""
from nanolib import Project, BACKEND

SPEC = r'''
openapi: 3.0.3
info:
  title: Card authorisation and fraud screening
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # Card authorisation on the DataPower Nano Gateway

    A card processor receives authorisation requests from merchants and
    acquirers. Before the request reaches the authorisation engine the gateway
    should reject what is plainly wrong, score what is risky, keep card data out
    of the engine's logs, and keep working when the engine hiccups.

    | Control | Policy |
    |---|---|
    | The body matches the contract | `Parse`, `ValidateAPISpecification` |
    | Card number checksum (Luhn), expiry, risk score | `LuaScript` |
    | Reject with a status and message you choose | `If` + `Throw` |
    | Higher-risk authorisations use more of the allowance | `RateLimit` with `weightExpr` |
    | The security code never leaves the gateway | `Remove` |
    | The card number never reaches the engine | `Redact` |
    | Pick the engine path (normal, or a test variant) | `Switch` |
    | A second try when the engine fails | `Retry` |
    | If the engine is still down, small payments are approved on the processor's behalf | `Try` / catch, `Switch`, `Set`, `Throw` |
    | Browsers have no business calling this API | `CORS` (deny everything) |

    The authorisation engine is the sample echo service. It returns what it
    received, so the response carries proof of what the gateway sent it: the
    redacted card number, and whether a security code arrived.

    ## Risk score

    | Signal | Points |
    |---|---|
    | Amount 500 or more | 2 |
    | Amount 2000 or more | 4 (instead of 2) |
    | Channel `ecom` | 1 |
    | Merchant category code 7995, 6051 or 4829 | 3 |
    | Merchant country is not `GB` | 1 |

    Score 0-2 is `low` (weight 1), 3-5 is `medium` (weight 3), 6 or more is
    `high` (weight 5) and is declined without calling the engine.

    ## Test hook - remove before production

    The header `X-Test-Engine` steers the call to a failing engine so the
    resilience policies can be demonstrated: `flaky` fails the first attempt,
    `down` fails every attempt. A header that lets a caller break your own
    engine path has no place in a production API. Delete the `Switch` and the
    two test `Invoke` policies from the sequence.

servers:
  - url: /bank-cardfraud
tags:
  - name: authorisations
paths:
  /authorisations:
    post:
      operationId: authorise
      tags: [authorisations]
      summary: Authorise a card payment
      description: |
        Order of checks, each one stops the request:

        1. body matches the schema - `400`
        2. the card number passes the Luhn check - `422`
        3. the card has not expired - `422`
        4. the risk band is not `high` - `403`
        5. the weighted allowance is not used up (6 a minute per card: low
           authorisations cost 1, medium cost 3) - `429`
        6. the engine is called with the card number redacted and no security
           code. It is retried once on failure.
        7. if the engine still fails, an authorisation of 30 or less is
           approved in stand-in mode; anything larger is `503`
      parameters:
        - name: X-Test-Engine
          in: header
          required: false
          description: Test hook. `flaky` or `down`. Remove in production.
          schema:
            type: string
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/AuthorisationRequest'
      responses:
        '200':
          description: Approved
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Authorisation'
        '400':
          description: Body does not match the schema
        '403':
          description: Declined on risk
        '422':
          description: Card number or expiry invalid
        '429':
          description: Allowance for this card used up
        '503':
          description: Engine unavailable and the amount is too large for stand-in
components:
  schemas:
    AuthorisationRequest:
      type: object
      required: [card, amount, currency, channel, merchant]
      properties:
        card:
          type: object
          required: [pan, expiry, cvv]
          properties:
            pan:
              type: string
              minLength: 12
              maxLength: 23
            expiry:
              type: string
              pattern: '^[0-9]{2}/[0-9]{2}$'
            cvv:
              type: string
              pattern: '^[0-9]{3,4}$'
        amount:
          type: number
          minimum: 0.01
        currency:
          type: string
          enum: [GBP, EUR, USD]
        channel:
          type: string
          enum: [pos, ecom, atm]
        merchant:
          type: object
          required: [id, mcc, country]
          properties:
            id:
              type: string
            mcc:
              type: string
              pattern: '^[0-9]{4}$'
            country:
              type: string
              pattern: '^[A-Z]{2}$'
    Authorisation:
      type: object
      properties:
        authorisationId:
          type: string
        decision:
          type: string
        mode:
          type: string
          description: ONLINE when the engine answered, STAND_IN when the gateway approved.
        amount:
          type: number
        currency:
          type: string
        riskBand:
          type: string
        riskScore:
          type: integer
        card:
          type: object
          properties:
            bin:
              type: string
            last4:
              type: string
        upstream:
          type: object
          description: What the engine received. Absent in stand-in mode.
'''

APPROVED = r"""
{
  "authorisationId": $gtid(),
  "decision": 'APPROVED',
  "mode": 'ONLINE',
  "amount": $body('request').amount,
  "currency": $body('request').currency,
  "riskBand": $header('request', 'X-Risk-Band'),
  "riskScore": $number($header('request', 'X-Risk-Score')),
  "card": {
    "bin": $header('request', 'X-Pan-Bin'),
    "last4": $header('request', 'X-Pan-Last4')
  },
  "upstream": {
    "path": $body('core').path,
    "panSeen": $body('core').body.card.pan,
    "cvvSeen": $exists($body('core').body.card.cvv),
    "engineCall": $body('core').call
  }
}
"""

STAND_IN = r"""
{
  "authorisationId": $gtid(),
  "decision": 'APPROVED',
  "mode": 'STAND_IN',
  "amount": $body('request').amount,
  "currency": $body('request').currency,
  "riskBand": $header('request', 'X-Risk-Band'),
  "riskScore": $number($header('request', 'X-Risk-Score')),
  "card": {
    "bin": $header('request', 'X-Pan-Bin'),
    "last4": $header('request', 'X-Pan-Last4')
  }
}
"""

# `statusException` on the engine Invoke raises CustomError, not InternalError
# (defects/30): without it the retry retries nothing and the stand-in branch of
# the Try is dead code, so an engine outage is a 500 to the caller.
ENGINE_ERRORS = ("InternalError", "ConnectionError", "TimeoutError", "CustomError")


def build():
    p = Project("bank-cardfraud", "Card authorisation",
                "Card authorisation: Luhn and expiry checks, risk scoring, weighted rate limit, redaction, retry and stand-in approval.")

    parse = p.parse()
    validate = p.validate()
    checks = p.lua("card-checks", "card-checks")
    g_pan = p.guard("guard-pan", "$not($header('request', 'X-Pan-Valid') = 'true')",
                    422, "card number failed the checksum")
    g_expired = p.guard("guard-expired", "$header('request', 'X-Card-Expiry-Status') = 'expired'",
                        422, "card has expired")
    g_expiry = p.guard("guard-expiry-invalid", "$header('request', 'X-Card-Expiry-Status') = 'invalid'",
                       422, "expiry must be a real month written MM/YY")
    g_risk = p.guard("guard-risk", "$header('request', 'X-Risk-Band') = 'high'",
                     403, "declined: risk")

    allowance = p.ratelimit("card-allowance", "weighted-per-card", 6, "minute",
                            "$header('request', 'X-Pan-Bin') & $header('request', 'X-Pan-Last4')",
                            weight="$number($header('request', 'X-Risk-Weight'))")

    no_cvv = p.remove("remove-cvv", ["$.card.cvv"])
    no_pan = p.redact("redact-pan", ["$.card.pan"])

    # Engine variants. Only `engine-live` belongs in production.
    live = p.invoke("engine-live", f"{BACKEND}/echo", verb="POST", output="core")
    flaky = p.invoke("engine-flaky",
                     "'" + BACKEND + "/flaky?fail=1&key=' & $gtid()",
                     urltype="jsonata", output="core")
    down = p.invoke("engine-down", f"{BACKEND}/fail", output="core")
    pick = p.switch("engine-switch",
                    [("$header('request', 'X-Test-Engine') = 'flaky'", [flaky]),
                     ("$header('request', 'X-Test-Engine') = 'down'", [down])],
                    [live])
    retry = p.retry("engine-retry", [pick], max_retries=1, delay=200, on=ENGINE_ERRORS)
    parse_core = p.parse("parse-engine", "core")
    approved = p.set_body("approved-response", APPROVED)

    stand_in = p.set_body("stand-in-response", STAND_IN)
    unavailable = p.throw("throw-unavailable", 503, "authorisation service unavailable")
    fallback = p.switch("stand-in-switch",
                        [("$body('request').amount <= 30", [stand_in])],
                        [unavailable])
    guarded = p.try_("engine-try", [retry, parse_core, approved], [fallback],
                     errors=ENGINE_ERRORS)

    p.op("POST", "/authorisations",
         [parse, validate, checks, g_pan, g_expiry, g_expired, g_risk,
          allowance, no_cvv, no_pan, guarded])

    p.finish(SPEC, cors_rules="- action: deny\n  originList:\n    - '*'\n")
    return p
