# Agent Learnings Log

> **Switched off.** No entry is added and none is turned into a rule; the existing ones stay as they are.
> `${CLAUDE_PLUGIN_ROOT}/docs/agents-method.md` § Learning Log says what to do instead.

Running log of corrections and validated non-obvious approaches. Read by the `/improve` skill.

This file is the **ARCHIVE** half of the Learning Log. **No NEW entry is authored here** — new entries go
to `ai-docs/learnings/<username>-<branch>.md` ([§ Target file](${CLAUDE_PLUGIN_ROOT}/docs/templates/learnings-entry-format.md#target-file)).
`/improve`'s fold appends merged-branch files here verbatim at EOF.

**Never delete entries.** Only add. Use `/improve` to analyze patterns and escalate to rules.

## Format

```
### YYYY-MM-DD — [category] — [short description]
**What happened:** [quote or paraphrase of the correction/confirmation]
**Rule:** [what should happen instead, or what to keep doing]
**Kind:** correction | validation    (optional; defaults to `correction` when omitted)
**Escalated?** no | AGENTS.md | agents-method | skill:[name] | hook | settings | agent:[name] | rules:[name] | templates:[name] | gate:[script] | doc-convention | code-style | workflow | context.md | claude-tools-hierarchy (comma-separate multiple)
**Superseded by:** [ref] — [one-line reason]    (optional; omitted when not applicable)
```

Categories: `code-style` | `process` | `architecture` | `testing` | `documentation` | `tooling` | `search` | `other`

---

_(no archived entries yet)_
