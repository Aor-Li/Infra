# Record Format

A record has two sections, in this order: **Glossary**, then **Decisions**. Write only the section you have something for; add the other when its first entry arrives. Write in the language the surrounding file already uses, section titles included.

## In a description file (Markdown)

```md
## Glossary

**Order**:
{A one or two sentence description of the term}
_Avoid_: Purchase, transaction

**Invoice**:
A request for payment for an **Order**, sent to its **Customer** after delivery.
_Avoid_: Bill, payment request

## Decisions

### {Short title of the decision}

{1-3 sentences: what's the context, what did we decide, and why.}
```

Add the two sections to the description file that is already there, after its own description of the directory. A `README.md` created for the record opens with one or two sentences saying what the directory is, then the sections.

## In a file's opening comment

The same two sections, in the file's comment syntax, below whatever the comment already says about the file:

```
# Glossary
#   Order     A customer's request for goods. Avoid: Purchase, transaction.
#   Invoice   A request for payment for an Order, sent to its Customer after delivery.
#
# Decisions
#   Event-sourced write model: we need the full history for audit, and a projection
#   is cheap to rebuild. Rejected: CRUD with an audit table, which lost ordering.
```

## Glossary rules

- **Be opinionated.** When multiple words exist for the same concept, pick the best one and list the others under `_Avoid_`.
- **Keep definitions tight.** One or two sentences max. Define what it IS, not what it does.
- **Bold other glossary terms inside a definition** (Markdown records). When a definition mentions another term, write it as `**Order**`, and let the sentence around it say how the two relate.
- **Only include terms specific to this project's context.** General programming concepts (timeouts, error types, utility patterns) don't belong even if the project uses them extensively. Before adding a term, ask: is this a concept unique to this context, or a general programming concept? Only the former belongs.
- **Group terms under subheadings** when natural clusters emerge. If all terms belong to a single cohesive area, a flat list is fine.
- **One definition per term.** A term defined in a record higher on the path is used as-is below it; a lower record adds a term only when the concept exists only there.

## Decision rules

A decision can be a single paragraph. The value is in recording *that* a decision was made and *why*, not in filling out sections. Decisions carry a title, not a number.

Only include these when they add genuine value. Most decisions won't need them.

- **Rejected** (considered options): only when the rejected alternatives are worth remembering
- **Consequences**: only when non-obvious downstream effects need to be called out

### When a decision changes

The code says _what_ the app does, and stays the source of truth for it. A decision adds _why_. When the code moves on, rewrite the entry in place for the new decision and keep the old approach as one Rejected line ("we did this, and dropped it, because..."). Git keeps the old text. Also delete any entry that fails the bar below, and move an entry whose scope has changed.

### When to offer a decision

All three of these must be true:

1. **Hard to reverse**: the cost of changing your mind later is meaningful
2. **Surprising without context**: a future reader will look at the code and wonder "why on earth did they do it this way?"
3. **The result of a real trade-off**: there were genuine alternatives and you picked one for specific reasons

If a decision is easy to reverse, skip it: you'll just reverse it. If it's not surprising, nobody will wonder why. If there was no real alternative, there's nothing to record beyond "we did the obvious thing."

### What qualifies

- **Architectural shape.** "We're using a monorepo." "The write model is event-sourced, the read model is projected into Postgres."
- **Integration patterns between contexts.** "Ordering and Billing communicate via domain events, not synchronous HTTP."
- **Technology choices that carry lock-in.** Database, message bus, auth provider, deployment target. Not every library: just the ones that would take a quarter to swap out.
- **Boundary and scope decisions.** "Customer data is owned by the Customer context; other contexts reference it by ID only." The explicit no-s are as valuable as the yes-s.
- **Deliberate deviations from the obvious path.** "We're using manual SQL instead of an ORM because X." Anything where a reasonable reader would assume the opposite. These stop the next engineer from "fixing" something that was deliberate.
- **Constraints not visible in the code.** "We can't use AWS because of compliance requirements." "Response times must be under 200ms because of the partner API contract."
- **Rejected alternatives when the rejection is non-obvious.** If you considered GraphQL and picked REST for subtle reasons, record it; otherwise someone will suggest GraphQL again in six months.
