---
name: cleanroom-gpt
description: Use it only as the cleanroom-review skill dispatches it, each round before a branch's merge, once the GPT route check passes. Do NOT use it for any other review.
tools: Read, Grep, Glob, Bash
model: gpt-6-astra
effort: high
experimental:
  cacheTtl: 1h
---

{{ template "claude-agent-bodies/cleanroom.md" . -}}
