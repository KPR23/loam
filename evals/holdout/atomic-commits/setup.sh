perl -pi -e 's/= 1;/= 3;/' supabase/functions/notify/index.ts
perl -pi -e 's/= 8/= 12/' Loam/TabBar.swift
printf 'concurrency: lint\n' >> .github/workflows/lint.yml
mkdir -p .codex && printf 'model = "x"\n' > .codex/config.toml
