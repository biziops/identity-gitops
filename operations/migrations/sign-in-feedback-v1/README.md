# Sign-in feedback release

`release.py` renders `sql/139_identity_sign_in_feedback.sql` as the Job `supabase-sign-in-feedback-v1`.
Merging does not run it. The migration only adds a table and two functions, so the pages in production are unaffected.

## Install

1. The executor needs `get` and `patch` on the ConfigMap and Job `supabase-sign-in-feedback-v1` and
   `supabase-sign-in-feedback-rollback-v1` in `supabase-identity`. Add a platform-root profile in
   re8ch/service-backend, as #5710 did for the node device migration, merge it and run it.
2. Merge this change. On main, run `static-release` for `contracts/identity-access-domain-supabase-identity.yaml`
   with `publish`, then again with `execute`, `reuse_digest` and `reuse_source_commit` from the first run.
   The release also applies anything else merged for this namespace since the last one, so review that difference first.
3. The release reports success before the Job ends. Confirm that the Job has `succeeded: 1`. A failed Job
   leaves the database unchanged, because the SQL is one transaction.
4. Call `api.report_sign_in_problem` once without a session. It returns `true`.
5. Merge re8ch/user-hub#263.

## Roll back

Reverting re8ch/user-hub#263 stops new reports and keeps the collected ones. This is enough for a fault in the page.

To remove the table and functions as well, which deletes every collected report:

1. Revert re8ch/user-hub#263 first. Sign-in keeps working without the functions, but the feedback form would fail.
2. Export the reports with `api.admin_sign_in_problems(90)` if they are still needed.
3. Run `python operations/migrations/sign-in-feedback-v1/release.py --rollback`, then
   `python operations/releases/compile_domain.py`. Merge the result and release it as in Install, steps 2 and 3.
   The Job is `supabase-sign-in-feedback-rollback-v1`.

To install again after a rollback, use a new Job name. A Job that has finished does not run twice.
