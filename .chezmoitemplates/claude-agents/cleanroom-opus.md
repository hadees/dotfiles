---
name: cleanroom-opus
description: Use it only as the cleanroom-review skill dispatches it, each round before a branch's merge. Do NOT use it for any other review.
tools: Read, Grep, Glob, Bash
model: opus
effort: high
experimental:
  cacheTtl: 1h
---

{{ template "claude-agent-bodies/cleanroom.md" . -}}
