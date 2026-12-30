# Working on Flightdeck

- Keep the launcher native and dependency-free. The product name lives in Sources/Search.swift.
- Keep search on-device. Only an explicit Ask Finn action may start Hermes. Never bypass approvals or log prompts, tool payloads, answers, or credentials.
- Use an injected backend and repo-local fixtures. Tests must stay offscreen, leave shortcuts and running apps alone, and never call real Finn.
- Run `bash scripts/test.sh` and `bash scripts/build.sh`. Keep output in .build/ and dist/. Do not install or publish without authorization.
