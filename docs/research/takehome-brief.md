# Take-home brief (verbatim) + interview context

Saved from the recruiter email so the source of truth lives in the repo, not just a chat log.

## From Sabrina (founder, Blotato)

- Blotato is her startup — AI social-media automation. She teaches AI for free to a 3M+ audience and
  previously sold an AI startup (speech + NLP).
- Growing fast; hiring **1 dev** to help improve the **APIs and infrastructure**. **Fully remote.**
- Interview process, 3 steps:
  1. Take-home interview question *(this)*
  2. Video-call technical interview
  3. Non-technical / culture-fit interview

She also confirmed, legally, that our code will **not** be used outside the interview process — it remains
our code, fully ours.

## The take-home question (verbatim)

> # Blotato Take Home
>
> You are working on a social media scheduling API that supports multiple social platforms.
>
> Design and partially implement a comment system.
>
> Requirements:
>
> * Retrieve comments for a published post
> * Reply to a comment
> * Support multiple social platforms
> * Expose the functionality through a REST API
>
> Please provide:
>
> * Database schema
> * API design
> * Relevant TypeScript code
> * Explanation of major design decisions
>
> The system currently supports multiple social platforms and is expected to support more in the future.
>
> The requirements intentionally leave some details unspecified. Document any assumptions you make.
>
> This feature already exists in my product. I am not evaluating whether your solution matches my
> implementation; I am evaluating your reasoning and engineering decisions.
>
> You may use AI tools if desired. If you do, briefly describe how you used them.
>
> Reply to this email with the github repo link.

## How this repo answers it

| Required deliverable | Where it will live |
| --- | --- |
| Database schema | `docs/schema.md` + `migrations/` (TASK-3) |
| API design | `docs/api.md` + Fastify routes (TASK-6) |
| Relevant TypeScript code | `src/` — adapters (TASK-4), service (TASK-5), routes (TASK-6) |
| Explanation of major design decisions | `docs/design-decisions.md` (TASK-7) |
| Documented assumptions | `docs/assumptions.md` (TASK-2) |
| AI-usage note | section in `docs/design-decisions.md` (TASK-7) |
