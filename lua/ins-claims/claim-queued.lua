-- Fallback when the assessor service cannot be reached. The claim has been
-- accepted and checked; assigning an assessor will happen later. Say so with a
-- 202 rather than a 5xx, so the claimant (or the website) does not retry and
-- file the claim twice.
--
-- Reads the reference and triage the earlier policies put on the request.
local req = context:get_message('request')
local resp = context:create_message('response')

resp.status = 202
resp.headers:set('Content-Type', 'application/json')
resp.body:write({
  claimRef = req.headers:get('X-Claim-Ref'),
  status = 'QUEUED',
  triage = req.headers:get('X-Triage'),
  message = 'Your claim has been received. An assessor will be assigned shortly.',
})
console.warn('assessor unavailable, claim %s queued', tostring(req.headers:get('X-Claim-Ref')))
