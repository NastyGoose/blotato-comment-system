# Research — Blotato, the API, and the Senior Fullstack role

Gathered 2026-08-03 for the take-home interview. Sources are listed at the bottom.

## The company / product

Blotato is an AI-first **social media automation** platform: create, schedule, and publish a week of
content across every major network in minutes. Founded and run by **Sabrina** (the person who sent the
take-home), who teaches AI to a 3M+ audience and previously sold an AI startup in speech + NLP. The team
is tiny and growing fast — she is hiring **one** engineer to improve the APIs and infrastructure.

What it does:

- **AI content creation** — writing engine (captions + long-form), AI image and faceless-video
  generation with AI voiceovers (ElevenLabs) and auto-captions, viral-format templates.
- **Cross-platform scheduling** — recurring time slots, timezone-aware queueing, native publishing (no
  third-party re-share tax).
- **Developer surface** — a **native REST API** plus an **MCP server** (integrates with Claude/Cursor),
  and official **n8n** and **Make** nodes.

**Platforms supported (9):** Instagram, TikTok, LinkedIn, Facebook, X/Twitter, Threads, Bluesky,
Pinterest, YouTube. "Support more platforms in the future" is an explicit product direction — which is
exactly the extensibility axis the take-home is testing.

## The public API — conventions to mirror

Making the take-home feel native to Blotato means matching these:

- **Base:** `https://backend.blotato.com/v2` (REST/JSON). Separate MCP endpoint at `mcp.blotato.com/mcp`.
- **Auth:** header `blotato-api-key: <KEY>`; missing/invalid → `401`.
- **Style:** REST, `Content-Type: application/json`, standard verbs.
- **Resource shape:** publishing is `POST /v2/posts` with a **nested `post` object** (`accountId`,
  `content`, `target`) plus top-level scheduling fields (`scheduledTime`, `useNextFreeSlot`).
- **Known endpoints:** `GET /v2/users/me/accounts`, `POST /v2/posts`, `POST /v2/media`.
- **Account model:** a user connects platform accounts; a published post is tied to an `accountId` on a
  specific platform. Our comment feature hangs off exactly that: comments belong to a **published post**,
  which belongs to a **connected account** on a **platform**.

Design implication: reuse the `/v2` prefix, the `blotato-api-key` auth, the nested-resource style, and an
`accountId`-centric model so the comment endpoints read like a natural extension of the existing surface.

## The role (context on what she values)

**Remote Senior Fullstack Software Engineer**, ~\$100k, fully remote (worldwide), full-time.

- **Stack:** Next.js, **Fastify**, **TypeScript**, **Supabase** (Postgres BaaS), Heroku, AWS.
- Application asks candidates to name their favorite AI coding tool → she is AI-tooling-positive; the
  take-home explicitly allows AI use and asks us to describe how we used it.
- She states plainly: she is **not** checking whether our solution matches her real implementation — she
  is evaluating **reasoning and engineering decisions**. So the design-decisions writeup carries as much
  weight as the code.

Design implication: build the take-home on the **same stack she runs** — **Fastify + TypeScript +
Postgres (Supabase-flavored SQL)** — so it reads like something that could drop into her codebase.

## Take-home requirements (verbatim scope)

Design and partially implement a **comment system** for the social-media scheduling API:

1. Retrieve comments for a published post
2. Reply to a comment
3. Support multiple social platforms
4. Expose via a REST API

Deliverables: **database schema**, **API design**, **relevant TypeScript code**, **explanation of major
design decisions**. Requirements intentionally leave gaps — **document assumptions**. Submit as a GitHub
repo link by reply.

## Sources

- [Blotato — Social Media Automation & API](https://www.blotato.com/)
- [API Quickstart | Blotato Help](https://help.blotato.com/api/start)
- [7 Best Social Media Automation Tools in 2026 — Blotato](https://www.blotato.com/blog/social-media-automation-tools)
- [Remote Senior Fullstack Software Engineer — Blotato (RemoteOK)](https://remoteok.com/remote-jobs/remote-senior-fullstack-software-engineer-blotato-1093150)
- [Senior Fullstack Software Engineer — Blotato (Arbeitnow)](https://www.arbeitnow.com/jobs/companies/blotato/remote-senior-fullstack-software-engineer-324777)
