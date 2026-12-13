# codex-call.ps1 — wrapper for Codex CLI invocation per the cross-ai-review cycle.
# Cross-platform note: this is the PowerShell version; the bash equivalent
# (codex-call.sh) implements the same interface for Unix-like shells.
#
# Interface (same as .sh):
#   -Layer <int>            Layer index. Recorded in per-call .md header.
#   -Primitive <string>     Primitive code: P1 / P2 / P3 / P4 / P5 / P6.
#   -Phase <string>         One of: semantic-iterate | semantic-cross-check | semantic-verify
#   -Outer <int>            Outer cycle index (1, 2, 3).
#   -Iter <int>             Inner iteration index. Required for -Role iterating.
#   -Role <iterating|cross-check|verify>
#   -Model <slug>           Requested model slug.
#   -ThinkingLevel <fast|standard|deep>
#                           Abstract thinking level. Helper translates to model_reasoning_effort.
#   -PromptFile <path>      Path to file containing the reviewer prompt.
#   -StdinFile <path>       Optional. Artifact content appended to the prompt between
#                           "----- BEGIN/END ARTIFACT CONTENT -----" markers (Class B
#                           fallback from a provider that uses it works unchanged).
#   -Schema <path>          Path to JSON schema (default: ~/.claude/cross-ai-review-schema.json).
#   -RunDir <path>          Run directory.
#   -CallStarted <ts>       Timestamp prefix for output filenames.
#
# No override flag exists for actual-model extraction failure — the cycle halts as
# Class E unconditionally per methodology § Actual-model extraction failure.
#
# Output: writes .tmp-<ts>-out.json, .tmp-<ts>-err and .tmp-<ts>-events.jsonl (the
# codex exec --json event stream) in -RunDir; prints a JSON status object on stdout
# {exit_code, output_file, stderr_file, events_file, model_actual, model_evidence, native_thinking, halt_class}.
# model_evidence is always "configured" (the model Codex was configured to use for the turn).
# Same exit codes (0=ok, 1-7=halt classes A-G, 8=invalid args).
#
# Requires PowerShell 7+ (pwsh): ProcessStartInfo.ArgumentList does not exist on
# Windows PowerShell 5.1, where every flag (including -s read-only) would be dropped.

#Requires -Version 7.0

# Parameters are untyped, with no Mandatory/ValidateSet: a binding failure would exit 1
# (or prompt for a missing value) before this script could answer with the exit-8 JSON
# argument error. All checks happen below instead. Unknown names and stray values land in
# $UnexpectedArgs and are rejected. (Only a flag given with no value at all still fails
# inside PowerShell's binder.)
[CmdletBinding(PositionalBinding=$false)]
param(
    [Parameter()]$Layer, [Parameter()]$Primitive, [Parameter()]$Phase, [Parameter()]$Outer,
    [Parameter()]$Iter, [Parameter()]$Role, [Parameter()]$Model, [Parameter()]$ThinkingLevel,
    [Parameter()]$PromptFile, [Parameter()]$StdinFile,
    [Parameter()]$Schema = "$HOME\.claude\cross-ai-review-schema.json",
    [Parameter()]$RunDir, [Parameter()]$CallStarted,
    [Parameter(ValueFromRemainingArguments=$true)]$UnexpectedArgs
)

function Write-ArgError([string]$msg) {
    Write-Output ([ordered]@{ error = $msg } | ConvertTo-Json -Compress)
    exit 8
}

# --- classify-rules engine: keep IDENTICAL in every .ps1 helper (see classify-rules.json) ---
# Loads this provider's rows from classify-rules.json next to the helper, validates them
# (a missing or invalid file is an argument error: exit 8 via Write-ArgError, before the
# reviewer is called), and applies them in order — the same rules, line by line and
# case-insensitively unless a row says otherwise, as the bash helpers' engine.
$RulesFile = Join-Path $PSScriptRoot 'classify-rules.json'
$script:RuleRows = @()
$script:RulePatterns = @{}
function Test-RuleText($v) { return ($v -is [string] -and $v.Length -gt 0 -and $v -notmatch '[\x00-\x1f]') }
function Expand-RuleText([string]$s, [hashtable]$names, [string]$where) {
    foreach ($k in @($names.Keys)) { $s = $s.Replace('{' + $k + '}', [string]$names[$k]) }
    if ($s -match '[{][A-Za-z_][A-Za-z0-9_]*[}]') { throw "${where}: unknown {NAME} placeholder in $s" }
    return $s
}
function Import-ClassifyRules([string]$Provider, [string[]]$Required = @()) {
    if (-not (Test-Path -LiteralPath $RulesFile -PathType Leaf)) {
        Write-ArgError "classification rules not found: $RulesFile (install classify-rules.json next to the helper)"
    }
    try {
        # -NoEnumerate: a root array must stay an array (and be rejected), not be unwrapped.
        $doc = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($RulesFile, [System.Text.Encoding]::UTF8)) -AsHashtable -NoEnumerate
        if ($doc -isnot [hashtable]) { throw "the file must hold exactly one JSON object" }
        $ver = $doc['schema_version']
        if (-not ($ver -is [long] -or $ver -is [int] -or $ver -is [double] -or $ver -is [decimal]) -or $ver -ne 1) { throw "schema_version must be 1" }
        $defs = if ($null -eq $doc['defines']) { @{} } else { $doc['defines'] }
        if ($defs -isnot [hashtable] -or @($defs.Values | Where-Object { -not (Test-RuleText $_) }).Count) { throw "defines must be non-empty strings" }
        $provs = $doc['providers']
        if ($provs -isnot [hashtable] -or $provs[$Provider] -isnot [hashtable]) { throw "no rules for provider $Provider" }
        $pv = $provs[$Provider]
        $raw = if ($null -eq $pv['patterns']) { @{} } else { $pv['patterns'] }
        if ($raw -isnot [hashtable] -or @($raw.Values | Where-Object { -not (Test-RuleText $_) }).Count -or
            @($raw.Keys | Where-Object { $_ -cnotmatch '\A[a-z_][a-z0-9_]*\z' }).Count) { throw "patterns must be non-empty strings with lower-case names" }
        $np = @{}
        foreach ($k in @($raw.Keys)) { $np[$k] = Expand-RuleText $raw[$k] $defs "pattern" }
        $missing = @($Required | Where-Object { -not $np.ContainsKey($_) })
        if ($missing.Count) { throw "missing named pattern(s): $($missing -join ', ')" }
        $names = @{}; foreach ($k in @($defs.Keys)) { $names[$k] = $defs[$k] }; foreach ($k in @($np.Keys)) { $names[$k] = $np[$k] }
        $ladder = $pv['ladder']
        if ($ladder -isnot [array] -or $ladder.Count -eq 0) { throw "ladder must be a non-empty array" }
        $allowed = @('class','match','unless','line_match','line_unless','status','source','case_sensitive','c_locale','note')
        $rows = New-Object System.Collections.Generic.List[object]
        for ($i = 0; $i -lt $ladder.Count; $i++) {
            $r = $ladder[$i]
            if ($r -isnot [hashtable]) { throw "row $i is not an object" }
            $bad = @($r.Keys | Where-Object { $allowed -cnotcontains $_ })
            if ($bad.Count) { throw "row ${i}: unknown field(s) $($bad -join ', ')" }
            if ($r['class'] -isnot [string] -or $r['class'] -cnotmatch '\A[A-G]\z') { throw "row ${i}: class must be one of A-G" }
            foreach ($f in 'match','unless','line_match','line_unless','status','source') {
                if ($null -ne $r[$f] -and -not (Test-RuleText $r[$f])) { throw "row ${i}: pattern fields must be non-empty strings without control characters" }
            }
            if ($null -ne $r['source'] -and $r['source'] -cnotmatch '\A[a-z_]+\z') { throw "row ${i}: source must be a lower-case name" }
            if ($null -eq $r['match'] -and $null -eq $r['status'] -and $null -eq $r['line_match']) { throw "row ${i}: needs match, status or line_match" }
            if ($null -ne $r['line_unless'] -and $null -eq $r['line_match']) { throw "row ${i}: line_unless needs line_match" }
            foreach ($f in 'case_sensitive','c_locale') { if ($null -ne $r[$f] -and $r[$f] -isnot [bool]) { throw "row ${i}: case_sensitive and c_locale must be booleans" } }
            $row = [ordered]@{ Class = $r['class']; Source = $(if ($r['source']) { $r['source'] } else { 'signal' }); CaseSensitive = [bool]$r['case_sensitive'] }
            foreach ($f in @(@('status','Status'), @('match','Match'), @('unless','Unless'), @('line_match','LineMatch'), @('line_unless','LineUnless'))) {
                $x = if ($null -ne $r[$f[0]]) { Expand-RuleText $r[$f[0]] $names "row $i" } else { '' }
                if ($x) {
                    $test = if ($f[0] -eq 'status') { '^(' + $x + ')$' } else { $x }
                    try { $null = [regex]::new($test) } catch { throw "row ${i}: pattern does not compile: $x" }
                }
                $row[$f[1]] = $x
            }
            $rows.Add([pscustomobject]$row)
        }
        foreach ($k in @($np.Keys)) { try { $null = [regex]::new($np[$k]) } catch { throw "pattern $k does not compile: $($np[$k])" } }
    } catch {
        Write-ArgError "classification rules invalid: ${RulesFile}: $($_.Exception.Message)"
    }
    $script:RuleRows = $rows.ToArray()
    $script:RulePatterns = $np
}
function Test-RuleLine([string]$line, [string]$pattern, [bool]$caseSensitive) {
    if ($caseSensitive) { return [regex]::IsMatch($line, $pattern) }
    return [regex]::IsMatch($line, $pattern, [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant')
}
function Test-RuleAnyLine([string]$text, [string]$pattern, [bool]$caseSensitive) {
    foreach ($l in ([string]$text).Split("`n")) { if (Test-RuleLine $l $pattern $caseSensitive) { return $true } }
    return $false
}
# $Sources: source name -> text (e.g. @{ signal = ...; env_error = ... }); $Status: a status code.
# Returns the class of the first matching row, or "" when none matches.
function Get-RuleClass([hashtable]$Sources, [string]$Status = '') {
    foreach ($r in $script:RuleRows) {
        $t = [string]$Sources[$r.Source]
        if ($r.Status -and -not [regex]::IsMatch([string]$Status, '^(' + $r.Status + ')$')) { continue }
        if ($r.Match -and -not (Test-RuleAnyLine $t $r.Match $r.CaseSensitive)) { continue }
        if ($r.Unless -and (Test-RuleAnyLine $t $r.Unless $r.CaseSensitive)) { continue }
        if ($r.LineMatch) {
            $hit = $false
            foreach ($l in $t.Split("`n")) {
                if ((Test-RuleLine $l $r.LineMatch $r.CaseSensitive) -and -not ($r.LineUnless -and (Test-RuleLine $l $r.LineUnless $r.CaseSensitive))) { $hit = $true; break }
            }
            if (-not $hit) { continue }
        }
        return $r.Class
    }
    return ''
}
# --- end classify-rules engine ---
Import-ClassifyRules 'codex'

if ($PSBoundParameters.ContainsKey('UnexpectedArgs')) { Write-ArgError "unexpected argument(s): $(@($UnexpectedArgs) -join ' ')" }
foreach ($n in 'Layer','Primitive','Phase','Outer','Role','Model','ThinkingLevel','PromptFile','RunDir','CallStarted') {
    if ([string]::IsNullOrEmpty([string]$PSBoundParameters[$n])) { Write-ArgError "missing required -$n" }
}
function Assert-Choice([string]$name, [string]$val, [string[]]$set) {
    if ($set -notcontains $val) { Write-ArgError "invalid -${name}: $val (one of: $($set -join ', '))" }
}
Assert-Choice Primitive $Primitive @("P1","P2","P3","P4","P5","P6")
Assert-Choice Phase $Phase @("semantic-iterate","semantic-cross-check","semantic-verify")
Assert-Choice Role $Role @("iterating","cross-check","verify")
Assert-Choice ThinkingLevel $ThinkingLevel @("fast","standard","deep")
foreach ($p in @(@('Layer',0), @('Outer',1), @('Iter',1))) {
    if (-not $PSBoundParameters.ContainsKey($p[0])) { continue }
    $v = [string]$PSBoundParameters[$p[0]]
    if ($v -notmatch '^[0-9]{1,9}$' -or [int]$v -lt $p[1]) { Write-ArgError "invalid -$($p[0]): $v (must be an integer >= $($p[1]))" }
}
$Layer = [int]$Layer; $Outer = [int]$Outer; if ($PSBoundParameters.ContainsKey('Iter')) { $Iter = [int]$Iter }
$Primitive = [string]$Primitive; $Phase = [string]$Phase; $Role = [string]$Role; $Model = [string]$Model
$ThinkingLevel = [string]$ThinkingLevel; $PromptFile = [string]$PromptFile; $StdinFile = [string]$StdinFile
$Schema = [string]$Schema; $RunDir = [string]$RunDir; $CallStarted = [string]$CallStarted

# Validate iterating requires --iter
if ($Role -eq "iterating" -and -not $PSBoundParameters.ContainsKey('Iter')) {
    Write-ArgError '-Iter required for -Role iterating'
}

if (-not (Test-Path $PromptFile)) {
    Write-ArgError "prompt file not found: $PromptFile"
}
if ($StdinFile -and -not (Test-Path -LiteralPath $StdinFile -PathType Leaf)) {
    Write-ArgError "stdin file not found: $StdinFile"
}

# Translate thinking level → Codex native model_reasoning_effort
$NativeReasoning = switch ($ThinkingLevel) {
    "fast"     { "low" }
    "standard" { "medium" }
    "deep"     { "high" }
}

$TmpOut = Join-Path $RunDir ".tmp-$CallStarted-out.json"
$TmpErr = Join-Path $RunDir ".tmp-$CallStarted-err"
$TmpEvents = Join-Path $RunDir ".tmp-$CallStarted-events.jsonl"
# Resolve paths against PowerShell's current location (what the caller's relative
# -RunDir / -Schema mean), not the process working directory, which Set-Location does
# not change. Codex itself is started in that same location (WorkingDirectory below),
# so it reviews the caller's directory, not wherever the pwsh process began.
$ResolvePath = { param($p) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) }
$TmpOut = & $ResolvePath $TmpOut
$TmpErr = & $ResolvePath $TmpErr
$TmpEvents = & $ResolvePath $TmpEvents
if ($Schema -ne "none") { $Schema = & $ResolvePath $Schema }
$CallerDir = (Get-Location -PSProvider FileSystem).ProviderPath
# The prompt goes to codex on stdin ("-" argument), never as one argv string: Windows
# caps a command line at 32,767 characters, and a prompt starting with "-" could be
# parsed as an option.
try { $Prompt = Get-Content -LiteralPath $PromptFile -Raw -Encoding UTF8 -ErrorAction Stop }
catch { Write-ArgError "could not read prompt file: $PromptFile" }
# -StdinFile: the artifact is appended between markers (same format as codex-call.sh /
# agy-call.sh), so a Class B fallback that re-issues another provider's call works as is.
if ($StdinFile) {
    try { $Art = [System.IO.File]::ReadAllText((& $ResolvePath $StdinFile), [System.Text.Encoding]::UTF8) }
    catch { Write-ArgError "could not read stdin file: $StdinFile" }
    $Prompt = [string]$Prompt + "`n`n----- BEGIN ARTIFACT CONTENT -----`n" + $Art + "`n----- END ARTIFACT CONTENT -----`n"
}

# Invoke Codex with non-negotiable flags.
# Schema mode (default): --output-schema enforces JSON shape; used by /cross-ai-review.
# No-schema mode (-Schema none): --output-schema is omitted; codex writes the model's
# raw text response (typically markdown) to -o $TmpOut. Used by /clarify with codex
# as the analyst.
# Event mode (--json): Codex prints its session as JSONL events on stdout (captured to
# $TmpEvents) and keeps stderr free of the transcript, so classification can tell
# Codex's own errors from transcript text (same rule as codex-call.sh). In human mode
# stderr carries the whole session, including the output of every command the reviewer
# runs, so quoted error text in a reviewed file could decide the halt class.
# approval_policy=never: a command the read-only sandbox blocks fails straight back to
# the model instead of raising an approval request that codex exec would auto-reject
# (same as codex-call.sh; the sandbox is unchanged). The value is unquoted on purpose:
# Codex reads a value that is not valid TOML as a literal string, and no embedded
# quotes have to survive Windows argument quoting.
if ($Schema -eq "none") {
    $ArgList = @(
        "exec", "--json", "-s", "read-only", "-c", "approval_policy=never", "--skip-git-repo-check",
        "-m", $Model, "-c", "model_reasoning_effort=$NativeReasoning",
        "-o", $TmpOut,
        "-"
    )
} else {
    $ArgList = @(
        "exec", "--json", "-s", "read-only", "-c", "approval_policy=never", "--skip-git-repo-check",
        "-m", $Model, "-c", "model_reasoning_effort=$NativeReasoning",
        "--output-schema", $Schema,
        "-o", $TmpOut,
        "-"
    )
}

# Resolve how to start the CLI without a shell. Process.Start with UseShellExecute=$false
# can only start an executable image, but on Windows `npm install -g` puts a .cmd shim on
# PATH (codex.cmd). For a shim written by npm's cmd-shim, run node on the script the shim
# names ("%dp0%\node_modules\...\bin\codex.js"). Never go through cmd.exe: it re-parses the
# command line, so argument text could become extra flags. Returns the executable followed
# by any leading arguments (the script path), or just the bare name if nothing resolves
# (the launch then fails and is recorded as G with the reason).
function Resolve-CliLaunch([string]$name) {
    foreach ($c in @(Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue)) {
        $ext = [System.IO.Path]::GetExtension($c.Source).ToLowerInvariant()
        if ($ext -eq '.cmd' -or $ext -eq '.bat') {
            $shim = [string](Get-Content -LiteralPath $c.Source -Raw -ErrorAction SilentlyContinue)
            if ($shim -match '"%~?dp0%?\\([^"]+\.[cm]?js)"') {
                $dir = Split-Path -Parent $c.Source
                $script = Join-Path $dir $Matches[1]
                $node = Join-Path $dir 'node.exe'
                if (-not (Test-Path -LiteralPath $node)) {
                    # On Windows only node.exe is startable; elsewhere anything but a .cmd/.bat.
                    $node = (Get-Command -Name node -CommandType Application -ErrorAction SilentlyContinue |
                        Where-Object { $e = [System.IO.Path]::GetExtension($_.Source).ToLowerInvariant()
                                       if ($IsWindows) { $e -eq '.exe' } else { $e -notin @('.cmd', '.bat') } } |
                        Select-Object -First 1).Source
                }
                if ($node -and (Test-Path -LiteralPath $script)) { return @($node, $script) }
            }
            continue
        }
        # Windows: Get-Command also lists extensionless sh shims (npm writes one beside the
        # .cmd) that Process.Start cannot run; skip anything but .exe and keep searching.
        if ($IsWindows -and $ext -ne '.exe') { continue }
        return @($c.Source)
    }
    return @($name)
}
$Launch = @(Resolve-CliLaunch "codex")

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$ProcessInfo = New-Object System.Diagnostics.ProcessStartInfo
$ProcessInfo.FileName = $Launch[0]
$ProcessInfo.WorkingDirectory = $CallerDir
$ProcessInfo.RedirectStandardInput = $true
$ProcessInfo.RedirectStandardOutput = $true
$ProcessInfo.RedirectStandardError = $true
$ProcessInfo.StandardInputEncoding = $Utf8NoBom
$ProcessInfo.StandardOutputEncoding = $Utf8NoBom
$ProcessInfo.StandardErrorEncoding = $Utf8NoBom
$ProcessInfo.UseShellExecute = $false
$FullArgs = @($Launch | Select-Object -Skip 1) + $ArgList
foreach ($arg in $FullArgs) { $ProcessInfo.ArgumentList.Add($arg) }
if ($ProcessInfo.ArgumentList.Count -ne $FullArgs.Count) {
    Write-ArgError 'argument list not applied (PowerShell 7+ required)'
}

$Proc = New-Object System.Diagnostics.Process
$Proc.StartInfo = $ProcessInfo
$CodexExit = $null
$EventsCapture = ""
$StderrCapture = ""
$Launched = $false
try {
    $Proc.Start() | Out-Null
    $Launched = $true
} catch {
    # Launch failure (codex not on PATH as an executable — e.g. an npm .cmd shim, which
    # Process.Start cannot run without a shell). Recorded on the stderr file; unclassified
    # (G) below, never a retryable F.
    $StderrCapture = "helper: failed to launch codex: $($_.Exception.Message)"
}
if ($Launched) {
    # Read both streams concurrently (started before writing stdin) so no pipe buffer
    # can fill and deadlock.
    $StdoutTask = $Proc.StandardOutput.ReadToEndAsync()
    $StderrTask = $Proc.StandardError.ReadToEndAsync()
    # A stdin write can fail (broken pipe) when codex exits early, e.g. on an auth error.
    # Its own error output and exit code must still be collected and classified.
    $StdinError = ""
    try { $Proc.StandardInput.Write($Prompt) } catch { $StdinError = $_.Exception.Message }
    try { $Proc.StandardInput.Close() } catch { }
    $Proc.WaitForExit()
    $EventsCapture = $StdoutTask.GetAwaiter().GetResult()
    $StderrCapture = $StderrTask.GetAwaiter().GetResult()
    if ($StdinError) { $StderrCapture += "`nhelper: prompt write to stdin failed: $StdinError" }
    $CodexExit = $Proc.ExitCode
}
$StderrCapture | Out-File -FilePath $TmpErr -Encoding UTF8 -NoNewline
$EventsCapture | Out-File -FilePath $TmpEvents -Encoding UTF8 -NoNewline

# JSON handling mirrors codex-call.sh's jq (`fromjson? | objects`, `.x // empty | tostring`):
# System.Text.Json.JsonDocument, not ConvertFrom-Json, so a line whose root is an array is
# NOT unwrapped into an event, property names are exact (case-sensitive, last duplicate
# wins), and the nesting limit is jq's 10000 rather than .NET's default 64.
$JsonOpts = [System.Text.Json.JsonDocumentOptions]::new()
$JsonOpts.MaxDepth = 10000
function Get-JsonProp([System.Text.Json.JsonElement]$e, [string]$name) {
    if ($e.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $null }
    $found = $null
    foreach ($p in $e.EnumerateObject()) { if ($p.Name -ceq $name) { $found = $p } }
    if ($null -eq $found) { return $null }
    return $found.Value
}
# jq `X // empty | tostring`: $null for absent / null / false; a string as-is; any other
# value as compact JSON text.
function Get-JsonToString($e) {
    if ($null -eq $e -or $e.ValueKind -eq [System.Text.Json.JsonValueKind]::Null -or
        $e.ValueKind -eq [System.Text.Json.JsonValueKind]::False -or
        $e.ValueKind -eq [System.Text.Json.JsonValueKind]::Undefined) { return $null }
    if ($e.ValueKind -eq [System.Text.Json.JsonValueKind]::String) { return $e.GetString() }
    $wo = [System.Text.Json.JsonWriterOptions]::new()
    $wo.Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    $ms = [System.IO.MemoryStream]::new()
    $w = [System.Text.Json.Utf8JsonWriter]::new([System.IO.Stream]$ms, $wo)
    $e.WriteTo($w); $w.Flush()
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
}
# Parse JSONL text; keep only lines whose root is an object (jq `fromjson? | objects`).
function ConvertFrom-JsonLines([string]$Text) {
    $list = New-Object System.Collections.Generic.List[System.Text.Json.JsonElement]
    foreach ($l in ($Text -split "\r?\n")) {
        if (-not $l.Trim()) { continue }
        try { $o = [System.Text.Json.JsonDocument]::Parse([string]$l, $JsonOpts).RootElement } catch { continue }
        if ($o.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) { $list.Add($o) }
    }
    return ,$list
}
$Events = ConvertFrom-JsonLines $EventsCapture

# Halt-signal classification
$HaltClass = ""
# -Force: on Unix pwsh a leading-dot name (.tmp-…) is "hidden" and Get-Item without
# -Force cannot see it, which would make every successful output look empty.
$OutSize = if (Test-Path -LiteralPath $TmpOut) { (Get-Item -Force -LiteralPath $TmpOut).Length } else { 0 }
# Ordered rules (classify-rules.json): auth / account hard halts (A) and structured invalid
# requests (A; model-not-found → D) BEFORE quota/credit (B), because Class B triggers
# cross-provider fallback. Status numbers count only in HTTP/status/code context.

# Classify ONLY Codex's own errors (methodology § Codex CLI → Error source):
# top-level "error" events (.message) and "turn.failed" events (.error.message);
# command output (item.aggregated_output) and non-fatal item errors are never read.
# Plus stderr lines starting ERROR / Error / error (process-level failures; stderr
# carries no transcript in event mode), minus the benign rollout bookkeeping line.
$ErrTextList = New-Object System.Collections.Generic.List[string]
foreach ($ev in $Events) {
    $type = Get-JsonToString (Get-JsonProp $ev 'type')
    $msg = $null
    if ($type -ceq "error") { $msg = Get-JsonToString (Get-JsonProp $ev 'message') }
    elseif ($type -ceq "turn.failed") { $msg = Get-JsonToString (Get-JsonProp (Get-JsonProp $ev 'error') 'message') }
    if ($null -ne $msg) { $ErrTextList.Add($msg) }
}
foreach ($line in ($StderrCapture -split "\r?\n")) {
    if ($line -cmatch '^(ERROR|Error|error)([: ]|$)' -and $line -notmatch 'failed to record rollout items') { $ErrTextList.Add($line) }
}
$ErrText = $ErrTextList -join "`n"

if ($CodexExit -ne 0 -or $OutSize -eq 0) {
    # The ordered text rules live in classify-rules.json (providers.codex).
    $HaltClass = Get-RuleClass @{ signal = $ErrText }
    if ($HaltClass) { }
    # Killed / abnormal termination with no Codex error: exit 128+N on Unix pwsh, or a
    # Windows NTSTATUS exit such as 0xC000013A (negative as Int32). No API failure is
    # evidenced, so a suspected transient (F, one host retry) rather than unclassified.
    elseif ($null -ne $CodexExit -and ($CodexExit -ge 128 -or $CodexExit -lt 0) -and -not $ErrText) { $HaltClass = "F" }
    else { $HaltClass = "G" }
}

# Actual-model extraction (Class E check)
# Event mode prints no model header and no event names the model. Codex records each
# turn's model in its session log rollout-*-<thread_id>.jsonl under
# $env:CODEX_HOME (default ~/.codex)/sessions as turn_context records (.payload.model).
# The thread id comes from the run's single thread.started event. EVERY turn_context
# model must equal -Model; an empty value is reported as <empty>. No thread id, several,
# no log, or no turn_context record leaves $ModelActual empty → Class E (fail closed).
$ModelActual = ""
$ThreadIdList = New-Object System.Collections.Generic.List[string]
foreach ($ev in $Events) {
    if ((Get-JsonToString (Get-JsonProp $ev 'type')) -cne "thread.started") { continue }
    $tid = Get-JsonToString (Get-JsonProp $ev 'thread_id')
    if ($null -ne $tid -and -not $ThreadIdList.Contains($tid)) { $ThreadIdList.Add($tid) }
}
$ThreadIds = @($ThreadIdList)
if ($ThreadIds.Count -eq 1 -and $ThreadIds[0] -cmatch '^[A-Za-z0-9-]+$') {
    $CodexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
    $SessDir = Join-Path $CodexHome "sessions"
    $Rollout = $null
    if (Test-Path -LiteralPath $SessDir) {
        $Rollout = Get-ChildItem -Force -LiteralPath $SessDir -Recurse -File -Filter "rollout-*-$($ThreadIds[0]).jsonl" -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    if ($Rollout) {
        $Models = New-Object System.Collections.Generic.List[string]
        $Records = ConvertFrom-JsonLines (Get-Content -LiteralPath $Rollout.FullName -Raw)
        foreach ($rec in $Records) {
            if ((Get-JsonToString (Get-JsonProp $rec 'type')) -cne "turn_context") { continue }
            $m = Get-JsonToString (Get-JsonProp (Get-JsonProp $rec 'payload') 'model')
            if ($null -eq $m -or $m -eq "") { $m = "<empty>" }
            if (-not $Models.Contains($m)) { $Models.Add($m) }
        }
        $ModelActual = (@($Models) | Sort-Object -CaseSensitive) -join ","
    }
}

# Class E — extraction failure halts unconditionally (no override in v1)
if (-not $ModelActual -and -not $HaltClass) {
    $HaltClass = "E"
    $ModelActual = "extraction-failed"
}
elseif ($ModelActual -and $ModelActual -cne $Model) {
    $HaltClass = "E"  # silent fallback detected
}

# Map halt class to exit code
$ExitCode = switch ($HaltClass) {
    "A" { 1 } "B" { 2 } "C" { 3 } "D" { 4 }
    "E" { 5 } "F" { 6 } "G" { 7 }
    default { 0 }
}

$NativeThinking = "codex model_reasoning_effort=$NativeReasoning"
# ConvertTo-Json escapes paths and model_actual (external data from the session log).
$Status = [ordered]@{
    exit_code       = $ExitCode
    output_file     = ($TmpOut -replace '\\','/')
    stderr_file     = ($TmpErr -replace '\\','/')
    events_file     = ($TmpEvents -replace '\\','/')
    model_actual    = $ModelActual
    model_evidence  = "configured"   # the model Codex was configured to use, not server-reported
    native_thinking = $NativeThinking
    halt_class      = $(if ($HaltClass) { $HaltClass } else { $null })
}
Write-Output ($Status | ConvertTo-Json -Compress)
exit $ExitCode
