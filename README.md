# Nano Gateway use-case samples

Six API Studio projects for the DataPower Nano Gateway in API Connect 12.1. Each
project is one API with one product and one plan. Each one combines several
policies the way a real bank, insurer or finance firm would need to.

| Project | Use case | Operations |
|---|---|---|
| [`bank-payments`](bank-payments) | Idempotent payment initiation | `POST /payments`, `GET /payments/{paymentId}` |
| [`bank-openbanking`](bank-openbanking) | PSD2-style account information | `POST /consents`, `GET /accounts/{accountId}/balances`, `GET /accounts/{accountId}/transactions` |
| [`bank-cardfraud`](bank-cardfraud) | Card authorisation and fraud screening | `POST /authorisations` |
| [`ins-motorquotes`](ins-motorquotes) | Motor insurance quoting | `POST /quotes/motor`, `POST /quotes/motor/schedule` |
| [`ins-claims`](ins-claims) | First notice of loss | `POST /claims`, `GET /claims/{claimId}` |
| [`fin-marketdata`](fin-marketdata) | Market data and FX | `GET /prices/{symbol}`, `POST /fx/convert` |

`VALIDATION.md` is the measured report (what passed, what did not, and why);
`WRITEUP.md` is the same thing written for whoever authors the next sample - the
four traps these six hit on the live gateway and the rules that avoid them.

The backend for every API is the sample echo service in the `pi-sample`
namespace (`echo` and `echo2`). It returns what it received, so the tests can
prove what the gateway sent upstream: a redacted card number, a missing
national id, a forwarded bearer token.

## What has and has not been run

**Run, and passing:** `apic lint` on all six projects, the JSONata subset check
(93 expressions), 193 Lua unit assertions, 259 JSONata unit assertions against
the generated YAML, `bash -n` on every live script, and - against the products
published in the `sandbox` catalog - the live matrices of four of the six
projects: `bank-payments` 68, `bank-openbanking` 78, `ins-motorquotes` 83 and
`fin-marketdata` 60 assertions, 0 failed.

**Run, and failing on the published revisions:** `bank-cardfraud` (38 of 65) and
`ins-claims` (62 of 67). Both are fixed in this folder and both need a republish
to be proved: `ins-claims` caught `InternalError` on its assessment calls, which
`statusException` never raises (`defects/30`), so an assessor outage was a `500`
instead of the documented `202 QUEUED`; the published `bank-cardfraud` is a
debug build that approves a card failing the Luhn check.

`VALIDATION.md` has the measured table, the reproductions, the token rule that
`SetAuthorization` really enforces, and what could not be verified (Lua 5.1,
the TTL waits, and the two republishes).

## Layout

```
.apistudio-projects          project registry (generated)
<project>/                   one folder per project: the API Studio resources (generated)
lua/<project>/*.lua          Lua scripts; the generator embeds them in the LuaScript policies
scripts/nanolib.py           the generator library
scripts/projects/*.py        one module per project: policies, flow and OpenAPI document
scripts/generate.py          writes every project folder
tests/                       all tests
run-tests.sh                 runs everything
```

The YAML in each project folder is generated. Change `scripts/projects/<name>.py`
or the Lua file, then run `python3 scripts/generate.py`. The Lua tests and the
deployed policy always run the same file.

## Prerequisites

* `apic` (the API Connect toolkit), for `apic lint`
* `python3` with nothing extra
* `node` 18 or later, then `cd tests && npm ci`
* `lua` 5.1 or later, and ideally `luajit` (`brew install luajit`)
* `curl`, `jq` and `bash` 3.2 or later, for the live tests

## Build

Lint and build all six projects with the API Connect toolkit:

```bash
apic lint -l . -a
apic build -l . -a -o nanogw-usecase-samples.zip
```

The archive holds one combined YAML document per project (`<project>.yaml` with
every policy, plan and product resource) plus the OpenAPI documents under
`resources/<project>/`. Build a single project the same way:

```bash
apic build -l . bank-payments -o bank-payments.zip
```

`apic projects:publish` accepts an archive that describes exactly one project,
so to publish, stage one project at a time (this is what `publish.sh` does), or
open the folder in API Studio and publish each product from there. See
[Publish](#publish) below.

## Run the tests

Offline only:

```bash
NANOGW_OFFLINE_ONLY=1 ./run-tests.sh
```

Everything, against a published gateway:

```bash
export NANOGW_CLIENT_ID=...          # from an app subscribed to all six products
export NANOGW_CLIENT_SECRET=...
export NANOGW_DOMAIN=apps.example.com
./run-tests.sh
```

One project: `./run-tests.sh ins-claims`. One live script: `bash tests/ins-claims.sh`.

| Variable | Meaning |
|---|---|
| `NANOGW_CLIENT_ID`, `NANOGW_CLIENT_SECRET` | Credentials of a subscribed application. Read from the environment only. |
| `NANOGW_DOMAIN` | Ingress domain. The base URL is `https://<api>-product-<catalog>-<org>.<domain>/<version>/<api>`. |
| `NANOGW_CATALOG`, `NANOGW_ORG`, `NANOGW_VERSION` | Default `sandbox`, `myorg`, `1.0.0`. |
| `NANOGW_URL_<API>` | Full base URL for one API, which overrides the above. Dashes become underscores: `NANOGW_URL_INS_CLAIMS`. |
| `NANOGW_CACERT` | CA bundle that signed the gateway certificate. |
| `NANOGW_SLOW_TESTS=1` | Also run the tests that wait for a cache or breaker to expire (about a minute each). |

TLS is always verified. There is no insecure switch.

## Publish

1. Open this folder in API Studio. It reads `.apistudio-projects`.
2. Publish each project's product (`<project>-product`) to a catalog that has a
   Nano Gateway service.
3. Subscribe one application to all six products and use its client id and
   secret above.

## Re-running the tests

* `ins-claims` uses `CountLimit`, which never resets. The tests use a fresh
  policy number every time, so repeated runs are fine.
* `fin-marketdata` opens a circuit breaker on purpose. Wait a minute between runs.
* `bank-openbanking` uses a 4-a-day limit keyed on the account. The tests use a
  fresh account id every time.

## What each project shows

| Project | Policies |
|---|---|
| `bank-payments` | `Parse`, `ValidateAPISpecification`, `LuaScript` (IBAN mod-97, decimals, bands), `If` + `Throw` (eight guards), `Cache` (idempotency), `RateLimit` (per debtor, inside the cache), `SetAuthorization` (forward the caller's bearer), `Invoke`, `Set`, `SQLInjectionFilter` |
| `bank-openbanking` | `CORS` (with a catch-all deny), `Block` (header and query-parameter deny lists), `SQLInjectionFilter`, `ValidateAPISpecification` (`query: true`), `LuaScript` (consent expiry), `If` + `Throw`, `Transform`, `If` + `RateLimit` (unattended calls only), `Cache`, `Switch` + `Set` (page size clamp), `SetAuthorization` |
| `bank-cardfraud` | `LuaScript` (Luhn, expiry, risk score), `RateLimit` with `weightExpr`, `Remove` (cvv), `Redact` (pan), `Switch`, `Retry`, `Try` / catch with a stand-in `Switch`, `Throw`, strict `CORS` |
| `ins-motorquotes` | `LuaScript` ×2 (eligibility, rating), seven `If` + `Throw` guards, `Cache`, `LoadBalancer` (round robin over two pods), `Try` / catch, `HandlebarsTemplate` + `Set` header |
| `ins-claims` | `LuaScript` ×2 (date window and triage, and a 202 fallback), `CountLimit`, `Remove` (PII), `Switch` + `Set` (queue routing), `Retry`, `Try` / catch, `SQLInjectionFilter`, `Set` header with `$gtid()` |
| `fin-marketdata` | `CORS`, `ValidateAPISpecification` (`query: true`), `Switch` + `Set` header (weight), `Cache` around `RateLimit`, `EnforceCircuitBreaker`, `Or` (primary then secondary feed), `Try` / catch, `LuaScript` (FX table), second `Cache` |

## Things to know before you trust a result

**Test hooks.** Four APIs accept a header that deliberately breaks a backend
call: `X-Test-Engine` (`bank-cardfraud`), `X-Test-Store` (`ins-motorquotes`),
`X-Test-Assessor` (`ins-claims`), `X-Test-Feed` (`fin-marketdata`). They exist so
`Retry`, `Try`, `Or` and the breaker can be shown working. **Remove them before
production.** Each API's description says which policies to delete.

**The Lua-to-JSONata channel.** Lua scripts write their results to request
headers (`X-Pan-Valid`, `X-Risk-Band`, `X-Eligibility`, ...). Later `If`
policies read them with `$header('request', ...)`. The script always sets each
header, so a caller cannot forge one. Every test script checks that.

**Fail closed.** A JSONata comparison against a missing header is `false`, not
an error, so `$header(...) != 'true'` lets a request through when the header is
missing. The guards are written `$not($header(...) = 'true')` instead. The unit
tests cover the missing-header case. A `$contains()` over a missing header
selects nothing, so the scope guards in `bank-openbanking` rely on an earlier
guard to prove the header exists. The unit test documents that.

**Behaviours to expect, not bugs:**

* A `SQLInjectionFilter` hit is a `500`, not a `400`.
* A `Block` hit is a bare `403`.
* `CountLimit` answers `429`, never `409`, and never resets.
* A `RateLimit` hit is a plain `429 Too Many Requests`.
* The gateway forwards the incoming bearer token with `SetAuthorization`, so no
  upstream password appears anywhere in these projects.

## What the live run settled

The first live run answered every assumption this README used to list. The
short version, with the evidence in `VALIDATION.md`:

* **Confirmed:** `Invoke` forwards the POST body; `$telemetry('client_id')`
  works in a `Cache` key and in a `RateLimitDef` `dynamicValue`; a header set by
  a `LuaScript` is visible to a later JSONata `If` and to the response `Set`;
  `ValidateAPISpecification` enforces `pattern`, `enum`, `minimum` and `maximum`
  on query parameters and in request bodies; `Block` deny lists match exactly;
  the catch-all `CORS` deny rule stops an unlisted origin from getting
  `Access-Control-Allow-Origin`; `LoadBalancer` with `output: core` works and
  `Parse` reads it; `HandlebarsTemplate` does not HTML-escape triple braces; a
  cache hit skips the `RateLimit` inside it; a breaker inside an `Or` option
  moves to the next option.
* **Refuted:** `Retry` and `Try` do **not** catch `InternalError` from a
  `statusException` `Invoke` - they catch `CustomError` (`defects/30`).
* **Refined:** `SetAuthorization` forwards the caller's token only if it is
  three dot-separated base64url segments that decode as JSON; anything else is a
  bare `400`. It does not verify the signature or the expiry.
* **Still open:** a Lua response with status 202 (the `ins-claims` path that
  exercises it is the one waiting for a republish).
