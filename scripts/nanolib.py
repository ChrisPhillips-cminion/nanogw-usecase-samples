#!/usr/bin/env python3
"""Shared generator for the Nano Gateway use-case sample projects.

Each project is one API Studio project holding exactly one API. A project
definition (scripts/projects/<name>.py) describes its policies and operations;
this module writes the resource files API Studio code view shows:

    <project>/<api>-<suffix>.yml     one file per resource
    <project>/<api>-spec.yml         the OpenAPI document

Rules this library enforces (all learnt on a live Nano Gateway):

* JSONata is a small subset. A ternary, lambda or `:=` passes lint and then
  stops the whole API from starting. tests/check-jsonata.js parses every
  expression in every project and rejects those, plus functions that are not
  on the supported list.
* A Lua script is not compiled until its operation is called. The scripts live
  in lua/<project>/*.lua and are embedded into the policy here, so the unit
  tests in tests/lua run exactly the code that is deployed.
* No secret appears in any file. Credentials come from the caller.
"""
import json
import os
import re
import textwrap

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VER = "1.0.0"
BACKEND = "http://echo.pi-sample.svc.cluster.local"
BACKEND2 = "http://echo2.pi-sample.svc.cluster.local"

_PLAIN_BAD = re.compile(r"(^[\s\[\]{}&*!|>'\"%@`,?#-])|(: )|( #)|(:$)|(^$)")


def scalar(s):
    """YAML scalar: plain when that is safe, JSON-quoted otherwise."""
    s = str(s)
    if "\n" in s or _PLAIN_BAD.search(s) or s.strip() != s:
        return json.dumps(s, ensure_ascii=False)
    if s.lower() in ("true", "false", "null", "yes", "no", "on", "off", "~"):
        return json.dumps(s)
    if re.fullmatch(r"[-+]?(\d[\d_]*)?\.?\d+([eE][-+]?\d+)?|0[xo][0-9a-fA-F]+", s):
        return json.dumps(s)                # would otherwise load as a number
    return s


def block(s, indent_n):
    """Literal block scalar body (the lines under `key: |`)."""
    s = textwrap.dedent(s).strip("\n")
    pad = " " * indent_n
    return "\n".join((pad + ln) if ln.strip() else "" for ln in s.split("\n"))


def indent(s, n):
    pad = " " * n
    return "\n".join((pad + ln) if ln.strip() else "" for ln in s.split("\n"))


class Project:
    def __init__(self, api, title, summary):
        self.api = api
        self.ns = api                      # project name == metadata.namespace
        self.title = title
        self.summary = summary
        self.dir = os.path.join(ROOT, api)
        self.ops = []                      # (verb, path, [ref, ...])
        self.written = []
        os.makedirs(self.dir, exist_ok=True)
        for f in os.listdir(self.dir):     # regenerate from scratch
            if f.endswith(".yml"):
                os.remove(os.path.join(self.dir, f))

    # -- naming ---------------------------------------------------------
    def name(self, suffix):
        return f"{self.api}-{suffix}"

    def ref(self, suffix):
        return f"{self.ns}:{self.name(suffix)}:{VER}"

    @staticmethod
    def refs(refs, pad):
        return "\n".join(f"{' ' * pad}- $ref: {r}" for r in refs)

    # -- writing --------------------------------------------------------
    def _meta(self, kind, name):
        return (f"kind: {kind}\napiVersion: api.ibm.com/v1\nmetadata:\n"
                f"  name: {name}\n  namespace: {self.ns}\n  version: '{VER}'\n"
                f"  tags: []\n  labels:\n    gatewayTypes:\n      - nano\n")

    def _write(self, fname, text):
        with open(os.path.join(self.dir, fname), "w") as f:
            f.write(text.rstrip("\n") + "\n")
        self.written.append(fname)

    def policy(self, suffix, kind, spec):
        """Write one policy resource. `spec` is the YAML that goes below `spec:`."""
        text = self._meta(kind, self.name(suffix)) + "spec:\n" + indent(
            textwrap.dedent(spec).strip("\n"), 2)
        self._write(f"{self.name(suffix)}.yml", text)
        return self.ref(suffix)

    # -- convenience builders -----------------------------------------------
    def parse(self, suffix="parse-request", message="request"):
        return self.policy(suffix, "Parse",
                           f"input: {message}\ndocumentType:\n  json: {{}}\n")

    def validate(self, suffix="validate-request"):
        return self.policy(suffix, "ValidateAPISpecification",
                           "input: request\nvalidate:\n  request:\n    schema:\n      validate: true\n")

    def set_body(self, suffix, expr, message="response"):
        body = block(expr, 4)
        return self.policy(
            suffix, "Set",
            f"valueType: jsonata\nmessageBody:\n  messageName: {message}\n  value: |\n{body}\n")

    def set_var(self, suffix, var, expr):
        return self.policy(
            suffix, "Set",
            f"valueType: jsonata\nvariable:\n  name: {var}\n  value: {scalar(expr)}\n")

    def set_header(self, suffix, header, value, message="request", jsonata=True):
        vt = "valueType: jsonata\n" if jsonata else ""
        return self.policy(
            suffix, "Set",
            f"{vt}messageHeader:\n  messageName: {message}\n  action: set\n"
            f"  headerName: {header}\n  value: {scalar(value)}\n")

    def throw(self, suffix, status, message):
        return self.policy(
            suffix, "Throw",
            f"error:\n  CustomError:\n    message: {scalar(message)}\n"
            f"    messageType: plain\n    status: {status}\n")

    def guard(self, suffix, condition, status, message):
        """If <condition> then Throw. Returns the If policy's ref."""
        t = self.throw(f"{suffix}-throw", status, message)
        return self.policy(
            suffix, "If",
            f"condition: {scalar(condition)}\nexecute:\n  - $ref: {t}\n")

    def invoke(self, suffix, url, verb="GET", urltype="plain", output=None,
               fail_on=("500",), timeout=10):
        lines = ["endpoint:", "  http:"]
        if fail_on:
            lines.append("    statusException:")
            lines += [f"      - pattern: '{p}'" for p in fail_on]
        lines += ["    target:", f"      url: {scalar(url)}",
                  f"      urlType: {urltype}", f"      timeout: {timeout}",
                  "      version: HTTP/1.1", f"    verb: {verb}"]
        if output:
            lines.append(f"output: {output}")
        return self.policy(suffix, "Invoke", "\n".join(lines) + "\n")

    def lua(self, suffix, script_name):
        path = os.path.join(ROOT, "lua", self.api, f"{script_name}.lua")
        with open(path) as f:
            src = f.read()
        return self.policy(suffix, "LuaScript",
                           "source: |\n" + block(src, 2) + "\n")

    # -- flow and traffic builders ---------------------------------------------
    def sqli(self, suffix="sqli-uri", on="uri"):
        return self.policy(suffix, "SQLInjectionFilter", f"""
            filterOn: {on}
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

    def if_(self, suffix, condition, refs):
        return self.policy(suffix, "If",
                           f"condition: {scalar(condition)}\nexecute:\n{self.refs(refs, 2)}\n")

    def switch(self, suffix, cases, otherwise=()):
        """cases: [(condition, [ref, ...]), ...]"""
        lines = ["cases:"]
        for cond, refs in cases:
            lines += [f"  - condition: {scalar(cond)}", "    execute:",
                      self.refs(refs, 6)]
        if otherwise:
            lines += ["otherwise:", self.refs(otherwise, 2)]
        return self.policy(suffix, "Switch", "\n".join(lines) + "\n")

    def cache(self, suffix, key_expr, seconds, refs):
        return self.policy(suffix, "Cache", f"""
            inputs:
              - custom:
                  expression: {scalar(key_expr)}
            outputs:
              - messageBody:
                  name: response
            expire:
              static:
                seconds: {seconds}
            execute:
{self.refs(refs, 14)}
        """)

    def ratelimit(self, suffix, name, max_, unit, dynamic, weight=None, length=1):
        ext = [f"dynamicValue: {scalar(dynamic)}"]
        if weight:
            ext.insert(0, f"weightExpr: {scalar(weight)}")
        d = self.policy(f"{suffix}-def", "RateLimitDef", f"""
            max: {max_}
            intervalLen: {length}
            intervalUnit: {unit}
            extensions:
              dp-nano-gateway:
                apiVersion: api.ibm.com/v1
                spec:
{indent(chr(10).join(ext), 18)}
        """)
        return self.policy(suffix, "RateLimit", f"""
            limits:
              - limitDef:
                  name: {name}
                  operation: consume
                  definition:
                    $ref: {d}
        """)

    def countlimit(self, suffix, name, max_, dynamic):
        d = self.policy(f"{suffix}-def", "CountLimitDef", f"""
            max: {max_}
            autoDecrement: false
            extensions:
              dp-nano-gateway:
                apiVersion: api.ibm.com/v1
                spec:
                  dynamicValue: {scalar(dynamic)}
        """)
        return self.policy(suffix, "CountLimit", f"""
            limits:
              - limitDef:
                  name: {name}
                  definition:
                    $ref: {d}
                  operation: increment
        """)

    def _paths(self, kind, suffix, paths, message="request"):
        caps = "\n".join(f"- {scalar(x)}" for x in paths)
        spec = (f"message:\n  messageName: {message}\n  body:\n    captures:\n"
                f"      jsonata:\n{indent(caps, 8)}\n")
        return self.policy(suffix, kind, spec)

    def remove(self, suffix, paths, message="request"):
        return self._paths("Remove", suffix, paths, message)

    def redact(self, suffix, paths, message="request"):
        return self._paths("Redact", suffix, paths, message)

    def transform_upper(self, suffix, headers, message="request"):
        items = "\n".join(
            f"  - headerNames:\n      - {h}\n    transform: $uppercase($header('{message}', '{h}'))"
            for h in headers)
        return self.policy(suffix, "Transform",
                           f"messageHeader:\n  messageName: {message}\n  jsonataTransforms:\n{items}\n")

    def forward_bearer(self, suffix="forward-bearer"):
        return self.policy(suffix, "SetAuthorization",
                           "message: request\njwt:\n  useIncoming: {}\n")

    def handlebars(self, suffix, template, message="response"):
        return self.policy(suffix, "HandlebarsTemplate", f"""
            input:
              - message: request
            template: {scalar(template)}
            destination:
              messageBody:
                message: {message}
        """)

    def try_(self, suffix, execute, catch, errors=("CustomError",), finally_=()):
        lines = ["execute:", self.refs(execute, 2), "catch:",
                 "  - errors:"] + [f"      - {e}" for e in errors]
        lines += ["    execute:", self.refs(catch, 6)]
        if finally_:
            lines += ["finally:", self.refs(finally_, 2)]
        return self.policy(suffix, "Try", "\n".join(lines) + "\n")

    def retry(self, suffix, refs, max_retries=2, delay=200, on=("CustomError",)):
        on_l = "\n".join(f"  - {e}" for e in on)
        return self.policy(suffix, "Retry",
                           f"delay: {delay}\nmaxRetries: {max_retries}\nretryOn:\n{on_l}\n"
                           f"execute:\n{self.refs(refs, 2)}\n")

    def or_(self, suffix, options):
        """options: [[ref, ...], [ref, ...]]"""
        lines = ["options:"]
        for opt in options:
            lines.append("  - " + self.refs(opt, 0).replace("\n", "\n    "))
        return self.policy(suffix, "Or", "\n".join(lines) + "\n")

    def breaker(self, suffix, execute, fallback, failures=3, window=30, recovery=10):
        return self.policy(suffix, "EnforceCircuitBreaker", f"""
            preventHalfOpen: true
            recoveryDuration: {recovery}
            breakConditions:
              reportedFailures:
                failureCount: {failures}
                failureDuration: {window}
            execute:
{self.refs(execute, 14)}
            fallbackExecute:
{self.refs(fallback, 14)}
        """)

    def balance(self, suffix, urls, verb="GET", output="response"):
        eps = "\n".join(f"""      - endpoint:
          url: {u}
          urlType: plain
          version: HTTP/1.1
          timeout: 10
          persistentConnections: true
        suspendTimeout: 60""" for u in urls)
        return self.policy(suffix, "LoadBalancer",
                           f"input: request\noutput: {output}\nroundRobinHttp:\n  verb: {verb}\n  endpoints:\n{eps}\n")

    def block(self, suffix, body):
        return self.policy(suffix, "Block", body)

    # -- operations -----------------------------------------------------
    def op(self, verb, path, refs):
        self.ops.append((verb.upper(), path, list(refs)))

    def _operation_switch(self):
        cases = []
        for verb, path, refs in self.ops:
            cases.append(
                "- conditions:\n"
                "    - verbPath:\n"
                f"        path: {path}\n"
                f"        verb: {verb}\n"
                "  execute:\n" + self.refs(refs, 4))
        return self.policy("operation-switch", "OperationSwitch",
                           "cases:\n" + indent("\n".join(cases), 2) + "\n")

    # -- the standard wrapper around every API --------------------------------
    def finish(self, spec_yaml, cors_rules=None, pre=(), post=()):
        api, w = self.api, self._write
        w(f"{api}-extract-identity.yml", self._meta("ExtractIdentity", f"{api}-extract-identity") + """spec:
  credentialType:
    apiKey:
      clientId:
        httpHeader:
          name: X-IBM-Client-Id
      clientSecret:
        httpHeader:
          name: X-IBM-Client-Secret
""")
        w(f"{api}-authenticate.yml", self._meta("Authenticate", f"{api}-authenticate")
          + "spec:\n  operation:\n    subscription: {}\n")
        w(f"{api}-authorize.yml", self._meta("Authorize", f"{api}-authorize")
          + "spec:\n  operation:\n    subscription: {}\n")
        w(f"{api}-telemetry.yml", self._meta("Telemetry", f"{api}-telemetry") + """spec:
  verbosity:
    - level: detailed
      onSuccessTrimTo: detailed
      inboundLevel: detailed
      outboundLevel: detailed
      operations:
        - method: GET
""")
        w(f"{api}-uri.yml", self._meta("URISchemes", f"{api}-uri")
          + "spec:\n  uriSchemes:\n    - https\n")
        rules = cors_rules or "- action: allow\n  originList:\n    - '*'\n"
        w(f"{api}-cors.yml", self._meta("CORS", f"{api}-cors") + "spec:\n  rules:\n"
          + indent(textwrap.dedent(rules).strip("\n"), 4))
        w(f"{api}-plan.yml", f"""kind: Plan
apiVersion: api.ibm.com/v1
metadata:
  name: {api}-plan
  namespace: {self.ns}
  version: '{VER}'
  tags: []
  description: Default plan for {api}; unlimited quota. Limits live in the assembly.
spec:
  qos:
    withQuota:
      unlimited: {{}}
""")
        w(f"{api}-product.yml", f"""kind: Product
apiVersion: api.ibm.com/v1
metadata:
  name: {api}-product
  namespace: {self.ns}
  version: '{VER}'
  tags: []
  description: {scalar(self.summary)}
spec:
  apis:
    - $ref: {self.ns}:{api}:{VER}
  plans:
    - $ref: {self.ref('plan')}
  extensions:
    portal-config:
      apiVersion: api.ibm.com/v1
      spec:
        visibility:
          view:
            type: public
            orgs: []
            enabled: true
            tags: []
          subscribe:
            type: authenticated
            orgs: []
            enabled: true
            tags: []
""")
        w(f"{api}.yml", f"""kind: API
apiVersion: api.ibm.com/v1
metadata:
  name: {api}
  namespace: {self.ns}
  version: '{VER}'
  tags: []
  type: REST
  description: {scalar(self.summary)}
spec:
  api-spec:
    $path: ./{api}-spec.yml
  policy-sequence:
    - $ref: {self.ref('sequence')}
  uriSchemes:
    $ref: {self.ref('uri')}
  cors:
    $ref: {self.ref('cors')}
""")
        self._operation_switch()
        main = [self.ref("extract-identity"), self.ref("authenticate"),
                self.ref("authorize")]
        main += list(pre) + [self.ref("operation-switch")] + list(post)
        w(f"{api}-sequence.yml", self._meta("FreeFlowPolicySequence", f"{api}-sequence")
          + "spec:\n  main:\n" + "\n".join(f"    - $ref: {r}" for r in main)
          + f"\n  monitoring:\n    $ref: {self.ref('telemetry')}\n")
        w(f"{api}-spec.yml", spec_yaml)
        print(f"{api}: wrote {len(self.written)} files")


def write_registry(projects):
    entries = {}
    for p in projects:
        entries[p.api] = {
            "id": re.sub(r"[^a-z0-9]", "", p.api)[:8] + "uc",
            "description": p.summary,
            "tags": ["nanogw", "usecase"],
            "lastUpdated": 1796200000000,
        }
    with open(os.path.join(ROOT, ".apistudio-projects"), "w") as f:
        json.dump({"projects": entries}, f, indent=2)
        f.write("\n")
