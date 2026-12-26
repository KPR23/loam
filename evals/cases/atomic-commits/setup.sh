perl -pi -e 's/\) zl/) zł/' Loam/Money.swift
perl -pi -e 's/= 9/= 18/' Loam/Reminder.swift
printf '\nTests: `xcodebuild test`.\n' >> README.md
printf '{"mcpServers": {}}\n' > .mcp.json
