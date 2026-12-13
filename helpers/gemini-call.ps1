# gemini-call.ps1 — wrapper for Gemini CLI invocation per the cross-ai-review cycle.
# PowerShell version of gemini-call.sh; same interface and behavior.
#
# Interface (PowerShell parameter casing):
#   -Layer <int>            Layer index.
#   -Primitive <string>     P1 / P2 / P3 / P4 / P5 / P6.
#   -Phase <string>         semantic-iterate | semantic-cross-check | semantic-verify
#   -Outer <int>            Outer cycle index.
#   -Iter <int>             Inner iteration (only for -Role iterating).
#   -Role <iterating|cross-check|verify>
#   -Model <slug>           Requested model.
#   -ThinkingLevel <fast|standard|deep>
#                           Abstract thinking level. Validated and recorded only: Gemini CLI
#                           (checked through 0.70) has no thinking-budget flag, so
#                           native_thinking is always "unsupported" (CLI default applies).
#   -PromptFile <path>      Reviewer prompt file.
#   -StdinFile <path>       REQUIRED: file content piped via stdin (all review inputs).
#                           Gemini runs from an empty neutral directory and cannot read
#                           the repo, so the helper exits 8 without it.
#   -RunDir <path>          Run directory.
#   -CallStarted <ts>       Timestamp prefix.
#
# No override flag exists for actual-model extraction failure — the cycle halts as
# Class E unconditionally per methodology § Actual-model extraction failure.
#
# Output: JSON status object on stdout.
# Exit codes: 0=ok, 1-7=halt classes A-G, 8=invalid args.
#
# Requires PowerShell 7+ (pwsh): ProcessStartInfo.ArgumentList does not exist on
# Windows PowerShell 5.1, where every flag (including --approval-mode plan) would be dropped.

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
    [Parameter()]$PromptFile,
    [Parameter()]$StdinFile,
    # Schema mode (default ""): validate envelope's .response as /cross-ai-review findings JSON.
    # No-schema mode ("none"): treat .response as raw markdown. Used by /clarify with gemini analyst.
    [Parameter()]$Schema = "",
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
Import-ClassifyRules 'gemini' @('strict_auth')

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

if ($Role -eq "iterating" -and -not $PSBoundParameters.ContainsKey('Iter')) {
    Write-ArgError '-Iter required for -Role iterating'
}

if (-not (Test-Path $PromptFile)) {
    Write-ArgError "prompt file not found: $PromptFile"
}

if (-not $StdinFile) {
    Write-ArgError '-StdinFile required: gemini runs from an empty neutral directory and cannot read the repo'
}
if (-not (Test-Path $StdinFile)) {
    Write-ArgError "stdin file not found: $StdinFile"
}

# Thinking level is validated by the parameter set only: Gemini CLI has no
# thinking-budget flag, so nothing is passed and the audit records "unsupported".

# Schema mode needs the findings schema file for validation (-Schema "" = default path).
# JSON is parsed with System.Text.Json.JsonDocument, not ConvertFrom-Json, for
# validation: JsonDocument keeps exact JSON types (ConvertFrom-Json turns date-shaped
# strings into DateTime and unwraps a top-level array), compares property names
# case-sensitively, and rejects trailing content, so "exactly one JSON value" matches
# the jq validator's `length == 1`. Every parse in this helper goes through
# ConvertFrom-JsonText, and every property read through Get-JsonProp, so there is one
# set of JSON semantics: exact (case-sensitive) names, last duplicate wins (as jq), and
# jq's nesting limit (10000) instead of .NET's default 64, which would stop parsing early
# and hide later evidence.
$JsonOpts = [System.Text.Json.JsonDocumentOptions]::new()
$JsonOpts.MaxDepth = 10000
function ConvertFrom-JsonText([string]$text) {
    return [System.Text.Json.JsonDocument]::Parse([string]$text, $JsonOpts).RootElement
}
# Property value by exact name (last occurrence wins, as jq), or $null when absent or
# when $e is not an object.
function Get-JsonProp([System.Text.Json.JsonElement]$e, [string]$name) {
    if ($e.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $null }
    $found = $null
    foreach ($p in $e.EnumerateObject()) { if ($p.Name -ceq $name) { $found = $p } }
    if ($null -eq $found) { return $null }
    return $found.Value
}
# True for a present value that jq's `//` keeps (anything but absent, null or false).
function Test-JsonTruthy($e) {
    return ($null -ne $e -and $e.ValueKind -ne [System.Text.Json.JsonValueKind]::Null -and
            $e.ValueKind -ne [System.Text.Json.JsonValueKind]::False)
}
# JSON text like `jq -c` (compact; strings decoded and re-escaped minimally), or like
# `jq` (2-space indented) with -Indented. Used so text classification sees the same
# evidence as gemini-call.sh.
function ConvertTo-JsonText([System.Text.Json.JsonElement]$e, [switch]$Indented) {
    $wo = [System.Text.Json.JsonWriterOptions]::new()
    $wo.Indented = [bool]$Indented
    $wo.Encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    $ms = [System.IO.MemoryStream]::new()
    $w = [System.Text.Json.Utf8JsonWriter]::new([System.IO.Stream]$ms, $wo)
    $e.WriteTo($w); $w.Flush()
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
}
$SchemaRoot = $null
if ($Schema -ne "none") {
    $SchemaFile = if ($Schema) { $Schema } else { Join-Path $HOME ".claude/cross-ai-review-schema.json" }
    if (-not (Test-Path -LiteralPath $SchemaFile)) {
        Write-ArgError "schema file not found: $($SchemaFile -replace '\\','/')"
    }
    # The schema must be exactly one JSON object: an empty or malformed file would
    # otherwise validate nothing.
    try { $SchemaRoot = ConvertFrom-JsonText ([string](Get-Content -LiteralPath $SchemaFile -Raw -Encoding UTF8)) } catch { $SchemaRoot = $null }
    if ($null -eq $SchemaRoot -or $SchemaRoot.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
        Write-ArgError "schema file is not a single JSON object: $($SchemaFile -replace '\\','/')"
    }
}

# Findings-schema validator: the JSON-Schema subset the schema file uses (type incl.
# nullable lists, enum, required, properties, additionalProperties:false, items).
# Same rules as the jq validator in gemini-call.sh / grok-call.sh / agy-call.sh.
# Both the value and the schema are JsonElement. Supported enum values are strings,
# null and booleans (all the findings schema uses); numeric enums compare as doubles
# (literal text when out of range), which is not bit-exact with jq's arbitrary-precision
# number comparison.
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
            # Out-of-range literals (e.g. 1e400) would both become Infinity as doubles;
            # compare those by their literal text so distinct values never collapse.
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
# TryGetProperty has string / ReadOnlySpan<char> / ReadOnlySpan<byte> overloads, so the
# name is cast to [string] and the out variable is a typed JsonElement; with an untyped
# $null variable PowerShell cannot pick an overload and throws.
function Test-SchemaValue([System.Text.Json.JsonElement]$v, [System.Text.Json.JsonElement]$sch) {
    # Fail closed: a method error inside an `if` condition is otherwise non-terminating
    # and the check would be skipped (validator returning $true). With Stop it throws
    # to the caller's catch, which records G.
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
        # Duplicate property names: the LAST occurrence is the effective value, as in jq.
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

# Strip ONLY a wrapping code fence: an opening ``` / ```json first line and a closing
# ``` last line (trailing spaces/tabs/CR allowed). Inner fences, blank lines and an
# unmatched fence are kept. Same rule as the awk stripper in gemini-call.sh; trailing
# newlines are dropped before AND after stripping, as bash's two $(...) substitutions do.
function Remove-WrappingFence([string]$text) {
    $lines = $text.TrimEnd("`n") -split "`n"
    if ($lines.Count -ge 2 -and $lines[0] -cmatch '^```(json)?[ \t\r]*$' -and $lines[-1] -cmatch '^```[ \t\r]*$') {
        if ($lines.Count -eq 2) { return "" }
        return ($lines[1..($lines.Count - 2)] -join "`n").TrimEnd("`n")
    }
    return ($lines -join "`n")
}

# Split text holding one or more concatenated JSON values (as jq reads a file) into the
# parsed values, in order. Stops at the first value that does not parse, keeping the
# values before it — jq likewise processes the valid prefix and then errors.
function Get-JsonValues([string]$text) {
    $vals = New-Object System.Collections.Generic.List[System.Text.Json.JsonElement]
    $i = 0; $n = $text.Length
    while ($true) {
        while ($i -lt $n -and [char]::IsWhiteSpace($text[$i])) { $i++ }
        if ($i -ge $n) { break }
        $start = $i; $depth = 0; $inStr = $false; $esc = $false
        if ($text[$i] -eq '{' -or $text[$i] -eq '[') {
            for (; $i -lt $n; $i++) {
                $c = $text[$i]
                if ($inStr) { if ($esc) { $esc = $false } elseif ($c -eq '\') { $esc = $true } elseif ($c -eq '"') { $inStr = $false } }
                elseif ($c -eq '"') { $inStr = $true }
                elseif ($c -eq '{' -or $c -eq '[') { $depth++ }
                elseif ($c -eq '}' -or $c -eq ']') { $depth--; if ($depth -eq 0) { $i++; break } }
            }
        } elseif ($text[$i] -eq '"') {
            for ($i++; $i -lt $n; $i++) {
                $c = $text[$i]
                if ($esc) { $esc = $false } elseif ($c -eq '\') { $esc = $true } elseif ($c -eq '"') { $i++; break }
            }
        } else {
            while ($i -lt $n -and -not [char]::IsWhiteSpace($text[$i]) -and $text[$i] -ne '{' -and $text[$i] -ne '[' -and $text[$i] -ne '"') { $i++ }
        }
        try { $vals.Add((ConvertFrom-JsonText $text.Substring($start, $i - $start))) } catch { break }
    }
    return ,$vals
}
# True when stdout is exactly one JSON value and that value is an object (the envelope).
function Test-SingleJsonObject([string]$text) {
    $v = Get-JsonValues $text
    if ($v.Count -ne 1 -or $v[0].ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { return $false }
    # Get-JsonValues keeps a valid prefix; make sure nothing unparsed follows it.
    try { $null = ConvertFrom-JsonText $text.Trim(); return $true } catch { return $false }
}

$TmpOut = Join-Path $RunDir ".tmp-$CallStarted-out.json"
$TmpReviewer = Join-Path $RunDir ".tmp-$CallStarted-reviewer.json"
$TmpErr = Join-Path $RunDir ".tmp-$CallStarted-err"

$Prompt = Get-Content -LiteralPath $PromptFile -Raw -Encoding UTF8

# Absolutize output paths: gemini runs from a neutral directory (below).
# Resolve against PowerShell's current location (what the caller's relative
# -RunDir means), not the process working directory, which Set-Location does
# not change.
$ResolvePath = { param($p) $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p) }
$TmpOut = & $ResolvePath $TmpOut
$TmpReviewer = & $ResolvePath $TmpReviewer
$TmpErr = & $ResolvePath $TmpErr

# Neutral working directory. Gemini CLI >= 0.70 refuses headless runs in an
# untrusted folder AND overrides --approval-mode plan to "default" there.
# --skip-trust fixes both, but trusting a folder loads its .gemini/ settings
# (which can declare MCP servers). Trust an EMPTY temp dir, never the reviewed repo;
# gemini needs no file access (artifact arrives on stdin).
$NeutralDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cair-gemini." + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $NeutralDir | Out-Null

# Resolve how to start the CLI without a shell. Process.Start with UseShellExecute=$false
# can only start an executable image, but on Windows `npm install -g` puts a .cmd shim on
# PATH (gemini.cmd). For a shim written by npm's cmd-shim, run node on the script the shim
# names ("%dp0%\node_modules\...\gemini.js"). Never go through cmd.exe: it re-parses the
# command line, so prompt text could become extra flags. Returns the executable followed by
# any leading arguments (the script path), or just the bare name if nothing resolves (the
# launch then fails and is recorded as G with the reason). Same function as codex-call.ps1.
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
$Launch = @(Resolve-CliLaunch "gemini")

# Invoke Gemini. Required flags: --approval-mode plan, --skip-trust (neutral dir only), --output-format json.
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$ProcessInfo = New-Object System.Diagnostics.ProcessStartInfo
$ProcessInfo.FileName = $Launch[0]
$ProcessInfo.WorkingDirectory = $NeutralDir
$ProcessInfo.RedirectStandardInput = $true
$ProcessInfo.RedirectStandardOutput = $true
$ProcessInfo.RedirectStandardError = $true
$ProcessInfo.StandardInputEncoding = $Utf8NoBom
$ProcessInfo.StandardOutputEncoding = $Utf8NoBom
$ProcessInfo.StandardErrorEncoding = $Utf8NoBom
$ProcessInfo.UseShellExecute = $false
$GeminiArgs = @($Launch | Select-Object -Skip 1) + @("-p", $Prompt, "-m", $Model, "--approval-mode", "plan", "--skip-trust", "--output-format", "json")
foreach ($arg in $GeminiArgs) { $ProcessInfo.ArgumentList.Add($arg) }
if ($ProcessInfo.ArgumentList.Count -ne $GeminiArgs.Count) {
    Remove-Item -Recurse -Force $NeutralDir -ErrorAction SilentlyContinue
    Write-ArgError 'argument list not applied (PowerShell 7+ required)'
}

$Proc = New-Object System.Diagnostics.Process
$Proc.StartInfo = $ProcessInfo
$GeminiExit = $null
$StdoutCapture = ""
$StderrCapture = ""
$StdinContent = [string](Get-Content -LiteralPath $StdinFile -Raw -Encoding UTF8)
$Launched = $false
try {
    $Proc.Start() | Out-Null
    $Launched = $true
} catch {
    # Launch failure (gemini not on PATH as an executable — e.g. an npm .cmd shim, which
    # Process.Start cannot run without a shell). Recorded on the stderr file → G below.
    $StderrCapture = "helper: failed to launch gemini: $($_.Exception.Message)"
}
if ($Launched) {
    # Start reading both output streams BEFORE writing stdin, so neither pipe buffer
    # can fill and deadlock while the artifact is still being written.
    $StdoutTask = $Proc.StandardOutput.ReadToEndAsync()
    $StderrTask = $Proc.StandardError.ReadToEndAsync()
    # A stdin write can fail (broken pipe) when gemini exits early, e.g. on an auth
    # error; its own output, envelope and exit code must still be classified.
    $StdinError = ""
    try { $Proc.StandardInput.Write($StdinContent) } catch { $StdinError = $_.Exception.Message }
    try { $Proc.StandardInput.Close() } catch { }
    $Proc.WaitForExit()
    $StdoutCapture = $StdoutTask.GetAwaiter().GetResult()
    $StderrCapture = $StderrTask.GetAwaiter().GetResult()
    if ($StdinError) { $StderrCapture += "`nhelper: artifact write to stdin failed: $StdinError" }
    $GeminiExit = $Proc.ExitCode
}
Remove-Item -Recurse -Force $NeutralDir -ErrorAction SilentlyContinue

$StdoutCapture | Out-File -FilePath $TmpOut -Encoding UTF8 -NoNewline
$StderrCapture | Out-File -FilePath $TmpErr -Encoding UTF8 -NoNewline

# Halt-signal classification
$HaltClass = ""
# -Force: on Unix pwsh a leading-dot name (.tmp-…) is "hidden" and Get-Item without
# -Force cannot see it, which would make every successful output look empty.
$OutSize = if (Test-Path -LiteralPath $TmpOut) { (Get-Item -Force -LiteralPath $TmpOut).Length } else { 0 }
# Prepaid-credit (402) evidence may be on stderr OR in the stdout envelope's .error.
# Like gemini-call.sh's `jq -c '.error // empty'`: the .error of EVERY JSON value printed
# (concatenated envelopes included), not just a single parsed envelope.
# Each value's .error is rendered as compact JSON with strings decoded (jq -c), so
# escapes such as u or extra whitespace cannot change which pattern matches.
$StdoutValues = Get-JsonValues $StdoutCapture
$StdoutIsEnvelope = Test-SingleJsonObject $StdoutCapture
$EnvErrorList = New-Object System.Collections.Generic.List[string]
foreach ($val in $StdoutValues) {
    $ee = Get-JsonProp $val 'error'
    if (Test-JsonTruthy $ee) { $EnvErrorList.Add((ConvertTo-JsonText $ee)) }
}
$EnvErrorPre = $EnvErrorList -join "`n"
$CreditText = "$StderrCapture`n$EnvErrorPre"
# Authentication / permission (Class A) is checked FIRST on the same evidence, so an
# auth failure that also mentions payment never becomes B (provider fallback).
# Status numbers count only in HTTP/status/code context (never a bare number such as
# a reset duration "Resets in 403 seconds").
# The ordered rules live in classify-rules.json (providers.gemini): hard auth/account
# signals first (pattern strict_auth, including IneligibleTier — Google no longer serves
# this Gemini CLI sign-in; the user must switch to agy or an API key); "billing issue" and
# bare "permission denied" only after the B/C/D checks find nothing.
# One ordered taxonomy check, used for stderr + envelope .error on the non-zero path
# AND for the envelope .error on the exit-0 path. Returns "" when nothing matches.
function Get-HaltClassFromText([string]$t) { return (Get-RuleClass @{ signal = $t }) }
if ($GeminiExit -ne 0 -or $OutSize -eq 0) {
    $HaltClass = Get-HaltClassFromText $CreditText
    if ($HaltClass) { }
    elseif ($StderrCapture -match "Ripgrep is not available" -and $OutSize -gt 0) { }
    # No taxonomy signal and stdout is not one JSON object: a malformed shape → F (one
    # retry), the same class the exit-0 path gives it below (as gemini-call.sh).
    elseif ($OutSize -gt 0 -and -not $StdoutIsEnvelope) { $HaltClass = "F" }
    else { $HaltClass = "G" }
}

# Parse envelope and extract reviewer JSON
$ModelActual = ""
$NativeThinking = "unsupported"
# stdout must be exactly ONE JSON object (the envelope), as in gemini-call.sh: concatenated,
# array-wrapped or non-JSON output is a malformed shape → F (one retry). The envelope stays a
# JsonElement (no ConvertFrom-Json re-parse), so property names are exact, as in jq.
if (-not $HaltClass -and $OutSize -gt 0 -and -not $StdoutIsEnvelope) { $HaltClass = "F" }
if (-not $HaltClass -and $OutSize -gt 0) {
    try {
        $Envelope = $StdoutValues[0]
        if (Test-JsonTruthy (Get-JsonProp $Envelope 'error')) {
            # As gemini-call.sh's `.error // empty`: any present error other than null/false
            # (including 0, "" and []) takes the error path. Same ordered taxonomy check on the
            # same combined stderr + envelope evidence; only an unmatched error is G.
            $HaltClass = Get-HaltClassFromText $CreditText
            if (-not $HaltClass) { $HaltClass = "G" }
        } else {
            # As `jq -r '.response // empty'`: a string as-is, another JSON value as
            # indented JSON text, absent/null/false as empty.
            $RespEl = Get-JsonProp $Envelope 'response'
            $Response = if (-not (Test-JsonTruthy $RespEl)) { "" }
                        elseif ($RespEl.ValueKind -eq [System.Text.Json.JsonValueKind]::String) { $RespEl.GetString() }
                        else { ConvertTo-JsonText $RespEl -Indented }
            $ResponseClean = Remove-WrappingFence $Response
            if ($Schema -eq "none") {
                # No-schema mode: write raw markdown response; caller (e.g. /clarify) parses it.
                "$ResponseClean`n" | Out-File -FilePath $TmpReviewer -Encoding utf8NoBOM -NoNewline
            } else {
                # Schema mode: exactly one JSON value, valid against the schema file (not
                # PowerShell truthiness: an approve with findings: [] is valid).
                try {
                    $Reviewer = ConvertFrom-JsonText $ResponseClean
                    if (Test-SchemaValue $Reviewer $SchemaRoot) {
                        "$ResponseClean`n" | Out-File -FilePath $TmpReviewer -Encoding utf8NoBOM -NoNewline
                    } else {
                        $HaltClass = "G"
                    }
                } catch {
                    $HaltClass = "G"
                }
            }
        }
    } catch {
        $HaltClass = "G"
    }
}

# Actual model — read from the envelope on EVERY call, including error envelopes, so a
# reported mismatch is Class E and overrides any B/C/D/F/G classification.
$ModelMismatch = $false
if ($OutSize -gt 0) {
    # Same rule as gemini-call.sh's jq: for EVERY JSON value printed (concatenated
    # envelopes included), every key of an object value's .stats.models is compared,
    # case-sensitively; keys are listed per value in sorted (ordinal) order, an empty key
    # is shown as <empty> and never matches. JsonDocument keeps empty and case-variant keys.
    $ModelKeys = New-Object System.Collections.Generic.List[string]
    foreach ($val in $StdoutValues) {
        $mo = Get-JsonProp (Get-JsonProp $val 'stats') 'models'
        if ($null -eq $mo -or $mo.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) { continue }
        $names = New-Object System.Collections.Generic.SortedSet[string] ([System.StringComparer]::Ordinal)
        foreach ($p in $mo.EnumerateObject()) { $null = $names.Add($p.Name) }
        foreach ($k in $names) {
            $ModelKeys.Add($(if ($k -eq "") { "<empty>" } else { $k }))
            if ($k -cne $Model) { $ModelMismatch = $true }
        }
    }
    if ($ModelKeys.Count -gt 0) { $ModelActual = $ModelKeys -join "," }
}

# Auth evidence on stderr halts as A even on native exit 0 with a usable response and no
# envelope .error. Strict signals only — bare "permission denied" is excluded because a
# read-only tool refusal can print it on an otherwise successful call. Also overrides an
# F / G from malformed output; B/C/D keep their class; a model mismatch still overrides as E.
if ((-not $HaltClass -or $HaltClass -eq "F" -or $HaltClass -eq "G") -and (Test-RuleAnyLine $StderrCapture $script:RulePatterns['strict_auth'] $false)) {
    $HaltClass = "A"
}

# Class E — extraction failure halts unconditionally on an otherwise successful call
# (no override in v1); a mismatch halts on any call.
if (-not $ModelActual -and -not $HaltClass) {
    $HaltClass = "E"
    $ModelActual = "extraction-failed"
}
elseif ($ModelMismatch) {
    $HaltClass = "E"
}

$ExitCode = switch ($HaltClass) {
    "A" { 1 } "B" { 2 } "C" { 3 } "D" { 4 }
    "E" { 5 } "F" { 6 } "G" { 7 }
    default { 0 }
}

# ConvertTo-Json escapes paths and model_actual (envelope data).
$Status = [ordered]@{
    exit_code       = $ExitCode
    output_file     = ($TmpOut -replace '\\','/')
    reviewer_file   = ($TmpReviewer -replace '\\','/')
    stderr_file     = ($TmpErr -replace '\\','/')
    model_actual    = $ModelActual
    native_thinking = $NativeThinking
    halt_class      = $(if ($HaltClass) { $HaltClass } else { $null })
}
Write-Output ($Status | ConvertTo-Json -Compress)
exit $ExitCode
