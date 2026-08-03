---
paths:
  - "**/*.md"
---

# Markdown line length

All Markdown files in this repo (CLAUDE.md, `.claude/rules/*.md`, `docs/**/*.md`,
`roadmap/**/*.md`, `README.md`) wrap prose at **120 characters per line** maximum.

- Wrap at word boundaries; align continuation lines under the list/bullet content.
- **Do not** wrap inside fenced code blocks (```), JSON samples, or Markdown tables —
  reformatting those breaks rendering. Lines there may exceed 120.
- This applies to Markdown only. Code (`.ts`/`.tsx`) is formatted by Biome at
  `lineWidth: 80` (see `biome.json`) — do not apply the 120 limit to code files.
