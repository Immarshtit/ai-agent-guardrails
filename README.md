# ai-agent-guardrails

Deterministic, zero-token guardrails and two procedure skills for repositories that are edited by AI coding agents
(Claude Code, Codex, Gemini/Antigravity, …).

## Contents

| Path | What |
|---|---|
| `scripts/Test-RepoGuard.ps1` | One-pass guard over **git-tracked** files (see checks below). Exit 0 = pass, 1 = fail |
| `scripts/Test-RepoGuard.Tests.ps1` | Offline tests on throw-away synthetic git repos (18 cases) |
| `skills/recover-context/SKILL.md` | Low-cost procedure to repair context after repeated `/compact` (contamination, conflicts, lost user decisions) |
| `skills/ds-adversarial-turn/SKILL.md` | Checkpoint-time adversarial review with a cheap model (DeepSeek via OpenCode Go) before the final review gate |

## Guard checks

1. **`Ps1Utf8Bom`** (FAIL) — PowerShell files containing Korean (Hangul) text must be UTF-8 **with BOM**; Windows PowerShell 5.1
   otherwise reads them in the ANSI code page and breaks strings.
2. **`BulkProcessKill`** (FAIL) — no killing `python` / `node` / `msedgewebview2` by name (`Stop-Process -Name`, `taskkill /IM`,
   `taskkill /FI "IMAGENAME eq …"`, `Get-Process … | Stop-Process`, `pkill`, `killall`). Comments and doc strings are ignored.
3. **`TrackedSecrets`** (FAIL) — secret files tracked by git (`.env`, `.env.*` except `.example/.sample/.template`, `*token*.txt`,
   `credentials*`, `auth.json`, `oauth_creds.json`, `service-account*.json`, `id_rsa*`, `.netrc`, `*.pem/.key/.pfx/.p12/.jks`)
   — matched by name only, never opened — plus plain-text keys inside tracked text (private key headers, Discord webhooks,
   `sk-…`, `AIza…`, `ghp_…`). Add project-specific names with `-ExtraSecretPatterns`.
4. **`WorkaroundSlop`** (WARN; FAIL with `-Strict`) — "temporary workaround / hack: / flaky fix" comments and sleep-based hacks.
5. **`InstructionSize`** (optional) — `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` stay under `-MaxInstructionLines`.
6. **`ExtraCheck`** (optional) — run your own check scripts; a non-zero exit code is a FAIL.

```powershell
pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root>
pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root> -Paths "src/a.ps1,src/b.py" -Strict
pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root> -MaxInstructionLines 80 -ExtraSecretPatterns '(^|/)my-secret\.md$' -Json
```

Requirements: PowerShell 7 (`pwsh`) and `git`. The script also parses under Windows PowerShell 5.1.

## Tests

```powershell
pwsh -NoProfile -File scripts/Test-RepoGuard.Tests.ps1            # uses the system temp folder
pwsh -NoProfile -File scripts/Test-RepoGuard.Tests.ps1 -WorkDir .\.tmp
```

## Skills

The `SKILL.md` files use the common agent-skill format (YAML front matter `name` / `description` + Markdown body) and can be
copied into `~/.claude/skills/<name>/` or your agent host's skills folder. They are written in Korean.

## 한국어 요약

AI 코딩 에이전트가 고치는 저장소를 위한 결정론적(토큰 0) 검사기와 절차 스킬 두 개입니다. `Test-RepoGuard.ps1` 은 git 추적 파일에서 ① 한글 `.ps1` UTF-8 BOM 누락 ② `python`/`node` 이름 일괄 종료 ③ 비밀값 파일·평문 키 ④ 임시 땜질 주석 ⑤ (선택) 지침 파일 줄 수 ⑥ (선택) 추가 검사 스크립트를 한 번에 검사합니다. `recover-context` 는 압축 뒤 컨텍스트 복구, `ds-adversarial-turn` 은 체크포인트마다 싼 모델로 적대적 조기 검수를 돌리는 절차입니다.

## License

MIT — see [LICENSE](LICENSE).
