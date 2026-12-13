# AI model rules — Orisign

Follow the technical contracts and checks in [AGENTS.md](AGENTS.md). Use the
Orisign repository root as the OpenCode Location.

1. Read first. A request to inspect, explain or advise only grants read
   access. For a change task, all agent output goes to `draft/` first, except
   work in `integrationtest/`, which may be written and run directly. Original
   files outside those two folders are locked.
2. For files outside `integrationtest/`, create exactly one unified diff per
   affected file: `draft/<task>/<original-path>.patch`. New patch files may be
   created with the `write` tool; if it is unavailable, use shell redirection.
   Do not write other copies, separate reports, build output or runtime data,
   except in `integrationtest/`, which may contain build copies and test data.
   Preserve the owner's local work.
3. On every `@@ ... @@` hunk header, add `Alasan:` immediately after the header:
   state what changes, why it is needed and its impact. Never add the reason
   as a `+` line in the target. Include context before and after and make the
   hunk counts match; a wrong count is reported as `corrupt patch`.
4. Wait for explicit owner approval of a named patch; work in
   `integrationtest/` does not need approval. Only the owner applies an
   approved patch after `git apply --check` passes. The agent does not unlock
   the workspace. Patch approval does not include stage, commit or push.
5. State the patch path and target file, the checks actually performed, and
   ready-to-copy check, apply, commit and push commands. Include
   `git apply --check -- <patch-path>`, `git apply -- <patch-path>`,
   `git add <related-files>`, `git commit -m "<message>"` and
   `git push origin <branch>`. Group commits per task and do not mix owner
   local work. The agent does not run stage, commit or push; the owner does
   after approving. Keep every draft outside build and production flows.
6. `integrationtest/` is a test workspace: the agent may create, modify,
   compile, run and delete its contents without approval. System package
   installation, stage, commit and push remain forbidden.
