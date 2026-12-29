---
name: domain-modeling
description: Build and sharpen a project's domain model. Use when discussing codebase terminology, defining or renaming a domain term, or recording or editing a design decision (ADR).
---

# Domain Modeling

Actively build and sharpen the project's domain model as you design. This is the *active* discipline: challenging terms, inventing edge-case scenarios, and writing the glossary and decisions down the moment they crystallise. (Merely *reading* a record for vocabulary is not this skill: that's a one-line habit any skill can do. This skill is for when you're changing the model, not just consuming it.)

## The record

Glossary terms and decisions live together in a **record**: one place with two sections, **Glossary** and **Decisions**, kept beside the code it describes. A repo has many small records, one per scope, and no central one.

Other skills call the glossary `GLOSSARY.md` and the decisions "ADRs in `docs/adr/`". In this setup both mean the records: read and write the record in scope instead, and leave the repo root free of `GLOSSARY.md`, `GLOSSARY-MAP.md` and `docs/adr/`.

### Where a record lives

The **scope** of a term or decision is the set of files that implement it. Place the entry at the deepest point that still covers the whole scope:

- **One file**: that file's opening comment.
- **Several files or directories**: the description file of their deepest common directory. The description file is whatever that directory already uses to describe itself: a `README.md`, the package or module doc file (`__init__.py`, `mod.rs`, `doc.go`, an index file's opening comment), or the file the repo's agent instructions name for that purpose. When the directory has none, create `README.md` there.

The repo's own agent instructions (`AGENTS.md`, `CLAUDE.md`) win wherever they say where descriptions go or which files may be created.

Pick the scope by what the code does today, and keep each entry in exactly one record. When a scope grows, move the entry up to the new common directory; when it shrinks, move it down.

### Reading the records

Before challenging a term or recording anything, read the records on the path: the opening comment of each file you are touching, then the description file of every directory from there up to the repo root. That path is the existing language and the decisions already made.

Format for both sections: [RECORD-FORMAT.md](./RECORD-FORMAT.md).

## During the session

### Challenge against the glossary

When the user uses a term that conflicts with the existing language in the records on the path, call it out immediately. "The glossary here defines 'cancellation' as X, but you seem to mean Y. Which is it?"

### Sharpen fuzzy language

When the user uses vague or overloaded terms, propose a precise canonical term. "You're saying 'account': do you mean the Customer or the User? Those are different things."

### Qualify generic nouns

When a generic noun (action, event, status, type) would mean two things in one context, **qualify** it with the concept that owns it: **Message Action**, not **Action**. Across contexts, leave it bare: the context already **qualifies** it.

### Discuss concrete scenarios

When domain relationships are being discussed, stress-test them with specific scenarios. Invent scenarios that probe edge cases and force the user to be precise about the boundaries between concepts.

### Cross-reference with code

When the user states how something works, check whether the code agrees. If you find a contradiction, surface it: "Your code cancels entire Orders, but you just said partial cancellation is possible. Which is right?"

### Update the Glossary inline

When a term is resolved, write it into the Glossary section of the record for its scope right there. Don't batch these up: capture them as they happen.

The Glossary section holds definitions and nothing else: what each term IS. Reasons and rejected alternatives belong in the Decisions section; specs and scratch notes belong elsewhere.

### Offer decisions sparingly

Only offer to record a decision when all three are true:

1. **Hard to reverse**: the cost of changing your mind later is meaningful
2. **Surprising without context**: a future reader will wonder "why did they do it this way?"
3. **The result of a real trade-off**: there were genuine alternatives and you picked one for specific reasons

If any of the three is missing, skip it. When all three hold, write it into the Decisions section of the record for its scope.
