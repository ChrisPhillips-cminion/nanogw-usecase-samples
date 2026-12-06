# Validation report — 2026-12-03

`WRITEUP.md` is the authoring-agent version of this: the same findings framed as
rules for writing the next sample.

Six use-case projects, offline checks and the live curl matrices, run against
the products published in the `sandbox` catalog of `sample-org` on the lab
cluster. Reproduce with:

```bash
NANOGW_OFFLINE_ONLY=1 ./run-tests.sh            # generate, lint, JSONata, Lua, unit tests, bash -n
export NANOGW_CLIENT_ID=... NANOGW_CLIENT_SECRET=...
export NANOGW_DOMAIN=nanogw.apic12.apps.ocp.example.com
export NANOGW_ORG=sample-org NANOGW_CATALOG=sandbox NANOGW_CACERT=/tmp/apic-ca.pem
./run-tests.sh                                  # the same, plus tests/<project>.sh
```

## Result

| Project | `apic lint` | JSONata (93 expr) | Lua (193) | Unit (259) | Live | Status |
|---|---|---|---|---|---|---|
| `bank-payments` | ok | ok | 27 ok | ok | **68 passed, 0 failed** | green |
| `bank-openbanking` | ok | ok | 15 ok | ok | **78 passed, 0 failed, 1 skipped** | green |
| `ins-motorquotes` | ok | ok | 47 ok | ok | **83 passed, 0 failed, 1 skipped** | green |
| `fin-marketdata` | ok | ok | 21 ok | ok | **60 passed, 0 failed, 2 skipped** | green |
| `ins-claims` | ok | ok | 35 ok | ok | 62 passed, **5 failed** | source fixed, **needs a republish** |
| `bank-cardfraud` | ok | ok | 48 ok | ok | 38 passed, **27 failed** | source fixed, **needs a republish** |

Live totals: **389 passed, 32 failed, 4 skipped**. The four skips are the
TTL-expiry waits (`NANOGW_SLOW_TESTS=1` turns them on).

`ins-claims` and `bank-cardfraud` fail **against the published revisions**, not
against the source: the last publish predates the fixes below, and no
management-server session was available to republish (see the last section).
Everything in this report was measured; nothing is inferred except where it says
"not verified".

## Findings

### 1. `SetAuthorization` `jwt: useIncoming` forwards only a token it can parse — and a bare `400` when it cannot

**Fixed in the tests; verified live.** This was the single largest cause of
failure: 55 assertions across `bank-payments` and `bank-openbanking`.

`SetAuthorization` runs before every other policy, and it needs the `Authorization`
value to be three dot-separated base64url segments whose header and payload
decode as JSON. Anything else is answered with `400 Bad Request` and an empty
body — no message, no policy name, no hint that a security policy is what
refused the call. Measured on the live gateway, one request per shape, fresh
IBAN so the per-debtor rate limit cannot interfere:

| `Authorization` sent | Answer |
|---|---|
| `Bearer <HS256 JWT, valid signature>` | `200` |
| `Bearer <HS256 JWT, garbage signature>` | `200` |
| `Bearer <alg:none JWT, empty signature>` | `200` |
| `Bearer <HS256 JWT, expired>` | `200` |
| `Bearer test.jwt.token` | `400 Bad Request` |
| `Bearer <opaque API key>` | `400 Bad Request` |

So the gateway decodes the JWT but does not verify it: signature and `exp` are
forwarded, not checked. `Bearer test.jwt.token` is three dot-separated segments
and still fails, because the segments are not base64url JSON.

The tests had drifted to `Bearer test.jwt.token` (a placeholder that cannot
work), so every authenticated call was refused before the assembly ran. They now
carry a decodable token, and the comment in `tests/bank-payments.sh` and
`tests/bank-openbanking.sh` states the rule.

### 2. `statusException` raises `CustomError` — two projects caught `InternalError`

**Fixed in the source; not verifiable until a republish.** `defects/30` in the
policy project proved this on the cluster; the use-case samples had the same
mistake in two places:

| Project | Policy | Was | Is |
|---|---|---|---|
| `bank-cardfraud` | `engine-retry` (`retryOn`), `engine-try` (`catch.errors`) | `InternalError, ConnectionError, TimeoutError` | `+ CustomError` |
| `ins-claims` | `assessor-retry` (`retryOn`), `assessor-try` (`catch.errors`) | `InternalError, ConnectionError, TimeoutError` | `+ CustomError` |

The visible result on the live gateway is the `ins-claims` outage path: the
assessor is made to fail with `X-Test-Assessor: down`, the `Invoke` has
`statusException: pattern 500` on it, and the caller gets **`500 Internal Server
Error`** instead of the documented `202 QUEUED` with a claim reference and a
triage. The `Retry` never retried either.

`fin-marketdata` already had `CustomError` in its `Try`, which is why its
failover assertions pass; `ins-motorquotes` already had it in `store-try`, which
is why its `X-Test-Store: down` fallback passes.

### 3. The published `bank-cardfraud` is a debug build

**Found live; needs a republish.** The deployed revision is not the source in
this folder. It approves a card that fails the Luhn check:

```
POST /authorisations  {"card":{"pan":"4111111111111112",...}}   ->  200 APPROVED
```

and its 200 body carries the scaffolding that was used to debug it:

```json
{"authorisationId":"...","decision":"APPROVED","mode":"ONLINE","amount":20,
 "currency":"GBP","card":{},
 "upstream":{"cvvSeen":false,"dbg":[]}}
```

`card` is empty (the `X-Pan-Bin`/`X-Pan-Last4` header reads return null),
`riskBand`/`riskScore` are absent, and `upstream.path`/`upstream.engineCall` are
absent — the response in the published revision reads `$variable()` values that
were never set, and the assembly runs three `Set` variable policies where the
guards, `Remove` and `Redact` should be.

Two things to take from it:

* The source here is fixed (guards, `Remove`, `Redact` wired; no `dbg`), but a
  *published product* can serve a debugging state indefinitely. Nothing in
  `apic lint`, `apic build` or `projects:publish` compares the deployed revision
  to the sources, and the API answers `200`, so a smoke test does not catch it.
  Treat "the product answers" as unrelated to "the product is this code" — the
  matrix is the check.
* The debug build was useless as a debugger: `$variable('dbgBin')` and friends
  came back empty in the response, so the three `Set` variable policies told the
  author nothing. Worth knowing before reaching for `$variable()` to inspect a
  running assembly.

### 4. Two source edits reverted — they would have broken the next publish

Both were uncommitted changes in the working tree; neither had been published,
and each contradicts a defect already proven on this cluster.

* `ins-motorquotes` declared `schema: {type: string}` for the `text/plain`
  schedule response. `defects/08` shows that a non-JSON *response schema*
  crash-loops the runtime, and that every operation of the API then answers
  `503 Connection error`. Reverted to a schema-less response with an example;
  the spec says why.
* `ins-motorquotes` read the cover from `$body('request').cover` in the quote
  response, and removed the `X-Cover` header the rating script sets. The
  `LoadBalancer` to the quote store consumes the request body, so the body read
  is null by the time the response is built. The live run proves the header form
  (`.cover` is echoed as `comprehensive`, and 83 assertions pass); reverted to
  the header, and the JSONata unit test now feeds the header rather than the body.

## Not verified

* **`bank-cardfraud` and `ins-claims` live, with the fixes above.** The published
  revisions are older than the source, and the management server refused every
  login during this run (`apic login` → `Unauthorized` for both realms), as did
  `oc` (expired token). Republishing is one command once a session exists:

  ```bash
  # needs both sessions: `apic login` for the publish, `oc` for the runtime gate
  ./publish.sh bank-cardfraud ins-claims    # lint, build, publish, runtime, subscribe
  ./run-tests.sh bank-cardfraud ins-claims
  ```

  Expect `bank-cardfraud` 65 assertions and `ins-claims` 67; the 27 + 5 failures
  above are the assertions that the stale revisions fail.
* **Lua 5.1 / LuaJIT.** Only Lua 5.4 was available on this host, and every
  assertion passes there. The gateway runs Lua 5.1; the scripts use no 5.4-only
  syntax (the syntax check the runtime performs is stricter), but the version
  difference is not exercised here.
* **The TTL-expiry assertions** (4 skips): set `NANOGW_SLOW_TESTS=1` to run them.
