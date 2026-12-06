# Testing writeup — how these six samples were validated

For whoever (or whatever) writes the next sample. This is the evidence trail,
the four traps that cost the most time, and the rule that keeps them from coming
back. Nothing here is a claim about intent: every number was measured against
the live gateway on 2026-12-03.

Raw evidence: `evidence-live-20261203.txt` (per-assertion output of all six
matrices), `evidence-live-before-fixes-20261203.txt` (the same run before the
token fix, kept because the failure pattern is instructive), `VALIDATION.md`
(the report with reproductions).

## What "validated" means here

Four layers, cheapest first, and the cheap ones are not allowed to speak for the
expensive one:

| Layer | Command | What it can prove | What it cannot |
|---|---|---|---|
| Generate | `python3 scripts/generate.py` | the YAML in each project folder is not hand-edited; the Lua you test is the Lua that gets deployed | — |
| Static | `apic lint <project> -l .` | the CRs match the project schema | that the runtime accepts them (see trap 3) |
| Unit | `tests/check-jsonata.js`, `tests/run-lua.sh`, `tests/jsonata-unit.js` | every expression and script behaves, on the **generated** YAML, not a copy | that a policy chain behaves, that headers survive between policies |
| Live | `./run-tests.sh` | the product in the catalog answers a real request with the documented status *and* body | nothing about a policy that is not in the deployed revision |

The live layer is the only one that can fail for an interesting reason, and it
is the only one that catches all four traps below. A green lint is compatible
with an API that approves a stolen card (trap 1), retries nothing (trap 2), or
crash-loops at publish (trap 3).

## The result, and what it took to get there

```
bank-payments      68 passed,  0 failed
bank-openbanking   78 passed,  0 failed, 1 skipped
ins-motorquotes    83 passed,  0 failed, 1 skipped
fin-marketdata     60 passed,  0 failed, 2 skipped
ins-claims         62 passed,  5 failed   <- fixed here, needs a republish
bank-cardfraud     38 passed, 27 failed   <- fixed here, needs a republish
```

The four skips are TTL waits (`NANOGW_SLOW_TESTS=1`). The 32 failures are not
mysteries: two root causes, both fixed in the sources, both waiting on a publish
because no management-server or cluster session existed during this run. That is
the only thing standing between here and 421/421.

## Trap 1 — `$variable()` and a published debug build

The published `bank-cardfraud` approved a card whose Luhn check fails
(`4111111111111112` → `200 APPROVED`), and its body carried the scaffolding:

```json
{"decision":"APPROVED","card":{},"upstream":{"cvvSeen":false,"dbg":[]}}
```

The assembly in use had three `Set` policies *writing variables* where the guards,
`Remove` and `Redact` should have been, and a response expression reading them
back with `$variable('dbgBin')`. The reads came back empty, so the debugging aid
told its author nothing — and the API still answered `200`, so a smoke test
would have called it healthy.

Two lessons, and neither is about Nano policy semantics:

* **The deployed revision is not the repository.** Nothing in `apic lint`,
  `apic build` or `projects:publish` compares what is serving with what is in the
  folder. The matrix is the only thing that checks *this* code is what answers.
  When a live assertion fails in a way the source cannot explain, suspect the
  revision before the policy.
* **Never leave a debug scaffold, and never trust `$variable()` to inspect a
  running assembly.** If you need to see an intermediate value, put it in a
  response field (`$header('request', ...)` — that path is proved) and delete it
  before publishing, or the next publish ships the scaffold.

## Trap 2 — `statusException` raises `CustomError`, not `InternalError`

The most expensive silent failure in the set, and it is already
`defects/30` in the policy project. An `Invoke` with

```yaml
      statusException:
        - pattern: '500'
```

turns the backend's `500` into an error of type **`CustomError`**. So this

```yaml
  retryOn:
    - InternalError
```

retries nothing, and this

```yaml
    - errors:
        - InternalError
```

catches nothing — the caller gets a `500`, not the fallback branch that was
written for exactly that case. Measured on `ins-claims`: `X-Test-Assessor: down`
→ `500 Internal Server Error` where the sample documents `202 QUEUED` with a
claim reference and a triage.

`fin-marketdata` already listed `CustomError`, which is why its failover
assertions have always passed. That is the tell: the same policy works in one
project and silently does nothing in another, and only the live matrix
distinguishes them.

**Rule:** an `Invoke` that uses `statusException` produces `CustomError`. Every
`retryOn` and every `catch.errors` that is meant to handle a backend failure must
name `CustomError`. Keep `InternalError`/`ConnectionError`/`TimeoutError` beside
it — they catch the other failure modes, not this one.

## Trap 3 — `SetAuthorization` forwards only a token it can decode, and says so with a bare `400`

This one produced 55 failures across two projects from a single line in two test
scripts, and it is invisible from the policy document. `SetAuthorization` with
`jwt: useIncoming` runs before everything else. It needs the `Authorization`
value to be three dot-separated base64url segments whose header and payload
decode as JSON. Measured, one request per shape, fresh IBAN each time so the
per-debtor limit cannot confound it:

| `Authorization` | Answer |
|---|---|
| HS256 JWT, valid signature | `200` |
| HS256 JWT, garbage signature | `200` |
| `alg: none` JWT, empty signature | `200` |
| HS256 JWT, expired | `200` |
| `Bearer test.jwt.token` | `400 Bad Request` |
| opaque API key | `400 Bad Request` |

It decodes the token; it does not verify it. `Bearer test.jwt.token` has three
segments and still fails, because `test` is not base64url JSON. The `400` has no
body, no policy name and no hint, so a test that sends a placeholder token looks
like "the sample is broken" when the sample is fine.

**Rule:** a sample test that exercises `SetAuthorization` must carry a decodable
token (`Bearer eyJ...`), and the comment in `tests/bank-payments.sh` says why.
If you write an assertion that sends `Authorization`, assert the *body* of the
success case as well — a bare `400` here is otherwise indistinguishable from a
validation failure.

## Trap 4 — a policy that consumes the request body

`ins-motorquotes` renders the quote from the request, but the `LoadBalancer` to
the quote store consumes the body first. `$body('request').cover` is then null,
and because JSONata omits null keys, the response simply *lacks* `"cover"` — no
error, no warning, one missing field that a reviewer would blame on the schema.
The fix in the sample is to have the rating script copy the value to a header
before the load balancer runs, and to read it back with
`$header('request', 'X-Cover')`.

The same shape of bug appeared on the *publish* side: declaring a
`schema: {type: string}` for the `text/plain` schedule response makes the runtime
refuse the whole API (`Improper type found for Non-JSON schema`, `defects/08`) —
every operation of that API then answers `503`. `apic lint` and `apic build` both
accept it. A non-JSON response can be documented with an `example`; it must not
carry a schema.

Both of these were sitting uncommitted in the working tree at the start of this
validation. They are reverted, with the reasoning in the spec comments, because
each one would have turned a republish into a new outage.

## Traps not to forget when writing the next one

* **Rate limits make probe order matter.** `bank-payments` allows 3 a minute per
  debtor and the counter is inside the `Cache`. A manual probe that reuses a
  debtor looks like a policy bug after the third call (`429`), and a cached
  replay answers `200` even after the limit is spent — which is the documented
  behaviour, not a leak.
* **A cache hit hides the whole assembly.** Any experiment on a cached operation
  needs a fresh key (unique `Idempotency-Key`, unique debtor/account/policy
  number), or you will measure the cache, not the policy under test.
* **Distinct keys for stateful policies.** `CountLimit` never resets
  (`ins-claims` uses a fresh policy number per run); a `Cache` TTL and a breaker
  recovery are time-based, and the breaker's `recoveryDuration` is a *floor*
  (`defects/31`: a 10 s `recoveryDuration` reopened only after 20–32 s), so poll
  for the transition instead of sleeping the configured value and asserting.
* **`Try`/`Retry` inside a `Try`** (cardfraud does this) is fine, but the inner
  policy's error must be catchable by *both* layers, or the outer one turns a
  handled failure into a `500`.
* **Check the body, not just the status.** Two of the four traps above answer
  `200` while doing the wrong thing (guards missing, a field quietly omitted),
  and the third is a bare `400` that looks like a validation error. Only the
  body tells you which policy spoke.

## How to reproduce a failure, in order

1. `bash tests/<project>.sh` and read the *body* in the failure line.
2. Is the body a bare `400` with a security policy in the assembly? Trap 3.
3. Is it `500 Internal Server Error` where a fallback should run? Trap 2.
4. Is the field simply missing from an otherwise correct `200`? Trap 4 — look
   for a body-consuming policy between the producer and the reader.
5. Does the source say something the live body contradicts (guards that do not
   fire, fields that do not exist in the source)? Trap 1 — the deployed revision
   is older than the folder.
6. Only then look at the policy itself. In this set, every failure had one of
   those five causes; none needed a new Nano behaviour.

## To close the loop

Two projects are validated in every layer except the live one, because their
products serve older revisions. With a management-server session and `oc`:

```bash
./publish.sh bank-cardfraud ins-claims
./run-tests.sh bank-cardfraud ins-claims
```

`bank-cardfraud` should reach 65 assertions and `ins-claims` 67. If either
still fails, the failure is in the fix, not in the environment: the fix is three
`CustomError` entries and the removal of the debug scaffold.

Not verified at all, and worth knowing before trusting it: a `LuaScript` writing
a response with status `202` (only `ins-claims` exercises it, and that is the
path waiting for the republish), and the Lua 5.1/LuaJIT runtime difference (this
host only had Lua 5.4; every assertion passes there, and the scripts use no
5.4-only syntax).
