"""bank-payments: idempotent payment initiation (retail / corporate banking)."""
from nanolib import Project, BACKEND

SPEC = r'''
openapi: 3.0.3
info:
  title: Payment initiation
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # Payment initiation on the DataPower Nano Gateway

    A bank exposes one write operation that moves money. The mistakes that cost
    real money are duplicate submissions, bad account numbers, payments above an
    approval limit and one customer firing off payments faster than a person
    could. This API puts those controls in the gateway, in front of the core
    banking system.

    | Control | Policy |
    |---|---|
    | The body matches the contract | `Parse`, `ValidateAPISpecification` |
    | IBAN checksum, two-decimal amount, high-value band | `LuaScript` |
    | Reject with a status and message you choose | `If` + `Throw` |
    | A retry with the same `Idempotency-Key` is not a second payment | `Cache` |
    | At most three payments a minute from one debtor account | `RateLimit` |
    | Forward the customer's own bearer token to the core system | `SetAuthorization` |
    | Build the receipt, masking the debtor account | `Invoke`, `Parse`, `Set` (JSONata) |
    | A hostile payment id never reaches the status lookup | `SQLInjectionFilter` |

    The "core banking system" is the sample echo service. It returns what it
    received, so the tests can prove what the gateway sent upstream.

    Every call needs the subscribed application's `X-IBM-Client-Id` and
    `X-IBM-Client-Secret`. The customer's token goes in `Authorization`.

servers:
  - url: /bank-payments
tags:
  - name: payments
    description: Payment initiation
paths:
  /payments:
    post:
      operationId: initiatePayment
      tags: [payments]
      summary: Initiate a payment
      description: |
        Order of checks, each one stops the request:

        1. body is JSON and matches the schema - `400 Bad Request`
        2. `Idempotency-Key` present - `400`
        3. `Authorization` bearer present - `401`
        4. debtor and creditor IBAN pass the mod-97 checksum - `422`
        5. the two accounts differ - `422`
        6. the amount has at most two decimal places - `422`
        7. an amount above 10000 carries an `X-Approval-Token` - `428`
        8. a repeat of an earlier `Idempotency-Key` is answered from memory,
           skipping everything below, so it neither counts towards the velocity
           limit nor reaches the core system twice
        9. no more than three payments a minute from one debtor IBAN - `429`

        The receipt masks the middle of the debtor IBAN.
      parameters:
        - name: Idempotency-Key
          in: header
          required: false
          description: Required. Enforced by the gateway policy, not the schema, so the rejection is a 400 with a message.
          schema:
            type: string
        - name: X-Approval-Token
          in: header
          required: false
          description: Required for amounts above 10000.
          schema:
            type: string
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/PaymentRequest'
      responses:
        '200':
          description: Payment accepted
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/PaymentReceipt'
        '400':
          description: Invalid body or missing Idempotency-Key
        '401':
          description: Missing bearer token
        '422':
          description: A business rule failed
        '428':
          description: Approval token required
        '429':
          description: Velocity limit exceeded
  /payments/{paymentId}:
    get:
      operationId: getPayment
      tags: [payments]
      summary: Look up a payment
      description: |
        `paymentId` must start `PAY-`. The id is checked for SQL injection
        patterns first, then used to build the upstream URL, so the core system
        sees `?paymentId=...`.
      parameters:
        - name: paymentId
          in: path
          required: true
          schema:
            type: string
      responses:
        '200':
          description: Payment status
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/PaymentStatus'
        '400':
          description: Malformed payment id
components:
  schemas:
    PaymentRequest:
      type: object
      required: [debtorIban, creditorIban, amount, currency]
      properties:
        debtorIban:
          type: string
          minLength: 15
          maxLength: 42
        creditorIban:
          type: string
          minLength: 15
          maxLength: 42
        creditorName:
          type: string
          maxLength: 70
        amount:
          type: number
          minimum: 0.01
        currency:
          type: string
          enum: [GBP, EUR, USD]
        reference:
          type: string
          maxLength: 35
    PaymentReceipt:
      type: object
      properties:
        paymentId:
          type: string
        status:
          type: string
        amount:
          type: number
        currency:
          type: string
        reference:
          type: string
        debtorAccount:
          type: string
        creditorIban:
          type: string
        band:
          type: string
        idempotencyKey:
          type: string
        bearerForwarded:
          type: boolean
        core:
          type: object
          properties:
            method:
              type: string
            path:
              type: string
    PaymentStatus:
      type: object
      properties:
        paymentId:
          type: string
        status:
          type: string
        source:
          type: string
'''

RECEIPT = r"""
{
  "paymentId": $gtid(),
  "status": 'ACCEPTED',
  "amount": $body('core').body.amount,
  "currency": $body('core').body.currency,
  "reference": $body('core').body.reference,
  "debtorAccount": $substring($body('core').body.debtorIban, 0, 4) & '**********' & $substring($body('core').body.debtorIban, $length($body('core').body.debtorIban) - 4, 4),
  "creditorIban": $body('core').body.creditorIban,
  "band": $header('request', 'X-Payment-Band'),
  "idempotencyKey": $header('request', 'Idempotency-Key'),
  "bearerForwarded": $body('core').headers.authorization = $header('request', 'Authorization'),
  "core": {
    "method": $body('core').method,
    "path": $body('core').path
  }
}
"""

STATUS = r"""
{
  "paymentId": $body('statusResult').query.paymentId,
  "status": 'SETTLED',
  "source": 'core-banking-sample'
}
"""


def build():
    p = Project("bank-payments", "Payment initiation",
                "Idempotent payment initiation: validation, IBAN checks, approval limit, velocity limit and token forwarding.")

    parse = p.parse()
    validate = p.validate()
    g_key = p.guard("guard-idempotency-key",
                    "$not($exists($header('request', 'Idempotency-Key')))",
                    400, "Idempotency-Key header is required")
    g_bearer = p.guard("guard-bearer",
                       "$not($exists($header('request', 'Authorization')))",
                       401, "Authorization bearer token is required")
    checks = p.lua("payment-checks", "payment-checks")
    g_debtor = p.guard("guard-debtor-iban",
                       "$not($header('request', 'X-Debtor-Iban-Valid') = 'true')",
                       422, "debtorIban failed the IBAN checksum")
    g_creditor = p.guard("guard-creditor-iban",
                         "$not($header('request', 'X-Creditor-Iban-Valid') = 'true')",
                         422, "creditorIban failed the IBAN checksum")
    g_same = p.guard("guard-same-account",
                     "$header('request', 'X-Same-Account') = 'true'",
                     422, "debtorIban and creditorIban must be different accounts")
    g_prec = p.guard("guard-amount-precision",
                     "$not($header('request', 'X-Amount-Precision-Valid') = 'true')",
                     422, "amount must have at most two decimal places")
    g_approval = p.guard("guard-approval",
                         "$header('request', 'X-Payment-Band') = 'high' and $not($exists($header('request', 'X-Approval-Token')))",
                         428, "payments above 10000 need an X-Approval-Token")

    # Velocity: three payments a minute per debtor account.
    p.policy("velocity-def", "RateLimitDef", """
        max: 3
        intervalLen: 1
        intervalUnit: minute
        extensions:
          dp-nano-gateway:
            apiVersion: api.ibm.com/v1
            spec:
              dynamicValue: $body('request').debtorIban
    """)
    velocity = p.policy("velocity-limit", "RateLimit", f"""
        limits:
          - limitDef:
              name: payments-per-debtor
              operation: consume
              definition:
                $ref: {p.ref('velocity-def')}
    """)

    forward_jwt = p.policy("forward-bearer", "SetAuthorization", """
        message: request
        jwt:
          useIncoming: {}
    """)
    core = p.invoke("invoke-core", f"{BACKEND}/echo", verb="POST", output="core")
    parse_core = p.parse("parse-core", "core")
    receipt = p.set_body("receipt", RECEIPT)

    idem = p.policy("idempotent-payment", "Cache", f"""
        inputs:
          - custom:
              expression: "$telemetry('client_id') & '|' & $header('request', 'Idempotency-Key') & '|' & $body('request').debtorIban & '|' & $string($body('request').amount)"
        outputs:
          - messageBody:
              name: response
        expire:
          static:
            seconds: 120
        execute:
          - $ref: {velocity}
          - $ref: {forward_jwt}
          - $ref: {core}
          - $ref: {parse_core}
          - $ref: {receipt}
    """)

    p.op("POST", "/payments", [parse, validate, g_key, g_bearer, checks,
                               g_debtor, g_creditor, g_same, g_prec, g_approval, idem])

    # Status lookup
    sqli = p.policy("sqli-uri", "SQLInjectionFilter", """
        filterOn: uri
        injectionRules:
          predefined:
            - likeMatch
            - escapeSequence
            - keywordInjection
            - metacharacters
            - oracleBufferOverflow
            - simpleMetacharacters
          custom: []
        message: request
    """)
    g_id = p.guard("guard-payment-id",
                   "$substringBefore($pathParameter('paymentId'), '-') != 'PAY'",
                   400, "paymentId must start with PAY-")
    lookup = p.invoke("invoke-status",
                      "'" + BACKEND + "/echo?paymentId=' & $pathParameter('paymentId')",
                      urltype="jsonata", output="statusResult")
    parse_status = p.parse("parse-status", "statusResult")
    status = p.set_body("status-response", STATUS)
    p.op("GET", "/payments/{paymentId}", [sqli, g_id, lookup, parse_status, status])

    p.finish(SPEC)
    return p
