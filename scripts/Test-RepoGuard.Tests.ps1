# Test-RepoGuard.Tests.ps1 — offline unit tests for Test-RepoGuard.ps1 using synthetic git repositories.
# Never touches a real repository: creates a throw-away git repo under -WorkDir (default: system temp folder) and deletes it.
param(
    [string]$GuardScript = (Join-Path $PSScriptRoot 'Test-RepoGuard.ps1'),
    [string]$WorkDir = [IO.Path]::GetTempPath()
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$tmp = Join-Path $WorkDir ("repo-guard-test-" +[guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

$passed = 0
$failed = 0

function Assert-Case {
    param([string]$Name, [bool]$Condition, [string]$Detail)
    if ($Condition) {
        $script:passed++
        Write-Output "  PASS: $Name"
    } else {
        $script:failed++
        Write-Output "  FAIL: $Name — $Detail"
    }
}

function Run-Guard {
    param([string]$Repo, [switch]$StrictMode, [string]$PathsArg = '', [string[]]$Extra = @())
    $argsList = @('-NoProfile', '-File', $GuardScript, '-Root', $Repo, '-Json')
    if ($StrictMode) { $argsList += '-Strict' }
    if ($PathsArg) { $argsList += @('-Paths', $PathsArg) }
    if ($Extra.Count) { $argsList += $Extra }
    $raw = (& pwsh @argsList 2>$null | Out-String).Trim()
    $rc = $LASTEXITCODE
    $obj = $null
    try { $obj = $raw | ConvertFrom-Json } catch {}
    return [pscustomobject]@{ rc = $rc; raw = $raw; json = $obj }
}

function Write-Utf8File {
    param([string]$Path, [string]$Content, [bool]$Bom)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($Bom))
}

try {
    & git -C $tmp init -q
    & git -C $tmp config user.email "test@example.com"
    & git -C $tmp config user.name "test"

    # Case 1: 정상 저장소 (BOM 포함 한글 .ps1, PS 블록 주석·인라인 주석 내 금지 예시, Python 삼중 따옴표, .env.example)
    $okPs1 = "<#`n.EXAMPLE`nStop-Process -Name python`n#>`n# 정상 한글 스크립트`nStop-Process -Id 12345 # -Name python 금지`n"
    Write-Utf8File (Join-Path $tmp 'ok.ps1') $okPs1 $true
    Write-Utf8File (Join-Path $tmp 'doc.py') "PROMPT = `"`"`"`n예시: Stop-Process -Name python`n`"`"`"`nprint('한글')`n" $false
    Write-Utf8File (Join-Path $tmp '.env.example') "API_KEY=replace-me`n" $false
    & git -C $tmp add -A 2>$null
    $r1 = Run-Guard $tmp
    Assert-Case '1. 정상 파일·PS블록주석·인라인주석·Py문서·.env.example 통과 (오탐 0)' ($r1.rc -eq 0 -and $r1.json.failCount -eq 0 -and $r1.json.warnCount -eq 0) $r1.raw

    # Case 2: BOM 누락 한글 .ps1 탐지
    Write-Utf8File (Join-Path $tmp 'no-bom.ps1') "# 한글 BOM 누락`nWrite-Output '안녕'`n" $false
    & git -C $tmp add no-bom.ps1 2>$null
    $r2 = Run-Guard $tmp
    $hasBomFail = @($r2.json.findings | Where-Object { $_.check -eq 'Ps1Utf8Bom' -and $_.file -eq 'no-bom.ps1' }).Count -eq 1
    Assert-Case '2. 한글 .ps1 UTF-8 BOM 누락 탐지' ($r2.rc -eq 1 -and $hasBomFail) $r2.raw
    & git -C $tmp rm -q -f no-bom.ps1 2>$null

    # Case 3: P1-1 회귀 — 한글 파일명(core.quotePath=true 기본값에서도 누락 없이 탐지)
    Write-Utf8File (Join-Path $tmp '한글배치.bat') "taskkill /F /IM python.exe`n" $false
    & git -C $tmp add '한글배치.bat' 2>$null
    $r3 = Run-Guard $tmp
    $hasKorKill = @($r3.json.findings | Where-Object { $_.check -eq 'BulkProcessKill' -and $_.file -eq '한글배치.bat' }).Count -eq 1
    Assert-Case '3. P1-1 회귀: 한글 파일명 누락 없이 BulkProcessKill 탐지' ($r3.rc -eq 1 -and $hasKorKill) $r3.raw
    & git -C $tmp rm -q -f '한글배치.bat' 2>$null

    # Case 4: P2-1 회귀 — 다양한 이름 일괄 종료 변형 탐지 (Stop-Process, spps -ProcessName, taskkill /FI, Get-Process 파이프)
    $badKills = "Stop-Process -Name python -Force`nspps -ProcessName msedgewebview2`ntaskkill /FI `"IMAGENAME eq node.exe`"`nGet-Process python | Stop-Process`n"
    Write-Utf8File (Join-Path $tmp 'bad-kill.ps1') $badKills $true
    & git -C $tmp add bad-kill.ps1 2>$null
    $r4 = Run-Guard $tmp
    $killCount = @($r4.json.findings | Where-Object { $_.check -eq 'BulkProcessKill' }).Count
    Assert-Case '4. P2-1 회귀: 이름 일괄 종료 변형 4건 모두 탐지' ($r4.rc -eq 1 -and $killCount -eq 4) $r4.raw
    & git -C $tmp rm -q -f bad-kill.ps1 2>$null

    # Case 5: P1-2 회귀 — -Paths '.env' 및 './ok.ps1' 점 파일 보존
    Write-Utf8File (Join-Path $tmp 'token.txt') "placeholder" $false
    Write-Utf8File (Join-Path $tmp '.env') "FOO=bar" $false
    & git -C $tmp add token.txt .env 2>$null
    $r5a = Run-Guard $tmp
    $r5b = Run-Guard $tmp -PathsArg '.env'
    $r5c = Run-Guard $tmp -PathsArg './ok.ps1'
    $secNameCount = @($r5a.json.findings | Where-Object { $_.check -eq 'TrackedSecrets' }).Count
    Assert-Case '5a. 금지 비밀값 파일명(token.txt, .env) 2건 탐지' ($r5a.rc -eq 1 -and $secNameCount -eq 2) $r5a.raw
    Assert-Case '5b. P1-2 회귀: -Paths .env 점 파일 누락 없이 탐지' ($r5b.rc -eq 1 -and $r5b.json.checkedFiles -eq 1 -and $r5b.json.failCount -eq 1) $r5b.raw
    Assert-Case '5c. P1-2 회귀: -Paths ./ok.ps1 접두사만 제거해 통과' ($r5c.rc -eq 0 -and $r5c.json.checkedFiles -eq 1) $r5c.raw
    & git -C $tmp rm -q -f token.txt .env 2>$null

    # Case 6: TrackedSecrets — 평문 키 패턴 (synthetic dummy key)
    $dummyKey = 'sk-' + ('A' * 32)
    $dummyPriv = '-----BEGIN ' + 'RSA PRIVATE KEY-----'
    Write-Utf8File (Join-Path $tmp 'leak.py') "K = '$dummyKey'`nP = '$dummyPriv'`n" $false
    & git -C $tmp add leak.py 2>$null
    $r6 = Run-Guard $tmp
    $secValCount = @($r6.json.findings | Where-Object { $_.check -eq 'TrackedSecrets' }).Count
    Assert-Case '6. 평문 키·개인키 헤더 패턴 2건 탐지' ($r6.rc -eq 1 -and $secValCount -eq 2) $r6.raw
    & git -C $tmp rm -q -f leak.py 2>$null

    # Case 7: WorkaroundSlop — 기본은 WARN(exit 0), -Strict 는 FAIL(exit 1), 정확한 개수 2건
    Write-Utf8File (Join-Path $tmp 'slop.ps1') "# 임시 우회: 타이밍 문제`nStart-Sleep -Seconds 2 # flaky`n" $true
    & git -C $tmp add slop.ps1 2>$null
    $r7a = Run-Guard $tmp
    $r7b = Run-Guard $tmp -StrictMode
    Assert-Case '7a. 임시 땜질 경고 — 기본 모드 WARN 2건 & exit 0' ($r7a.rc -eq 0 -and $r7a.json.warnCount -eq 2) $r7a.raw
    Assert-Case '7b. 임시 땜질 경고 — -Strict 모드 exit 1' ($r7b.rc -eq 1 -and $r7b.json.warnCount -eq 2) $r7b.raw
    & git -C $tmp rm -q -f slop.ps1 2>$null

    # Case 8: P1-2/P2-2 회귀 — 추적 목록에 없는 -Paths 지정 시 PathNotTracked WARN 발생
    $r8 = Run-Guard $tmp -PathsArg 'does-not-exist.ps1'
    $hasMissingPathWarn = @($r8.json.findings | Where-Object { $_.check -eq 'PathNotTracked' }).Count -eq 1
    Assert-Case '8. 미추적 -Paths 지정 시 PathNotTracked WARN 발생' ($r8.rc -eq 0 -and $hasMissingPathWarn) $r8.raw

    # Case 9: 일반 비밀값 파일명 (id_rsa, credentials.json, *.pem) + -ExtraSecretPatterns
    Write-Utf8File (Join-Path $tmp 'id_rsa') "placeholder" $false
    Write-Utf8File (Join-Path $tmp 'config/credentials.json') "{}" $false
    Write-Utf8File (Join-Path $tmp 'certs/server.pem') "placeholder" $false
    Write-Utf8File (Join-Path $tmp 'private-notes.md') "placeholder" $false
    & git -C $tmp add -A 2>$null
    $r9a = Run-Guard $tmp
    $r9b = Run-Guard $tmp -Extra @('-ExtraSecretPatterns', '(^|/)private-notes\.md$')
    $n9a = @($r9a.json.findings | Where-Object { $_.check -eq 'TrackedSecrets' }).Count
    $n9b = @($r9b.json.findings | Where-Object { $_.check -eq 'TrackedSecrets' }).Count
    Assert-Case '9a. 일반 비밀값 파일명(id_rsa, credentials.json, *.pem) 3건 탐지' ($r9a.rc -eq 1 -and $n9a -eq 3) $r9a.raw
    Assert-Case '9b. -ExtraSecretPatterns 로 프로젝트 전용 비밀 파일 추가 탐지' ($r9b.rc -eq 1 -and $n9b -eq 4) $r9b.raw
    & git -C $tmp rm -q -f id_rsa config/credentials.json certs/server.pem private-notes.md 2>$null

    foreach ($name in 'credentials-prod.json', 'id_rsa_backup', '.env-prod.json', '.env_local',
                      'credentials2.json', 'aws-credentials.json', 'id_rsa2', '.env-', '.env_') {
        Write-Utf8File (Join-Path $tmp $name) "placeholder" $false
        & git -C $tmp add -- $name
        $result = Run-Guard $tmp -PathsArg $name
        $hits = @($result.json.findings | Where-Object { $_.check -eq 'TrackedSecrets' })
        Assert-Case "9c. Block $name" ($result.rc -eq 1 -and $hits.Count -eq 1) $result.raw
        & git -C $tmp rm -q -f -- $name
    }

    Write-Utf8File (Join-Path $tmp 'aws.txt') ('AKIA' + ('X' * 16)) $false
    & git -C $tmp add -- aws.txt
    $aws = Run-Guard $tmp -PathsArg 'aws.txt'
    Assert-Case '9d. AWS access key' ($aws.rc -eq 1 -and $aws.raw -match 'AwsAccessKey') $aws.raw
    & git -C $tmp rm -q -f -- aws.txt

    # Case 10: 지침 파일 줄 수 상한 (-MaxInstructionLines) — 기본은 꺼짐
    Write-Utf8File (Join-Path $tmp 'AGENTS.md') ((1..12 | ForEach-Object { "- rule $_" }) -join "`n") $false
    & git -C $tmp add AGENTS.md 2>$null
    $r10a = Run-Guard $tmp
    $r10b = Run-Guard $tmp -Extra @('-MaxInstructionLines', '10')
    $r10c = Run-Guard $tmp -Extra @('-MaxInstructionLines', '20')
    $hasSize = @($r10b.json.findings | Where-Object { $_.check -eq 'InstructionSize' -and $_.file -eq 'AGENTS.md' }).Count -eq 1
    Assert-Case '10a. 지침 크기 검사 기본 꺼짐' ($r10a.rc -eq 0) $r10a.raw
    Assert-Case '10b. 12줄 > 10줄 상한 FAIL' ($r10b.rc -eq 1 -and $hasSize) $r10b.raw
    Assert-Case '10c. 12줄 <= 20줄 상한 통과' ($r10c.rc -eq 0) $r10c.raw

    # Case 11: -ExtraCheck — 실패하는 추가 검사 스크립트는 FAIL, 통과하면 통과
    Write-Utf8File (Join-Path $tmp 'checks/fail.ps1') "Write-Output 'private-marker'`nexit 3`n" $false
    Write-Utf8File (Join-Path $tmp 'checks/pass.ps1') "exit 0`n" $false
    $r11a = Run-Guard $tmp -Extra @('-ExtraCheck', 'checks/fail.ps1')
    $r11b = Run-Guard $tmp -Extra @('-ExtraCheck', 'checks/pass.ps1')
    $hasExtra = @($r11a.json.findings | Where-Object { $_.check -eq 'ExtraCheck' }).Count -eq 1
    Assert-Case '11a. -ExtraCheck 실패 스크립트 FAIL' ($r11a.rc -eq 1 -and $hasExtra) $r11a.raw
    Assert-Case '11c. ExtraCheck output redacted' ($r11a.raw -notmatch 'private-marker' -and $r11a.raw -match 'exit 3\): fail\.ps1') $r11a.raw
    Assert-Case '11b. -ExtraCheck 통과 스크립트 통과' ($r11b.rc -eq 0) $r11b.raw
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output ("`n결과: PASS={0}, FAIL={1}" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
