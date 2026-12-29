# AGENTS.md

`CLAUDE.md` is a symlink to this file.

1. **The main agent plans.** It reads the code, resolves open questions with the user and writes a concrete plan. It doesn't write code, but it makes every other change itself: `README.md`, agent instructions and CI workflows.
2. **It hands the plan off to the subagent that owns the code**, only when code has to change. The subagent implements it using TDD: a failing test first, then the code that makes it pass.
   - `implementer`: `lib/`, `test/` and the root tooling (`Rakefile`, `Gemfile`, `ruby_langfuse.gemspec`).
3. **The main agent reviews** the diff, runs `bundle exec rake`, and owns commits and pushes.
