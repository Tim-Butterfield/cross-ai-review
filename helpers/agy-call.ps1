# agy-call.ps1 — wrapper for the Antigravity `agy` CLI per the cross-ai-review cycle.
# PowerShell version of agy-call.sh; same interface, transport, classification and
# status object (keep in sync).
#
# STATUS: PER-INVOCATION READ-ONLY, GATED. Read-only is enforced with agy's
# session-only `--settings` flag (agy >= 1.5.20), passing the deny-list on EVERY agy
# call; the user's global ~/.gemini/antigravity-cli/settings.json is never read or
# modified. A user enables agy only after the read-only gate passes on their machine
# (methodology § agy CLI → Verification gate).
#
# Interface (PowerShell parameter casing):
#   -Layer <int> -Primitive <P1..P6> -Phase <semantic-iterate|semantic-cross-check|semantic-verify>
#   -Outer <int> -Iter <int> (required for -Role iterating) -Role <iterating|cross-check|verify>
#   -Model <display-name>   e.g. "Gemini 4 Neon (High)" (from `agy models`).
#   -ThinkingLevel <fast|standard|deep>
#                           Validated, recorded as native `unsupported`: the reasoning tier
#                           is the model variant suffix; agy rejects --effort for those.
#   -PromptFile <path>      Reviewer prompt file.
#   -StdinFile <path>       Optional: artifact content, inlined into the prompt.
#   -Schema <path|none>     "" (default) = ~/.claude/cross-ai-review-schema.json;
#                           "none" = /clarify-style markdown (the result's .response).
#   -RunDir <path>          Run directory.
#   -CallStarted <ts>       Timestamp prefix for output filenames.
#
# Transport: `--input-format stream-json --output-format stream-json` in both modes; the
# prompt (and inlined artifact) is ONE NDJSON user message on stdin,
# {"event":"user","message":{"content":"…"}} — never on the command line, which Windows
# caps at 32,767 characters. The answer is the final `result` event's .result object.
# See agy-call.sh's header for the observed event shapes and the model-identity order
# (envelope → agy's transcript → self-report), recorded as status.model_source.
#
# Output files in -RunDir: .tmp-<ts>-in.jsonl, .tmp-<ts>-out.txt (raw event stream),
# .tmp-<ts>-result.json, .tmp-<ts>-reviewer.json, .tmp-<ts>-err.
# Output: JSON status object on stdout. Exit codes: 0=ok, 1-7=halt classes A-G, 8=invalid args.
#
# Requires PowerShell 7+ (pwsh): ProcessStartInfo.ArgumentList does not exist on
# Windows PowerShell 5.1, where every flag (including --settings) would be dropped.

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
    [Parameter()]$PromptFile, [Parameter()]$StdinFile, [Parameter()]$Schema = "",
    [Parameter()]$RunDir, [Parameter()]$CallStarted,
    [Parameter(ValueFromRemainingArguments=$true)]$UnexpectedArgs
)

function Write-ArgError([string]$msg) {
    $o = [ordered]@{ error = $msg }
    [Console]::Error.WriteLine(($o | ConvertTo-Json -Compress))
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
Import-ClassifyRules 'agy' @('strict_auth', 'timeout')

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
if ($Role -eq "iterating" -and -not $PSBoundParameters.ContainsKey('Iter')) { Write-ArgError "-Iter required for -Role iterating" }
if (-not (Test-Path -LiteralPath $PromptFile -PathType Leaf)) { Write-ArgError "prompt file not found: $PromptFile" }
if ($StdinFile -and -not (Test-Path -LiteralPath $StdinFile -PathType Leaf)) { Write-ArgError "stdin file not found: $StdinFile" }
$SchemaFile = $null
if ($Schema -ne "none") {
    $SchemaFile = if ($Schema) { $Schema } else { Join-Path $HOME ".claude/cross-ai-review-schema.json" }
    if (-not (Test-Path -LiteralPath $SchemaFile -PathType Leaf)) { Write-ArgError "schema file not found: $SchemaFile (pass -Schema none for raw markdown)" }
}
# Output paths are built from these two: the run dir must exist, and the timestamp must
# be a plain filename token (no separators, so it can never point outside the run dir).
if (-not (Test-Path -LiteralPath $RunDir -PathType Container)) { Write-ArgError "run dir not found: $RunDir" }
if ($CallStarted -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Write-ArgError "invalid -CallStarted: $CallStarted (letters, digits, '.', '_', '-' only)" }
$NativeThinking = "unsupported"

# Per-call read-only policy. All three entries are REQUIRED; the guard below refuses to
# run if any is missing (protects against a local edit weakening it).
$ReadonlySettings = '{"permissions":{"deny":["write_file(*)","command(*)","mcp(*)"]}}'

# Resolve paths against PowerShell's current location (what the caller's relative
# -RunDir / -Schema mean), not the process working directory. agy itself is started in
# that same location.
$ResolvePath = { param($p) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) }
$TmpIn       = & $ResolvePath (Join-Path $RunDir ".tmp-$CallStarted-in.jsonl")
$TmpOut      = & $ResolvePath (Join-Path $RunDir ".tmp-$CallStarted-out.txt")
$TmpResult   = & $ResolvePath (Join-Path $RunDir ".tmp-$CallStarted-result.json")
$TmpReviewer = & $ResolvePath (Join-Path $RunDir ".tmp-$CallStarted-reviewer.json")
$TmpErr      = & $ResolvePath (Join-Path $RunDir ".tmp-$CallStarted-err")
if ($SchemaFile) { $SchemaFile = & $ResolvePath $SchemaFile }
# Writability probe: create a NEW uniquely named file (an existing, writable stderr file
# in a read-only directory would not prove the other outputs can be created).
$probe = & $ResolvePath (Join-Path $RunDir (".tmp-probe-" + [guid]::NewGuid().ToString('N')))
try {
    $fs = [System.IO.FileStream]::new($probe, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
    $fs.Dispose(); [System.IO.File]::Delete($probe)
} catch { Write-ArgError "run dir not writable: $RunDir" }
$CallerDir = (Get-Location -PSProvider FileSystem).ProviderPath
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Status object; same fields as agy-call.sh. Paths use forward slashes like the sibling
# .ps1 helpers.
$AgyExit = $null; $ModelSource = ""; $ConvId = ""; $TranscriptFile = ""; $DeniedToolCalls = $null
function Write-Status([int]$code, [string]$halt, [string]$modelActual) {
    $s = [ordered]@{
        exit_code         = $code
        output_file       = ($TmpOut -replace '\\','/')
        result_file       = ($TmpResult -replace '\\','/')
        reviewer_file     = ($TmpReviewer -replace '\\','/')
        stderr_file       = ($TmpErr -replace '\\','/')
        model_actual      = $modelActual
        model_source      = $(if ($script:ModelSource) { $script:ModelSource } else { $null })
        native_thinking   = $NativeThinking
        halt_class        = $(if ($halt) { $halt } else { $null })
        native_exit       = $script:AgyExit
        conversation_id   = $(if ($script:ConvId) { $script:ConvId } else { $null })
        transcript_file   = $(if ($script:TranscriptFile) { ($script:TranscriptFile -replace '\\','/') } else { $null })
        denied_tool_calls = $script:DeniedToolCalls
    }
    Write-Output ($s | ConvertTo-Json -Compress)
}

# Any error not handled where it occurs (e.g. an output file that cannot be written)
# ends the call as Class G instead of continuing to a success status, as agy-call.sh's
# `set -e` stops on a failed redirection. Errors inside try/catch are not affected.
trap {
    try { [Console]::Error.WriteLine("agy-call.ps1: unexpected error: $($_.Exception.Message)") } catch { }
    Write-Status 7 "G" $(if ($script:ModelActual) { $script:ModelActual } else { "" })
    exit 7
}

# --- JSON helpers (same semantics as gemini-call.ps1 / codex-call.ps1: exact names,
#     last duplicate wins, jq's nesting limit). ---
$JsonOpts = [System.Text.Json.JsonDocumentOptions]::new()
$JsonOpts.MaxDepth = 10000
function ConvertFrom-JsonText([string]$text) {
    return [System.Text.Json.JsonDocument]::Parse([string]$text, $JsonOpts).RootElement
}
function Get-JsonProp([System.Text.Json.JsonElement]$e, [string]$name) {
    if ($e.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $null }
    $found = $null
    foreach ($p in $e.EnumerateObject()) { if ($p.Name -ceq $name) { $found = $p } }
    if ($null -eq $found) { return $null }
    return $found.Value
}
function ConvertTo-JsonText([System.Text.Json.JsonElement]$e, [switch]$Indented) {
    $wo = [System.Text.Json.JsonWriterOptions]::new()
    $wo.Indented = [bool]$Indented
    $wo.Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    $ms = [System.IO.MemoryStream]::new()
    $w = [System.Text.Json.Utf8JsonWriter]::new([System.IO.Stream]$ms, $wo)
    $e.WriteTo($w); $w.Flush()
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
}
# jq `X // empty | tostring`-style: $null for absent/null/false; a string as-is; any
# other value as compact JSON text.
function Get-JsonToString($e) {
    if ($null -eq $e -or $e.ValueKind -eq [System.Text.Json.JsonValueKind]::Null -or
        $e.ValueKind -eq [System.Text.Json.JsonValueKind]::False -or
        $e.ValueKind -eq [System.Text.Json.JsonValueKind]::Undefined) { return $null }
    if ($e.ValueKind -eq [System.Text.Json.JsonValueKind]::String) { return $e.GetString() }
    return (ConvertTo-JsonText $e)
}
function Test-IsString($e) { return ($null -ne $e -and $e.ValueKind -eq [System.Text.Json.JsonValueKind]::String) }
function Test-IsObject($e) { return ($null -ne $e -and $e.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) }

# Findings-schema validator (same rules as gemini-call.ps1 and the jq validator).
function Get-JsonKindName([System.Text.Json.JsonElement]$e) {
    switch ($e.ValueKind.ToString()) {
        'Object' { return 'object' }  'Array' { return 'array' }  'String' { return 'string' }
        'Number' { return 'number' }  'True' { return 'boolean' } 'False' { return 'boolean' }
        'Null'   { return 'null' }
        default  { return 'undefined' }
    }
}
function Test-JsonScalarEqual([System.Text.Json.JsonElement]$a, [System.Text.Json.JsonElement]$b) {
    $ka = Get-JsonKindName $a
    if ($ka -cne (Get-JsonKindName $b)) { return $false }
    switch ($ka) {
        'string'  { return [string]::Equals($a.GetString(), $b.GetString(), [System.StringComparison]::Ordinal) }
        'number'  {
            [double]$da = 0; [double]$db = 0
            if ($a.TryGetDouble([ref]$da) -and $b.TryGetDouble([ref]$db) -and
                -not [double]::IsInfinity($da) -and -not [double]::IsInfinity($db)) { return $da -eq $db }
            return $a.GetRawText() -ceq $b.GetRawText()
        }
        'boolean' { return $a.ValueKind -eq $b.ValueKind }
        'null'    { return $true }
        default   { return $a.GetRawText() -ceq $b.GetRawText() }
    }
}
function Test-SchemaValue([System.Text.Json.JsonElement]$v, [System.Text.Json.JsonElement]$sch) {
    $ErrorActionPreference = 'Stop'
    $vt = Get-JsonKindName $v
    [System.Text.Json.JsonElement]$x = [System.Text.Json.JsonElement]::new()
    if ($sch.TryGetProperty([string]'type', [ref]$x)) {
        $types = if ($x.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) { @($x.EnumerateArray() | ForEach-Object { $_.GetString() }) } else { @($x.GetString()) }
        $ok = $false
        foreach ($t in $types) {
            if ($t -ceq $vt -or ($t -ceq 'integer' -and $vt -ceq 'number' -and $v.GetDouble() -eq [math]::Floor($v.GetDouble()))) { $ok = $true }
        }
        if (-not $ok) { return $false }
    }
    if ($sch.TryGetProperty([string]'enum', [ref]$x)) {
        $ok = $false
        foreach ($e in $x.EnumerateArray()) { if (Test-JsonScalarEqual $e $v) { $ok = $true } }
        if (-not $ok) { return $false }
    }
    if ($vt -eq 'object') {
        [System.Text.Json.JsonElement]$o = [System.Text.Json.JsonElement]::new()
        if ($sch.TryGetProperty([string]'required', [ref]$x)) {
            foreach ($r in $x.EnumerateArray()) { if (-not $v.TryGetProperty([string]$r.GetString(), [ref]$o)) { return $false } }
        }
        [System.Text.Json.JsonElement]$props = [System.Text.Json.JsonElement]::new()
        $hasProps = $sch.TryGetProperty([string]'properties', [ref]$props)
        [System.Text.Json.JsonElement]$ap = [System.Text.Json.JsonElement]::new()
        $closed = $sch.TryGetProperty([string]'additionalProperties', [ref]$ap) -and $ap.ValueKind -eq [System.Text.Json.JsonValueKind]::False
        $eff = New-Object 'System.Collections.Generic.Dictionary[string,System.Text.Json.JsonElement]' ([System.StringComparer]::Ordinal)
        foreach ($p in $v.EnumerateObject()) { $eff[$p.Name] = $p.Value }
        [System.Text.Json.JsonElement]$ps = [System.Text.Json.JsonElement]::new()
        foreach ($name in @($eff.Keys)) {
            if ($hasProps -and $props.TryGetProperty([string]$name, [ref]$ps)) { if (-not (Test-SchemaValue $eff[$name] $ps)) { return $false } }
            elseif ($closed) { return $false }
        }
    }
    if ($vt -eq 'array') {
        if ($sch.TryGetProperty([string]'items', [ref]$x)) {
            $itemSch = $x
            foreach ($item in $v.EnumerateArray()) { if (-not (Test-SchemaValue $item $itemSch)) { return $false } }
        }
    }
    return $true
}

# Start a CLI without a shell (same function as codex-call.ps1 / gemini-call.ps1). On
# Windows winget installs agy as an .exe alias; an npm-style .cmd shim is run through
# node on the script it names. Never cmd.exe: it re-parses the command line.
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
                    $node = (Get-Command -Name node -CommandType Application -ErrorAction SilentlyContinue |
                        Where-Object { $e = [System.IO.Path]::GetExtension($_.Source).ToLowerInvariant()
                                       if ($IsWindows) { $e -eq '.exe' } else { $e -notin @('.cmd', '.bat') } } |
                        Select-Object -First 1).Source
                }
                if ($node -and (Test-Path -LiteralPath $script)) { return @($node, $script) }
            }
            continue
        }
        if ($IsWindows -and $ext -ne '.exe') { continue }
        return @($c.Source)
    }
    return @($name)
}
$Launch = @(Resolve-CliLaunch "agy")

# Run agy with the given arguments; optional stdin text. Returns exit (null when the
# launch failed), stdout, stderr. Both streams are read concurrently so no pipe fills.
function Invoke-Agy([string[]]$AgyArgs, [string]$StdinText) {
    $pi = New-Object System.Diagnostics.ProcessStartInfo
    $pi.FileName = $Launch[0]
    $pi.WorkingDirectory = $CallerDir
    $pi.RedirectStandardInput = $true
    $pi.RedirectStandardOutput = $true
    $pi.RedirectStandardError = $true
    $pi.StandardInputEncoding = $Utf8NoBom
    $pi.StandardOutputEncoding = $Utf8NoBom
    $pi.StandardErrorEncoding = $Utf8NoBom
    $pi.UseShellExecute = $false
    $full = @($Launch | Select-Object -Skip 1) + $AgyArgs
    foreach ($a in $full) { $pi.ArgumentList.Add($a) }
    if ($pi.ArgumentList.Count -ne $full.Count) { Write-ArgError "argument list not applied (PowerShell 7+ required)" }
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $pi
    try { $p.Start() | Out-Null } catch {
        return [pscustomobject]@{ Exit = $null; Out = ""; Err = "helper: failed to launch agy: $($_.Exception.Message)" }
    }
    $ot = $p.StandardOutput.ReadToEndAsync()
    $et = $p.StandardError.ReadToEndAsync()
    $stdinErr = ""
    try { if ($StdinText) { $p.StandardInput.Write($StdinText) } } catch { $stdinErr = $_.Exception.Message }
    try { $p.StandardInput.Close() } catch { }
    $p.WaitForExit()
    $o = $ot.GetAwaiter().GetResult(); $e = $et.GetAwaiter().GetResult()
    if ($stdinErr) { $e += "`nhelper: stdin write failed: $stdinErr" }
    return [pscustomobject]@{ Exit = $p.ExitCode; Out = $o; Err = $e }
}

# --- Read-only safety guards (Class A config errors, never transient). ---
# 1. The policy must parse and its permissions.deny array must hold all three entries
#    (checked on the parsed value, not as substrings), with no allow list.
$guardOk = $false
try {
    $gd = [System.Text.Json.JsonDocument]::Parse($ReadonlySettings)
    $root = $gd.RootElement
    $perm = if (Test-IsObject $root) { Get-JsonProp $root 'permissions' } else { $null }
    $deny = if (Test-IsObject $perm) { Get-JsonProp $perm 'deny' } else { $null }
    if ($null -ne $deny -and $deny.ValueKind -eq [System.Text.Json.JsonValueKind]::Array) {
        $have = @($deny.EnumerateArray() | Where-Object { Test-IsString $_ } | ForEach-Object { $_.GetString() })
        $allow = Get-JsonProp $perm 'allow'
        $noAllow = ($null -eq $allow) -or $allow.ValueKind -eq [System.Text.Json.JsonValueKind]::Null -or
                   ($allow.ValueKind -eq [System.Text.Json.JsonValueKind]::Array -and $allow.GetArrayLength() -eq 0)
        $guardOk = $noAllow -and ($have -ccontains 'write_file(*)') -and ($have -ccontains 'command(*)') -and ($have -ccontains 'mcp(*)')
    }
} catch { $guardOk = $false }
if (-not $guardOk) {
    [System.IO.File]::WriteAllText($TmpErr, "agy read-only NOT enforced: ReadonlySettings in agy-call.ps1 does not deny write_file(*), command(*) and mcp(*) (or adds an allow list). Refusing to run.", $Utf8NoBom)
    Write-Status 1 "A" "readonly-guard-failed"; exit 1
}
$Help = Invoke-Agy @('--help') ""
if (-not ("$($Help.Out)`n$($Help.Err)").Contains('--settings')) {
    [System.IO.File]::WriteAllText($TmpErr, "agy read-only NOT enforceable: installed agy has no --settings flag (need agy >= 1.5.20; run 'agy update'), or agy could not be started. Refusing to run.`n$($Help.Err)", $Utf8NoBom)
    Write-Status 1 "A" "readonly-guard-failed"; exit 1
}

# --- Build the one stream-json user message: prompt + inlined artifact. ---
$PromptText = [System.IO.File]::ReadAllText((& $ResolvePath $PromptFile), [System.Text.Encoding]::UTF8)
if ($StdinFile) {
    $Art = [System.IO.File]::ReadAllText((& $ResolvePath $StdinFile), [System.Text.Encoding]::UTF8)
    if ($Art.Length -gt 0) {
        $PromptText += "`n`n----- BEGIN ARTIFACT CONTENT -----`n" + $Art + "`n----- END ARTIFACT CONTENT -----`n"
    }
}
$wo = [System.Text.Json.JsonWriterOptions]::new()
$wo.Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
$ms = [System.IO.MemoryStream]::new()
$w = [System.Text.Json.Utf8JsonWriter]::new([System.IO.Stream]$ms, $wo)
$w.WriteStartObject(); $w.WriteString('event', 'user'); $w.WriteStartObject('message'); $w.WriteString('content', $PromptText); $w.WriteEndObject(); $w.WriteEndObject(); $w.Flush()
$InLine = [System.Text.Encoding]::UTF8.GetString($ms.ToArray()) + "`n"
[System.IO.File]::WriteAllText($TmpIn, $InLine, $Utf8NoBom)

$AgyArgs = @('--model', $Model, '--settings', $ReadonlySettings, '--print-timeout', '1200s',
             '--disable-slash-commands', '--input-format', 'stream-json', '--output-format', 'stream-json')
if ($SchemaFile) { $AgyArgs += @('--json-schema', $SchemaFile) }

# --- Main review call (read-only via per-call --settings deny-list). ---
$Run = Invoke-Agy $AgyArgs $InLine
$AgyExit = $Run.Exit
[System.IO.File]::WriteAllText($TmpOut, [string]$Run.Out, $Utf8NoBom)
[System.IO.File]::WriteAllText($TmpErr, [string]$Run.Err, $Utf8NoBom)

# --- Read the event stream (same rules as agy-call.sh). ---
$ResultCount = 0; $BadLines = 0; $ResultObj = $null; $InitCid = $null
$TextLines = New-Object System.Collections.Generic.List[string]
$AllResults = New-Object System.Collections.Generic.List[object]
foreach ($l in ([string]$Run.Out -split "\r?\n")) {
    if ($l -notmatch '\S') { continue }
    $o = $null
    try { $o = ConvertFrom-JsonText $l } catch {
        if ($l -match '^\s*[{\[]') { $BadLines++ } else { $TextLines.Add($l) }
        continue
    }
    if (-not (Test-IsObject $o)) { continue }
    $ev = Get-JsonProp $o 'event'
    if ((Test-IsString $ev) -and $ev.GetString() -ceq 'result') {
        $ResultCount++
        $ResultObj = Get-JsonProp $o 'result'   # last result event wins (content)
        if (Test-IsObject $ResultObj) { $AllResults.Add($ResultObj) }   # every one (identity)
    } elseif ((Test-IsString $ev) -and $ev.GetString() -ceq 'init' -and $null -eq $InitCid) {
        $c = Get-JsonProp $o 'conversation_id'
        if (Test-IsString $c) { $InitCid = $c.GetString() }
    }
}
if (Test-IsObject $ResultObj) {
    [System.IO.File]::WriteAllText($TmpResult, (ConvertTo-JsonText $ResultObj), $Utf8NoBom)
} else {
    $ResultObj = $null
    [System.IO.File]::WriteAllText($TmpResult, "", $Utf8NoBom)
}
$ResultStatus = if ($ResultObj) { Get-JsonToString (Get-JsonProp $ResultObj 'status') } else { $null }
$EnvError = if ($ResultObj) { Get-JsonToString (Get-JsonProp $ResultObj 'error') } else { $null }
$EnvMeta = ""
if ($ResultObj) {
    $parts = @()
    foreach ($k in @('code','statusCode','error_code','errorCode')) {
        $v = Get-JsonProp $ResultObj $k
        if ($null -ne $v -and $v.ValueKind -ne [System.Text.Json.JsonValueKind]::Null) { $parts += ('"' + $k + '":' + (ConvertTo-JsonText $v)) }
    }
    if ($parts.Count -gt 0) { $EnvMeta = '{' + ($parts -join ',') + '}' }
}

# --- Halt classification on failure (same ordered rules as agy-call.sh). ---
$HaltClass = ""
# agy's own deny-list tool refusals ("Permission denied for command(grep -n authentication
# …). Matches user-configured deny rule.") are read-only enforcement working, not errors:
# dropped before any pattern runs, as in agy-call.sh, so words inside a refused command
# can never classify the call.
# Only the refusal itself is cut out (from agy's optional "permission check failed for
# <tool> …:" lead-in through "Matches user-configured deny rule."), from stderr, plain
# stdout lines AND the result's .error; anything else on the same line (a real "HTTP 401")
# is kept. Both agy markers must be present. Same pattern, per line, as agy-call.sh.
# Each replacement is bounded to ONE refusal record (the body may not cross the end
# marker), so text between two refusals on one line is never swallowed — same rule as
# the control-character bound in agy-call.sh.
$DenyBody = '(?:(?!Matches user-configured deny rule).)*'
$DenyEventRe = '(permission check failed for [a-z_]+ ' + $DenyBody + ': )?Permission denied for (write_file|command|mcp)\(' + $DenyBody + 'Matches user-configured deny rule\.?'
function Remove-DenyEvents([string]$t) { return ((($t -split "\r?\n") | ForEach-Object { [regex]::Replace($_, $DenyEventRe, '[deny-list refusal]') }) -join "`n") }
$StderrText = Remove-DenyEvents ([string]$Run.Err)
if ($EnvError) {
    $EnvError = Remove-DenyEvents $EnvError
    # Nothing but tool refusals (and whitespace): not a call error.
    if (($EnvError -replace '\[deny-list refusal\]', '' -replace '\s', '') -eq '') { $EnvError = $null }
}
$SignalText = "$StderrText`n$EnvMeta`n$EnvError`n$(Remove-DenyEvents ($TextLines -join "`n"))"
$StrictAuth = $script:RulePatterns['strict_auth']
$Failed = ($AgyExit -ne 0) -or ($ResultCount -eq 0) -or ($ResultStatus -cne 'SUCCESS') -or [bool]$EnvError
if ($Failed) {
    # Ordered rules in classify-rules.json (providers.agy), as in agy-call.sh.
    $HaltClass = Get-RuleClass @{ signal = $SignalText; env_error = [string]$EnvError }
    if ($HaltClass) { }
    elseif (-not (Test-RuleAnyLine $SignalText $script:RulePatterns['timeout'] $false) -and ($ResultCount -eq 0 -or $BadLines -gt 0)) {
        $HaltClass = "F"   # malformed stream with no recognized error → one retry
    } else {
        $HaltClass = "G"   # timeout and anything else
    }
}
if (-not $HaltClass -and ($ResultCount -ne 1 -or $BadLines -gt 0)) { $HaltClass = "F" }

# --- Extract reviewer content from the result object. ---
function Test-IsFindings($e) {
    if (-not (Test-IsObject $e)) { return $false }
    return ($null -ne (Get-JsonProp $e 'summary') -and $null -ne (Get-JsonProp $e 'verdict') -and $null -ne (Get-JsonProp $e 'findings'))
}
function ConvertTo-FindingsObject($e) {
    # jq asobj: an object as-is; a string with an optional wrapping ```json fence parsed.
    if (Test-IsObject $e) { return $e }
    if (Test-IsString $e) {
        $t = $e.GetString() -replace '^\s*```(json)?\s*|\s*```\s*$', ''
        try { return (ConvertFrom-JsonText $t) } catch { return $null }
    }
    return $null
}
if (-not $HaltClass) {
    if (-not $SchemaFile) {
        $resp = Get-JsonProp $ResultObj 'response'
        $txt = if (Test-IsString $resp) { $resp.GetString() } else { "" }
        [System.IO.File]::WriteAllText($TmpReviewer, $txt, $Utf8NoBom)
        if ($txt -notmatch '\S') { $HaltClass = "G" }
    } else {
        $reviewerText = $null
        if (Test-IsFindings $ResultObj) {
            # Findings at the result root: keep only the reviewer fields.
            $ms2 = [System.IO.MemoryStream]::new()
            $w2 = [System.Text.Json.Utf8JsonWriter]::new([System.IO.Stream]$ms2, $wo)
            $w2.WriteStartObject()
            foreach ($k in @('summary','verdict','findings')) { $w2.WritePropertyName($k); (Get-JsonProp $ResultObj $k).WriteTo($w2) }
            $w2.WriteEndObject(); $w2.Flush()
            $reviewerText = ConvertTo-JsonText (ConvertFrom-JsonText ([System.Text.Encoding]::UTF8.GetString($ms2.ToArray()))) -Indented
        } else {
            foreach ($k in @('structured_output','structuredOutput','result','response','text','output')) {
                $cand = Get-JsonProp $ResultObj $k
                if ($null -eq $cand -or $cand.ValueKind -eq [System.Text.Json.JsonValueKind]::Null) { continue }
                $obj = ConvertTo-FindingsObject $cand
                if ($null -ne $obj -and (Test-IsFindings $obj)) { $reviewerText = ConvertTo-JsonText $obj -Indented; break }
            }
        }
        if ($null -eq $reviewerText) {
            [System.IO.File]::WriteAllText($TmpReviewer, "", $Utf8NoBom)
            $HaltClass = "G"
        } else {
            [System.IO.File]::WriteAllText($TmpReviewer, $reviewerText + "`n", $Utf8NoBom)
            try {
                $schemaRoot = ConvertFrom-JsonText ([System.IO.File]::ReadAllText($SchemaFile, [System.Text.Encoding]::UTF8))
                if (-not (Test-SchemaValue (ConvertFrom-JsonText $reviewerText) $schemaRoot)) { $HaltClass = "G" }
            } catch { $HaltClass = "G" }
        }
    }
}

# Strict auth evidence on stderr halts as A on EVERY result; overrides empty / F / G.
if ((-not $HaltClass -or $HaltClass -eq 'F' -or $HaltClass -eq 'G') -and (Test-RuleAnyLine $StderrText $StrictAuth $false)) { $HaltClass = "A" }

# --- Actual-model extraction (Class E). ---
function Get-Norm([string]$s) { return ($s.ToLowerInvariant() -replace '[^a-z0-9]', '') }
function Remove-VariantSuffix([string]$s) { return ($s -replace '\s*\([^)]*\)\s*$', '') }
$ModelActual = ""
# 1. Model id(s) from the result object: EVERY identity present — each non-empty scalar
#    AND every modelUsage key (so one field cannot hide another naming a fallback).
#    Identities come from EVERY result event, not only the last (an earlier event naming
#    a substitute must still halt E). An id containing CR/LF is shown escaped and prefixed
#    "<newline-in-id>" (as in agy-call.sh), so it can never normalize into a match → E.
function Get-EscapedId([string]$s) {
    if ($s -notmatch "[`r`n]") { return $s }
    return ('<newline-in-id>' + ($s -replace "`r", '\r' -replace "`n", '\n'))
}
$EnvelopeIds = @()
if ($AllResults.Count -gt 0) {
    $eids = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ro in $AllResults) {
        foreach ($k in @('model','model_id','modelId')) {
            $v = Get-JsonProp $ro $k
            if ((Test-IsString $v) -and $v.GetString().Length -gt 0) { $n = Get-EscapedId $v.GetString(); if (-not $eids.Contains($n)) { $eids.Add($n) } }
        }
        $mu = Get-JsonProp $ro 'modelUsage'
        if (Test-IsObject $mu) {
            foreach ($p in $mu.EnumerateObject()) { $n = $(if ($p.Name -eq '') { '<empty>' } else { Get-EscapedId $p.Name }); if (-not $eids.Contains($n)) { $eids.Add($n) } }
        }
    }
    $earr = $eids.ToArray(); [Array]::Sort($earr, [System.StringComparer]::Ordinal)
    $EnvelopeIds = @($earr)
}
# 2. agy's own per-conversation record (conversation id from the result, else init).
$cidCand = $null
if ($ResultObj) { $c = Get-JsonProp $ResultObj 'conversation_id'; if ((Test-IsString $c) -and $c.GetString().Length -gt 0) { $cidCand = $c.GetString() } }
if (-not $cidCand) { $cidCand = $InitCid }
$TranscriptIds = @()
if ($cidCand -and $cidCand -cmatch '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$') {
    $ConvId = $cidCand
    $T = Join-Path $HOME ".gemini/antigravity-cli/brain/$ConvId/.system_generated/logs/transcript.jsonl"
    # An unreadable transcript (permissions, or removed after Test-Path) just leaves this
    # evidence unavailable, as in agy-call.sh; it must not reach the script-level trap.
    $TText = $null
    if (Test-Path -LiteralPath $T -PathType Leaf) {
        try { $TText = [System.IO.File]::ReadAllText($T, [System.Text.Encoding]::UTF8) } catch { $TText = $null }
    }
    if ($null -ne $TText) {
        $TranscriptFile = $T
        $ids = New-Object System.Collections.Generic.List[string]
        $denied = 0
        foreach ($l in ($TText -split "\r?\n")) {
            if ($l -notmatch '\S') { continue }
            try { $o = ConvertFrom-JsonText $l } catch { continue }
            if (-not (Test-IsObject $o)) { continue }
            $src = Get-JsonProp $o 'source'; $typ = Get-JsonProp $o 'type'
            if ((Test-IsString $src) -and $src.GetString() -ceq 'MODEL' -and (Test-IsString $typ) -and $typ.GetString() -ceq 'PLANNER_RESPONSE') {
                $m = Get-JsonProp $o 'model'
                if ($null -ne $m) {
                    $id = if ((Test-IsString $m) -and $m.GetString().Length -gt 0) { Get-EscapedId $m.GetString() } else { '<empty>' }
                    if (-not $ids.Contains($id)) { $ids.Add($id) }
                }
            }
            $st = Get-JsonProp $o 'status'; $er = Get-JsonProp $o 'error'
            if ((Test-IsString $st) -and $st.GetString() -ceq 'ERROR' -and (Test-IsString $er) -and
                $er.GetString() -cmatch 'Permission denied for [a-z_]+\(' -and $er.GetString().Contains('deny rule')) { $denied++ }
        }
        $arr = $ids.ToArray(); [Array]::Sort($arr, [System.StringComparer]::Ordinal)
        $TranscriptIds = @($arr)
        $DeniedToolCalls = $denied
    }
}
function Test-Ids([string[]]$ids) {
    $reqBase = Get-Norm (Remove-VariantSuffix $Model)
    foreach ($id in $ids) {
        if (-not $id) { continue }
        if ($id -ceq '<empty>') { $script:HaltClass = "E" }
        elseif ((Get-Norm $id) -ceq $reqBase) { continue }
        elseif ((Get-Norm $id) -cne (Get-Norm $Model)) { $script:HaltClass = "E" }
    }
}
if ($EnvelopeIds.Count -gt 0) {
    # Envelope first for reporting, but EVERY available identity is checked (a transcript
    # naming a different serving model must not be hidden by a matching envelope).
    $allSet = New-Object 'System.Collections.Generic.List[string]'
    foreach ($i in @($EnvelopeIds) + @($TranscriptIds)) { if ($i -and -not $allSet.Contains($i)) { $allSet.Add($i) } }
    $allArr = $allSet.ToArray(); [Array]::Sort($allArr, [System.StringComparer]::Ordinal)
    $ModelSource = "envelope"; $ModelActual = ($allArr -join ","); Test-Ids $allArr
} elseif ($TranscriptIds.Count -gt 0) {
    $ModelSource = "transcript"; $ModelActual = ($TranscriptIds -join ","); Test-Ids $TranscriptIds
} elseif (-not $HaltClass) {
    # 3. Self-report: short fixed prompt (safe on the command line), same read-only settings.
    $SR = Invoke-Agy @('-p', 'Reply with ONLY your exact model identifier and nothing else.', '--model', $Model,
                       '--settings', $ReadonlySettings, '--print-timeout', '120s', '--disable-slash-commands') ""
    $srExit = if ($null -eq $SR.Exit) { -1 } else { $SR.Exit }
    [System.IO.File]::AppendAllText($TmpErr, "`n--- self-report call (exit $srExit) stderr ---`n$($SR.Err)", $Utf8NoBom)
    $first = @(([string]$SR.Out -split "\r?\n") | ForEach-Object { $_.Trim() } | Where-Object { $_ }) | Select-Object -First 1
    $ModelActual = if ($first) { [string]$first } else { "" }
    $allErr = Remove-DenyEvents ([System.IO.File]::ReadAllText($TmpErr, [System.Text.Encoding]::UTF8))
    if (Test-RuleAnyLine $allErr $StrictAuth $false) {
        $HaltClass = "A"; if (-not $ModelActual) { $ModelActual = "extraction-failed" }
    } elseif ($srExit -ne 0 -or -not $ModelActual) {
        $HaltClass = "E"; $ModelActual = "extraction-failed"
    } else {
        $ModelSource = "self-report"
        if ((Get-Norm (Remove-VariantSuffix $ModelActual)) -cne (Get-Norm (Remove-VariantSuffix $Model))) { $HaltClass = "E" }
    }
}

$ExitCode = switch ($HaltClass) { "A" { 1 } "B" { 2 } "C" { 3 } "D" { 4 } "E" { 5 } "F" { 6 } "G" { 7 } default { 0 } }
Write-Status $ExitCode $HaltClass $ModelActual
exit $ExitCode
