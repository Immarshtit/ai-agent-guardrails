# Test-RepoGuard.ps1 — deterministic, zero-token repository guard for AI-agent-edited repos.
# Checks git-tracked files in one pass:
#   1. Non-ASCII (Korean) PowerShell files must have a UTF-8 BOM (Windows PowerShell 5.1 reads BOM-less files as the ANSI code page)
#   2. No bulk "kill by process name" for python/node/msedgewebview2 (kill by PID / command line / port instead)
#   3. No tracked secret files (.env, *.pem, *credentials*, auth.json, ...) and no plain-text keys in tracked text
#   4. Warn on "temporary workaround" comments and sleep-based hacks
#   5. (optional) Agent instruction files (CLAUDE.md, AGENTS.md, GEMINI.md) stay under -MaxInstructionLines
#   + (optional) any extra check scripts you pass with -ExtraCheck (non-zero exit = FAIL)
# Usage:
#   pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root>
#   pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root> -Paths "src/a.ps1,src/b.py" -Strict
#   pwsh -NoProfile -File scripts/Test-RepoGuard.ps1 -Root <repo-root> -MaxInstructionLines 80 -Strict -Json
param(
    [string]$Root = (Get-Location).Path,
    [string[]]$Paths = @(),
    # Extra secret file-name regexes (matched against the repo-relative path with '/' separators)
    [string[]]$ExtraSecretPatterns = @(),
    # Instruction-file size check (0 = off)
    [int]$MaxInstructionLines = 0,
    [string[]]$InstructionFiles = @('CLAUDE.md', 'AGENTS.md', 'GEMINI.md'),
    [switch]$SkipInstructionSize,
    # Extra check scripts (run with the current PowerShell; non-zero exit code = FAIL)
    [string[]]$ExtraCheck = @(),
    [switch]$Strict,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

if (-not (Test-Path -LiteralPath $Root)) {
    throw "Root 경로를 찾을 수 없습니다: $Root"
}

$rootFull = (Resolve-Path -LiteralPath $Root).Path.TrimEnd('\', '/')
$findings = New-Object System.Collections.Generic.List[object]

function Add-Finding {
    param(
        [string]$Check,
        [ValidateSet('FAIL', 'WARN')][string]$Severity,
        [string]$File,
        [int]$Line,
        [string]$Message,
        [string]$Fix
    )
    $findings.Add([pscustomobject]@{
        check    = $Check
        severity = $Severity
        file     = $File
        line     = $Line
        message  = $Message
        fix      = $Fix
    })
}

# 0. git 추적 파일 목록 수집 (P1-1: core.quotePath=false 로 한글 파일명 8진수 이스케이프 방지)
$gitOut = & git -C $rootFull -c core.quotePath=false ls-files 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "git ls-files 실패 ($rootFull): $($gitOut -join ' ')"
}
$trackedFiles = @($gitOut | Where-Object { $_ -and $_.Trim() -ne '' } | ForEach-Object { $_.Trim() })

if ($Paths.Count -gt 0) {
    $trackedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($tf in $trackedFiles) { [void]$trackedSet.Add($tf.Replace('\', '/')) }

    $normWanted = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $Paths) {
        foreach ($part in ($p -split ',')) {
            # P1-2: TrimStart('./') 대신 정확한 './' 접두사만 제거 ('.env' 같은 점 파일 보존)
            $clean = $part.Trim().Replace('\', '/')
            while ($clean.StartsWith('./')) { $clean = $clean.Substring(2) }
            if (-not $clean) { continue }
            [void]$normWanted.Add($clean)
            if (-not $trackedSet.Contains($clean)) {
                Add-Finding -Check 'PathNotTracked' -Severity 'WARN' -File $clean -Line 0 `
                    -Message '지정한 -Paths 항목이 git 추적 목록에 없어 검사에서 제외됨' `
                    -Fix '경로 철자를 확인하거나 추적 대상이면 git add 후 다시 검사하세요.'
            }
        }
    }
    $trackedFiles = @($trackedFiles | Where-Object { $normWanted.Contains($_.Replace('\', '/')) })
}

$codeExts = @('.ps1', '.py', '.mjs', '.js', '.rs', '.bat', '.cmd')
# This guard and its tests contain the forbidden patterns on purpose — skip their bodies.
$selfFull = @($PSCommandPath, (Join-Path $PSScriptRoot 'Test-RepoGuard.Tests.ps1')) | ForEach-Object { [IO.Path]::GetFullPath($_) }
$maxScanBytes = 2MB

$secretFilePatterns = @(
    '(^|/)[^/]*token[^/]*\.txt$',
    '(^|/)[^/]*credentials?[^/]*$',
    '(^|/)auth\.json$',
    '(^|/)oauth_creds\.json$',
    '(^|/)google_accounts\.json$',
    '(^|/)service[-_]account[^/]*\.json$',
    '(^|/)\.env(?!(?:\.(?:example|sample|template))$)[^/]*$',
    '(^|/)id_(?:rsa|dsa|ecdsa|ed25519)[^/]*$',
    '(^|/)\.(netrc|pgpass|pypirc)$',
    '\.(pem|key|pfx|p12|jks|keystore)$'
) + $ExtraSecretPatterns

$secretContentRules = @(
    @{ Name = 'AwsAccessKey';       Pattern = '\bAKIA[0-9A-Z]{16}\b' }
    @{ Name = 'PrivateKey';         Pattern = '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----' }
    @{ Name = 'DiscordWebhook';     Pattern = 'https://discord(?:app)?\.com/api/webhooks/\d{10,}/[A-Za-z0-9_-]{20,}' }
    @{ Name = 'OpenAIAnthropicKey'; Pattern = '\bsk-(?:proj-|ant-)?[A-Za-z0-9_-]{24,}\b' }
    @{ Name = 'GoogleApiKey';       Pattern = '\bAIza[0-9A-Za-z_-]{35}\b' }
    @{ Name = 'GitHubToken';        Pattern = '\bgh[pousr]_[A-Za-z0-9]{30,}\b' }
)

# P2-1: Stop-Process/spps/kill + -Name/-ProcessName/-n, taskkill /IM 및 /FI IMAGENAME eq, Get-Process 파이프, pkill/killall
$bulkKillRules = @(
    '(?i)\b(Stop-Process|spps|kill)\b[^\r\n]*-(Name|ProcessName|n)\b[^\r\n]*\b(pythonw?|node|msedgewebview2)\b',
    '(?i)\bGet-Process\b[^\r\n]*\b(pythonw?|node|msedgewebview2)\b[^\r\n]*\|\s*(Stop-Process|spps|kill|%|ForEach-Object)\b',
    '(?i)\btaskkill\b[^\r\n]*/im\s+["'']?(pythonw?|node|msedgewebview2)(\.exe)?["'']?',
    '(?i)\btaskkill\b[^\r\n]*/fi\s+["'']?imagename\s+eq\s+(pythonw?|node|msedgewebview2)(\.exe)?["'']?',
    '(?i)\b(pkill|killall)\b[^\r\n]*\b(python3?|node)\b'
)

$workaroundPattern = '(?i)(임시\s*(우회|땜질|해결|패치)|(?:hack|workaround)\s*:|flaky\s*fix)'
$sleepHackPattern  = '(?i)\b(Start-Sleep|setTimeout|time\.sleep|thread::sleep|Thread::Sleep|timeout\s+/t)\b[^\r\n]*(임시|hack|workaround|flaky)'

$checkedCount = 0

foreach ($rel in $trackedFiles) {
    $relNorm = $rel.Replace('\', '/')
    $fullPath = Join-Path $rootFull ($relNorm.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        Add-Finding -Check 'TrackedMissing' -Severity 'WARN' -File $relNorm -Line 0 `
            -Message 'git 추적 목록에 있으나 디스크에 파일이 없음 (삭제 스테이징 등 확인 필요)' `
            -Fix 'git status 로 삭제 상태를 확인하세요.'
        continue
    }
    $checkedCount++

    # Check 3a: 금지 비밀값 파일명 추적 여부 (파일을 열지 않고 이름만으로 차단)
    $isSecretName = $false
    foreach ($sp in $secretFilePatterns) {
        if ($relNorm -imatch $sp) {
            Add-Finding -Check 'TrackedSecrets' -Severity 'FAIL' -File $relNorm -Line 0 `
                -Message "비밀값 파일 패턴이 git 추적 대상에 포함됨 ($sp)" `
                -Fix "이미 커밋됐다면 키/토큰 교체(회전) 먼저 진행하고 git -C `"$rootFull`" rm --cached `"$relNorm`" 후 .gitignore 제외 확인"
            $isSecretName = $true
            break
        }
    }
    if ($isSecretName) { continue }

    $fileLen = (Get-Item -LiteralPath $fullPath).Length
    if ($fileLen -gt $maxScanBytes) {
        Add-Finding -Check 'LargeTrackedFile' -Severity 'WARN' -File $relNorm -Line 0 `
            -Message ("추적 파일 크기 초과({0:N1} MB > 2 MB)로 본문 스캔 생략" -f ($fileLen / 1MB)) `
            -Fix '대용량 파일이 의도한 추적 대상인지 확인하세요.'
        continue
    }

    $ext = [IO.Path]::GetExtension($relNorm).ToLowerInvariant()
    $bytes = [IO.File]::ReadAllBytes($fullPath)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)

    # 바이너리 추정 파일(NUL 바이트 포함)은 본문 스캔 제외
    $isBinary = $false
    $scanLen = [Math]::Min($bytes.Length, 4096)
    for ($bi = 0; $bi -lt $scanLen; $bi++) {
        if ($bytes[$bi] -eq 0) { $isBinary = $true; break }
    }
    if ($isBinary) { continue }

    $text = [Text.Encoding]::UTF8.GetString($bytes)

    # Check 1: 한글 포함 .ps1/.psm1/.psd1 UTF-8 BOM 검사
    if ($ext -in @('.ps1', '.psm1', '.psd1')) {
        if (($text -match '[\uAC00-\uD7A3\u3131-\u318E]') -and (-not $hasBom)) {
            Add-Finding -Check 'Ps1Utf8Bom' -Severity 'FAIL' -File $relNorm -Line 1 `
                -Message '한글 포함 PowerShell 파일에 UTF-8 BOM 누락 (PS 5.1 CP949 깨짐 위험)' `
                -Fix "UTF-8 BOM 으로 다시 저장: `$t = [IO.File]::ReadAllText(`"$fullPath`"); [IO.File]::WriteAllText(`"$fullPath`", `$t, [Text.UTF8Encoding]::new(`$true))"
        }
    }

    $isSelf = $selfFull -contains [IO.Path]::GetFullPath($fullPath)
    if ($isSelf) { continue }

    $lines = $text -split "`r?`n"

    # Check 3b: 추적 텍스트 파일 내 평문 비밀값/토큰 패턴
    for ($i = 0; $i -lt $lines.Length; $i++) {
        $ln = $lines[$i]
        foreach ($sr in $secretContentRules) {
            if ($ln -cmatch $sr.Pattern) {
                Add-Finding -Check 'TrackedSecrets' -Severity 'FAIL' -File $relNorm -Line ($i + 1) `
                    -Message "추적 파일에서 비밀값/키 패턴($($sr.Name)) 감지" `
                    -Fix '이미 커밋됐다면 키 교체(회전) 후 평문 키를 제거하고 환경 변수 또는 Windows 자격 증명 관리자로 이전하세요.'
            }
        }
    }

    if ($codeExts -contains $ext) {
        $inPyTriple = $null
        $inPsBlockComment = $false
        for ($i = 0; $i -lt $lines.Length; $i++) {
            $ln = $lines[$i]
            $trim = $ln.TrimStart()

            # Python 삼중 따옴표 문서/프롬프트 블록 내부는 코드 실행 줄로 보지 않음
            $inMultilineDoc = $false
            if ($ext -eq '.py') {
                if ($null -ne $inPyTriple) {
                    $inMultilineDoc = $true
                    $closeMatches = [regex]::Matches($ln, [regex]::Escape($inPyTriple)).Count
                    if (($closeMatches % 2) -eq 1) { $inPyTriple = $null }
                } else {
                    foreach ($delim in @('"""', "'''")) {
                        $cnt = [regex]::Matches($ln, [regex]::Escape($delim)).Count
                        if (($cnt % 2) -eq 1) {
                            $inPyTriple = $delim
                            $inMultilineDoc = $true
                            break
                        }
                    }
                }
            }

            # P2-3: PowerShell <# ... #> 블록 주석 추적
            $inPsCommentLine = $false
            if ($ext -eq '.ps1') {
                if ($inPsBlockComment) {
                    $inPsCommentLine = $true
                    if ($ln -match '#>') { $inPsBlockComment = $false }
                } elseif ($trim.StartsWith('<#')) {
                    $inPsCommentLine = $true
                    if ($ln -notmatch '#>') { $inPsBlockComment = $true }
                }
            }

            # Check 4: 변명 주석 / 임시 땜질 경고 (4순위)
            if (-not $inMultilineDoc) {
                if (($ln -match $workaroundPattern) -or ($ln -match $sleepHackPattern)) {
                    Add-Finding -Check 'WorkaroundSlop' -Severity 'WARN' -File $relNorm -Line ($i + 1) `
                        -Message '임시 우회/변명 주석 또는 수면 땜질 패턴 감지' `
                        -Fix '우회 주석으로 덮지 말고 근본 원인 수정 또는 결정론적 조건 대기로 바꾸세요.'
                }
            }

            # 순수 주석 줄·PS 블록 주석·Python 삼중 따옴표 문자열은 BulkProcessKill 에서 제외
            if ($inMultilineDoc -or $inPsCommentLine -or $trim.StartsWith('#') -or $trim.StartsWith('//') -or $trim -imatch '^(rem\b|::)') { continue }

            # P2-3: 인라인 꼬리 주석 제거 후 코드 부분만 검사
            $codePart = $ln
            if ($ext -in @('.ps1', '.py')) {
                $codePart = $ln -replace '\s+#.*$', ''
            } elseif ($ext -in @('.rs', '.js', '.mjs')) {
                $codePart = $ln -replace '\s+//.*$', ''
            }

            # Check 2: python/node/msedgewebview2 이름 일괄 종료 금지
            foreach ($bk in $bulkKillRules) {
                if ($codePart -match $bk) {
                    Add-Finding -Check 'BulkProcessKill' -Severity 'FAIL' -File $relNorm -Line ($i + 1) `
                        -Message 'python/node/msedgewebview2 이름 일괄 종료 패턴 감지 (같은 PC 의 다른 서비스까지 죽는다)' `
                        -Fix 'Win32_Process.CommandLine 또는 포트/PID 로 대상을 특정해 종료하세요.'
                    break
                }
            }
        }
    }
}

# Check 5 (optional): 에이전트 지침 파일 줄 수 상한 (-MaxInstructionLines, 0 = 끔)
if (-not $SkipInstructionSize -and $MaxInstructionLines -gt 0) {
    foreach ($inst in $InstructionFiles) {
        $instPath = Join-Path $rootFull $inst
        if (-not (Test-Path -LiteralPath $instPath -PathType Leaf)) { continue }
        $lineCount = @([IO.File]::ReadAllLines($instPath)).Count
        if ($lineCount -gt $MaxInstructionLines) {
            Add-Finding -Check 'InstructionSize' -Severity 'FAIL' -File ($inst.Replace('\', '/')) -Line 0 `
                -Message ("지침 줄 수 상한 초과: {0}줄 > {1}줄" -f $lineCount, $MaxInstructionLines) `
                -Fix '늘어난 절차는 지침 파일에서 스킬(예: .claude/skills/<name>/SKILL.md)로 옮기세요.'
        }
    }
}

# Check 6 (optional): 사용자 지정 추가 검사 스크립트 (-ExtraCheck, 종료 코드 0 이 아니면 FAIL)
foreach ($extra in $ExtraCheck) {
    $extraPath = if ([IO.Path]::IsPathRooted($extra)) { $extra } else { Join-Path $rootFull $extra }
    if (-not (Test-Path -LiteralPath $extraPath -PathType Leaf)) {
        Add-Finding -Check 'ExtraCheckMissing' -Severity 'WARN' -File $extra -Line 0 `
            -Message '추가 검사 스크립트를 찾지 못해 생략함' -Fix '경로를 확인하세요.'
        continue
    }
    $hostExe = (Get-Process -Id $PID).Path
    $chkName = Split-Path -Leaf $extraPath
    & $hostExe -NoProfile -File $extraPath *> $null
    if ($LASTEXITCODE -ne 0) {
        Add-Finding -Check 'ExtraCheck' -Severity 'FAIL' -File $chkName -Line 0 `
            -Message "추가 검사 실패 (exit $LASTEXITCODE): $chkName" `
            -Fix '추가 검사 스크립트의 출력을 확인하세요.'
    }
}

$failCount = @($findings | Where-Object { $_.severity -eq 'FAIL' }).Count
$warnCount = @($findings | Where-Object { $_.severity -eq 'WARN' }).Count
$exitCode = if ($failCount -gt 0 -or ($Strict -and $warnCount -gt 0)) { 1 } else { 0 }

if ($Json) {
    $outObj = [ordered]@{
        root         = $rootFull
        checkedFiles = $checkedCount
        failCount    = $failCount
        warnCount    = $warnCount
        strict       = [bool]$Strict
        passed       = ($exitCode -eq 0)
        findings     = $findings.ToArray()
    }
    [pscustomobject]$outObj | ConvertTo-Json -Depth 5
} else {
    Write-Output "=== Repo Guard 검사 ($rootFull) ==="
    Write-Output ("검사 파일: {0}개 | FAIL: {1} | WARN: {2} | Strict: {3}" -f $checkedCount, $failCount, $warnCount, [bool]$Strict)
    foreach ($f in $findings) {
        $loc = if ($f.line -gt 0) { "$($f.file):$($f.line)" } else { $f.file }
        Write-Output ("[{0}] ({1}) {2} — {3}" -f $f.severity, $f.check, $loc, $f.message)
        Write-Output ("       수정: {0}" -f $f.fix)
    }
    if ($exitCode -eq 0) {
        Write-Output "PASS: 규칙 위반 없음"
    } else {
        Write-Output "FAIL: 위 항목을 수정하세요 (exit $exitCode)"
    }
}

exit $exitCode
