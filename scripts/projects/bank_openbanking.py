"""bank-openbanking: PSD2-style account information (open banking)."""
from nanolib import Project, BACKEND

SPEC = r'''
openapi: 3.0.3
info:
  title: Account information (open banking)
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # PSD2-style account information on the DataPower Nano Gateway

    A bank lets licensed third-party providers (TPPs) read a customer's
    balances and transactions, with the customer's consent. The gateway is
    where the consent is enforced, because the account system behind it knows
    nothing about consents.

    | Control | Policy |
    |---|---|
    | Only the TPP's web origin may call from a browser | `CORS` |
    | Known scanner user agents are turned away (exact match) | `Block` (header `denyList`) |
    | Debug switches on the query string are turned away | `Block` (`queryParam` `denyList`, including a flag) |
    | Query parameters match the OpenAPI document before any logic runs | `ValidateAPISpecification` (`query: true`) |
    | A hostile account id never reaches the account system | `SQLInjectionFilter` |
    | The consent covers this call (`balances` or `transactions`) | `If` + `Throw` |
    | Consent expiry is within 90 days | `LuaScript` |
    | `X-Request-Id` is normalised to upper case | `Transform` |
    | Unattended calls are capped at 4 a day per account | `If` + `RateLimit` |
    | Repeated reads inside 10 seconds are answered from memory | `Cache` |
    | The page size is clamped to 1-100, default 25 | `Switch` + `Set` |
    | The TPP's own bearer token is forwarded to the account system | `SetAuthorization` |

    The "account system" is the sample echo service, which returns what it
    received so the tests can prove what the gateway sent.

    **How consent reaches the gateway.** In production the gateway would verify
    the TPP's token and look the consent up. This sample reads the consent from
    two request headers, `X-Consent-Id` and `X-Consent-Scope`, so the policies
    can be exercised without an authorisation server. Do not trust headers like
    these from a caller in production.

servers:
  - url: /bank-openbanking
tags:
  - name: consents
  - name: accounts
paths:
  /consents:
    post:
      operationId: createConsent
      tags: [consents]
      summary: Create an account-information consent
      description: |
        The expiry must be today or later and at most 90 days away.
        Checks run in this order: schema (`400`), then the date (`422`).
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/ConsentRequest'
      responses:
        '200':
          description: Consent created, awaiting the customer's authorisation
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Consent'
        '400':
          description: Body does not match the schema
        '422':
          description: Expiry date missing, malformed, in the past or beyond 90 days
  /accounts/{accountId}/balances:
    get:
      operationId: getBalances
      tags: [accounts]
      summary: Read balances
      description: |
        Order of checks, each one stops the request:

        1. `User-Agent` is not a known scanner - `403`
        2. no `debug=true` and no `admin` flag on the query string - `403`
        3. the account id carries no SQL injection pattern - `500` (the filter's own status)
        4. `Authorization` bearer present - `401`
        5. `X-Consent-Id` present - `403`
        6. `X-Consent-Scope` present and contains `balances` - `403`
        7. an unattended call (no `PSU-IP-Address`) counts against 4 a day per account - `429`
        8. a read repeated within 10 seconds is answered from memory

        The cached answer includes the first caller's `requestId`.
      parameters:
        - name: accountId
          in: path
          required: true
          schema:
            type: string
        - name: Authorization
          in: header
          required: false
          description: Bearer token. Enforced by the gateway policy so the rejection is a 401 with a message.
          schema:
            type: string
        - name: X-Consent-Id
          in: header
          required: false
          schema:
            type: string
        - name: X-Consent-Scope
          in: header
          required: false
          description: Comma-separated scopes the consent grants.
          schema:
            type: string
        - name: PSU-IP-Address
          in: header
          required: false
          description: Present when the customer is online. Absent means the TPP is calling unattended.
          schema:
            type: string
        - name: X-Request-Id
          in: header
          required: false
          schema:
            type: string
      responses:
        '200':
          description: Balances
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Balances'
        '401':
          description: Missing bearer token
        '403':
          description: Blocked, or the consent does not cover this call
        '429':
          description: Unattended call limit reached
  /accounts/{accountId}/transactions:
    get:
      operationId: getTransactions
      tags: [accounts]
      summary: Read transactions
      description: |
        Order of checks, each one stops the request:

        1. the query string matches this document: `fromDate` present, dates written `YYYY-MM-DD`, `limit` an integer from 1 to 1000 - `400`
        2. `Authorization` bearer present - `401`
        3. `toDate` is not before `fromDate` - `400`
        4. a consent is supplied and its scope contains `transactions` - `403`

        `limit` is clamped to the range 1-100 and defaults to 25.
      parameters:
        - name: accountId
          in: path
          required: true
          schema:
            type: string
        - name: fromDate
          in: query
          required: true
          schema:
            type: string
            pattern: '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        - name: toDate
          in: query
          required: false
          schema:
            type: string
            pattern: '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        - name: limit
          in: query
          required: false
          description: Clamped to 100 by the gateway. Default 25.
          schema:
            type: integer
            minimum: 1
            maximum: 1000
      responses:
        '200':
          description: Transactions
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Transactions'
        '400':
          description: Missing or inconsistent dates
        '401':
          description: Missing bearer token
        '403':
          description: Blocked, or the consent does not cover this call
components:
  schemas:
    ConsentRequest:
      type: object
      required: [permissions, expirationDate]
      properties:
        permissions:
          type: array
          minItems: 1
          items:
            type: string
            enum: [accounts, balances, transactions]
        expirationDate:
          type: string
          description: YYYY-MM-DD, at most 90 days ahead.
    Consent:
      type: object
      properties:
        consentId:
          type: string
        status:
          type: string
        validDays:
          type: integer
        permissions:
          type: array
          items:
            type: string
        expirationDate:
          type: string
    Balances:
      type: object
      properties:
        accountId:
          type: string
        requestId:
          type: string
        balances:
          type: array
          items:
            type: object
        upstream:
          type: object
    Transactions:
      type: object
      properties:
        accountId:
          type: string
        fromDate:
          type: string
        toDate:
          type: string
        limit:
          type: integer
        upstream:
          type: object
'''

CORS = """
- action: allow
  originList:
    - https://tpp.example.test
  allowMethods: [GET, POST, OPTIONS]
  allowHeaders: [Authorization, Content-Type, X-Request-Id, X-Consent-Id, X-Consent-Scope]
  exposeHeaders:
    predefined: true
    backend: true
  allowCredentials: false
- action: deny
  originList:
    - '*'
"""

CONSENT = r"""
{
  "consentId": $gtid(),
  "status": 'AWAITING_AUTHORISATION',
  "validDays": $number($header('request', 'X-Consent-Days')),
  "permissions": $body('request').permissions,
  "expirationDate": $body('request').expirationDate
}
"""

BALANCES = r"""
{
  "accountId": $pathParameter('accountId'),
  "requestId": $header('request', 'X-Request-Id'),
  "balances": [
    { "type": 'closingBooked', "amount": '1250.40', "currency": 'GBP' },
    { "type": 'interimAvailable', "amount": '1100.40', "currency": 'GBP' }
  ],
  "upstream": {
    "path": $body('core').path,
    "accountId": $body('core').query.accountId,
    "type": $body('core').query.type,
    "bearerForwarded": $body('core').headers.authorization = $header('request', 'Authorization')
  }
}
"""

TRANSACTIONS = r"""
{
  "accountId": $pathParameter('accountId'),
  "fromDate": $queryParameter('request', 'fromDate'),
  "toDate": $queryParameter('request', 'toDate'),
  "limit": $number($body('core').query.limit),
  "upstream": {
    "path": $body('core').path,
    "accountId": $body('core').query.accountId,
    "bearerForwarded": $body('core').headers.authorization = $header('request', 'Authorization')
  }
}
"""

def build():
    p = Project("bank-openbanking", "Account information",
                "PSD2-style account information: consent checks, scanner blocking, unattended-call limit and caching.")

    # ---- POST /consents ------------------------------------------------------
    parse = p.parse()
    validate = p.validate()
    consent_lua = p.lua("consent-checks", "consent-checks")
    g_invalid = p.guard("guard-expiry-invalid",
                        "$header('request', 'X-Consent-Expiry-Status') = 'invalid'",
                        422, "expirationDate must be a real date written YYYY-MM-DD")
    g_past = p.guard("guard-expiry-past",
                     "$header('request', 'X-Consent-Expiry-Status') = 'past'",
                     422, "expirationDate is in the past")
    g_far = p.guard("guard-expiry-too-far",
                    "$header('request', 'X-Consent-Expiry-Status') = 'too-far'",
                    422, "expirationDate is more than 90 days away")
    consent = p.set_body("consent-response", CONSENT)
    p.op("POST", "/consents", [parse, validate, consent_lua, g_invalid, g_past, g_far, consent])

    # ---- shared guards ---------------------------------------------------------
    g_bearer = p.guard("guard-bearer",
                       "$not($exists($header('request', 'Authorization')))",
                       401, "Authorization bearer token is required")
    g_consent = p.guard("guard-consent-id",
                        "$not($exists($header('request', 'X-Consent-Id')))",
                        403, "no consent supplied")
    g_scope_missing = p.guard("guard-scope-present",
                              "$not($exists($header('request', 'X-Consent-Scope')))",
                              403, "consent scope is missing")
    g_scope_bal = p.guard("guard-scope-balances",
                          "$not($contains($header('request', 'X-Consent-Scope'), 'balances'))",
                          403, "consent does not cover balances")
    g_scope_tx = p.guard("guard-scope-transactions",
                         "$not($contains($header('request', 'X-Consent-Scope'), 'transactions'))",
                         403, "consent does not cover transactions")
    forward = p.forward_bearer()

    # ---- GET /accounts/{accountId}/balances ------------------------------------
    block_agents = p.block("block-scanners", """
        header:
          denyList:
            - name: User-Agent
              value: sqlmap/1.7.2
            - name: User-Agent
              value: Nikto/2.1.6
    """)
    block_debug = p.block("block-debug", """
        queryParam:
          denyList:
            - name: debug
              value: 'true'
            - name: admin
    """)
    sqli = p.sqli()
    upper_id = p.transform_upper("upper-request-id", ["X-Request-Id"])
    unattended = p.ratelimit("unattended-limit", "unattended-per-account", 4, "day",
                             "$pathParameter('accountId')")
    if_unattended = p.if_("if-unattended",
                          "$not($exists($header('request', 'PSU-IP-Address')))",
                          [unattended])
    core_bal = p.invoke("invoke-balances",
                        "'" + BACKEND + "/echo?accountId=' & $pathParameter('accountId') & '&type=balances'",
                        urltype="jsonata", output="core")
    parse_core_bal = p.parse("parse-balances", "core")
    balances = p.set_body("balances-response", BALANCES)
    cache = p.cache("cache-balances",
                    "$telemetry('client_id') & '|' & $pathParameter('accountId')",
                    10, [forward, core_bal, parse_core_bal, balances])
    p.op("GET", "/accounts/{accountId}/balances",
         [block_agents, block_debug, sqli, g_bearer, g_consent, g_scope_missing,
          g_scope_bal, upper_id, if_unattended, cache])

    # ---- GET /accounts/{accountId}/transactions --------------------------------
    # Query parameters are checked against the OpenAPI document: fromDate and
    # toDate must match the date pattern, limit must be an integer 1-1000.
    validate_query = p.policy("validate-query", "ValidateAPISpecification",
                              "input: request\nvalidate:\n  request:\n    query: true\n")
    g_order = p.guard("guard-date-order",
                      "$exists($queryParameter('request', 'toDate')) and $queryParameter('request', 'toDate') < $queryParameter('request', 'fromDate')",
                      400, "toDate must not be before fromDate")
    limit_given = p.set_var("set-limit-clamped", "limit",
                            "$string($max([$min([$number($queryParameter('request', 'limit')), 100]), 1]))")
    limit_default = p.set_var("set-limit-default", "limit", "'25'")
    pick_limit = p.switch("switch-limit",
                          [("$exists($queryParameter('request', 'limit'))", [limit_given])],
                          [limit_default])
    core_tx = p.invoke(
        "invoke-transactions",
        "'" + BACKEND + "/echo?accountId=' & $pathParameter('accountId')"
        " & '&fromDate=' & $queryParameter('request', 'fromDate')"
        " & '&limit=' & $variable('limit')",
        urltype="jsonata", output="core")
    parse_core_tx = p.parse("parse-transactions", "core")
    tx = p.set_body("transactions-response", TRANSACTIONS)
    p.op("GET", "/accounts/{accountId}/transactions",
         [validate_query, g_bearer, g_order, g_consent, g_scope_missing, g_scope_tx,
          pick_limit, forward, core_tx, parse_core_tx, tx])

    p.finish(SPEC, cors_rules=CORS)
    return p
