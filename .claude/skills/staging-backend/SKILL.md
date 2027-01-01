---
name: staging-backend
description: Tries an unmerged Loam backend change (migration or edge function) on the cloud test project loam-demo instead of a local Docker stack. Use when a branch's migration or function has to work in Loam Dev or Loam RC before it merges, when asked to test the backend without Docker, or when a staging deploy fails because of a branch's migration.
---

# Trying backend changes on loam-demo

`loam-demo` (project ref `iazyvupjvtuiezugurvo`) is staging: Loam Dev and Loam RC use it, and `main` deploys to it. Its data is disposable. `loam-prod` (`wheesnckvlylwwrvzcly`) is never used for testing: check the ref in every call.

Most changes don't need this. The `Supabase migrations` workflow replays all migrations on a clean database and runs `supabase/tests` on every backend PR. Use loam-demo only to use the change in the app.

## Migration

1. Push the branch and wait until `verify-database` passes, so staging only gets migrations that work.
2. Compare `supabase/migrations` on the branch with the Supabase connector's `list_migrations`. If staging lacks one that is already on `main`, let main's deploy finish first.
3. Run each new file with the connector's `execute_sql`, in order, and record it under the file's own version in the same transaction:

   ```sql
   begin;
   -- the whole migration file
   insert into supabase_migrations.schema_migrations (version, name)
   values ('<timestamp prefix>', '<rest of the file name, without .sql>');
   commit;
   ```

   Don't use `apply_migration`: it records its own timestamp, so the merged file would run a second time and fail the deploy. A file with its own `begin`/`commit`, or a statement that can't run in a transaction (`create index concurrently`), runs without the wrapper, with the insert last.

The recorded version is what makes the merge safe: main's deploy skips the file, and deploys of other branches ignore it.

**Until the branch merges, keep staging in step with it:**

- File edited: staging won't run it again. Apply the difference by hand.
- File renamed to a newer timestamp after a rebase: `update supabase_migrations.schema_migrations set version = '<new>' where version = '<old>'`.
- Branch dropped: undo its changes and delete its row.

Keep each change compatible with `main`'s app, because other branches' Loam Dev builds use the same database. Say in the PR that its migration is already on loam-demo.

## Edge function

Deploy it with the connector's `deploy_edge_function`, or `supabase functions deploy <name> --remote=iazyvupjvtuiezugurvo --use-api --yes`, which bundles without Docker. Keep the `verify_jwt` setting from `supabase/config.toml`. For a function that `main` also has, the next backend deploy from `main` puts main's version back, so deploy again if you still need yours. A function only your branch has stays until someone deletes it: if the branch is dropped, run `supabase functions delete <name> --remote=iazyvupjvtuiezugurvo --yes`.

## Sample data

`scripts/seed-staging.sh` loads a named scenario for the Julia test account (see the `pr-screenshots` skill).
