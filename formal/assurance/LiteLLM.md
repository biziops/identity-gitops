# LiteLLM grant verification

Run from this directory on a trusted host after independent issuer and consumer
collection. Pass one private JSON line on stdin. Only a zero exit with
`accepted` qualifies the sample. Running without arguments exercises synthetic
examples only. The verifier checks consistency. The collector must authenticate
both sources and join the same operation before invoking it.

```sh
lean -DwarningAsError=true --run LiteLLM.lean "$(date +%s)" < "$PRIVATE_RECEIPT"
```

Use the field names in `Evidence`. Supply opaque, nonempty references for
`Binding`, never keys, cookies, session tokens, raw prompts or response bodies.

- `authority` is the approved team allocation for this principal. `prior`
  and `current` are its effective grants before and after renewal. Measure
  ceiling and cumulative spend in the same integer microcurrency units in
  one accounting period. A reset or expansion requires a new authorization.
- Obtain active status, owner, start, expiry and versions from the identity
  provider. Times are Unix seconds. Require a strictly newer lease under the
  same durable grant.
- Obtain caller attribution independently from the scoped key, visible model
  IDs from its model list and completion status, actual model, usage token
  count and observation time from its Responses call under that new session.
  A gateway-only response lacks the identity evidence and must fail.

A sample expires after five minutes. It does not prove uninterrupted coverage,
mailbox access or GitHub delivery.
