# UID and optional contact email

The subject identifier is the GoTrue user UUID. The profile and personal organization use this UUID. Neither an email address nor a tenant reference can substitute for it. Never insert a credential row or assign a placeholder address to provision a subject.

## Start without an email

An installation with phone signup and a working SMS provider can accept a phone-only signup. Use the configured public GoTrue base over HTTPS.

1. Send `POST /signup` with the user's own phone and password. Keep the returned user ID for comparison. The pending registration alone grants no session.
2. Use `POST /verify` with type `sms`, the same phone and the user-supplied challenge code. Check the authenticated `GET /user` returns the expected UUID and a confirmed phone. Never log codes, passwords or session material.
3. Use the authenticated profile and active organization APIs. A phone challenge does not verify an email or grant an organization role.

The pinned [GoTrue admin create handler](https://github.com/supabase/auth/blob/v2.196.0/internal/api/admin.go#L404) requires an email or a phone. Anonymous accounts are disabled in the installation profile. There is no credential-free UID creation operation here. The administrative email-only API and phone self-registration are separate flows.

## Save an optional unverified address

Use a current bearer session with the [identity RPC API](../api/identity/identity-organization.yaml). POST `{"p_email":"contact@example.invalid"}` to `/rpc/set_my_unverified_email` and read it with POST `{}` to `/rpc/my_unverified_email`. Use `{"p_email":null}` to clear it. The private value persists on the existing profile until changed or cleared. The response always reports `verified: false`. No message is sent, no address is reserved, and neither the current login nor recovery address changes. Do not route notifications or authentication to this field. It is independent of pending challenges and verified contacts.

The [migration](../sql/100_identity_optional_email.sql) requires the session guard from migration 049. Run the [contact regression](../sql/tests/035_identity_contact.sql) only in an isolated test database after installing the new RPCs.

## Verify an address separately

Use the same authenticated subject throughout. Complete any required MFA step first.

1. Send `POST /rpc/begin_contact_verification` to the [identity RPC API](../api/identity/identity-organization.yaml) with `p_email`. This records a pending contact for one day. It neither reserves the address nor sends a message. An already verified address belonging to someone else must be rejected.
2. Send `PUT /user` to GoTrue with the same email. The signed email-change hook checks this user's pending recipient and expiry. If delivery fails, treat the contact as pending.
3. Complete the provider's email-change challenges with the recipient's proof. Verify the original UUID and confirmed email using `GET /user`, then verify the contact and timestamp using `POST /rpc/my_profile`. Pending or expired requests never count as a verified binding.

The [profile migration](../sql/031_identity_profile_devices.sql) enforces unique verified contacts. The [hook authority](../sql/035_identity_email_hook_authority.sql) checks verified contacts for login links and recovery. The [transactional regression](../sql/tests/035_identity_contact.sql) exercises the pending state in a disposable database. It does not test delivery, provider login or a live account.
