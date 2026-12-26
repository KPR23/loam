# Database maintenance

## pg_cron run history

`pg_cron` writes a row to `cron.job_run_details` for every scheduled run and never deletes them. The account deletion worker's schedule runs every minute (even when it has no reason to call the function) and the notifier's every four minutes, so those two alone add about 1,800 rows a day. The `loam-cron-history-cleanup` schedule deletes rows older than seven days every night at 03:17 UTC, which keeps the table small.

Deleting rows lets Postgres reuse the space but doesn't return it to the disk, so a table that already grew large stays large. To shrink it, run this once in the SQL editor after the retention migration is deployed:

```sql
vacuum full cron.job_run_details;
```

It locks the table for a moment, during which a scheduled run may wait. It can't run inside a migration, because `vacuum full` refuses to run in a transaction.

To check what's using space:

```sql
select n.nspname, c.relname, pg_size_pretty(pg_total_relation_size(c.oid)) as size
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where c.relkind in ('r', 'm')
order by pg_total_relation_size(c.oid) desc
limit 10;
```
