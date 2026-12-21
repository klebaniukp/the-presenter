# Model and effort

**Model and effort (user rule, 2026-12-21; it overrides every table, skill and agent file that says otherwise).**

- **Versions:** Opus means Opus 5.6 and Sonnet means Sonnet 5.6. Don't use Opus 5.5 or Sonnet 5.5, by full ID or `--model`. The `opus` and `sonnet` aliases resolve to 5.6 from Claude Code 2.1.354.
- **Sonnet** runs at `low`, `medium`, `high` or `xhigh`, never `max`.
- **Haiku** runs only at `low`. Work that would need Haiku at `medium` or above runs on Sonnet at `low`.
- **Opus** runs at `low`, `medium` or `high`, never above.
- Pick by the type of task and its severity: the cheapest model and effort whose checks can still prove the unit.
- Opus agents need no per-unit permission. Every agent's description starts with `[model/effort]`.
- Fable never writes code. Fable's review of Opus's work stays wherever the workflow already has it.
- **Security and vulnerability reviews** run on Opus (5.6), at `high` at most, in a fresh context, also when Opus wrote the code. For vital parts (auth, data isolation, money, personal data, migrations, execution of LLM-proposed actions) the orchestrator may decide to add a Fable security review on top.
