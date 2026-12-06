"""ins-claims: first notice of loss."""
from nanolib import Project, BACKEND

SPEC = r'''
openapi: 3.0.3
info:
  title: Claims first notice of loss
  version: 1.0.0
  contact:
    name: Nano Gateway use-case samples
  description: |
    # First notice of loss on the DataPower Nano Gateway

    A policyholder reports a claim through the website, the app or a broker.
    The gateway checks that the report is worth passing on, stops the same
    incident being filed twice, keeps personal data away from the assessor
    service, routes the claim to the right queue, and accepts the claim even
    when the assessor service is down.

    | Control | Policy |
    |---|---|
    | The request matches the contract | `Parse`, `ValidateAPISpecification` |
    | Incident date within the last 30 days, not in the future | `LuaScript` (`claim-checks`) |
    | Triage: fast-track, standard or complex, and an injury flag | `LuaScript` (`claim-checks`) |
    | A refusal names the reason | `If` + `Throw` |
    | A claim reference | `Set` (header, JSONata `$gtid()`) |
    | The same incident is not filed twice | `CountLimit` |
    | National id and date of birth stay inside the gateway | `Remove` |
    | Claim type picks the assessor queue | `Switch` + `Set` |
    | One more try when the assessor service fails | `Retry` |
    | If it still fails, accept the claim and queue it | `Try` / catch, `LuaScript` (202) |
    | A hostile claim id never reaches the lookup | `SQLInjectionFilter` |

    The assessor service is the sample echo service. It returns what it
    received, so the response proves the national id never arrived.

    ## Duplicates

    `CountLimit` allows one claim for each combination of policy number,
    incident date and claim type. A second one is answered `429 Too Many
    Requests`. `CountLimit` has no time window and never resets by itself, and
    its status is not `409`. In production, key it on something that expires,
    or move the duplicate check behind the gateway.

    ## Test hook - remove before production

    `X-Test-Assessor: down` sends the assessor call to a failing endpoint so
    the retry and the fallback can be demonstrated. Delete the `Switch`
    and the `assessor-down` `Invoke` from the sequence before production.

servers:
  - url: /ins-claims
tags:
  - name: claims
paths:
  /claims:
    post:
      operationId: reportClaim
      tags: [claims]
      summary: Report a claim
      description: |
        Order of checks, each one stops the request:

        1. body matches the schema - `400`
        2. incident date is a real date - `422`
        3. incident date is not in the future - `422`
        4. incident date is within the last 30 days - `422`
        5. no earlier claim for the same policy, date and type - `429`
        6. the assessor service is called without national id or date of birth,
           and retried once on failure
        7. if the assessor service is still down the claim is accepted and
           queued - `202`
      parameters:
        - name: X-Test-Assessor
          in: header
          required: false
          description: Test hook. `down` simulates an assessor outage. Remove in production.
          schema:
            type: string
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: '#/components/schemas/ClaimRequest'
      responses:
        '200':
          description: Claim received and passed to an assessor queue
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/ClaimReceipt'
        '202':
          description: Claim received and queued; no assessor yet
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/ClaimQueued'
        '400':
          description: Body does not match the schema
        '422':
          description: Incident date not acceptable
        '429':
          description: This incident has already been reported
  /claims/{claimId}:
    get:
      operationId: getClaim
      tags: [claims]
      summary: Look up a claim
      description: |
        `claimId` must start `CLM-`. The id is checked for SQL injection
        patterns, then used to build the upstream URL.
      parameters:
        - name: claimId
          in: path
          required: true
          schema:
            type: string
      responses:
        '200':
          description: Claim status
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/ClaimStatus'
        '400':
          description: Malformed claim id
components:
  schemas:
    ClaimRequest:
      type: object
      required: [policyNumber, claimant, incident]
      properties:
        policyNumber:
          type: string
          pattern: '^POL-[0-9]{6}$'
        claimant:
          type: object
          required: [name, nationalId, dateOfBirth]
          properties:
            name:
              type: string
            nationalId:
              type: string
            dateOfBirth:
              type: string
            phone:
              type: string
        incident:
          type: object
          required: [date, type, description, estimatedLoss]
          properties:
            date:
              type: string
              pattern: '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
            type:
              type: string
              enum: [motor, property, travel]
            description:
              type: string
              maxLength: 1000
            estimatedLoss:
              type: number
              minimum: 0
    ClaimReceipt:
      type: object
      properties:
        claimRef:
          type: string
        status:
          type: string
        triage:
          type: string
        injury:
          type: boolean
        claimantName:
          type: string
        assessor:
          type: object
          properties:
            queue:
              type: string
            path:
              type: string
            receivedNationalId:
              type: boolean
            receivedDateOfBirth:
              type: boolean
    ClaimQueued:
      type: object
      properties:
        claimRef:
          type: string
        status:
          type: string
        triage:
          type: string
        message:
          type: string
    ClaimStatus:
      type: object
      properties:
        claimId:
          type: string
        status:
          type: string
        source:
          type: string
'''

RECEIPT = r"""
{
  "claimRef": $header('request', 'X-Claim-Ref'),
  "status": 'RECEIVED',
  "triage": $header('request', 'X-Triage'),
  "injury": $header('request', 'X-Injury') = 'true',
  "claimantName": $body('core').body.claimant.name,
  "assessor": {
    "queue": $body('core').query.queue,
    "path": $body('core').path,
    "receivedNationalId": $exists($body('core').body.claimant.nationalId),
    "receivedDateOfBirth": $exists($body('core').body.claimant.dateOfBirth)
  }
}
"""

LOOKUP = r"""
{
  "claimId": $body('lookup').query.claimId,
  "status": 'UNDER_ASSESSMENT',
  "source": 'claims-system-sample'
}
"""

DUP_KEY = ("$body('request').policyNumber & '|' & $body('request').incident.date"
           " & '|' & $body('request').incident.type")
# The assessor Invoke uses statusException, which raises CustomError, not
# InternalError (defects/30): without it the retry retries nothing and the
# QUEUED fallback is dead code, so an outage is a 500 instead of a 202.
ASSESSOR_ERRORS = ("InternalError", "ConnectionError", "TimeoutError", "CustomError")


def build():
    p = Project("ins-claims", "Claims first notice of loss",
                "First notice of loss: date window, triage, duplicate detection, PII removal, queue routing and a queued fallback.")

    parse = p.parse()
    validate = p.validate()
    checks = p.lua("claim-checks", "claim-checks")
    g_invalid = p.guard("guard-incident-invalid", "$header('request', 'X-Incident-Status') = 'invalid'",
                        422, "incident date must be a real date written YYYY-MM-DD")
    g_future = p.guard("guard-incident-future", "$header('request', 'X-Incident-Status') = 'future'",
                       422, "incident date is in the future")
    g_late = p.guard("guard-incident-late", "$header('request', 'X-Incident-Status') = 'late'",
                     422, "claims must be reported within 30 days of the incident")
    ref = p.set_header("set-claim-ref", "X-Claim-Ref", "'CLM-' & $gtid()")
    duplicate = p.countlimit("duplicate-check", "one-claim-per-incident", 1, DUP_KEY)
    no_nin = p.remove("remove-pii", ["$.claimant.nationalId", "$.claimant.dateOfBirth"])

    q_motor = p.set_var("set-queue-motor", "queue", "'motor-assessors'")
    q_property = p.set_var("set-queue-property", "queue", "'property-assessors'")
    q_travel = p.set_var("set-queue-travel", "queue", "'travel-assessors'")
    queue = p.switch("queue-switch",
                     [("$body('request').incident.type = 'motor'", [q_motor]),
                      ("$body('request').incident.type = 'property'", [q_property]),
                      ("$body('request').incident.type = 'travel'", [q_travel])])

    live = p.invoke("assessor-live",
                    "'" + BACKEND + "/echo?queue=' & $variable('queue')",
                    verb="POST", urltype="jsonata", output="core")
    down = p.invoke("assessor-down", f"{BACKEND}/fail", output="core")
    pick = p.switch("assessor-switch",
                    [("$header('request', 'X-Test-Assessor') = 'down'", [down])], [live])
    retry = p.retry("assessor-retry", [pick], max_retries=1, delay=200, on=ASSESSOR_ERRORS)
    parse_core = p.parse("parse-assessor", "core")
    receipt = p.set_body("receipt", RECEIPT)
    queued = p.lua("queued", "claim-queued")
    assess = p.try_("assessor-try", [retry, parse_core, receipt], [queued], errors=ASSESSOR_ERRORS)

    p.op("POST", "/claims", [parse, validate, checks, g_invalid, g_future, g_late,
                              ref, duplicate, no_nin, queue, assess])

    # ---- lookup ---------------------------------------------------------------------
    sqli = p.sqli()
    g_id = p.guard("guard-claim-id", "$substringBefore($pathParameter('claimId'), '-') != 'CLM'",
                   400, "claimId must start with CLM-")
    find = p.invoke("invoke-lookup",
                    "'" + BACKEND + "/echo?claimId=' & $pathParameter('claimId')",
                    urltype="jsonata", output="lookup")
    parse_lookup = p.parse("parse-lookup", "lookup")
    status = p.set_body("lookup-response", LOOKUP)
    p.op("GET", "/claims/{claimId}", [sqli, g_id, find, parse_lookup, status])

    p.finish(SPEC)
    return p
